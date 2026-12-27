//
//  PortalAPI+Install.swift
//  ram 6itoon
//
//  The developer-portal calls installing an app takes: this iPhone, a
//  certificate, app groups and provisioning profiles.
//

import Foundation
import StosSign_API
import StosSign_Common

/// A development certificate Apple lists for the team.
struct PortalCertificate: Identifiable {
    let id: String
    let name: String
    let machineName: String?
    /// See `SigningIdentity.normalized(serial:)`.
    let serial: String
    /// DER.
    let content: Data?
}

struct PortalProfile {
    let identifier: String
    let data: Data
    let expires: Date?
}

/// Apple won't make another certificate while the team has its share.
struct CertificateLimitError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension PortalAPI {
    // MARK: Devices

    /// Makes sure profiles are made for this iPhone. Already listed is fine.
    static func registerDevice(udid: String, name: String, team: Team, session: AppleAPISession) async throws {
        let listed = try await post("ios/listDevices.action", parameters: nil, team: team, session: session)
        guard let devices = listed["devices"] as? [[String: Any]] else { throw failure(in: listed) }
        let known = devices.contains { ($0["deviceNumber"] as? String)?.caseInsensitiveCompare(udid) == .orderedSame }
        if known { return }
        let response = try await post("ios/addDevice.action",
                                      parameters: ["deviceNumber": udid, "name": sanitized(name, fallback: "iPhone")],
                                      team: team, session: session)
        // 35: it was registered meanwhile.
        guard response["device"] != nil || integer(response["resultCode"]) == 35 else { throw failure(in: response) }
    }

    // MARK: Certificates

    static func certificates(team: Team, session: AppleAPISession) async throws -> [PortalCertificate] {
        var request = URLRequest(url: AppleAPI.shared.v1URL.appendingPathComponent("certificates"))
        request.httpMethod = "GET"
        let response: [String: Any]
        do {
            response = try await AppleAPI.shared.sendServicesRequest(
                originalRequest: request, additionalParameters: ["filter[certificateType]": "IOS_DEVELOPMENT"],
                session: session, team: team)
        } catch {
            throw readable(error)
        }
        guard let data = response["data"] as? [[String: Any]] else { throw failure(in: response) }
        return data.compactMap { entry in
            guard let id = entry["id"] as? String,
                  let attributes = entry["attributes"] as? [String: Any],
                  let serial = attributes["serialNumber"] as? String else { return nil }
            let content = (attributes["certificateContent"] as? String).flatMap {
                Data(base64Encoded: $0, options: .ignoreUnknownCharacters)
            }
            return PortalCertificate(id: id,
                                     name: attributes["displayName"] as? String ?? attributes["name"] as? String ?? "",
                                     machineName: attributes["machineName"] as? String,
                                     serial: serial, content: content)
        }
    }

    static func requestCertificate(csr: String, team: Team, session: AppleAPISession) async throws {
        let response = try await post("ios/submitDevelopmentCSR.action",
                                      parameters: ["csrContent": csr, "machineId": UUID().uuidString,
                                                   "machineName": "ram 6itoon"],
                                      team: team, session: session)
        guard response["certRequest"] is [String: Any] else {
            // 7460: "You already have a current iOS Development certificate".
            if integer(response["resultCode"]) == 7460 {
                throw CertificateLimitError(message: failure(in: response).localizedDescription)
            }
            throw failure(in: response)
        }
    }

    static func revokeCertificate(_ certificate: PortalCertificate, team: Team, session: AppleAPISession) async throws {
        var request = URLRequest(url: AppleAPI.shared.v1URL.appendingPathComponent("certificates")
            .appendingPathComponent(certificate.id))
        request.httpMethod = "DELETE"
        let response: [String: Any]
        do {
            response = try await AppleAPI.shared.sendServicesRequest(originalRequest: request, session: session, team: team)
        } catch {
            throw readable(error)
        }
        // Success is an empty answer.
        if response["errors"] != nil { throw failure(in: response) }
    }

    // MARK: App IDs

    static func addAppID(name: String, bundleID: String, team: Team, session: AppleAPISession) async throws -> AppID {
        let response = try await post("ios/addAppId.action",
                                      parameters: ["identifier": bundleID, "name": sanitized(name, fallback: "App")],
                                      team: team, session: session)
        guard let dictionary = response["appId"] as? [String: Any],
              let appID = AppID(responseDictionary: dictionary) else { throw failure(in: response) }
        return appID
    }

    /// Lets the App ID use `groups`, making those that don't exist yet.
    static func assign(groups: [String], to appID: AppID, team: Team, session: AppleAPISession) async throws {
        let listed = try await post("ios/listApplicationGroups.action", parameters: nil, team: team, session: session)
        var known: [String: String] = [:]
        for group in listed["applicationGroupList"] as? [[String: Any]] ?? [] {
            if let identifier = group["identifier"] as? String, let id = group["applicationGroup"] as? String {
                known[identifier] = id
            }
        }
        var ids: [String] = []
        for group in groups {
            if let id = known[group] {
                ids.append(id)
                continue
            }
            let response = try await post("ios/addApplicationGroup.action",
                                          parameters: ["identifier": group, "name": sanitized(group, fallback: "Group")],
                                          team: team, session: session)
            guard let made = response["applicationGroup"] as? [String: Any],
                  let id = made["applicationGroup"] as? String else { throw failure(in: response) }
            ids.append(id)
        }
        let response = try await post("ios/assignApplicationGroupToAppId.action",
                                      parameters: ["appIdId": appID.identifier, "applicationGroups": ids.joined(separator: ",")],
                                      team: team, session: session)
        guard integer(response["resultCode"]) == 0 else { throw failure(in: response) }
    }

    // MARK: Profiles

    static func profile(for appID: AppID, team: Team, session: AppleAPISession) async throws -> PortalProfile {
        let response = try await post("ios/downloadTeamProvisioningProfile.action",
                                      parameters: ["appIdId": appID.identifier, "DTDK_Platform": "ios"],
                                      team: team, session: session)
        guard let dictionary = response["provisioningProfile"] as? [String: Any],
              let data = dictionary["encodedProfile"] as? Data else { throw failure(in: response) }
        return PortalProfile(identifier: dictionary["provisioningProfileId"] as? String ?? "",
                             data: data, expires: dictionary["dateExpire"] as? Date)
    }

    static func deleteProfile(_ profile: PortalProfile, team: Team, session: AppleAPISession) async throws {
        let response = try await post("ios/deleteProvisioningProfile.action",
                                      parameters: ["provisioningProfileId": profile.identifier],
                                      team: team, session: session)
        guard integer(response["resultCode"]) == 0 else { throw failure(in: response) }
    }

    /// Apple takes only plain letters, digits and spaces in names.
    static func sanitized(_ name: String, fallback: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
        let plain = latin.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let kept = plain.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        let result = String(kept).split(separator: " ").joined(separator: " ")
        return result.isEmpty ? fallback : String(result.prefix(50))
    }
}
