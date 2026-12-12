import Foundation
import Security
import CryptoKit

/// Public code identity information for the particular process requesting system access.
struct PermissionIdentity {
    let path: String
    let signer: String
    let shortHash: String
    let certificateFingerprint: String

    var isAdHoc: Bool { certificateFingerprint.isEmpty && !shortHash.isEmpty }

    static func current() -> Self {
        let path = Bundle.main.bundleURL.path
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
              let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any] else {
            return Self(path: path, signer: "签名身份未能读取", shortHash: "", certificateFingerprint: "")
        }
        let digest = (info[kSecCodeInfoUnique as String] as? Data)?.prefix(6).map { String(format: "%02x", $0) }.joined() ?? ""
        if let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let first = certificates.first, let subject = SecCertificateCopySubjectSummary(first) as String? {
            let fingerprint = SHA256.hash(data: SecCertificateCopyData(first) as Data).prefix(8).map { String(format: "%02x", $0) }.joined()
            return Self(path: path, signer: subject, shortHash: digest, certificateFingerprint: fingerprint)
        }
        return Self(path: path, signer: "临时签名 · 更新可能需要重新授权", shortHash: digest, certificateFingerprint: "")
    }
}
