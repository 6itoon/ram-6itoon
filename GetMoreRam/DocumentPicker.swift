//
//  DocumentPicker.swift
//  ram 6itoon
//
//  Files from the Files app. SwiftUI's `fileImporter` asks iOS for the file
//  in its own place, which iOS doesn't allow an app whose bundle identifier
//  was changed by sideloading: its rows can't be tapped. Asking for a copy works.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension View {
    /// Shows the picker. Every file can be tapped, whatever iOS takes its type
    /// for, so what comes back has to be checked. The copy is the app's own.
    func documentPicker(isPresented: Binding<Bool>, onPick: @escaping (URL) -> Void) -> some View {
        modifier(DocumentPickerSheet(isPresented: isPresented, onPick: onPick))
    }
}

private struct DocumentPickerSheet: ViewModifier {
    @Binding var isPresented: Bool
    var onPick: (URL) -> Void
    @State private var picked: URL?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            // Only now: what it leads to may be a sheet as well, and iOS drops
            // one that's asked for while another is closing.
            if let url = picked { onPick(url) }
            picked = nil
        } content: {
            DocumentPicker { url in
                picked = url
                isPresented = false
            }
            .ignoresSafeArea()
        }
    }
}

private struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}
