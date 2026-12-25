import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct ReviewRequest: Identifiable {
    let id = UUID()
    let areas: [RegionID]
    let config: AIConfig

}

@MainActor
final class ReaderModel: ObservableObject {
    @Published private(set) var reader: PageReader?
    @Published private(set) var filename = ""
    @Published var rules = Rule.projectPresets
    @Published var onlyPending = false
    @Published var selection: Int?
    @Published private(set) var results = UniqueResults()
    @Published var marked = Set<Int>()
    @Published private(set) var output: RecognitionOutput?
    private var deleted = Set<Int>()
    private var allRows = [ResultRow]()
    var rows: [PageResult] { results.rows }
    var readyForExport: Bool { canRun && pages.count == reader?.count }
    @Published private(set) var busy = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published var message = "选择 PDF 后，先在本机识别。"
    @Published var failure: String?
    @Published var request: ReviewRequest?
    private var pages = [PageText]()
    private var pcText = [RegionID: [OCRLine]]()
    private var confirmations = [RowID: String]()
    private var job: Task<Void, Never>?

    var enabled: [Rule] { rules.filter { $0.enabled && $0.problem == nil }.sorted { $0.priority < $1.priority } }
    var visible: [PageResult] { onlyPending ? rows.filter(\.pending) : rows }
    var selected: ResultRow? {
        guard let page = rows.first(where: { $0.id == selection }) else { return nil }
        return page.match
    }
    var batchCandidates: [ResultRow] {
        var seen = Set<RegionID>()
        return visible.filter(\.pending).map(\.match).filter {
            $0.pc == nil && $0.error == nil && seen.insert($0.areaID).inserted
        }
    }
    var pendingCount: Int { rows.filter(\.pending).count }
    var canRun: Bool { !busy && reader != nil && !enabled.isEmpty && rules.allSatisfy { $0.problem == nil } }

