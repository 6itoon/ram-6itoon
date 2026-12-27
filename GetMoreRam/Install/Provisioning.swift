//
//  Provisioning.swift
//  ram 6itoon
//
//  Getting what an app is signed with from Apple.
//

import Foundation
import InstallKit
import Security
import StosSign_API
import StosSign_Common

enum Provisioning {
    /// The saved certificate, while Apple still lists it.
    @MainActor
    static func savedIdentity(team: Team, session: AppleAPISession) async throws -> SigningIdentity? {
        let center = InstallCenter.shared
        guard let saved = center.identity(for: team.identifier) else { return nil }
        let listed = try await PortalAPI.certificates(team: team, session: session)
        if saved.expires > Date(),
           listed.contains(where: { SigningIdentity.normalized(serial: $0.serial) == saved.serial }) { return saved }
        LogStore.shared.append("The saved certificate is no longer valid")
        center.setIdentity(nil, for: team.identifier)
        return nil
    }

    /// The certificate to sign with: the saved one, or else a new one. Never
    /// revokes anything.
    @MainActor
    static func identity(team: Team, session: AppleAPISession) async throws -> SigningIdentity {
        if let saved = try await savedIdentity(team: team, session: session) { return saved }
        let center = InstallCenter.shared

        LogStore.shared.append("Asking Apple for a certificate")
        guard let request = await Task.detached(operation: { SigningIdentity.newRequest() }).value else {
            throw "A key for the certificate couldn't be made.".loc
        }
        do {
            try await PortalAPI.requestCertificate(csr: request.csr, team: team, session: session)
        } catch let error as CertificateLimitError {
            LogStore.shared.append("No new certificate: \(error.message)")
            throw InstallProblem.certificateTaken
        }
        // The answer doesn't hold the certificate, and the list can lag.
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
            for certificate in try await PortalAPI.certificates(team: team, session: session) {
                guard let content = certificate.content,
                      let identity = SigningIdentity(certificate: content, key: request.key) else { continue }
                center.setIdentity(identity, for: team.identifier)
                return identity
            }
        }
        throw "Apple made the certificate but didn't hand it over. Try again in a minute.".loc
    }

    /// A profile that runs its full time. Apple hands out the existing one
    /// until it's deleted.
    static func freshProfile(for appID: AppID, identity: SigningIdentity, udid: String?, team: Team,
                             session: AppleAPISession) async throws -> PortalProfile {
        var profile = try await PortalAPI.profile(for: appID, team: team, session: session)
        let created = ProfileContents(profile.data)?.created ?? .distantPast
        // One from before the certificate was made, or the iPhone registered,
        // doesn't list it.
        if Date().timeIntervalSince(created) > 600 || !lists(identity, in: profile) || !lists(udid, in: profile),
           !profile.identifier.isEmpty {
            do {
                try await PortalAPI.deleteProfile(profile, team: team, session: session)
                profile = try await PortalAPI.profile(for: appID, team: team, session: session)
            } catch {
                LogStore.shared.append("Kept the existing profile: \(error.localizedDescription)")
            }
        }
        // iOS turns down an app signed with a certificate its profile doesn't
        // list; better to say so than to fail at the last step.
        guard lists(identity, in: profile) else {
            throw "Apple's profile doesn't include the certificate in use. Try again in a minute.".loc
        }
        return PortalProfile(identifier: profile.identifier, data: profile.data,
                             expires: ProfileContents(profile.data)?.expires ?? profile.expires)
    }

    private static func lists(_ udid: String?, in profile: PortalProfile) -> Bool {
        guard let udid, let devices = ProfileContents(profile.data)?.devices, !devices.isEmpty else { return true }
        return devices.contains { $0.caseInsensitiveCompare(udid) == .orderedSame }
    }

    /// True as well when the profile can't be read, which isn't a reason to stop.
    private static func lists(_ identity: SigningIdentity, in profile: PortalProfile) -> Bool {
        let serials = (ProfileContents(profile.data)?.certificates ?? []).compactMap(certificateSerial)
        return serials.isEmpty || serials.contains(identity.serial)
    }

    private static func certificateSerial(_ der: Data) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let serial = SecCertificateCopySerialNumberData(certificate, nil) as Data? else { return nil }
        return SigningIdentity.normalized(serial: serial.map { String(format: "%02X", $0) }.joined())
    }
}
