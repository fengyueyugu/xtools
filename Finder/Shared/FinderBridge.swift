import AppKit
import Carbon
import Security

/// Launch Services delivers a system-stamped sender audit token even when the app is launched cold.
enum FinderBridge {
    static let payloadLimit = FinderRequest.maximumSize
    static func address(for request: FinderRequest, id: UUID = UUID()) throws -> URL {
        let data = try JSONEncoder().encode(request)
        guard data.count <= payloadLimit else { throw FinderError("本次选择过大，请分批操作。") }
        var parts = URLComponents()
        parts.scheme = FinderRequest.scheme
        parts.host = "action"
        parts.path = "/" + id.uuidString
        parts.fragment = data.base64EncodedString()
        guard let url = parts.url else { throw FinderError("无法生成 Finder 请求。") }
        return url
    }

    /// Bind a single AppKit delivery to the very same system event whose sender we checked.
    static func eventURL(_ event: NSAppleEventDescriptor?, matching delivered: [URL]) -> URL? {
        guard let event, delivered.count == 1, event.eventClass == AEEventClass(kInternetEventClass),
              event.eventID == AEEventID(kAEGetURL),
              let direct = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              direct == delivered[0].absoluteString else { return nil }
        return delivered[0]
    }

    private static let installedPeer = FinderPeer(host: Bundle.main.bundleURL,
                                                  extensionName: "XToolsFinder.appex")

    static func isInstalledSender(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let token = event?.attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data else { return false }
        return installedPeer?.accepts(token: token) == true
    }
}

/// Pins the nested executable from the host's sealed resources once per host lifetime.
struct FinderPeer {
    private let path: String
    private let requirement: SecRequirement
    private let digest: Data

    init?(host: URL, extensionName: String) {
        let flags = SecCSFlags()
        var envelope: SecStaticCode?
        var nested: SecStaticCode?
        var rule: SecRequirement?
        let plugin = host.appendingPathComponent("Contents/PlugIns").appendingPathComponent(extensionName)
        guard SecStaticCodeCreateWithPath(host as CFURL, flags, &envelope) == errSecSuccess, let envelope,
              Self.matchesRunningHost(envelope),
              SecStaticCodeCheckValidity(envelope, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil) == errSecSuccess,
              SecStaticCodeCreateWithPath(plugin as CFURL, flags, &nested) == errSecSuccess, let nested,
              SecCodeCopyDesignatedRequirement(nested, flags, &rule) == errSecSuccess, let rule,
              let hash = Self.codeDigest(nested) else { return nil }
        path = plugin.resolvingSymlinksInPath().standardizedFileURL.path
        requirement = rule
        digest = hash
    }

    func accepts(token: Data) -> Bool {
        guard token.count == MemoryLayout<audit_token_t>.size else { return false }
        let flags = SecCSFlags()
        var guest: SecCode?
        var guestStatic: SecStaticCode?
        var actualPath: CFURL?
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, flags, &guest) == errSecSuccess, let guest,
              SecCodeCheckValidity(guest, flags, requirement) == errSecSuccess,
              SecCodeCopyStaticCode(guest, flags, &guestStatic) == errSecSuccess, let guestStatic,
              SecCodeCopyPath(guestStatic, flags, &actualPath) == errSecSuccess, let actualPath,
              Self.codeDigest(guestStatic) == digest else { return false }
        return (actualPath as URL).resolvingSymlinksInPath().standardizedFileURL.path == path
    }

    private static func matchesRunningHost(_ installed: SecStaticCode) -> Bool {
        guard let hash = codeDigest(installed) else { return false }
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        let flags = SecCSFlags()
        var rule: SecRequirement?
        var running: SecCode?
        guard SecRequirementCreateWithString(("cdhash H\"" + hex + "\"") as CFString, flags, &rule) == errSecSuccess,
              let rule, SecCodeCopySelf(flags, &running) == errSecSuccess, let running else { return false }
        return SecCodeCheckValidity(running, flags, rule) == errSecSuccess
    }

    private static func codeDigest(_ code: SecStaticCode) -> Data? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as NSDictionary?)?[kSecCodeInfoUnique as String] as? Data
    }

}

struct FinderIncomingRequests {
    private var recent: [UUID: Date] = [:]

    mutating func consume(_ url: URL, now: Date = Date()) throws -> FinderRequest? {
        guard url.scheme == FinderRequest.scheme, url.host == "action", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, let id = UUID(uuidString: url.lastPathComponent),
              url.path == "/" + id.uuidString, let encoded = url.fragment else { return nil }
        recent = recent.filter { now.timeIntervalSince($0.value) <= FinderRequest.lifetime + 2 }
        guard recent[id] == nil, encoded.utf8.count <= 4 * ((FinderBridge.payloadLimit + 2) / 3),
              let data = Data(base64Encoded: encoded), data.count <= FinderBridge.payloadLimit else { return nil }
        let request = try JSONDecoder().decode(FinderRequest.self, from: data)
        recent[id] = now
        return request
    }
}
