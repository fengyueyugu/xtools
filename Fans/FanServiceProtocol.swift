import Foundation

let fanServiceLabel = "local.xtools.fan.control"

// No executable paths or shell strings cross the privileged boundary.
// A zero-duration operation is reserved for returning control to firmware.
@objc(XToolsFanService) protocol FanServiceProtocol: NSObjectProtocol {
    func ping(_ reply: @escaping (String) -> Void)
    func perform(_ mode: String, index: Int32, rpm: Int32, seconds: Int32, keeper: Int32,
                 reply: @escaping (Int32, String) -> Void)
}
