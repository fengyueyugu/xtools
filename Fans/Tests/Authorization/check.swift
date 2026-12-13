import Foundation
import Security
import LocalAuthentication

final class MockServer: NSObject, NSXPCListenerDelegate, FanServiceProtocol {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: FanServiceProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }
    func ping(_ reply: @escaping (String) -> Void) { reply("touchID") }
    func perform(_ mode: String, index: Int32, rpm: Int32, seconds: Int32, keeper: Int32,
                 reply: @escaping (Int32, String) -> Void) {
        precondition(mode == "touchID" && index == -1 && rpm == 3000 && seconds == 60 && keeper == 112)
        reply(0, "restored")
    }
}

@main struct AuthorizationTests {
    @MainActor static func main() async {
        if CommandLine.arguments.contains("--invalid-metadata") {
            guard FanSigningIdentity.current() == nil else {
                print("Tampered app metadata was trusted")
                exit(1)
            }
            print("Rejected modified app metadata")
            return
        }
        let identity = FanSigningIdentity.current()!
        precondition(identity.digest("XToolsFanInstallerSHA256") != nil)
        precondition(identity.digest("XToolsFanServiceCDHash", length: 40) != nil)
        let hash = identity.cdHash
        precondition(hash.count == 40 && identity.hardened)
        let service = "/Library/PrivilegedHelperTools/local.xtools.fan.control/XToolsFanService"
        let good = [service, "501", hash, "touchID"]
        func mode(_ args: [String], disabled: Bool = false) -> FanAuthorizationMode {
            FanAuthorizationState.installed(arguments: args, client: hash, uid: 501, disabled: disabled).mode
        }
        precondition(FanAuthorizationState().mode == .administrator)
        precondition(mode(good) == .touchID)
        precondition(mode([service, "501", hash, "remembered"]) == .remembered)
        precondition(mode(good, disabled: true) == .administrator)
        for bad in [[], good + ["extra"], ["/tmp/bad", "501", hash, "remembered"],
                    [service, "502", hash, "remembered"], [service, "501", "stale", "remembered"],
                    [service, "501", hash, "unknown"]] {
            precondition(mode(bad) == .administrator)
        }
        let op = FanOperation(index: -1, rpm: 3000, seconds: 60, keeper: 112)
        precondition(op.arguments == ["boost","-1","3000","60","112"])
        precondition(FanOperation(index: 0).arguments == ["auto","0"])
        var evaluations = 0
        for (mode, succeeds, sends) in [(FanAuthorizationMode.administrator, true, false),
                                        (.touchID, false, false), (.touchID, true, true),
                                        (.remembered, false, true)] {
            var sent = false
            let result = await FanAuthorization.authorize(mode: mode, verify: {
                evaluations += 1
                if !succeeds { throw LAError(.userCancel) }
            }, send: { sent = true; return (0, "ok") })
            precondition(sent == sends && (result.0 == 0) == sends)
            if mode == .touchID && !succeeds { precondition(result.1.contains("(-128)")) }
        }
        precondition(evaluations == 2)
        let listener = NSXPCListener.anonymous()
        let server = MockServer()
        listener.delegate = server
        listener.setConnectionCodeSigningRequirement("cdhash H\"\(hash)\"")
        listener.resume()
        defer { listener.invalidate(); withExtendedLifetime(server) {} }
        func rpc(_ pin: String) -> FanConnection {
            FanConnection(connection: NSXPCConnection(listenerEndpoint: listener.endpoint), serviceHash: pin)
        }
        let ping = await rpc(hash).call(mode: .touchID, operation: nil)
        precondition(ping.0 == 0 && ping.1 == "touchID")
        let mismatch = await rpc(hash).call(mode: .remembered, operation: nil)
        precondition(mismatch.0 != 0)
        let ran = await rpc(hash).call(mode: .touchID, operation: op)
        precondition(ran.0 == 0 && ran.1 == "restored")
        let denied = await rpc(String(repeating: "0", count: 40)).call(mode: .touchID, operation: nil)
        precondition(denied.0 != 0)
        print("Authorization, routing, refusal, protected mode, upgrade and mutually pinned XPC passed")
    }
}
