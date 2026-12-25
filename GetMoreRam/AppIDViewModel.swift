//
//  AppIDViewModel.swift
//  ram 6itoon
//
//  Created by s s on 2025/3/15.
//
import SwiftUI
import UserNotifications
import StosSign_API
import StosSign_Auth
import StosSign_Common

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
    @Published var failures: [String] = []
    /// Capability ids known to be on this App ID.
    @Published var enabledCapabilities: Set<String>
    @Published var isWorking = false

    init(appID: AppID) {
        self.appID = appID
        bundleID = appID.bundleIdentifier
        name = appID.name
        var caps = DataManager.shared.model.markedCapabilities(appID.bundleIdentifier)
        caps.formUnion(AppIDModel.capabilities(in: appID.features))
        enabledCapabilities = caps
    }

    var expirationDate: Date? { appID.expirationDate }

    var isExpired: Bool {
        guard let date = expirationDate else { return false }
        return date <= Date()
    }

    /// Kept for the list's "Enabled" count: Increased Memory Limit is on.
    var isEnabled: Bool { enabledCapabilities.contains(Capability.increasedMemory.id) }

    func has(_ capability: String) -> Bool { enabledCapabilities.contains(capability) }

    /// Whether every capability in `wanted` is already on.
    func hasAll(_ wanted: [String]) -> Bool { wanted.allSatisfy(enabledCapabilities.contains) }

    /// The portal's feature keys vary; match them loosely to known capabilities.
    private static func capabilities(in features: [String: Any]) -> Set<String> {
        var found = Set<String>()
        for key in features.keys {
            let k = key.lowercased().replacingOccurrences(of: "_", with: "")
            if k.contains("increasedmemorydebugging") || k.contains("increaseddebuggingmemory") {
                found.insert(Capability.increasedDebuggingMemory.id)
            } else if k.contains("increasedmemory") {
                found.insert(Capability.increasedMemory.id)
            } else if k.contains("extendedvirtualaddress") {
                found.insert(Capability.extendedVirtualAddressing.id)
            }
        }
        return found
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

    /// Kept for callers from 1.1: adds Increased Memory Limit.
    @MainActor
    func addIncreasedMemory() async throws {
        try await apply([Capability.increasedMemory.id])
    }

    /// Adds each capability with its own request, so one Apple refuses
    /// doesn't stop the others. Throws only if none could be added.
    @MainActor
    func apply(_ capabilities: [String]) async throws {
        let model = DataManager.shared.model
        guard let team = model.team, let session = model.session else {
            throw "Please Login First".loc
        }
        guard !capabilities.isEmpty else { throw "Choose at least one capability.".loc }
        isWorking = true
        defer { isWorking = false }

        var added: [String] = []
        var failed: [String] = []
        for capability in capabilities {
            await model.refreshAnisette()
            do {
                appID = try await AppleAPI.shared.updateAppID(appID, capabilities: [capability], team: team, session: session)
                enabledCapabilities.insert(capability)
                model.markEnabled(bundleID, capability: capability)
                added.append(capability)
                LogStore.shared.append("Enabled \(capability) for \(bundleID)")
            } catch {
                let name = Capability.named(capability)?.localizedName ?? capability
                failed.append("\(name): \(error.localizedDescription)")
                LogStore.shared.append("Failed \(capability) for \(bundleID): \(error.localizedDescription)")
            }
        }

        failures = failed
        if added.isEmpty {
            throw failed.joined(separator: "\n")
        }

        let names = added.compactMap { Capability.named($0)?.localizedName }.joined(separator: "، ")
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        result = "%@ was added to %@ at %@.".localizeWithFormat(names, bundleID, formatter.string(from: Date()))
            + "\n\n" + "Now reinstall or refresh this app from SideStore / AltStore / SideInstaller so the new profile is used.".loc
    }

    @MainActor
    func delete() async throws {
        let model = DataManager.shared.model
        guard let team = model.team, let session = model.session else {
            throw "Please Login First".loc
        }
        isWorking = true
        defer { isWorking = false }
        await model.refreshAnisette()
        _ = try await AppleAPI.shared.deleteAppID(appID, team: team, session: session)
        model.forgetMarks(bundleID)
        LogStore.shared.append("Deleted App ID \(bundleID)")
    }
}

@MainActor
class AppIDViewModel : ObservableObject {
    @Published var appIDs : [AppIDModel] = []
    @Published var searchText = ""
    @Published var lastUpdated: Date?
    @Published var batchProgress: (done: Int, total: Int)?

    /// A free Apple ID can create this many App IDs per 7 days.
    static let freeWeeklyLimit = 10

