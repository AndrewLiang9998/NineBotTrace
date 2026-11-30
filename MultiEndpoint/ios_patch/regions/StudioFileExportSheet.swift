private struct StudioFileExportSheet: UIViewControllerRepresentable {
    let url: URL
    let finished: (String) -> Void
    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let expectedName: String
        private let finished: (String) -> Void
        private var delivered = false
        init(expectedName: String, finished: @escaping (String) -> Void) { self.expectedName = expectedName; self.finished = finished }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !delivered else { return }; delivered = true
            // A returned URL is not independent verification of a cloud copy.
            if urls.count == 1, let returned = urls.first, returned.pathExtension.lowercased() == "zip" {
                let renamed = returned.lastPathComponent != expectedName
                finished(renamed ? "系统返回了重命名后的 ZIP。请在目标文件夹核对名称；本机证据包仍保留。" : "系统已返回 ZIP 存储结果。请在所选文件夹确认；本机证据包仍保留。")
            } else { finished("系统未返回预期文件，请核对目标文件夹；可重新存储。") }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !delivered else { return }; delivered = true
            finished("已取消存储。证据包仍可分享或再次存储。")
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(expectedName: url.lastPathComponent, finished: finished) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}


private struct StudioArchiveShareSheet: UIViewControllerRepresentable {
    let url: URL
    let finished: (String) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in
            DispatchQueue.main.async {
                finished(error != nil ? "分享失败，证据包仍保留，可重新尝试。" : completed ? "系统已完成分享操作，请核对接收结果。" : "已取消分享，证据包仍保留。")
            }
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
