import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Each presentation gets a new controller. A previously opened file dialog
// cannot leave the folder dialog with a file-only content filter, or vice versa.
enum XboxPickerMode: String, Identifiable {
    case gameFile, gameFolder, compiler
    var id: String { rawValue }

    var types: [UTType] {
        if self == .gameFolder { return [.folder] }
        // File Providers can label the same ISO as a disk image, generic
        // data, or a dynamic UTI. Validate what was picked after opening.
        var types: [UTType] = [.item, .data, .diskImage]
        let suffixes = self == .compiler ? ["iso","xex","ppc"] : ["iso","xex","zar"]
        for ext in suffixes {
            if let type = UTType(filenameExtension:ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }
}

// Keep the URL granted by Files alive across sheet dismissal and a queued scan.
final class XboxSource {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }
    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

struct XboxFileBrowser: UIViewControllerRepresentable {
    #if targetEnvironment(simulator) && FORGE_PLAY
    @MainActor static weak var visiblePicker: UIDocumentPickerViewController?
    #endif
    let mode: XboxPickerMode
    let complete: (XboxSource?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(mode,complete) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Open in place. Only the library makes a local copy of a multi-GB image.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:mode.types, asCopy:false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        #if targetEnvironment(simulator) && FORGE_PLAY
        Self.visiblePicker = picker
        #endif
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private var completion: ((XboxSource?) -> Void)?
        let mode: XboxPickerMode
        init(_ mode: XboxPickerMode, _ completion: @escaping (XboxSource?) -> Void) {
            self.mode = mode
            self.completion = completion
        }

        private func finish(_ source: XboxSource?) {
            let answer = completion
            completion = nil
            answer?(source)
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls.first.map(XboxSource.init))
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(nil)
        }
    }
}