    var filteredAppIDs: [AppIDModel] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return appIDs }
        return appIDs.filter { $0.bundleID.lowercased().contains(q) || $0.name.lowercased().contains(q) }
    }

    var enabledCount: Int { appIDs.filter(\.isEnabled).count }

    var isFreeTeam: Bool { DataManager.shared.model.team?.type == .free }

    /// A free App ID expires 7 days after it was made, so the ones that haven't
    /// expired are the ones made this week and still count against the limit.
    /// Deleting one does not give its slot back.
    var activeThisWeek: [AppIDModel] {
        appIDs.filter { !$0.isExpired && $0.expirationDate != nil }
    }

    var slotsLeft: Int { max(0, Self.freeWeeklyLimit - activeThisWeek.count) }

    /// When the next slot frees up (the earliest expiry), if all are used.
    var nextSlotDate: Date? {
        activeThisWeek.compactMap(\.expirationDate).min()
    }

    var expiredAppIDs: [AppIDModel] { appIDs.filter(\.isExpired) }

    func fetchAppIDs() async throws {
        let model = DataManager.shared.model
        guard let team = model.team, let session = model.session else {
            throw "Please Login First".loc
        }
        await model.refreshAnisette()
        let ids = try await AppleAPI.shared.fetchAppIDsForTeam(team: team, session: session)
        appIDs = ids
            .map { AppIDModel(appID: $0) }
            .sorted { $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending }
        lastUpdated = Date()
        LogStore.shared.append("Loaded \(ids.count) App ID(s)")
        await ExpiryReminders.reschedule(for: appIDs)
    }

    /// Adds the selected capabilities to every App ID that lacks any of them.
    /// Returns the bundle IDs that failed with their errors.
    func enableAll(_ capabilities: [String]) async -> [(String, Error)] {
        let pending = appIDs.filter { !$0.hasAll(capabilities) && !$0.isExpired }
        var failures: [(String, Error)] = []
        batchProgress = (0, pending.count)
        for (index, model) in pending.enumerated() {
            do {
                let missing = capabilities.filter { !model.has($0) }
                try await model.apply(missing)
                if !model.failures.isEmpty {
                    failures.append((model.bundleID, model.failures.joined(separator: "; ") as Error))
                }
            } catch {
                failures.append((model.bundleID, error))
            }
            batchProgress = (index + 1, pending.count)
        }
        batchProgress = nil
        objectWillChange.send()
        return failures
    }

    func remove(_ model: AppIDModel) {
        appIDs.removeAll { $0 === model }
    }

    /// Deletes the given App IDs; returns the ones that failed.
    func delete(_ models: [AppIDModel]) async -> [(String, Error)] {
        var failures: [(String, Error)] = []
        batchProgress = (0, models.count)
        for (index, model) in models.enumerated() {
            do {
                try await model.delete()
                remove(model)
            } catch {
                failures.append((model.bundleID, error))
            }
            batchProgress = (index + 1, models.count)
        }
        batchProgress = nil
        return failures
    }

    func clear() {
        appIDs = []
        lastUpdated = nil
        searchText = ""
    }
}

// MARK: - Expiry countdown

enum ExpiryFormat {
    /// "6d 4h left", "3h 20m left" or "Expired".
    static func remaining(until date: Date?) -> String? {
        guard let date else { return nil }
        let seconds = date.timeIntervalSinceNow
        if seconds <= 0 { return "Expired".loc }
        let minutes = Int(seconds / 60)
        let days = minutes / (60 * 24)
        let hours = (minutes / 60) % 24
        if days > 0 { return "%dd %dh left".localizeWithFormat(days, hours) }
        if hours > 0 { return "%dh %dm left".localizeWithFormat(hours, minutes % 60) }
        return "%dm left".localizeWithFormat(max(1, minutes))
    }

    static func color(until date: Date?) -> Color {
        guard let date else { return .secondary }
        let seconds = date.timeIntervalSinceNow
        if seconds <= 0 { return .red }
        if seconds < 86_400 { return .orange }
        if seconds < 3 * 86_400 { return .yellow }
        return .green
    }
}

// MARK: - Reminders

enum ExpiryReminders {
    static let prefix = "ram6itoon.expiry."

    /// Asks for permission. Returns whether reminders may be shown.
    static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    static func cancelAll() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    /// One reminder a day before each day on which App IDs expire, at most 20.
    @MainActor
    static func reschedule(for appIDs: [AppIDModel]) async {
        guard DataManager.shared.model.expiryReminders else { return }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })

        let calendar = Calendar.current
        var byDay: [Date: [AppIDModel]] = [:]
        for model in appIDs {
            guard let date = model.expirationDate, date > Date() else { continue }
            byDay[calendar.startOfDay(for: date), default: []].append(model)
        }

        for (day, models) in byDay.sorted(by: { $0.key < $1.key }).prefix(20) {
            guard let earliest = models.compactMap(\.expirationDate).min() else { continue }
            var fire = earliest.addingTimeInterval(-24 * 3600)
            if fire <= Date().addingTimeInterval(60) {
                // Less than a day left: remind two hours before, if there's time.
                fire = earliest.addingTimeInterval(-2 * 3600)
                if fire <= Date().addingTimeInterval(60) { continue }
            }
            let content = UNMutableNotificationContent()
            content.title = "App IDs expire soon".loc
            let names = models.prefix(3).map(\.displayName).joined(separator: "، ")
            let more = models.count > 3 ? " +\(models.count - 3)" : ""
            content.body = "%@ expire on %@. Refresh them in SideStore / AltStore before then.".localizeWithFormat(
                names + more, earliest.formatted(date: .abbreviated, time: .shortened))
            content.sound = .default
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let id = prefix + String(Int(day.timeIntervalSince1970))
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
}
