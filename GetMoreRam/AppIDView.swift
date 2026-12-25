//
//  AppIDView.swift
//  ram 6itoon
//
//  Created by s s on 2025/3/15.
//
import SwiftUI
import UIKit

// MARK: - Capability picker

/// Toggles for the capabilities to add, shared by the list and detail screens.
struct CapabilityPicker: View {
    @EnvironmentObject private var sharedModel: SharedModel
    /// When set, shows which capabilities this App ID already has.
    var model: AppIDModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Capabilities".loc, systemImage: "slider.horizontal.3")
            ForEach(Capability.all) { capability in
                let selected = sharedModel.selectedCapabilities.contains(capability.id)
                Button {
                    Haptics.tap()
                    sharedModel.setCapability(capability.id, selected: !selected)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        IconBadge(systemImage: capability.systemImage, tint: capability.tint)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(capability.localizedName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if let model, model.has(capability.id) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                        .accessibilityLabel("Enabled".loc)
                                }
                            }
                            Text(capability.localizedDetail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? Theme.accent2 : Color.secondary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Detail

struct AppIDEditView : View {
    @ObservedObject var viewModel : AppIDModel
    @EnvironmentObject private var sharedModel: SharedModel
    @Environment(\.dismiss) private var dismiss
    /// Called after the App ID was deleted.
    var onDelete: (() -> Void)? = nil

    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var copied = false
    @State private var confirmDelete = false

    private var missing: [String] {
        sharedModel.selectedCapabilities.filter { !viewModel.has($0) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrandHeader(icon: "memorychip.fill",
                            title: viewModel.displayName,
                            subtitle: viewModel.bundleID) {
                    HStack(spacing: 8) {
                        EnabledPill(enabled: viewModel.isEnabled)
                        if viewModel.expirationDate != nil {
                            // Counts down while the screen stays open.
                            TimelineView(.everyMinute) { _ in
                                StatusPill(text: ExpiryFormat.remaining(until: viewModel.expirationDate) ?? "",
                                           systemImage: "clock.fill",
                                           color: ExpiryFormat.color(until: viewModel.expirationDate))
                            }
                        }
                    }
                }
                .cascadeItem(0)

                PanelCard {
                    CapabilityPicker(model: viewModel)
                }
                .cascadeItem(1)

                Button {
                    Task { await apply() }
                } label: {
                    HStack(spacing: 10) {
                        if viewModel.isWorking {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: missing.isEmpty ? "arrow.triangle.2.circlepath" : "bolt.fill")
                        }
                        Text(missing.isEmpty ? "Apply Again".loc : "Add Selected Capabilities".loc)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(viewModel.isWorking || viewModel.isExpired)
                .cascadeItem(2)

                if viewModel.isExpired {
                    CalloutCard(tint: .red) {
                        Text("This App ID has expired. Reinstall the app from SideStore / AltStore to get a new one.".loc)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !viewModel.result.isEmpty {
                    CalloutCard(tint: .green) {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Done".loc, systemImage: "checkmark.circle.fill")
                                .font(.headline)
                                .foregroundStyle(.green)
                            Text(viewModel.result)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if !viewModel.failures.isEmpty {
                                Text("Not added:".loc + "\n" + viewModel.failures.joined(separator: "\n"))
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }

                PanelCard {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(title: "Details".loc, systemImage: "info.circle.fill")
                        detailRow("Name".loc, viewModel.name)
                        detailRow("Bundle ID".loc, viewModel.bundleID, copyable: true)
                        detailRow("App ID".loc, viewModel.appID.identifier)
                        if let date = viewModel.expirationDate {
                            detailRow("Expires".loc, date.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }
                .cascadeItem(3)

                PanelCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(title: "Next steps".loc, systemImage: "list.number")
                        StepRow(number: 1, text: "Pick capabilities and add them with the button above.".loc)
                        StepRow(number: 2, text: "Open SideStore, AltStore or SideInstaller and refresh or reinstall this app.".loc)
                        StepRow(number: 3, text: "The app now runs with the new capabilities.".loc)
                    }
                }
                .cascadeItem(4)

                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete App ID".loc, systemImage: "trash")
                }
                .buttonStyle(SecondaryButtonStyle(tint: .red))
                .disabled(viewModel.isWorking)
                .cascadeItem(5)
            }
            .padding(20)
            .animation(.smooth, value: viewModel.result)
            .animation(.smooth, value: viewModel.enabledCapabilities)
        }
        .background(AppBackground())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: sharedModel.isLogin) { _, loggedIn in
            // This App ID belongs to the account that was just left.
            if !loggedIn { dismiss() }
        }
        .alert("Error".loc, isPresented: $errorShow) {
            Button("OK".loc, action: {})
        } message: {
            Text(errorInfo)
        }
        .confirmationDialog("Delete App ID".loc, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete".loc, role: .destructive) { Task { await delete() } }
            Button("Cancel".loc, role: .cancel) {}
        } message: {
            Text("The app that uses it stops refreshing until it's reinstalled. On a free account this does not give back a weekly App ID slot.".loc)
        }
    }

    private func detailRow(_ title: String, _ value: String, copyable: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            if copyable {
                Button {
                    UIPasteboard.general.string = value
                    Haptics.tap()
                    withAnimation { copied = true }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        withAnimation { copied = false }
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(copied ? .green : Theme.accent2)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy".loc)
            }
        }
    }

    func apply() async {
        let wanted = missing.isEmpty ? sharedModel.selectedCapabilities : missing
        do {
            try await viewModel.apply(wanted)
            if viewModel.failures.isEmpty { Haptics.success() } else { Haptics.warning() }
        } catch {
            Haptics.error()
            errorInfo = error.detailedDescription
            errorShow = true
        }
    }

    func delete() async {
        do {
            try await viewModel.delete()
            Haptics.success()
            dismiss()
            onDelete?()
        } catch {
            Haptics.error()
            errorInfo = error.detailedDescription
            errorShow = true
        }
    }
}

// MARK: - List

struct AppIDView : View {
    @StateObject var viewModel : AppIDViewModel
    @EnvironmentObject private var sharedModel : SharedModel

    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var isRefreshing = false
    @State private var loadError: String?
    @State private var confirmEnableAll = false
    @State private var confirmDeleteExpired = false
    @State private var pendingDelete: AppIDModel?
    @State private var batchSummary: String?
    @State private var showCapabilities = false

    private var pendingForAll: [AppIDModel] {
        viewModel.appIDs.filter { !$0.hasAll(sharedModel.selectedCapabilities) && !$0.isExpired }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    BrandHeader(useAppIcon: true,
                                title: "App IDs".loc,
                                subtitle: "Memory & emulator capabilities".loc) {
                        HStack(spacing: 8) {
                            StatusPill(
                                text: viewModel.appIDs.count.formatted() + " " + "App IDs".loc,
                                systemImage: "number",
                                color: Theme.accent2
                            )
                            if !viewModel.appIDs.isEmpty {
                                StatusPill(
                                    text: viewModel.enabledCount.formatted() + " " + "Enabled".loc,
                                    systemImage: "bolt.fill",
                                    color: .green
                                )
                            }
                        }
                    }
                    .cascadeItem(0)

                    if !sharedModel.isLogin {
                        CalloutCard(tint: .orange) {
                            Label("Sign in from Settings first.".loc, systemImage: "person.crop.circle.badge.exclamationmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                        .cascadeItem(1)
                    }

                    if sharedModel.isLogin && viewModel.isFreeTeam && viewModel.lastUpdated != nil {
                        quotaCard.cascadeItem(1)
                    }

                    capabilitiesCard.cascadeItem(2)

                    HStack(spacing: 12) {
                        Button {
                            Task { await refreshButtonClicked() }
                        } label: {
                            HStack(spacing: 10) {
                                if isRefreshing {
                                    ProgressView().tint(.white)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text("Refresh".loc)
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isRefreshing || viewModel.batchProgress != nil || !sharedModel.isLogin)

                        if !pendingForAll.isEmpty {
                            Button {
                                confirmEnableAll = true
                            } label: {
                                if let progress = viewModel.batchProgress {
                                    Text("\(progress.done)/\(progress.total)")
                                        .monospacedDigit()
                                } else {
                                    Label("Enable All".loc, systemImage: "bolt.fill")
                                }
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            .frame(maxWidth: 150)
                            .disabled(viewModel.batchProgress != nil || isRefreshing)
                        }
                    }
                    .cascadeItem(3)

                    if let loadError {
                        CalloutCard(tint: .red) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Couldn't load App IDs".loc, systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.red)
                                Text(loadError)
                                    .font(.footnote)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .transition(.opacity)
                    }

                    if let batchSummary {
                        CalloutCard(tint: Theme.accent2) {
                            Text(batchSummary)
                                .font(.footnote)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(.opacity)
                    }

                    if viewModel.appIDs.isEmpty {
                        emptyState.cascadeItem(4)
                    } else {
                        searchField.cascadeItem(4)
                        listCard.cascadeItem(5)
                        if let updated = viewModel.lastUpdated {
                            Text("Updated %@".localizeWithFormat(updated.formatted(date: .omitted, time: .shortened)))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(20)
                .animation(.smooth, value: viewModel.appIDs.count)
                .animation(.smooth, value: batchSummary)
                .animation(.smooth, value: showCapabilities)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                // In its own task: SwiftUI cancels this one when the list
                // redraws, which would fail the request with "cancelled".
                if sharedModel.isLogin { await Task { await refreshButtonClicked() }.value }
            }
            .statusBarFade()
            .background(AppBackground())
            .toolbar(.hidden, for: .navigationBar)
            .alert("Error".loc, isPresented: $errorShow) {
                Button("OK".loc, action: {})
            } message: {
                Text(errorInfo)
            }
            .confirmationDialog("Enable All".loc, isPresented: $confirmEnableAll, titleVisibility: .visible) {
                Button("Enable for %d App IDs".localizeWithFormat(pendingForAll.count)) {
                    Task { await enableAll() }
                }
                Button("Cancel".loc, role: .cancel) {}
            } message: {
                Text("Adds the selected capabilities to every App ID that doesn't have them yet.".loc)
            }
            .confirmationDialog("Delete expired App IDs".loc, isPresented: $confirmDeleteExpired, titleVisibility: .visible) {
                Button("Delete %d App IDs".localizeWithFormat(viewModel.expiredAppIDs.count), role: .destructive) {
                    Task { await deleteExpired() }
                }
                Button("Cancel".loc, role: .cancel) {}
            } message: {
                Text("Only tidies the list; it does not give back weekly App ID slots.".loc)
            }
            .confirmationDialog("Delete App ID".loc,
                                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible, presenting: pendingDelete) { model in
                Button("Delete".loc, role: .destructive) {
                    Task { await delete(model) }
                }
                Button("Cancel".loc, role: .cancel) {}
            } message: { model in
                Text(model.bundleID + "\n\n" + "The app that uses it stops refreshing until it's reinstalled. On a free account this does not give back a weekly App ID slot.".loc)
            }
            .onChange(of: sharedModel.isLogin) { _, loggedIn in
                if loggedIn {
                    Task { await refreshButtonClicked() }
                } else {
                    viewModel.clear()
                    batchSummary = nil
                    loadError = nil
                }
            }
        }
    }

    // MARK: Cards

    private var quotaCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Weekly App ID limit".loc, systemImage: "gauge.with.dots.needle.50percent")
                let limit = viewModel.weeklyLimit
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(viewModel.slotsLeft)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(viewModel.slotsLeft == 0 ? Color.red : (viewModel.slotsLeft <= 2 ? Color.orange : Color.green))
                        .contentTransition(.numericText())
                    Text("of %d left this week".localizeWithFormat(limit))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: Double(limit - viewModel.slotsLeft), total: Double(limit))
                    .tint(viewModel.slotsLeft == 0 ? Color.red : Theme.accent2)
                if let next = viewModel.nextSlotDate, viewModel.slotsLeft < limit {
                    Text("Next slot frees up %@".localizeWithFormat(next.formatted(.relative(presentation: .named))))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text(viewModel.quotaIsEstimated
                     ? "Estimated from App IDs that haven't expired. Deleting an App ID does not give its slot back.".loc
                     : "Deleting an App ID does not give its slot back.".loc)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if !viewModel.expiredAppIDs.isEmpty {
                    Button(role: .destructive) {
                        confirmDeleteExpired = true
                    } label: {
                        Label("Delete %d expired".localizeWithFormat(viewModel.expiredAppIDs.count), systemImage: "trash")
                    }
                    .buttonStyle(SecondaryButtonStyle(tint: .red))
                    .disabled(viewModel.batchProgress != nil)
                }
            }
        }
    }

    private var capabilitiesCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    showCapabilities.toggle()
                } label: {
                    HStack(spacing: 10) {
                        IconBadge(systemImage: "slider.horizontal.3")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Capabilities to add".loc)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(sharedModel.selectedCapabilities
                                    .compactMap { Capability.named($0)?.localizedName }
                                    .joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(showCapabilities ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showCapabilities {
                    Divider().overlay(Color.white.opacity(0.08))
                    CapabilityPicker()
                }
            }
        }
    }

    private var emptyState: some View {
        PanelCard {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.brand)
                Text("No App IDs found".loc)
                    .font(.subheadline.weight(.semibold))
                Text(sharedModel.isLogin
                     ? "Tap Refresh to load your App IDs.".loc
                     : "Sign in from Settings first.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search App IDs".loc, text: $viewModel.searchText)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .fieldBackground()
    }

    private var listCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: "App IDs".loc, systemImage: "square.stack.3d.up.fill")
                    .padding(.bottom, 14)
                let items = viewModel.filteredAppIDs
                if items.isEmpty {
                    Text("No matches".loc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                }
                ForEach(Array(items.enumerated()), id: \.element) { index, appID in
                    if index > 0 {
                        Divider().overlay(Color.white.opacity(0.08))
                    }
                    NavigationLink {
                        AppIDEditView(viewModel: appID, onDelete: {
                            viewModel.remove(appID)
                            Task { await viewModel.updateReminders() }
                        })
                    } label: {
                        AppIDRow(model: appID)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = appID.bundleID
                            Haptics.tap()
                        } label: {
                            Label("Copy Bundle ID".loc, systemImage: "doc.on.doc")
                        }
                        if !appID.hasAll(sharedModel.selectedCapabilities) && !appID.isExpired && !appID.isWorking {
                            Button {
                                Task { await quickEnable(appID) }
                            } label: {
                                Label("Add Selected Capabilities".loc, systemImage: "bolt.fill")
                            }
                        }
                        Button(role: .destructive) {
                            pendingDelete = appID
                        } label: {
                            Label("Delete App ID".loc, systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    // MARK: Actions

    func refreshButtonClicked() async {
        guard !isRefreshing, viewModel.batchProgress == nil else { return }
        isRefreshing = true
        batchSummary = nil
        defer { isRefreshing = false }
        do {
            try await viewModel.fetchAppIDs()
            loadError = nil
        } catch {
            Haptics.error()
            // Shown in the page, not as an alert: after signing in this runs
            // while the Settings tab is in front.
            loadError = error.detailedDescription
        }
    }

    func quickEnable(_ model: AppIDModel) async {
        do {
            let missing = sharedModel.selectedCapabilities.filter { !model.has($0) }
            try await model.apply(missing)
            if model.failures.isEmpty {
                Haptics.success()
            } else {
                report([(model.bundleID, model.failures.joined(separator: "; ") as Error)], success: "")
            }
            viewModel.objectWillChange.send()
        } catch {
            Haptics.error()
            errorInfo = error.detailedDescription
            errorShow = true
        }
    }

    func enableAll() async {
        let failures = await viewModel.enableAll(sharedModel.selectedCapabilities)
        report(failures, success: "All App IDs now have the selected capabilities. Refresh or reinstall the apps in SideStore / AltStore.".loc)
    }

    func delete(_ model: AppIDModel) async {
        let failures = await viewModel.delete([model])
        report(failures, success: "Deleted %@.".localizeWithFormat(model.bundleID))
    }

    func deleteExpired() async {
        let failures = await viewModel.delete(viewModel.expiredAppIDs)
        report(failures, success: "Expired App IDs deleted.".loc)
    }

    private func report(_ failures: [(String, Error)], success: String) {
        if failures.isEmpty {
            Haptics.success()
            batchSummary = success
        } else {
            Haptics.warning()
            let list = failures.map { "• \($0.0): \($0.1.localizedDescription)" }.joined(separator: "\n")
            batchSummary = "Some App IDs failed:".loc + "\n" + list
        }
    }
}

// MARK: - Rows

private struct AppIDRow: View {
    @ObservedObject var model: AppIDModel

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: model.isEnabled ? "bolt.fill" : "app.fill",
                      tint: model.isExpired ? Color.gray : (model.isEnabled ? Color.green : Theme.accent2))
            VStack(alignment: .leading, spacing: 3) {
                Text(model.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(model.bundleID)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    if model.expirationDate != nil {
                        TimelineView(.everyMinute) { _ in
                            Label(ExpiryFormat.remaining(until: model.expirationDate) ?? "", systemImage: "clock")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(ExpiryFormat.color(until: model.expirationDate))
                                .labelStyle(.titleAndIcon)
                        }
                    }
                    ForEach(Capability.all.filter { model.has($0.id) }) { capability in
                        Image(systemName: capability.systemImage)
                            .font(.caption2)
                            .foregroundStyle(capability.tint)
                            .accessibilityLabel(capability.localizedName)
                    }
                }
            }
            Spacer(minLength: 8)
            if model.isWorking {
                ProgressView()
            } else if model.isEnabled {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

struct EnabledPill: View {
    var enabled: Bool

    var body: some View {
        StatusPill(text: enabled ? "Enabled".loc : "Not enabled yet".loc,
                   systemImage: enabled ? "checkmark.seal.fill" : "circle.dashed",
                   color: enabled ? .green : .orange)
    }
}

struct StepRow: View {
    var number: Int
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.brand))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
