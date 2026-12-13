import CryptoKit
import Foundation
import LocalAuthentication
import Security
import ServiceManagement

extension FanController {
    static let shared = FanController(access: FanAuthorization())
    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}

extension FanAuthorizationState {
    static func installed(arguments args: [String], client: String, uid: uid_t, disabled: Bool) -> Self {
        let executable = "/Library/PrivilegedHelperTools/\(fanServiceLabel)/XToolsFanService"
        guard args.count == 4, args[0] == executable, let mode = FanAuthorizationMode(rawValue: args[3]),
              mode != .administrator else {
            return Self(installed: true, note: "无法识别风扇服务，请检查安装。")
        }
        guard args[1] == String(uid) else {
            return Self(installed: true, note: "风扇服务已由其他账户设置，请由原账户撤销。")
        }
        guard client.count == 40, args[2] == client else {
            return Self(installed: true, note: "风扇授权属于其他构建，请重新选择快捷方式或撤销旧授权。")
        }
        guard !disabled else {
            return Self(installed: true, note: "风扇服务已停用，请检查「登录项与扩展」。")
        }
        return Self(mode: mode, installed: true)
    }
}

/// Pin the running client instead of trusting a mutable path or bundle identifier.
struct FanSigningIdentity {
    let cdHash: String
    let hardened: Bool
    let metadata: [String: Any]

    static func current() -> Self? {
        var process: SecCode?
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &process) == errSecSuccess, let process,
              SecCodeCheckValidity(process, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(process, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any],
              let hash = info[kSecCodeInfoUnique as String] as? Data, hash.count == 20,
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber else { return nil }
        return Self(cdHash: hash.map { String(format: "%02x", $0) }.joined(),
                    hardened: flags.uint32Value & SecCodeSignatureFlags.runtime.rawValue != 0,
                    metadata: info[kSecCodeInfoPList as String] as? [String: Any] ?? [:])
    }

    func digest(_ key: String, length: Int = 64) -> String? {
        guard let value = metadata[key] as? String, value.utf8.count == length,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return value
    }
}

@MainActor final class FanAuthorization: FanAuthorizing {
    private static let plist = URL(fileURLWithPath: "/Library/LaunchDaemons/\(fanServiceLabel).plist")
    private lazy var identity = FanSigningIdentity.current()
    private var authentication: LAContext?

