//
//  AppIDViewModel.swift
//  ram 6itoon
//
//  Created by s s on 2025/3/15.
//
import SwiftUI
import StosSign_API
import StosSign_Auth
import StosSign_Common

let increasedMemoryCapability = "INCREASED_MEMORY_LIMIT"

class AppIDModel : ObservableObject, Hashable, Identifiable {
    static func == (lhs: AppIDModel, rhs: AppIDModel) -> Bool {
        return lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }

    var id: String { appID.identifier }

    var appID: AppID
    @Published var bundleID: String
    @Published var name: String
    @Published var result: String = ""
    @Published var isEnabled: Bool
    @Published var isWorking = false

    init(appID: AppID) {
        self.appID = appID
        bundleID = appID.bundleIdentifier
        name = appID.name
        isEnabled = AppIDModel.featuresMention(appID.features) || DataManager.shared.model.isMarkedEnabled(appID.bundleIdentifier)
    }

    var expirationDate: Date? { appID.expirationDate }

    /// The portal's feature keys vary; look for anything naming the memory limit.
    private static func featuresMention(_ features: [String: Any]) -> Bool {
        features.keys.contains { key in
            let k = key.lowercased().replacingOccurrences(of: "_", with: "")
            return k.contains("increasedmemory")
        }
    }

    /// Bundle IDs SideStore/AltStore create look like `<original>.<TEAMID>`;
    /// show the original part as a friendlier subtitle.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, !trimmed.hasPrefix("XC "), trimmed.lowercased() != bundleID.lowercased() {
            return trimmed
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    @MainActor
    func addIncreasedMemory() async throws {
        guard let team = DataManager.shared.model.team, let session = DataManager.shared.model.session else {
            throw "Please Login First".loc
        }
        isWorking = true
        defer { isWorking = false }

        let updated = try await AppleAPI.shared.updateAppID(appID, capabilities: [increasedMemoryCapability], team: team, session: session)
        appID = updated
        isEnabled = true
        DataManager.shared.model.markEnabled(bundleID)
        LogStore.shared.append("Enabled Increased Memory Limit for \(bundleID)")

        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        result = "Increased Memory Limit was added to %@ at %@.".localizeWithFormat(bundleID, formatter.string(from: Date()))
            + "\n\n" + "Now reinstall or refresh this app from SideStore / AltStore / SideInstaller so the new profile is used.".loc
    }
}

@MainActor
class AppIDViewModel : ObservableObject {
    @Published var appIDs : [AppIDModel] = []
    @Published var searchText = ""
    @Published var lastUpdated: Date?
    @Published var batchProgress: (done: Int, total: Int)?

    var filteredAppIDs: [AppIDModel] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return appIDs }
        return appIDs.filter { $0.bundleID.lowercased().contains(q) || $0.name.lowercased().contains(q) }
    }

    var enabledCount: Int { appIDs.filter(\.isEnabled).count }

    func fetchAppIDs() async throws {
        guard let team = DataManager.shared.model.team, let session = DataManager.shared.model.session else {
            throw "Please Login First".loc
        }

        let ids = try await AppleAPI.shared.fetchAppIDsForTeam(team: team, session: session)
        appIDs = ids
            .map { AppIDModel(appID: $0) }
            .sorted { $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending }
        lastUpdated = Date()
        LogStore.shared.append("Loaded \(ids.count) App ID(s)")
    }

    /// Adds the capability to every App ID that doesn't have it yet. Returns
    /// the bundle IDs that failed with their errors.
    func enableAll() async -> [(String, Error)] {
        let pending = appIDs.filter { !$0.isEnabled }
        var failures: [(String, Error)] = []
        batchProgress = (0, pending.count)
        for (index, model) in pending.enumerated() {
            do {
                try await model.addIncreasedMemory()
            } catch {
                failures.append((model.bundleID, error))
            }
            batchProgress = (index + 1, pending.count)
        }
        batchProgress = nil
        objectWillChange.send()
        return failures
    }

    func clear() {
        appIDs = []
        lastUpdated = nil
        searchText = ""
    }
}
