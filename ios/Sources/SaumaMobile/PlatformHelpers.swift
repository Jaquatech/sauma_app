import SwiftUI
import SaumaCore

#if os(iOS) && canImport(UIKit)
import UIKit

public struct CameraPickerView: UIViewControllerRepresentable {
    public let onCapture: (PendingAttachment) -> Void
    @Environment(\.dismiss) private var dismiss

    public init(onCapture: @escaping (PendingAttachment) -> Void) {
        self.onCapture = onCapture
    }

    public func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let parent: CameraPickerView

        init(_ parent: CameraPickerView) {
            self.parent = parent
        }

        public func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.85) {
                let filename = "photo-\(Int(Date().timeIntervalSince1970)).jpg"
                parent.onCapture(PendingAttachment(filename: filename, mimeType: "image/jpeg", data: data))
            }
            parent.dismiss()
        }

        public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif

public enum AttachmentPickerKind: Sendable {
    case photoLibrary
    case camera
    case voiceNote
    case files
}

@MainActor
public func dismissKeyboard() {
    #if os(iOS) && canImport(UIKit)
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    #endif
}

public func platformPasteboardString() -> String? {
    #if os(iOS) && canImport(UIKit)
    return UIPasteboard.general.string
    #elseif os(macOS) && canImport(AppKit)
    return NSPasteboard.general.string(forType: .string)
    #else
    return nil
    #endif
}

public func platformCopyToPasteboard(_ text: String) {
    #if os(iOS) && canImport(UIKit)
    UIPasteboard.general.string = text
    #elseif os(macOS) && canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}
