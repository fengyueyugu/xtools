import AppKit
import Foundation

struct FanReading: Decodable, Identifiable {
    let id: Int
    let rpm, minimum, maximum, target, mode: Int
    let writable: Bool

    var modeLabel: String {
        switch mode {
        case 0: return "系统自动"
        case 3: return "固件接管（模式 3）"
        case 1: return "手动控制"
        default: return "模式未知"
        }
    }
}

struct FanSnapshot: Decodable {
    let model: String
    let custom: Bool
    let fans: [FanReading]
    var temperature: Double? = nil
    var sensorCount: Int? = nil
}

enum FanAuthorizationMode: String, CaseIterable {
    case administrator, touchID, remembered
}

struct FanAuthorizationState {
    var mode: FanAuthorizationMode = .administrator
    var installed = false
    var touchID = false
    var note = ""
}

struct FanOperation {
    let index: Int32
    var rpm: Int32 = 0
    var seconds: Int32 = 0
    var keeper: Int32 = 0

    var arguments: [String] {
        if seconds == 0 { return ["auto", String(index)] }
        return ["boost", String(index), String(rpm), String(seconds), String(keeper)]
    }
}

@MainActor protocol FanAuthorizing: AnyObject {
    func status() -> FanAuthorizationState
    func configure(_ mode: FanAuthorizationMode) async -> String?
    func perform(_ operation: FanOperation, mode: FanAuthorizationMode) async -> (Int32, String)
    func cancelAuthentication()
}

@MainActor final class FanController: ObservableObject {
    private let access: FanAuthorizing?
    @Published private(set) var authorizationState = FanAuthorizationState()
    var authorizationMode: FanAuthorizationMode { authorizationState.mode }
    var serviceInstalled: Bool { authorizationState.installed }
    var touchIDAvailable: Bool { authorizationState.touchID }
    var authorizationNote: String { authorizationState.note }

    @Published private(set) var snapshot: FanSnapshot?
    @Published private(set) var thermalHistory: [FanTemperaturePoint] = []
    @Published private(set) var readError: String?
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published private(set) var mayStop = false
    @Published private(set) var targetConfirmed = false
    @Published private(set) var receipt: FanReceipt?
    private let prefs: UserDefaults
    private static let receiptKey = "fans.lastControlReceipt"
    private var observation: Process?
    private var observationInput: FileHandle?
    private var observerVersion = 0
    private var keeper: Process?
    private var keeperInput: FileHandle?
    private var authorization: Process?
    private var desired: [Int: Int] = [:]
    private let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/XToolsFan")

    init(prefs: UserDefaults = .standard, access: FanAuthorizing? = nil) {
        self.access = access
        self.prefs = prefs
        if let data = prefs.data(forKey: Self.receiptKey),
           var previous = try? JSONDecoder().decode(FanReceipt.self, from: data) {
            if let report = previous.temperature, !report.isSane { previous.temperature = nil }
            if [.requested, .returning].contains(previous.state) {
                previous.state = .interrupted
                previous.detail = "上次进程退出前未获得最终回执，请核对当前模式。"
            }
            receipt = previous
        }
    }

    func refreshAuthorization() {
        guard !busy, let access else { return }
        authorizationState = access.status()
    }

    func configureAuthorization(_ mode: FanAuthorizationMode) {
        guard !busy, !mayStop, let access else { return }
        if mode == .administrator && !serviceInstalled { return }
        busy = true
        authorizationState.note = "等待系统管理员授权…"
        Task {
            let result = await access.configure(mode)
            var state = access.status()
            if let result { state.note = result }
            authorizationState = state
            busy = false
            setPageVisible(pageVisible)
        }
    }

    private func record(_ update: FanReceipt?) {
        guard let update, update != receipt else { return }
        receipt = update
        if let data = try? JSONEncoder().encode(update) { prefs.set(data, forKey: Self.receiptKey) }
    }

    private var pageVisible = false

    static func needsSamples(visible: Bool, controlling: Bool) -> Bool { visible || controlling }

    func setPageVisible(_ visible: Bool) {
        pageVisible = visible
        if Self.needsSamples(visible: visible, controlling: busy || mayStop) {
            observe()
        } else if observation != nil { stopObserving() }
    }