    private static func hasTouchID() -> Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }

    func status() -> FanAuthorizationState {
        let available = Self.hasTouchID()
        let path = Self.plist
        guard FileManager.default.fileExists(atPath: path.path) else {
            return FanAuthorizationState(touchID: available)
        }
        var file = stat()
        guard lstat(path.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              file.st_uid == 0, file.st_mode & 0o022 == 0, file.st_size < 16384,
              let data = try? Data(contentsOf: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["Label"] as? String == fanServiceLabel, let args = plist["ProgramArguments"] as? [String] else {
            return FanAuthorizationState(installed: true, touchID: available, note: "无法确认风扇服务的安装状态。")
        }
        var state = FanAuthorizationState.installed(arguments: args, client: identity?.cdHash ?? "",
                                                   uid: getuid(), disabled: Self.disabled)
        state.touchID = available
        return state
    }

    private static var disabled: Bool {
        SMAppService.statusForLegacyPlist(at: plist) == .requiresApproval
    }

    func configure(_ mode: FanAuthorizationMode) async -> String? {
        guard mode != .touchID || Self.hasTouchID() else { return "Touch ID 暂不可用，请先在系统设置中检查指纹。" }
        guard mode == .administrator || !Self.disabled else { return "请先在「登录项与扩展」中允许风扇服务。" }
        guard let identity, identity.hardened,
              let pin = identity.digest("XToolsFanServiceCDHash", length: 40),
              let worker = identity.digest("XToolsFanSHA256"),
              let service = identity.digest("XToolsFanServiceSHA256"),
              let digest = identity.digest("XToolsFanInstallerSHA256"),
              let file = Bundle.main.url(forResource: "XToolsFanInstaller", withExtension: "sh"),
              let data = try? Data(contentsOf: file),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest,
              let script = String(data: data, encoding: .utf8) else {
            return "风扇组件签名信息不完整或校验失败，请重新安装 XTools。"
        }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
        let args = [script, mode.rawValue, String(getuid()), identity.cdHash, helpers, worker, service]
        let result = await Task.detached(priority: .userInitiated) { Self.manage(args) }.value
        if let result { return result }
        if mode == .administrator {
            return status().installed ? "未能确认风扇服务已卸载。" : "已撤销授权并卸载风扇服务。"
        }
        guard status().mode == mode else { return "风扇服务未就绪，请检查「登录项与扩展」及应用版本。" }
        let ping = await FanConnection(serviceHash: pin).call(mode: mode, operation: nil)
        return ping.0 == 0 ? "本机风扇服务已连接。更新 XTools 后需重新授权。" : "服务已安装，但未能确认连接。请检查「登录项与扩展」或撤销后重试。"
    }

    // Pass only the verified script bytes to the privileged shell. The installer
    // stages fresh copies of both executables and verifies them before bootstrap.
    nonisolated static let administrationScript = """
    on run inputs
      set cmd to "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " & quoted form of (item 1 of inputs) & " xtools-fan-mode"
      repeat with i from 2 to count of inputs
        set cmd to cmd & " " & quoted form of (item i of inputs)
      end repeat
      set reason to "XTools 需要管理员授权以安装或更新本机风扇控制服务。"
      if item 2 of inputs is "administrator" then set reason to "XTools 需要管理员授权以撤销并卸载风扇控制服务。"
      with timeout of 300 seconds
        return do shell script cmd with administrator privileges with prompt reason
      end timeout
    end run
    """

    private nonisolated static func manage(_ args: [String]) -> String? {
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", administrationScript] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do { try process.run() } catch { return "无法请求系统授权。" }
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return nil }
        if detail.contains("(-128)") { return "已取消管理员授权。" }
        // Keep system diagnostics, paths and any script text out of the UI.
        for reason in ["风扇控制正在进行，请先恢复系统自动控制。", "现有服务与此用户的 XTools 安装不符，已保留原文件。",
                       "无法安全读取风扇组件。", "风扇组件签名或摘要校验失败。", "无法确认系统服务归属。",
                       "系统辅助工具目录权限异常。", "系统服务目录权限异常。", "风扇服务未能停止。",
                       "系统未能启动风扇服务，请检查后台项目权限。"] where detail.contains(reason) {
            return reason
        }
        if detail.contains("无法完整回滚") { return "服务安装未能完整回滚，请检查本机风扇服务后再使用。" }
        return "无法更改风扇服务，请检查系统后台项目设置及安装状态。"
    }

    func cancelAuthentication() { authentication?.invalidate() }

    func perform(_ operation: FanOperation, mode: FanAuthorizationMode) async -> (Int32, String) {
        guard status().mode == mode, let pin = identity?.digest("XToolsFanServiceCDHash", length: 40) else {
            return (1, "风扇授权状态已改变，请检查授权方式。")
        }
        return await Self.authorize(mode: mode) {
            let context = LAContext()
            authentication = context
            defer { authentication = nil; context.invalidate() }
            context.localizedFallbackTitle = ""
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
                  context.biometryType == .touchID else { throw LAError(.biometryNotAvailable) }
            let reason = operation.seconds == 0 ? "将风扇交还系统控制" : "启用 \(operation.seconds / 60) 分钟的增强散热"
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            else { throw LAError(.authenticationFailed) }
        } send: {
            await FanConnection(serviceHash: pin).call(mode: mode, operation: operation)
        }
    }

    static func authorize(mode: FanAuthorizationMode, verify: () async throws -> Void,
                          send: () async -> (Int32, String)) async -> (Int32, String) {
        switch mode {
        case .administrator: return (1, "请使用系统管理员授权。")
        case .touchID:
            do { try await verify() }
            catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
                return (1, "Touch ID 验证已取消。(-128)")
            } catch { return (1, "Touch ID 验证未通过，未执行调节。") }
        case .remembered: break
        }
        return await send()
    }
}

/// One connection per operation. Completion, interruption and timeout compete
/// for the same continuation on the main actor, so a late reply cannot end a new lease.
@MainActor final class FanConnection {
    private let connection: NSXPCConnection
    private var pending: CheckedContinuation<(Int32, String), Never>?

    init(connection: NSXPCConnection = NSXPCConnection(machServiceName: fanServiceLabel, options: .privileged),
         serviceHash: String) {
        self.connection = connection
        connection.setCodeSigningRequirement("cdhash H\"\(serviceHash)\"")
        connection.remoteObjectInterface = NSXPCInterface(with: FanServiceProtocol.self)
    }

    func call(mode: FanAuthorizationMode, operation: FanOperation?) async -> (Int32, String) {
        defer { withExtendedLifetime(self) {} }
        return await withCheckedContinuation { continuation in
            pending = continuation
            let fail: @Sendable () -> Void = { [weak self] in
                Task { @MainActor in self?.finish(1, "风扇服务连接中断，请检查当前模式及「登录项与扩展」。") }
            }
            connection.invalidationHandler = fail
            connection.interruptionHandler = fail
            connection.resume()
            guard let remote = connection.remoteObjectProxyWithErrorHandler({ _ in fail() }) as? FanServiceProtocol
            else { fail(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(operation?.seconds ?? 0) + 15) { [weak self] in
                self?.finish(1, "等待风扇服务超时，请检查当前模式。")
            }
            if let op = operation {
                remote.perform(mode.rawValue, index: op.index, rpm: op.rpm, seconds: op.seconds, keeper: op.keeper) { status, output in
                    Task { @MainActor in self.finish(status, output) }
                }
            } else {
                remote.ping { value in
                    Task { @MainActor in
                        if value == mode.rawValue { self.finish(0, value) }
                        else { self.finish(1, "风扇服务授权模式不一致，请重新授权。") }
                    }
                }
            }
        }
    }

    private func finish(_ status: Int32, _ message: String) {
        guard let pending else { return }
        self.pending = nil
        connection.invalidate()
        pending.resume(returning: (status, message))
    }
}