    func pick() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "选择"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let source = try PageReader(document: PDFDocument(url: url))
            clear()
            reader = source
            filename = url.lastPathComponent
            message = "共 \(source.count) 页 · 等待本机识别"
        } catch { failure = error.localizedDescription }
    }

    func clear() {
        guard !busy else { return }
        selection = nil
        onlyPending = false
        marked.removeAll()
        deleted.removeAll()
        output = nil
        pages.removeAll()
        allRows.removeAll()
        results = UniqueResults()
        confirmations.removeAll()
        pcText.removeAll()
        reader = nil
        filename = ""
        request = nil
        message = "选择 PDF 后，先在本机识别。"
    }

    private func match(_ page: PageText, _ compiled: [CompiledRule]) -> ResultRow? {
        guard var row = page.firstMatch(compiled) else { return nil }
        if let text = pcText[row.areaID] {
            let review = PageText(page: page.page, header: text, full: text)
            row.pc = review.firstMatch(compiled)?.local ?? ""
        }
        row.confirmed = confirmations[row.id]
        return row
    }

    func rematch(previous: [Rule]? = nil) {
        if let previous {
            let changed = previous.filter { old in
                !rules.contains { $0.id == old.id && $0.pattern == old.pattern && $0.region == old.region }
            }.map(\.id)
            confirmations = confirmations.filter { !changed.contains($0.key.rule) }
        }
        let compiled = enabled.compactMap(CompiledRule.init)
        allRows.removeAll(keepingCapacity: true)
        var unique = UniqueResults()
        for page in pages where !deleted.contains(page.page) {
            if let row = match(page, compiled) {
                allRows.append(row)
                unique.append(row)
            }
        }
        results = unique
        if pages.count == reader?.count && rows.count == pages.count - deleted.count,
           rules.allSatisfy({ $0.problem == nil }), let output {
            do { try output.writeResults(rows) }
            catch { failure = "更新 Excel 失败。"+error.localizedDescription }
        }
        selectVisible()
    }

    func selectVisible() {
        let list = visible
        if !list.contains(where: { $0.id == selection }) { selection = list.first?.id }
    }

    private func start(_ amount: Int) {
        busy = true
        completed = 0
        total = amount
        failure = nil
    }

    private func finish() {
        busy = false
        job = nil
        selectVisible()
    }

    func scan() {
        guard canRun, let reader else { return }
        let compiled = enabled.compactMap(CompiledRule.init)
        let first = pages.count + 1
        guard first <= reader.count else { return }
        start(reader.count)
        completed = first - 1
        job = Task {
            defer { finish() }
            for index in first...reader.count {
                message = "Mac 正在识别第 \(index) / \(reader.count) 页"
                let page: PageText
                do {
                    page = try await reader.local(page: index)
                } catch {
                    page = PageText(page: index, header: [], full: [], error: error.localizedDescription)
                }
                if Task.isCancelled { message = "已停止，保留前 \(completed) 页结果。"; return }
                pages.append(page)
                if let row = match(page, compiled) {
                    allRows.append(row)
                    results.append(row)
                }
                completed = index
                if selection == nil { selectVisible() }
            }
            await persist(reader, removing: [])
        }
    }

    func saveSelection() {
        guard readyForExport, let reader else { return }
        let removing = marked
        guard removing.count < rows.count else { failure = "PDF 至少需要保留一页。"; return }
        start(1)
        job = Task {
            defer { finish() }
            await persist(reader, removing: removing)
        }
    }

    private func persist(_ reader: PageReader, removing: Set<Int>) async {
        let kept = rows.filter { !removing.contains($0.id) }
        let name = (filename as NSString).deletingPathExtension
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("output")
            .appendingPathComponent("\(name.prefix(48))_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6))")
        let target = output ?? RecognitionOutput(folder: folder)
        message = "正在保存识别结果和 PDF…"
        do {
            try await reader.save(kept, to: target)
            if !removing.isEmpty {
                deleted.formUnion(removing)
                marked.removeAll()
                allRows.removeAll { removing.contains($0.id.page) }
                var unique = UniqueResults()
                for row in allRows { unique.append(row) }
                results = unique
            }
            output = target
            message = "已保存到 output · 保留 \(kept.count) 页"
        } catch {
            message = "未保存，列表未删除。"
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    var scanTitle: String {
        if pages.isEmpty { return "开始本机识别" }
        return pages.count == reader?.count ? "重新匹配" : "继续本机识别"
    }

    func scanOrMatch() {
        if pages.count == reader?.count { rematch(); message = "已用本次识别文字重新匹配。" }
        else { scan() }
    }

    func prepare(_ candidates: [ResultRow]) {
        guard !busy else { return }
        var seen = Set<RegionID>()
        let areas = candidates.filter { $0.error == nil }.map(\.areaID).filter { seen.insert($0).inserted }
        guard !areas.isEmpty else { failure = "没有可发送的图片区域。"; return }
        do {
            let config = try AIConfig(root: Bundle.main.bundleURL.deletingLastPathComponent())
            request = ReviewRequest(areas: areas, config: config)
        } catch { failure = error.localizedDescription }
    }

    // 仅由确认弹窗的“发送”按钮调用。每个页码和区域只发一次。
    func send(_ confirmed: ReviewRequest) {
        guard !busy, let reader else { return }
        start(confirmed.areas.count)
        job = Task {
            defer { finish() }
            do {
                message = "正在连接 PC…"
                let server = LocalAI(config: confirmed.config)
                let model = try await server.modelName()
                for area in confirmed.areas {
                    try Task.checkCancellation()
                    message = "PC 正在复核第 \(area.page) 页 · \(area.region.rawValue) · \(completed + 1)/\(total)"
                    let data = try await reader.jpeg(area)
                    try Task.checkCancellation()
                    let text = try await server.recognize(jpeg: data, model: model)
                    try Task.checkCancellation()
                    pcText[area] = text.components(separatedBy: .newlines).map { OCRLine($0) }
                    completed += 1
                    rematch()
                }
                message = "PC 已返回 \(completed) 个区域的结果，请对照原图确认。"
            } catch {
                message = "PC 复核已停止，已完成 \(completed) / \(total) 个区域。"
                if !Task.isCancelled { failure = error.localizedDescription + " 本机识别结果已保留。" }
            }
        }
    }

    func confirm(_ row: ResultRow, value: String?) {
        guard !busy else { return }
        if let value {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { failure = "请填写或选择要确认的内容。"; return }
            confirmations[row.id] = trimmed
        } else { confirmations[row.id] = nil }
        rematch()
    }

    func markAbsent(_ row: ResultRow) {
        guard !busy else { return }
        confirmations[row.id] = ""
        rematch()
    }

    func duplicates(for rule: UUID) -> [DuplicatePage] {
        UniqueResults.duplicates(in: allRows, rule: rule)
    }

    func export(_ removed: Set<Int>) {
        guard readyForExport, let reader, !removed.isEmpty else { return }
        let removed = removed.union(deleted)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (filename as NSString).deletingPathExtension + "_去重.pdf"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        start(1)
        message = "正在保存去重副本…"
        job = Task {
            defer { finish() }
            do {
                try await reader.exportCopy(excluding: removed, to: url)
                message = "已移除 \(removed.count) 页，副本保留 \(reader.count - removed.count) 页。"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                message = "导出已停止。"
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    func cancel() { job?.cancel() }
}
