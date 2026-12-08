import Foundation
import Security

/// Public code identity information for the particular process requesting system access.
struct PermissionIdentity {
    let path: String
    let signer: String
    let shortHash: String

    static func current() -> Self {
        let path = Bundle.main.bundleURL.path
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
              let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any] else {
            return Self(path: path, signer: "签名身份未能读取", shortHash: "")
        }
        let digest = (info[kSecCodeInfoUnique as String] as? Data)?.prefix(6).map { String(format: "%02x", $0) }.joined() ?? ""
        if let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let first = certificates.first, let subject = SecCertificateCopySubjectSummary(first) as String? {
            return Self(path: path, signer: subject, shortHash: digest)
        }
        return Self(path: path, signer: "临时签名 · 更新可能需要重新授权", shortHash: digest)
    }
}
