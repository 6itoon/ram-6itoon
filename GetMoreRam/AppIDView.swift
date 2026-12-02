//
//  AppIDView.swift
//  ram 6itoon
//
//  Created by s s on 2025/3/15.
//
import SwiftUI
import UIKit

// MARK: - Detail

struct AppIDEditView : View {
    @ObservedObject var viewModel : AppIDModel

    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrandHeader(icon: "memorychip.fill",
                            title: viewModel.displayName,
                            subtitle: viewModel.bundleID) {
                    EnabledPill(enabled: viewModel.isEnabled)
                }
                .cascadeItem(0)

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
                .cascadeItem(1)

                Button {
                    Task { await addIncreasedMemoryLimit() }
                } label: {
                    HStack(spacing: 10) {
                        if viewModel.isWorking {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: viewModel.isEnabled ? "arrow.triangle.2.circlepath" : "bolt.fill")
                        }
                        Text(viewModel.isEnabled ? "Apply Again".loc : "Add Increased Memory Limit".loc)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(viewModel.isWorking)
                .cascadeItem(2)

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
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }

                PanelCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(title: "Next steps".loc, systemImage: "list.number")
                        StepRow(number: 1, text: "Add Increased Memory Limit with the button above.".loc)
                        StepRow(number: 2, text: "Open SideStore, AltStore or SideInstaller and refresh or reinstall this app.".loc)
                        StepRow(number: 3, text: "The app now runs with the higher memory limit.".loc)
                    }
                }
                .cascadeItem(3)
            }
            .padding(20)
            .animation(.smooth, value: viewModel.result)
            .animation(.smooth, value: viewModel.isEnabled)
        }
        .background(AppBackground())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Error".loc, isPresented: $errorShow) {
            Button("OK".loc, action: {})
        } message: {
            Text(errorInfo)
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

    func addIncreasedMemoryLimit() async {
        do {
            try await viewModel.addIncreasedMemory()
            Haptics.success()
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
    @State private var confirmEnableAll = false
    @State private var batchSummary: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    BrandHeader(useAppIcon: true,
                                title: "App IDs".loc,
                                subtitle: "Increased Memory Limit".loc) {
                        HStack(spacing: 8) {
                            StatusPill(
                                text: "\(viewModel.appIDs.count) " + "App IDs".loc,
                                systemImage: "number",
                                color: Theme.accent2
                            )
                            if !viewModel.appIDs.isEmpty {
                                StatusPill(
                                    text: "\(viewModel.enabledCount) " + "Enabled".loc,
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
                        .disabled(isRefreshing || !sharedModel.isLogin)

                        if viewModel.appIDs.contains(where: { !$0.isEnabled }) {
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
                            .disabled(viewModel.batchProgress != nil)
                        }
                    }
                    .cascadeItem(2)

                    if let batchSummary {
                        CalloutCard(tint: Theme.accent2) {
                            Text(batchSummary)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(.opacity)
                    }

                    if viewModel.appIDs.isEmpty {
                        emptyState.cascadeItem(3)
                    } else {
                        searchField.cascadeItem(3)
                        listCard.cascadeItem(4)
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
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                if sharedModel.isLogin { await refreshButtonClicked() }
            }
            .background(AppBackground())
            .toolbar(.hidden, for: .navigationBar)
            .alert("Error".loc, isPresented: $errorShow) {
                Button("OK".loc, action: {})
            } message: {
                Text(errorInfo)
            }
            .confirmationDialog("Enable All".loc, isPresented: $confirmEnableAll, titleVisibility: .visible) {
                Button("Enable for %d App IDs".localizeWithFormat(viewModel.appIDs.filter { !$0.isEnabled }.count)) {
                    Task { await enableAll() }
                }
                Button("Cancel".loc, role: .cancel) {}
            } message: {
                Text("Adds Increased Memory Limit to every App ID that doesn't have it yet.".loc)
            }
            .onChange(of: sharedModel.isLogin) { _, loggedIn in
                if loggedIn {
                    Task { await refreshButtonClicked() }
                } else {
                    viewModel.clear()
                    batchSummary = nil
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
                        AppIDEditView(viewModel: appID)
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
                        if !appID.isEnabled {
                            Button {
                                Task { await quickEnable(appID) }
                            } label: {
                                Label("Add Increased Memory Limit".loc, systemImage: "bolt.fill")
                            }
                        }
                    }
                }
            }
        }
    }

    func refreshButtonClicked() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            try await viewModel.fetchAppIDs()
        } catch {
            Haptics.error()
            errorInfo = error.detailedDescription
            errorShow = true
        }
    }

    func quickEnable(_ model: AppIDModel) async {
        do {
            try await model.addIncreasedMemory()
            Haptics.success()
            viewModel.objectWillChange.send()
        } catch {
            Haptics.error()
            errorInfo = error.detailedDescription
            errorShow = true
        }
    }

    func enableAll() async {
        let failures = await viewModel.enableAll()
        if failures.isEmpty {
            Haptics.success()
            batchSummary = "All App IDs now have Increased Memory Limit. Refresh or reinstall the apps in SideStore / AltStore.".loc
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
                      tint: model.isEnabled ? .green : Theme.accent2)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(model.bundleID)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
