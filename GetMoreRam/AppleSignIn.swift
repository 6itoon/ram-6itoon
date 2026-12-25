//
//  AppleSignIn.swift
//  ram 6itoon
//
//  The password exchange with Apple (GrandSlam), after StosSign's
//  `Authentication.authenticate`. It lives here because since 2026-12-25 the
//  request has to name the app it comes from, which StosSign's doesn't:
//  without a name Apple answers -20970, "Your account information was entered
//  incorrectly", whatever the account. (Found by SideInstaller, #260.)
//

import Foundation
import StosSign_API
import StosSign_Auth
import StosSign_Common

enum AppleSignIn {
    /// How a sign-in names itself to Apple: as this app.
    private static let appHeaders = [
        "X-Apple-I-Client-Bundle-Id": "com.aigch.getMoreRam",
        "X-Apple-Client-App-Name": "ram 6itoon",
    ]

    /// An Apple ID the way Apple expects it. Text copied from a Persian or
    /// Arabic page often carries invisible direction marks, and those
    /// keyboards type ۱۲۳: both make a right address an unknown one.
    static func cleaned(appleID: String) -> String {
        var result = ""
        for character in appleID {
            if character.isNumber, let digit = character.wholeNumberValue, digit < 10 {
                result.append(String(digit))
                continue
            }
            for scalar in character.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .format, .control, .spaceSeparator, .lineSeparator, .paragraphSeparator: continue
                default: result.unicodeScalars.append(scalar)
                }
            }
        }
        return result.lowercased()
    }

    /// Signs in. After the 2FA code `refreshed` gives new data for the same
    /// device, because the one-time password in it expires while the code is
    /// being typed. It must not move to another server: Apple trusts the
    /// device the code was entered for.
    static func signIn(
        appleID: String,
        password: String,
        anisette: () async throws -> AnisetteData,
        refreshed: () async -> AnisetteData?,
        verificationHandler: @escaping (@escaping (String?) -> Void) async -> Void
    ) async throws -> (Account, AppleAPISession) {
        var codeEntered = false
        var anisetteData = try await anisette()
        while true {
            let proof = try await passwordExchange(appleID: appleID, password: password, anisetteData: anisetteData)

            if let secondFactor = proof.secondFactor, !codeEntered {
                if secondFactor == "secondaryAuth" {
                    try await Authentication.requestSMSTwoFactorCode(
                        dsid: proof.dsid, idmsToken: proof.idmsToken,
                        anisetteData: anisetteData, verificationHandler: verificationHandler)
                } else {
                    try await Authentication.requestTrustedDeviceTwoFactorCode(
                        dsid: proof.dsid, idmsToken: proof.idmsToken,
                        anisetteData: anisetteData, verificationHandler: verificationHandler)
                }
                codeEntered = true
                anisetteData = await refreshed() ?? anisetteData
                continue
            }

            return try await developerSession(proof, anisetteData: anisetteData)
        }
    }

    // MARK: Steps

    private struct Proof {
        let context: GSAContext
        let clientData: [String: Any]
        let dsid: String
        let idmsToken: String
        let decrypted: [String: Any]
        /// Apple's name for the second factor it wants, if it wants one.
        let secondFactor: String?
    }

    private static func passwordExchange(appleID: String, password: String, anisetteData: AnisetteData) async throws -> Proof {
        let locale = anisetteData.locale.identifier
        let clientData: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "loc": locale,
            "X-Apple-Locale": locale,
            "X-Apple-I-MD": anisetteData.oneTimePassword,
            "X-Apple-I-MD-M": anisetteData.machineID,
            "X-Mme-Device-Id": anisetteData.deviceUniqueIdentifier,
            "X-Apple-I-MD-LU": anisetteData.localUserID,
            "X-Apple-I-MD-RINFO": anisetteData.routingInfo,
            "X-Apple-I-SRL-NO": anisetteData.deviceSerialNumber,
            "X-Apple-I-Client-Time": ISO8601DateFormatter().string(from: anisetteData.date),
            "X-Apple-I-TimeZone": anisetteData.timeZone.abbreviation() ?? "UTC",
        ]

        let context = GSAContext(username: appleID, password: password)
        guard let publicKey = context.start() else { throw AppleAPIError.authenticationHandshakeFailed }

        let first = try await send([
            "A2k": publicKey,
            "cpd": clientData,
            "ps": ["s2k", "s2k_fo"],
            "o": "init",
            "u": appleID,
        ], anisetteData: anisetteData)
        guard let c = first["c"] as? String,
              let salt = first["s"] as? Data,
              let iterations = first["i"] as? Int,
              let serverPublicKey = first["B"] as? Data else { throw AppleAPIError.badServerResponse }

        context.salt = salt
        context.serverPublicKey = serverPublicKey
        guard let message = context.makeVerificationMessage(iterations: iterations,
                                                            isHexadecimal: first["sp"] as? String == "s2k_fo") else {
            throw AppleAPIError.authenticationHandshakeFailed
        }

        let second = try await send([
            "c": c,
            "cpd": clientData,
            "M1": message,
            "o": "complete",
            "u": appleID,
        ], anisetteData: anisetteData)
        guard let serverMessage = second["M2"] as? Data,
              let encrypted = second["spd"] as? Data else { throw AppleAPIError.badServerResponse }
        guard context.verifyServerVerificationMessage(serverMessage),
              let plain = encrypted.decryptedCBC(context: context) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        guard let decrypted = (try? PropertyListSerialization.propertyList(from: plain, format: nil)) as? [String: Any],
              let dsid = decrypted["adsid"] as? String,
              let idmsToken = decrypted["GsIdmsToken"] as? String else { throw AppleAPIError.badServerResponse }
        context.dsid = dsid

        let wanted = (second["Status"] as? [String: Any])?["au"] as? String
        let secondFactor = ["trustedDeviceSecondaryAuth", "secondaryAuth"].contains(wanted ?? "") ? wanted : nil
        return Proof(context: context, clientData: clientData, dsid: dsid, idmsToken: idmsToken,
                     decrypted: decrypted, secondFactor: secondFactor)
    }

    private static func developerSession(_ proof: Proof, anisetteData: AnisetteData) async throws -> (Account, AppleAPISession) {
        let app = "com.apple.gs.xcode.auth"
        guard let sessionKey = proof.decrypted["sk"] as? Data,
              let c = proof.decrypted["c"] as? Data else { throw AppleAPIError.badServerResponse }
        proof.context.sessionKey = sessionKey
        guard let checksum = proof.context.makeChecksum(appName: app) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        let token = try await Authentication.fetchAuthToken(app: app, parameters: [
            "app": [app],
            "c": c,
            "checksum": checksum,
            "cpd": proof.clientData,
            "o": "apptokens",
            "t": proof.idmsToken,
            "u": proof.dsid,
        ], context: proof.context, anisetteData: anisetteData)

        let session = AppleAPISession(dsid: proof.dsid, authToken: token, anisetteData: anisetteData)
        return (try await AppleAPI.shared.fetchAccount(session: session), session)
    }

    // MARK: Request

    private static func send(_ parameters: [String: Any], anisetteData: AnisetteData) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://gsa.apple.com/grandslam/GsService2")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpBody = try PropertyListSerialization.data(
            fromPropertyList: ["Header": ["Version": "1.0.1"], "Request": parameters] as [String: Any], format: .xml, options: 0)
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(anisetteData.deviceDescription, forHTTPHeaderField: "X-MMe-Client-Info")
        request.setValue(AnisetteDataHelper.shared.userAgent ?? AnisetteDataHelper.currentMacUserAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in appHeaders { request.setValue(value, forHTTPHeaderField: name) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await AppleAPI.shared.session.data(for: request)
        } catch let error as URLError where error.code == .networkConnectionLost && parameters["o"] as? String == "init" {
            // Dropped, e.g. while the app was in the background. The first
            // request can be repeated; the second one uses up its ticket.
            (data, response) = try await AppleAPI.shared.session.data(for: request)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let body = plist["Response"] as? [String: Any],
              let outcome = body["Status"] as? [String: Any] else {
            if status == 429 {
                throw "Apple is limiting sign-ins right now (HTTP 429). Wait a few hours; every try makes it longer.".loc
            }
            throw "Apple answered HTTP %d.".localizeWithFormat(status)
        }

        let code = outcome["ec"] as? Int ?? 0
        switch code {
        case 0: return body
        case -20101, -22406: throw AppleAPIError.incorrectCredentials
        case -22421: throw AppleAPIError.invalidAnisetteData
        case -20209: throw AppleAPIError.accountLocked
        default: throw AppleAPIError.customError(code: code, message: outcome["em"] as? String ?? "")
        }
    }
}
