//
//  PairingHost.swift
//  InstallKit
//
//  Lets this iPhone pair with the app itself (iOS 27 and later). The caller
//  announces the host with Bonjour; see `Announcement`.
//

import Foundation
import RamKit

public final class PairingHost: @unchecked Sendable {
    /// What to publish as `_remotepairing-pairable-host._tcp`.
    public struct Announcement: Decodable, Sendable {
        public let port: Int32
        /// The service's name.
        public let identifier: String
        /// Its TXT record.
        public let records: [String: String]
    }

    public struct Result: Sendable {
        /// The pairing file. A computer's record the old one had is still in it.
        public let file: Data
        /// To pass to the next `init`, so iOS knows this host again.
        public let irk: Data
        public let device: String
    }

    private struct Answer: Decodable {
        let file: Data
        let irk: Data
        let device: String
    }

    private let handle: OpaquePointer
    public let announcement: Announcement

    public init(existing: Data?, irk: Data?) throws {
        var handle: OpaquePointer?
        var text: UnsafeMutablePointer<CChar>?
        let existing = existing ?? Data()
        let failure = existing.withUnsafeBytes { file -> UnsafeMutablePointer<CChar>? in
            let file = file.bindMemory(to: UInt8.self).baseAddress
            guard let irk, irk.count == 16 else {
                return rk_pairing_open(file, existing.count, nil, &handle, &text)
            }
            return irk.withUnsafeBytes {
                rk_pairing_open(file, existing.count, $0.bindMemory(to: UInt8.self).baseAddress, &handle, &text)
            }
        }
        if let error = EngineError(failure) { throw error }
        guard let handle else { throw EngineError(code: "internal", message: "no host") }
        do {
            announcement = try JSONDecoder().decode(Announcement.self, from: Data(take(text).utf8))
        } catch {
            rk_pairing_free(handle)
            throw error
        }
        self.handle = handle
    }

    deinit { rk_pairing_free(handle) }

    /// Ends `wait` with the code "canceled".
    public func cancel() { rk_pairing_cancel(handle) }

    private final class Code {
        let show: (String) -> Void
        init(_ show: @escaping (String) -> Void) { self.show = show }
    }

    /// Waits for the iPhone. `show` gets the code to type into Settings, on a
    /// background thread.
    public func wait(show: @escaping (String) -> Void) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { [self] in
                continuation.resume(with: Swift.Result {
                    let code = Code(show)
                    var text: UnsafeMutablePointer<CChar>?
                    let failure = withExtendedLifetime(code) {
                        rk_pairing_wait(handle, { context, digits in
                            guard let context, let digits else { return }
                            Unmanaged<Code>.fromOpaque(context).takeUnretainedValue().show(String(cString: digits))
                        }, Unmanaged.passUnretained(code).toOpaque(), &text)
                    }
                    if let error = EngineError(failure) { throw error }
                    let answer = try JSONDecoder().decode(Answer.self, from: Data(take(text).utf8))
                    return Result(file: answer.file, irk: answer.irk, device: answer.device)
                })
            }
        }
    }
}
