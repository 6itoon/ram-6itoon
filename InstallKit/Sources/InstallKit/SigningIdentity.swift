//
//  SigningIdentity.swift
//  InstallKit
//

import CSigner
import Foundation

extension CSBuffer {
    /// Copies the bytes and frees the original.
    mutating func take() -> Data {
        defer { cs_buffer_free(self); data = nil; length = 0 }
        guard let data else { return Data() }
        return Data(bytes: data, count: length)
    }
}

/// A development certificate with its private key.
public struct SigningIdentity: Codable, Equatable, Sendable {
    public let p12: Data
    public let password: String
    /// Upper-case hex without leading zeros; see `normalized(serial:)`.
    public let serial: String
    public let name: String
    public let expires: Date

    /// Nil when the password is wrong or the file has no key in it.
    public init?(p12: Data, password: String) {
        var serial = [CChar](repeating: 0, count: 256)
        var name = [CChar](repeating: 0, count: 512)
        var expires: Int64 = 0
        let ok = p12.withUnsafeBytes {
            cs_p12_info($0.bindMemory(to: UInt8.self).baseAddress, p12.count, password,
                        &serial, serial.count, &name, name.count, &expires)
        }
        guard ok else { return nil }
        self.p12 = p12
        self.password = password
        self.serial = Self.normalized(serial: String(cString: serial))
        self.name = String(cString: name)
        self.expires = Date(timeIntervalSince1970: TimeInterval(expires))
    }

    /// Joins the certificate Apple made (DER) with the key it was asked for.
    /// Nil when the two don't belong together.
    public init?(certificate: Data, key: Data) {
        var packed = CSBuffer()
        let password = UUID().uuidString
        let ok = certificate.withUnsafeBytes { certificateBytes in
            key.withUnsafeBytes { keyBytes in
                cs_make_p12(certificateBytes.bindMemory(to: UInt8.self).baseAddress, certificate.count,
                            keyBytes.bindMemory(to: UInt8.self).baseAddress, key.count, password, &packed)
            }
        }
        guard ok else { return nil }
        self.init(p12: packed.take(), password: password)
    }

    /// The portal, OpenSSL and SideStore write serial numbers differently.
    public static func normalized(serial: String) -> String {
        String(serial.uppercased().filter(\.isHexDigit).drop { $0 == "0" })
    }

    public struct Request {
        public let csr: String
        public let key: Data
    }

    /// A new key and the request to send Apple for it.
    public static func newRequest() -> Request? {
        var csr = CSBuffer(), key = CSBuffer()
        guard cs_new_request(&csr, &key) else { return nil }
        return Request(csr: String(decoding: csr.take(), as: UTF8.self), key: key.take())
    }
}
