import AppKit
import Photos
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ExportModel: ObservableObject {
    @Published var range = TimeRange.recent() {
        didSet { if range != oldValue { clear() } }
    }
    @Published var allowCloud = true
    @Published private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var batch: PhotoBatch?
    @Published private(set) var thumbnail: NSImage?
    @Published private(set) var reading = false
    @Published private(set) var exporting = false
    @Published private(set) var completed = 0
    @Published private(set) var message = ""
    @Published private(set) var problem = false
    @Published private(set) var saved: URL?
    private var job: Task<Void, Error>?
    var busy: Bool { reading || exporting }
    var denied: Bool { status == .denied || status == .restricted }
    var count: Int { batch?.count ?? 0 }

    private func clear() {
        batch = nil
        thumbnail = nil
        saved = nil
        problem = false
        message = ""
    }

    func refreshAccess() {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status != current && !busy {
            status = current
            clear()
        }
    }

    func settings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }

    func read() async {
        guard !busy else { return }
        clear()
        reading = true
        defer { reading = false }
        do {
            let dates = try range.bounds()
            if status == .notDetermined {
                message = "请在系统弹窗中允许访问照片。"
                status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            guard !denied else { return }
            message = "正在查找照片…"
            let (results, preview) = try await Task.detached(priority: .userInitiated) {
                let results = try PhotoBatch.fetch(dates)
                return (results, results.thumbnail())
            }.value
            batch = results
            thumbnail = preview
            message = count == 0 ? "这段时间没有照片，请调整时间范围。" : "共 \(count) 张照片，将生成 \(count) 页 PDF。"
        } catch {
            message = error.localizedDescription
            problem = true
        }
    }

    func save() async {
        guard let batch, count > 0, !busy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = range.filename
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let output = panel.url else { return }

        exporting = true
        completed = 0
        saved = nil
        problem = false
        let cloud = allowCloud
        let task = Task.detached(priority: .userInitiated) {
            try A4PDF.write(to: output, count: batch.count, photo: { index in
                try batch.photo(at: index, allowCloud: cloud)
            }, progress: { pages in
                DispatchQueue.main.async { self.completed = pages }
            })
        }
        job = task
        defer {
            job = nil
            exporting = false
            refreshAccess()
        }
        do {
            try await task.value
            message = "已导出 \(count) 页 PDF"
            saved = output
        } catch is CancellationError {
            message = "已取消导出，未保存本次文件。"
        } catch {
            message = error.localizedDescription
            problem = true
        }
    }

    func cancel() { job?.cancel() }

    func cancelBeforeQuit() async {
        job?.cancel()
        _ = await job?.result
    }
}
