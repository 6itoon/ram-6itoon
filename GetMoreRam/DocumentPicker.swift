//
//  DocumentPicker.swift
//  ram 6itoon
//
//  Files from the Files app. SwiftUI's `fileImporter` asks iOS for the file
//  in its own place, which iOS doesn't allow an app whose bundle identifier
//  was changed by sideloading: its rows can't be tapped. Asking for a copy works.
//
//  The picker is shown by UIKit itself. Inside a SwiftUI sheet, its page, which
//  another process draws, can stay empty.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension View {
    /// Shows the picker. Every file can be tapped, whatever iOS takes its type
    /// for, so what comes back has to be checked. The copy is the app's own.
    func documentPicker(isPresented: Binding<Bool>, onPick: @escaping (URL) -> Void) -> some View {
        onChange(of: isPresented.wrappedValue) { _, show in
            guard show else { return }
            isPresented.wrappedValue = false
            DocumentPicker.show(onPick: onPick)
        }
    }
}

@MainActor
private final class DocumentPicker: NSObject, UIDocumentPickerDelegate {
    /// UIKit doesn't keep the delegate, so it's kept here while it's needed.
    private static var current: DocumentPicker?

    private let onPick: (URL) -> Void

    private init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

    static func show(onPick: @escaping (URL) -> Void) {
        guard let front = frontmost() else { return }
        let delegate = DocumentPicker(onPick: onPick)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.overrideUserInterfaceStyle = .dark
        picker.delegate = delegate
        current = delegate
        front.present(picker, animated: true)
    }

    private static func frontmost() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var front = (scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first)?.rootViewController
        while let next = front?.presentedViewController, !next.isBeingDismissed { front = next }
        return front
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Self.current = nil
        guard let url = urls.first else { return }
        Task { @MainActor in
            // What it leads to may be a sheet, and iOS drops one that's asked
            // for while the picker is still closing.
            for _ in 0..<40 where controller.presentingViewController != nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            onPick(url)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.current = nil
    }
}
