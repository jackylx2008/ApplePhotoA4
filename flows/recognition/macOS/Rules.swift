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

    static var projectPresets: [Rule] {
        [
            Rule(name: "JZ-C2 编号", pattern: #"^(JZ)-(\d{2})-(\d{2})-(C2)-(\d{3})"#),
            Rule(name: "C2 编号", pattern: #"^(\d{2})-(\d{2})-(C2)-(\d{3})"#),
            Rule(name: "R20 编号", pattern: #"^R20-03-Z-(\d{2})"#),
            Rule(name: "泳池设计变更", pattern: #"^泳池设计变更"#, region: .full)
        ]
    }

    var priority: Int {
        switch name {
        case "JZ-C2 编号": return 0
        case "C2 编号": return 1
        default: return 2
        }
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
    var joined = false
    init(_ value: String, confidence: Float = 1, box: CGRect? = nil) {
        self.text = value.replacingOccurrences(
            of: #"(?<=[A-Za-z0-9])[\t \u00A0]*[-‐‑‒–—−﹣－][\t \u00A0]*(?=[A-Za-z0-9])"#,
            with: "-", options: .regularExpression)
        self.confidence = confidence
        self.box = box
    }
}

extension OCRLine {
    // 只在同一区域找续行。纯文本没有坐标，按原始行序读取。
    static func continuation(after index: Int, in lines: [OCRLine]) -> Int? {
        guard let first = lines[index].box else {
            return index + 1 < lines.count ? index + 1 : nil
        }
        var nearest: CGRect?
        var result: Int?
        for i in lines.indices {
            guard let next = lines[i].box else { continue }
            let height = max(first.height, next.height)
            guard next.midY > first.midY + 0.5 * height,
                  next.minY - first.maxY <= 1.2 * height,
                  min(first.maxX, next.maxX) + height >= max(first.minX, next.minX),
                  abs(first.midX - next.midX) <= max(first.width, next.width) / 2 + height
            else { continue }
            if let current = nearest {
                if abs(current.midY - next.midY) < height / 2 {
                    result = nil // 同一高度有多个候选，避免跨列误拼
                    continue
                }
                if current.midY < next.midY { continue }
            }
            nearest = next
            result = i
        }
        return result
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
        var seen = Set<String>()
        for line in lines {
            let text = line.text
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard match.range.length > 0, let range = Range(match.range, in: text) else { continue }
                let value = String(text[range])
                if seen.insert(value).inserted { hits.append(Hit(value: value, line: line)) }
            }
        }
        guard hits.isEmpty else { return hits }

        // 保留规则优先级。只有正则实际覆盖首行和末行的字符才算跨行命中。
        let next = lines.indices.map { OCRLine.continuation(after: $0, in: lines) }
        for start in lines.indices {
            var index = start
            let first = lines[start].text.trimmingCharacters(in: .whitespaces)
            guard !first.isEmpty else { continue }
            var prefixes = [first]
            var box = lines[start].box
            var confidence = lines[start].confidence
            for _ in 1..<3 {
                guard let following = next[index] else { break }
                index = following
                let line = lines[index]
                let tail = line.text.trimmingCharacters(in: .whitespaces)
                guard !tail.isEmpty else { break }
                confidence = min(confidence, line.confidence)
                if let rect = line.box { box = box?.union(rect) }
                var variants = [String]()
                for prefix in prefixes {
                    for separator in ["", " ", "-"] {
                        if separator == "-" && (prefix.hasSuffix("-") || tail.hasPrefix("-")) { continue }
                        var joined = OCRLine(prefix + separator + tail, confidence: confidence, box: box)
                        joined.joined = true
                        let text = joined.text
                        guard !variants.contains(text) else { continue }
                        variants.append(text)
                        let boundary = text.utf16.count - tail.utf16.count
                        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                            guard match.range.location < first.utf16.count,
                                  NSMaxRange(match.range) > boundary,
                                  let range = Range(match.range, in: text) else { continue }
                            let value = String(text[range])
                            if seen.insert(value).inserted { hits.append(Hit(value: value, line: joined)) }
                        }
                    }
                }
                prefixes = variants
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

    init(page: Int, header: [OCRLine], full: [OCRLine], error: String? = nil) {
        self.page = page
        self.header = header
        self.full = full
        self.error = error
    }

    func firstMatch(_ rules: [CompiledRule]) -> ResultRow? {
        var fallback: ResultRow?
        for rule in rules {
            let candidate = row(rule)
            if !candidate.hits.isEmpty { return candidate }
            if fallback == nil { fallback = candidate }
        }
        return fallback
    }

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
        else if hits[0].line.joined { issue = "跨行拼接" }
        else if region != rule.region { issue = "整页补查" }
        else if hits[0].line.confidence < 0.85 { issue = "置信度低" }
        else if rule.pattern == Rule.idPattern,
                hits[0].value.range(of: #"(?i)^JZ-\d{2}-\d{2}-[A-Z]\d-\d{3}$"#, options: .regularExpression) == nil {
            issue = "核对格式"
        } else { issue = nil }
        return ResultRow(id: RowID(page: page, rule: rule.id), name: rule.name,
                         region: region, hits: Array(hits.prefix(1)), issue: issue, error: error)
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
    var displayed: String?
    var values: [String] {
        if confirmed == nil && (issue == "多个匹配" || issue == "跨行拼接") { return [] }
        if let confirmed { return confirmed.isEmpty ? [] : [confirmed] }
        return hits.map(\.value)
    }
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

struct DuplicatePage: Identifiable {
    let id: Int
    let first: Int
    let value: String
}

struct PageResult: Identifiable {
    let id: Int
    let match: ResultRow
    var pending: Bool { match.pending }
    var status: String { match.status }
}

struct UniqueResults {
    private var seen = [UUID: [String: Int]]()
    private(set) var rows = [PageResult]()

    mutating func append(_ input: ResultRow) {
        var row = input
        if !row.value.isEmpty {
            if let first = seen[row.id.rule]?[row.value] {
                row.displayed = "同第 \(first) 页"
            } else {
                seen[row.id.rule, default: [:]][row.value] = row.id.page
            }
        }
        rows.append(PageResult(id: row.id.page, match: row))
    }

    static func duplicates(in results: [ResultRow], rule: UUID) -> [DuplicatePage] {
        var first = [String: Int]()
        var duplicates = [DuplicatePage]()
        for row in results where row.id.rule == rule {
            guard row.values.count == 1, let value = row.values.first,
                  !value.contains("、"), row.confirmed != nil || row.pc == nil || row.pc == value else { continue }
            if let page = first[value] {
                duplicates.append(DuplicatePage(id: row.id.page, first: page, value: value))
            } else {
                first[value] = row.id.page
            }
        }
        return duplicates
    }
}
