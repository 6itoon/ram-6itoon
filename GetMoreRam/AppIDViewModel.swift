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

    init(_ item: PortalAppID) {
        appID = item.appID
        bundleID = item.appID.bundleIdentifier
        name = item.appID.name
        var caps = DataManager.shared.model.markedCapabilities(item.appID.identifier)
        caps.formUnion(AppIDModel.capabilities(in: item.enabledFeatures))
        enabledCapabilities = caps
    }

    var expirationDate: Date? { appID.expirationDate }

    var isExpired: Bool {
        guard let date = expirationDate else { return false }
        return date <= Date()
    }

    /// At least one capability is on. Not tied to Increased Memory Limit,
    /// which can be deselected.
    var isEnabled: Bool { !enabledCapabilities.isEmpty }

    func has(_ capability: String) -> Bool { enabledCapabilities.contains(capability) }

    /// Whether every capability in `wanted` is already on.
    func hasAll(_ wanted: [String]) -> Bool { wanted.allSatisfy(enabledCapabilities.contains) }

    /// The portal's feature keys vary; match them loosely to known capabilities.
    private static func capabilities(in features: [String]) -> Set<String> {
        var found = Set<String>()
        for key in features {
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
    /// without a real name, use the last part of the original.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, !trimmed.hasPrefix("XC "), trimmed.lowercased() != bundleID.lowercased() {
            return trimmed
        }
        var parts = bundleID.split(separator: ".").map(String.init)
        if parts.count > 1, let team = DataManager.shared.model.team?.identifier, parts.last == team {
            parts.removeLast()
        }
        return parts.last ?? bundleID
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
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        // Don't show the last run's outcome next to this one's.
        result = ""
        failures = []

        var added: [String] = []
        var failed: [String] = []
        for capability in capabilities {
            await model.refreshAnisette()
            do {
                try await PortalAPI.enable(capability, on: appID, team: team, session: session)
                enabledCapabilities.insert(capability)
                model.markEnabled(appID.identifier, capability: capability)
                added.append(capability)
                LogStore.shared.append("Enabled \(capability) for \(bundleID)")
            } catch {
                let name = Capability.named(capability)?.localizedName ?? capability
                failed.append("\(name): \(error.localizedDescription)")
                LogStore.shared.append("Failed \(capability) for \(bundleID): \(error.localizedDescription)")
            }
        }

        if added.isEmpty {
            throw failed.joined(separator: "\n")
        }

        failures = failed
        let names = added.compactMap { Capability.named($0)?.localizedName }.formatted(.list(type: .and))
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
        guard !isWorking else { throw "Wait until the current change is finished.".loc }
        isWorking = true
        defer { isWorking = false }
        await model.refreshAnisette()
        try await PortalAPI.deleteAppID(appID, team: team, session: session)
        LogStore.shared.append("Deleted App ID \(bundleID)")
    }
}

@MainActor
class AppIDViewModel : ObservableObject {
    @Published var appIDs : [AppIDModel] = []
    @Published var searchText = ""
    @Published var lastUpdated: Date?
    @Published var batchProgress: (done: Int, total: Int)?
    /// Apple's own numbers for this team, when it sends them.
    @Published private var maxQuantity: Int?
    @Published private var availableQuantity: Int?

    /// A free Apple ID can create this many App IDs per 7 days.
    private static let freeWeeklyLimit = 10
    var weeklyLimit: Int { max(1, maxQuantity ?? Self.freeWeeklyLimit) }
    /// False when `slotsLeft` is Apple's number rather than an estimate.
    var quotaIsEstimated: Bool { availableQuantity == nil }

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

    var slotsLeft: Int {
        min(weeklyLimit, max(0, availableQuantity ?? (weeklyLimit - activeThisWeek.count)))
    }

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
        let listing = try await PortalAPI.listAppIDs(team: team, session: session)
        // Signed out, or into another account, while this was loading.
        guard model.session === session, model.team?.identifier == team.identifier else { return }
        model.keepMarks(onlyFor: Set(listing.items.map(\.appID.identifier)))
        maxQuantity = listing.maxQuantity
        availableQuantity = listing.availableQuantity
        // Keep the objects a change is running on, or its outcome would land on
        // one that is no longer in the list.
        let busy = Dictionary(appIDs.filter(\.isWorking).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        appIDs = listing.items
            .map { busy[$0.appID.identifier] ?? AppIDModel($0) }
            .sorted { $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending }
        lastUpdated = Date()
        LogStore.shared.append("Loaded \(listing.items.count) App ID(s)")
        await updateReminders()
    }

