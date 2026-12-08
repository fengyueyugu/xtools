import AppKit

private extension NativeSelectionCopy {
    static func copyAndVerify(board: NSPasteboard, timeout: TimeInterval, issue: () -> Outcome?) -> Outcome {
        let before = board.changeCount
        if let rejected = issue() { return rejected }
        return waitForText(board: board, after: before, timeout: timeout)
    }
}

precondition(NativeSelectionCopy.supports(bundleID: "com.tencent.xinWeChat"))
precondition(NativeSelectionCopy.supports(bundleID: "com.apple.Safari"))
precondition(!NativeSelectionCopy.supports(bundleID: "com.apple.finder"))
let board = NSPasteboard.withUniqueName()
defer { board.releaseGlobally() }
board.setString("previous", forType: .string)
func verify(_ issue: () -> NativeSelectionCopy.Outcome?) -> NativeSelectionCopy.Outcome {
    NativeSelectionCopy.copyAndVerify(board: board, timeout: 0.08, issue: issue)
}
precondition(verify({ nil }) == .noText)
precondition(board.string(forType: .string) == "previous")
precondition(verify({ .sourceChanged }) == .sourceChanged)
precondition(verify({
    board.clearContents()
    board.setData(Data([1]), forType: NSPasteboard.PasteboardType("local.xtools.fixture"))
    return nil
}) == .noText)
precondition(verify({
    board.clearContents()
    board.setString("verified", forType: .string)
    return nil
}) == .copied)
print("Native copy accepts fresh plain text only; unchanged/non-text boards and changed sources remain unsuccessful.")

func window(_ id: CGWindowID, owner: pid_t, layer: Int = 0, x: CGFloat = 0) -> [String:Any] {
    [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: owner, kCGWindowLayer as String: layer,
     kCGWindowBounds as String: CGRect(x:x,y:0,width:200,height:100).dictionaryRepresentation]
}
let point = CGPoint(x:10,y:10)
let target = window(30,owner:5), covered = window(32,owner:3), offscreen = window(31,owner:5,x:300)
precondition(NativeSelectionCopy.frontWindow(at:point,pid:5,rows:[window(7,owner:9,layer:5),target]) == 30)
precondition(NativeSelectionCopy.frontWindow(at:point,pid:5,rows:[covered,target]) == nil)
precondition(NativeSelectionCopy.frontWindow(at:point,pid:5,rows:[offscreen,target]) == nil)
let absent: (AXError,CFTypeRef?) = (.attributeUnsupported,nil)
precondition(NativeSelectionCopy.permitsRole(kAXGroupRole, subrole:absent, protected:absent))
precondition(!NativeSelectionCopy.permitsRole(kAXSecureTextFieldSubrole, subrole:absent, protected:absent))
precondition(!NativeSelectionCopy.permitsRole(kAXTextFieldRole, subrole:(.success,kAXSecureTextFieldSubrole as CFString), protected:absent))
precondition(!NativeSelectionCopy.permitsRole(kAXGroupRole, subrole:absent, protected:(.success,kCFBooleanTrue)))
precondition(!NativeSelectionCopy.permitsRole(kAXGroupRole, subrole:absent, protected:(.cannotComplete,nil)))
print("Same foreground window and protected/custom control policy passed.")
for role in [kAXToolbarRole,kAXImageRole,kAXScrollBarRole,kAXButtonRole] {
    precondition(!NativeSelectionCopy.permitsHit(role,subrole:nil))
}
precondition(!NativeSelectionCopy.permitsHit(kAXGroupRole,subrole:kAXCloseButtonSubrole))
precondition(NativeSelectionCopy.permitsHit(kAXGroupRole,subrole:nil))
precondition(NativeSelectionCopy.permitsHit(kAXStaticTextRole,subrole:nil))
print("Custom surfaces remain eligible; image/button/scrollbar/titlebar-control hits are suppressed.")

let asynchronous = NSPasteboard.withUniqueName()
defer { asynchronous.releaseGlobally() }
asynchronous.setString("older contents", forType: .string)
let delayed = NativeSelectionCopy.copyAndVerify(board: asynchronous, timeout: 0.6) {
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.06) {
        asynchronous.clearContents()
        asynchronous.setString("new asynchronously rendered text", forType: .string)
    }
    return nil
}
precondition(delayed == .copied)
print("Delayed native copy is acknowledged after the new text generation arrives.")
