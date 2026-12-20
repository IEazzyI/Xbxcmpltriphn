import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Each presentation gets a new controller. A previously opened file dialog
// cannot leave the folder dialog with a file-only content filter, or vice versa.
enum XboxPickerMode: String {
    case gameFile, gameFolder, compiler

    var types: [UTType] {
        if self == .gameFolder { return [.folder] }
        // File Providers can label the same ISO as a disk image, generic
        // data, or a dynamic UTI. Validate what was picked after opening.
        var types: [UTType] = [.data, .diskImage]
        let suffixes = self == .compiler ? ["iso","xex","ppc"] : ["iso","xex","zar"]
        for ext in suffixes {
            if let type = UTType(filenameExtension:ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }
}

// Keep the URL granted by Files alive across picker dismissal and a queued scan.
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

// Anchor the presenter to the tapped window even in a multi-window scene.
struct XboxBrowserAnchor: UIViewRepresentable {
    let browser: XboxFileBrowser
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        browser.anchor = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { browser.anchor = view }
}

// Files can close its view before delivering the security-scoped URL. Retain
// the delegate in the library, independently of the view being dismissed.
@MainActor final class XboxFileBrowser: NSObject, ObservableObject,
                                        UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    enum Answer {
        case picked(XboxSource), cancelled, unavailable
    }
    weak var anchor: UIView?
    private(set) var current: UIDocumentPickerViewController?
    private var completion: ((Answer) -> Void)?

    func present(_ mode: XboxPickerMode, complete: @escaping (Answer) -> Void) {
        guard let presenter = anchor?.window?.rootViewController,
              presenter.presentedViewController == nil else {
            complete(.unavailable)
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:mode.types, asCopy:false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        current = picker
        completion = complete
        // DocumentManager connects to Files asynchronously. UIKit can still
        // report a nil presentingViewController when present() returns.
        presenter.present(picker, animated:true) { [weak self, weak picker] in
            guard let self, let picker, self.current === picker else { return }
            picker.presentationController?.delegate = self
        }
    }

    private func finish(_ picker: UIDocumentPickerViewController, _ result: Answer) {
        guard current === picker else { return }
        let reply = completion
        current = nil
        completion = nil
        reply?(result)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { finish(controller,.unavailable); return }
        finish(controller,.picked(XboxSource(url)))
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentAt url: URL) {
        documentPicker(controller,didPickDocumentsAt:[url])
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(controller,.cancelled)
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        // Swiping the sheet away may skip documentPickerWasCancelled. Re-enable
        // the buttons but leave this request valid until Files answers or the
        // user starts another presentation. No timer can discard a late URL.
        guard current === presentationController.presentedViewController else { return }
        completion?(.cancelled)
    }
}