    func observe() {
        guard observation == nil else { return }
        observerVersion &+= 1
        let version = observerVersion
        let task = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        task.executableURL = helper
        task.arguments = ["monitor"]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = errors
        do { try task.run() } catch {
            readError = "无法启动风扇读数。\(error.localizedDescription)"
            return
        }
        observation = task
        observationInput = input.fileHandleForWriting
        readError = nil
        // A blocking pipe reader sleeps between samples and exists only while this page is visible.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var pending = Data()
            let handle = output.fileHandleForReading
            while true {
                let bytes = handle.availableData
                if bytes.isEmpty { break }
                pending.append(bytes)
                while let newline = pending.firstIndex(of: 10) {
                    let line = pending[..<newline]
                    if let sample = try? JSONDecoder().decode(FanSnapshot.self, from: line) {
                        DispatchQueue.main.async { [weak self] in self?.accept(sample, version: version) }
                    }
                    pending.removeSubrange(...newline)
                }
            }
            let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.observerVersion == version else { return }
                self.observation = nil
                self.observationInput = nil
                self.readError = detail.isEmpty ? "读数已中断，请重试。" : detail
            }
        }
    }

    private func accept(_ sample: FanSnapshot, version: Int) {
        guard version == observerVersion else { return }
        snapshot = sample
        if let value = sample.temperature, FanTemperatureReport.valid(value) {
            let now = ProcessInfo.processInfo.systemUptime
            thermalHistory = Array(thermalHistory.suffix(47)) + [FanTemperaturePoint(seconds: now, celsius: value)]
        } else if !thermalHistory.isEmpty { thermalHistory = [] }
        readError = nil
        if mayStop, !desired.isEmpty {
            var update = receipt
            update?.observe(sample)
            record(update)
            targetConfirmed = desired.allSatisfy { id, target in
                sample.fans.contains { $0.id == id && $0.mode == 1 && abs($0.target - target) <= 80 }
            }
        }
    }

    func retryObservation() {
        stopObserving()
        observe()
    }

    func stopObserving() {
        observerVersion &+= 1
        try? observationInput?.close()
        observationInput = nil
        observation = nil
        snapshot = nil
        thermalHistory = []
    }

    func boost(index: Int, rpm: Int, minutes: Int) {
        guard !busy, let sample = snapshot, [1, 5, 10, 30].contains(minutes) else { return }
        let chosen = sample.fans.filter { index == -1 || $0.id == index }
        guard !chosen.isEmpty, chosen.allSatisfy({ $0.writable && $0.mode == 0 && $0.maximum > $0.minimum }) else {
            message = "请先确认所选风扇支持控制并处于系统自动模式。"; return
        }
        guard rpm == 0 || (sample.custom &&
                chosen.allSatisfy { rpm >= max($0.minimum, $0.target, $0.rpm) && rpm <= $0.maximum }) else {
            message = "自定义目标需要位于硬件范围内，并高于当前系统需求。"; return
        }
        let child = Process(), pipe = Pipe()
        child.executableURL = helper
        child.arguments = ["keeper"]
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        do { try child.run() } catch { message = error.localizedDescription; return }
        keeper = child
        keeperInput = pipe.fileHandleForWriting
        desired = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id, rpm == 0 ? $0.maximum : rpm) })
        var request = FanReceipt(model: sample.model, fanIDs: chosen.map(\.id), targets: desired, minutes: minutes)
        request.requestedTemperature = sample.temperature.flatMap { FanTemperatureReport.valid($0) ? $0 : nil }
        record(request)
        mayStop = true
        authorize(FanOperation(index: Int32(index), rpm: Int32(rpm), seconds: Int32(minutes * 60),
                               keeper: child.processIdentifier))
    }

    func automatic(index: Int) {
        if mayStop {
            var update = receipt
            update?.state = .returning
            record(update)
            access?.cancelAuthentication()
            stopLease()
            message = "正在交还系统控制…"
        } else if !busy, let sample = snapshot {
            let ids = sample.fans.filter { index == -1 || $0.id == index }.map(\.id)
            guard !ids.isEmpty else { return }
            var update = FanReceipt(model: sample.model, fanIDs: ids, targets: [:], minutes: nil)
            update.state = .returning
            record(update)
            authorize(FanOperation(index: Int32(index)))
        }
    }

    private func stopLease() {
        try? keeperInput?.close()
        keeperInput = nil
        keeper = nil
        mayStop = false
        targetConfirmed = false
        desired.removeAll()
    }

    // The authorization dialog is scoped to this invocation. The root shell copies the
    // nested signed executable to a root-only directory and checks its build fingerprint
    // before running it. No user-writable executable path is launched as root.
    private static let launcher = #"""
    set -eu
    umask 077
    base=/private/var/run/local.xtools.fan-snapshots
    /bin/mkdir -p "$base"
    [ -d "$base" ] && [ ! -L "$base" ] && [ "$(/usr/bin/stat -f '%u:%Lp' "$base")" = 0:700 ] || exit 1
    now=$(/bin/date +%s)
    for old in "$base"/lease.????????; do
        [ -d "$old" ] && [ ! -L "$old" ] || continue
        modified=$(/usr/bin/stat -f %m "$old") || continue
        if [ "$((now - modified))" -gt 3600 ]; then
            /bin/rm -f "$old/fan"
            /bin/rmdir "$old" 2>/dev/null || :
        fi
    done
    stage=$(/usr/bin/mktemp -d "$base/lease.XXXXXXXX")
    trap '/bin/rm -f "$stage/fan"; /bin/rmdir "$stage" 2>/dev/null || :' EXIT
    /bin/cp "$1" "$stage/fan"
    /bin/chmod 700 "$stage/fan"
    digest=$(/usr/bin/shasum -a 256 "$stage/fan" | /usr/bin/cut -d ' ' -f 1)
    [ "$digest" = "$2" ] || { echo '风扇组件校验失败，请重新安装 XTools' >&2; exit 1; }
    shift 2
    "$stage/fan" "$@"
    """#

    private static let administratorRequest = """
    on run inputs
      set cmd to "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " & quoted form of (item 1 of inputs) & " xtools-fan"
      repeat with i from 2 to count of inputs
        set cmd to cmd & " " & quoted form of (item i of inputs)
      end repeat
      with timeout of 2100 seconds
        return do shell script cmd with administrator privileges with prompt "XTools 需要授权以调整风扇，结束时将恢复系统自动控制。"
      end timeout
    end run
    """

    private func authorize(_ operation: FanOperation) {
        let mode = authorizationMode
        if mode != .administrator {
            guard let access else {
                finishRequest(status: 1, detail: "风扇服务不可用。")
                return
            }
            busy = true
            message = mode == .touchID ? "等待 Touch ID 验证…" : "等待风扇服务确认…"
            Task {
                guard operation.seconds == 0 || mayStop else {
                    finishRequest(status: 1, detail: "操作已取消。")
                    return
                }
                let (status, detail) = await access.perform(operation, mode: mode)
                finishRequest(status: status, detail: detail)
                refreshAuthorization()
            }
            return
        }
        guard let digest = Bundle.main.object(forInfoDictionaryKey: "XToolsFanSHA256") as? String,
              digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
            finishRequest(status: 1, detail: "风扇组件缺少构建签名信息。")
            return
        }
        let task = Process(), out = Pipe(), err = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", Self.administratorRequest, Self.launcher, helper.path, digest] + operation.arguments
        task.standardOutput = out
        task.standardError = err
        task.terminationHandler = { [weak self] completed in
            let data = (completed.terminationStatus == 0 ? out : err).fileHandleForReading.readDataToEndOfFile()
            let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.finishRequest(status: completed.terminationStatus, detail: detail)
            }
        }
        do {
            try task.run()
            authorization = task
            busy = true
            message = "等待管理员授权和硬件确认…"
        } catch {
            finishRequest(status: 1, detail: error.localizedDescription)
        }
    }

    private func finishRequest(status: Int32, detail: String) {
        var update = receipt
        update?.finish(status: status, output: detail)
        record(update)
        stopLease()
        busy = false
        authorization = nil
        setPageVisible(pageVisible)
        let receiptMessage = update?.detail ?? ""
        message = receiptMessage.isEmpty ? "操作已结束，请核对当前模式。" : receiptMessage
    }
}
