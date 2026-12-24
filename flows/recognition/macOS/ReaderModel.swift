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
    @Published var rules = [Rule.documentID()]
    @Published var onlyPending = false
    @Published var ruleFilter: UUID?
    @Published var selection: RowID?
    @Published private(set) var rows = [ResultRow]()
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

    var enabled: [Rule] { rules.filter { $0.enabled && $0.problem == nil } }
    var visible: [ResultRow] {
        rows.filter { (!onlyPending || $0.pending) && (ruleFilter == nil || $0.id.rule == ruleFilter) }
    }
    var selected: ResultRow? { visible.first { $0.id == selection } }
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
        ruleFilter = nil
        onlyPending = false
        pages.removeAll()
        rows.removeAll()
        confirmations.removeAll()
        pcText.removeAll()
        reader = nil
        filename = ""
        request = nil
        message = "选择 PDF 后，先在本机识别。"
    }

    private func makeRows(_ page: PageText, _ compiled: [CompiledRule]) -> [ResultRow] {
        compiled.map { rule in
            var row = page.row(rule)
            if let text = pcText[row.areaID] {
                row.pc = rule.hits(text).map(\.value).joined(separator: "、")
            }
            row.confirmed = confirmations[row.id]
            return row
        }
    }

    func rematch(previous: [Rule]? = nil) {
        if let previous {
            let changed = previous.filter { old in
                !rules.contains { $0.id == old.id && $0.pattern == old.pattern && $0.region == old.region }
            }.map(\.id)
            confirmations = confirmations.filter { !changed.contains($0.key.rule) }
        }
        if !enabled.contains(where: { $0.id == ruleFilter }) { ruleFilter = nil }
        let compiled = enabled.compactMap(CompiledRule.init)
        rows = pages.flatMap { makeRows($0, compiled) }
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
                rows += makeRows(page, compiled)
                completed = index
                if selection == nil { selectVisible() }
            }
            message = "已在 Mac 处理 \(pages.count) 页 · 修改规则可直接重新匹配"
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

    func cancel() { job?.cancel() }
}
