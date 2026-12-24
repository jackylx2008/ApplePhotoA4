import Foundation

struct ReaderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Region: String, CaseIterable, Hashable {
    case header = "右上角"
    case full = "整页"

    // 坐标从页面左上角开始，单位为页面宽高的比例。
    var area: CGRect {
        self == .header ? CGRect(x: 0.45, y: 0, width: 0.55, height: 0.36)
                        : CGRect(x: 0, y: 0, width: 1, height: 1)
    }
}

struct Rule: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var pattern: String
    var region: Region = .header
    var enabled = true

    static let idPattern = #"(?i)JZ-[A-Z0-9]+(?:-[A-Z0-9]+)*"#
    static func documentID() -> Rule { Rule(name: "资料编号", pattern: idPattern) }
    static func time() -> Rule {
        Rule(name: "拍摄时间", pattern: #"\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}"#, region: .full)
    }

    var problem: String? {
        guard enabled else { return nil }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写规则名称" }
        if pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写正则表达式" }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "正则格式错误，请检查括号和转义符" }
        if regex.firstMatch(in: "", range: NSRange(location: 0, length: 0)) != nil {
            return "表达式可匹配空字符串，请限定内容"
        }
        return nil
    }
}

struct OCRLine {
    let text: String
    let confidence: Float
    let box: CGRect?
    init(_ value: String, confidence: Float = 1, box: CGRect? = nil) {
        self.text = value.replacingOccurrences(
            of: #"(?<=[A-Za-z0-9])[\t \u00A0]*[-‐‑‒–—−﹣－][\t \u00A0]*(?=[A-Za-z0-9])"#,
            with: "-", options: .regularExpression)
        self.confidence = confidence
        self.box = box
    }
}

struct Hit {
    let value: String
    let line: OCRLine
}

struct CompiledRule {
    let rule: Rule
    private let regex: NSRegularExpression

    init?(_ rule: Rule) {
        guard rule.enabled, rule.problem == nil,
              let regex = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
        self.rule = rule
        self.regex = regex
    }

    func hits(_ lines: [OCRLine]) -> [Hit] {
        var hits = [Hit]()
        for line in lines {
            let text = line.text
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard match.range.length > 0, let range = Range(match.range, in: text) else { continue }
                hits.append(Hit(value: String(text[range]), line: line))
            }
        }
        return hits
    }
}

struct RegionID: Hashable {
    let page: Int
    let region: Region
}

struct RowID: Hashable {
    let page: Int
    let rule: UUID
}

struct PageText {
    let page: Int
    let header: [OCRLine]
    let full: [OCRLine]
    var error: String? = nil

    func row(_ compiled: CompiledRule) -> ResultRow {
        let rule = compiled.rule
        var region = rule.region
        var hits = compiled.hits(region == .header ? header : full)
        if hits.isEmpty && region == .header {
            hits = compiled.hits(full)
            if !hits.isEmpty { region = .full }
        }
        let issue: String?
        if error != nil { issue = "读取失败" }
        else if hits.isEmpty { issue = "未匹配" }
        else if hits.count > 1 { issue = "多个匹配" }
        else if region != rule.region { issue = "整页补查" }
        else if hits[0].line.confidence < 0.85 { issue = "置信度低" }
        else if rule.pattern == Rule.idPattern,
                hits[0].value.range(of: #"(?i)^JZ-\d{2}-\d{2}-[A-Z]\d-\d{3}$"#, options: .regularExpression) == nil {
            issue = "核对格式"
        } else { issue = nil }
        return ResultRow(id: RowID(page: page, rule: rule.id), name: rule.name,
                         region: region, hits: hits, issue: issue, error: error)
    }
}

struct ResultRow: Identifiable {
    let id: RowID
    let name: String
    let region: Region
    let hits: [Hit]
    let issue: String?
    let error: String?
    var local: String { hits.map(\.value).joined(separator: "、") }
    var areaID: RegionID { RegionID(page: id.page, region: region) }
    var pc: String?
    var confirmed: String?
    var value: String { confirmed ?? local }
    var status: String {
        if let confirmed { return confirmed.isEmpty ? "已确认无值" : "已确认" }
        if let pc {
            if pc.isEmpty { return "PC 未匹配" }
            if pc == local { return "两端一致" }
            return local.isEmpty ? "PC 有结果" : "两端不同"
        }
        return issue ?? "已匹配"
    }
    var pending: Bool { confirmed == nil && (issue != nil || (pc != nil && pc != local)) }
}