    /// Adds the selected capabilities to every App ID that lacks any of them.
    /// Returns the bundle IDs that failed with their errors.
    func enableAll(_ capabilities: [String]) async -> [(String, Error)] {
        guard batchProgress == nil else { return [("App IDs".loc, "Wait until the current change is finished.".loc as Error)] }
        let pending = appIDs.filter { !$0.hasAll(capabilities) && !$0.isExpired && !$0.isWorking }
        var failures: [(String, Error)] = []
        batchProgress = (0, pending.count)
        for (index, model) in pending.enumerated() {
            // Signed out halfway: stop instead of failing for every one left.
            guard DataManager.shared.model.session != nil else {
                failures.append((model.bundleID, "Please Login First".loc as Error))
                break
            }
            // Deleted from its own screen while the batch was running.
            guard appIDs.contains(where: { $0.id == model.id }) else { continue }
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
        // By id: a refresh may have replaced the object meanwhile.
        appIDs.removeAll { $0.id == model.id }
    }

    /// Deletes the given App IDs; returns the ones that failed.
    func delete(_ models: [AppIDModel]) async -> [(String, Error)] {
        guard batchProgress == nil else {
            return models.map { ($0.bundleID, "Wait until the current change is finished.".loc as Error) }
        }
        var failures: [(String, Error)] = []
        batchProgress = (0, models.count)
        for (index, model) in models.enumerated() {
            guard DataManager.shared.model.session != nil else {
                failures.append((model.bundleID, "Please Login First".loc as Error))
                break
            }
            do {
                try await model.delete()
                remove(model)
            } catch {
                failures.append((model.bundleID, error))
            }
            batchProgress = (index + 1, models.count)
        }
        batchProgress = nil
        await updateReminders()
        return failures
    }

    /// Call after the list changed, so no reminder is left for a deleted one.
    func updateReminders() async {
        ExpiryReminders.remember(appIDs)
        await ExpiryReminders.reschedule()
    }

    func clear() {
        appIDs = []
        maxQuantity = nil
        availableQuantity = nil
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
    private static let storeKey = "ExpiryReminderEntries"

    /// What a reminder needs, saved so that turning reminders on works right
    /// away, without loading the App IDs again.
    private struct Entry: Codable {
        let name: String
        let expires: Date
    }

    @MainActor
    static func remember(_ appIDs: [AppIDModel]) {
        let entries = appIDs.compactMap { model in
            model.expirationDate.map { Entry(name: model.displayName, expires: $0) }
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: storeKey)
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: storeKey)
        cancelAll()
    }

    /// Asks for permission. Returns whether reminders may be shown.
    static func requestPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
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
    static func reschedule() async {
        guard DataManager.shared.model.expiryReminders else { return }
        let entries = UserDefaults.standard.data(forKey: storeKey)
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })

        let calendar = Calendar.current
        let byDay = Dictionary(grouping: entries.filter { $0.expires > Date() }) { calendar.startOfDay(for: $0.expires) }

        for (day, models) in byDay.sorted(by: { $0.key < $1.key }).prefix(20) {
            // Turned off while these were being added.
            guard DataManager.shared.model.expiryReminders else { return cancelAll() }
            guard let earliest = models.map(\.expires).min() else { continue }
            var fire = earliest.addingTimeInterval(-24 * 3600)
            if fire <= Date().addingTimeInterval(60) {
                // Less than a day left: remind two hours before, if there's time.
                fire = earliest.addingTimeInterval(-2 * 3600)
                if fire <= Date().addingTimeInterval(60) { continue }
            }
            let content = UNMutableNotificationContent()
            content.title = "App IDs expire soon".loc
            let shown = models.prefix(3).map(\.name).formatted(.list(type: .and, width: .narrow))
            let names = models.count > 3 ? "\(shown) +\(models.count - 3)" : shown
            content.body = "%@ expire on %@. Refresh them in SideStore / AltStore before then.".localizeWithFormat(
                names, earliest.formatted(date: .abbreviated, time: .shortened))
            content.sound = .default
            // By interval, not by date components: with the Persian calendar
            // those say year 1405, which a calendar trigger can misread.
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.timeIntervalSinceNow), repeats: false)
            let id = prefix + String(Int(day.timeIntervalSince1970))
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
}
