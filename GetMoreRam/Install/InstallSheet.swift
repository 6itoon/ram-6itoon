//
//  InstallSheet.swift
//  ram 6itoon
//
//  Options, progress and outcome of one install.
//

import InstallKit
import SwiftUI

struct InstallSheet: View {
    @ObservedObject var job: InstallJob
    @EnvironmentObject private var sharedModel: SharedModel
    @Environment(\.dismiss) private var dismiss
    var openSettings: () -> Void

    @State private var setup: SetupPage?
    @State private var showsDetail = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    switch job.state {
                    case .ready: options
                    case .running: progress
                    case .failed: failure; options
                    case .done: success
                    }
                }
                .padding(20)
                .animation(.smooth, value: job.state)
            }
            .background(AppBackground())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if job.isRunning {
                        Button("Cancel".loc) { job.cancel() }.disabled(!job.canCancel)
                    } else {
                        Button("Done".loc) { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(job.isRunning)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .sheet(item: $setup) { SetupView(page: $0).environmentObject(sharedModel) }
    }

    private var header: some View {
        VStack(spacing: 12) {
            AppIcon(url: job.iconURL, image: job.icon, size: 86)
                .shadow(color: Theme.glow, radius: 20, x: 0, y: 12)
            Text(job.name)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            if let info = job.info {
                Text(verbatim: "\(info.version) · \(info.bundleID)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if let host = job.host {
                Text("From %@".localizeWithFormat(host)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Options

    @ViewBuilder private var options: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 16) {
                Toggle(isOn: $job.addsMemory) {
                    optionLabel("Add more RAM".loc, "Turns on the capabilities chosen on the App IDs tab while installing.".loc)
                }
                Divider().overlay(Color.white.opacity(0.08))
                Toggle(isOn: $job.keepsExtensions) {
                    optionLabel("Keep app extensions".loc, "Widgets, keyboards and share sheets. Each uses one of the week's App IDs.".loc)
                }
            }
            .tint(Theme.accent)
        }
        Button {
            Haptics.tap()
            job.start()
        } label: {
            Label(job.state == .failed ? "Try Again".loc : "Install".loc, systemImage: "square.and.arrow.down.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        Text("Only install apps from people you trust. An app can see what you type into it.".loc)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func optionLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Progress

    private var stages: [InstallJob.Stage] {
        InstallJob.Stage.allCases.filter { $0 != .download || job.hasDownload }
    }

    private var progress: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(stages, id: \.self) { stage in
                    HStack(spacing: 12) {
                        mark(stage)
                        Text(stage.title)
                            .font(.subheadline.weight(stage == job.stage ? .semibold : .regular))
                            .foregroundStyle(stage.rawValue <= job.stage.rawValue ? .primary : .tertiary)
                        Spacer(minLength: 8)
                        if stage == job.stage, let fraction = job.fraction {
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if stage == job.stage, let fraction = job.fraction {
                        ProgressView(value: min(max(fraction, 0), 1)).tint(Theme.accent2)
                    }
                }
                Text("Keep this app open until it's done.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func mark(_ stage: InstallJob.Stage) -> some View {
        Group {
            if stage.rawValue < job.stage.rawValue {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else if stage == job.stage {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "circle").foregroundStyle(.tertiary)
            }
        }
        .frame(width: 24, height: 24)
    }

    // MARK: Outcome

    @ViewBuilder private var failure: some View {
        if let problem = job.problem {
            CalloutCard(tint: .red) {
                VStack(alignment: .leading, spacing: 12) {
                    Label(problem.title, systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if !problem.advice.isEmpty {
                        Text(problem.advice).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                    fixButton(problem.fix)
                    if let detail = problem.detail, !detail.isEmpty {
                        DisclosureGroup("Technical details".loc, isExpanded: $showsDetail) {
                            Text(verbatim: detail)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        .font(.footnote)
                    }
                }
            }
        }
    }

    @ViewBuilder private func fixButton(_ fix: InstallProblem.Fix) -> some View {
        switch fix {
        case .none:
            EmptyView()
        case .signIn:
            Button {
                dismiss()
                openSettings()
            } label: { Label("Sign In".loc, systemImage: "person.fill") }
                .buttonStyle(SecondaryButtonStyle())
        case .pairing:
            Button { setup = .pairing } label: { Label("Get a Pairing File".loc, systemImage: "link") }
                .buttonStyle(SecondaryButtonStyle())
        case .vpn, .wifi:
            Button { setup = .connection } label: { Label("Set Up the Connection".loc, systemImage: "wifi") }
                .buttonStyle(SecondaryButtonStyle())
        case .certificate:
            Button { setup = .certificate } label: { Label("Set Up the Certificate".loc, systemImage: "checkmark.seal") }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    @ViewBuilder private var success: some View {
        CalloutCard(tint: .green) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Installed".loc, systemImage: "checkmark.seal.fill").font(.headline).foregroundStyle(.green)
                Text("%@ is on the home screen. If iOS says the developer isn't trusted, allow it in Settings › General › VPN & Device Management.".localizeWithFormat(job.name))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        ForEach(job.warnings, id: \.self) { warning in
            CalloutCard(tint: .orange) {
                Label(warning, systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Button {
            dismiss()
        } label: {
            Label("Done".loc, systemImage: "checkmark")
        }
        .buttonStyle(PrimaryButtonStyle())
    }
}
