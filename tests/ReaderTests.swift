import AppKit
import PDFKit
import CoreText

@main
struct ReaderTests {
    static func main() async throws {
        let samples = ["JZ-05-03-C2-025", "05-03-C2-025", "R20-03-Z-07", "泳池设计变更"]
        let presets = Rule.projectPresets.compactMap(CompiledRule.init)
        precondition(presets.count == samples.count)
        for (rule, sample) in zip(presets, samples) {
            let lines = [OCRLine("前缀" + sample), OCRLine(sample + " 附件")]
            precondition(rule.hits(lines).map(\.value) == [sample])
        }
        let stem = OCRLine("JZ-06-00-C2-", box: CGRect(x: 0.4, y: 0.1, width: 0.4, height: 0.05))
        let tail = OCRLine("009", box: CGRect(x: 0.52, y: 0.17, width: 0.1, height: 0.05))
        let unrelated = OCRLine("123", box: CGRect(x: 0.03, y: 0.17, width: 0.1, height: 0.05))
        let joined = PageText(page: 1, header: [stem, unrelated, tail], full: []).firstMatch(presets)!
        precondition(joined.local == "JZ-06-00-C2-009" && joined.pending && joined.values.isEmpty)
        precondition(joined.hits.first?.line.box == stem.box!.union(tail.box!))
        precondition(PageText(page: 1, header: [stem, unrelated], full: []).firstMatch(presets)?.local == "")
        for suffix in ["009", "-009", "—009"] {
            let page = PageText(page: 1, header: [OCRLine("JZ-06-00-C2"), OCRLine(suffix)], full: [])
            precondition(page.firstMatch(presets)?.local == "JZ-06-00-C2-009")
        }
        for (rule, sample) in zip(presets, samples) {
            for split in 1..<sample.count {
                let parts = [OCRLine(String(sample.prefix(split))), OCRLine(String(sample.dropFirst(split)))]
                precondition(rule.hits(parts).first?.value == sample)
            }
        }
        let custom = CompiledRule(Rule(name: "自定义", pattern: #"^合同 [A-Z]{3}/\d{4}$"#))!
        let parts = [OCRLine("合同"), OCRLine("AB"), OCRLine("C/2026")]
        precondition(custom.hits(parts).first?.value == "合同 ABC/2026")
        precondition(custom.hits(parts + [OCRLine("合同 XYZ/2025")]).first?.value == "合同 XYZ/2025")
        precondition(PageText(page: 1, header: [OCRLine("JZ-"), OCRLine("06-00-C2-009")], full: [])
            .firstMatch(presets)?.local == "JZ-06-00-C2-009")
        let id = Rule.documentID()
        let number = CompiledRule(id)!
        let date = CompiledRule(.time())!
        let invalid = Rule(name: "错误", pattern: "[")
        var off = id
        off.enabled = false
        precondition(CompiledRule(off) == nil && invalid.problem != nil)
        precondition(Rule(name: "空", pattern: ".*").problem != nil)
        let sample = "JZ-05-03-C2-025"
        let line = OCRLine("资料编号：JZ – 05-03-C2-025")
        let page = PageText(page: 1, header: [line], full: [line, OCRLine("2026-12-24 11:03:09")])
        let first = page.row(number)
        precondition(first.local == sample && !first.pending)
        precondition(page.row(date).local == "2026-12-24 11:03:09")
        precondition(PageText(page: 1, header: [], full: [line]).row(number).issue == "整页补查")
        precondition(PageText(page: 1, header: [], full: []).row(number).issue == "未匹配")
        let same = PageText(page: 2, header: [line, line], full: []).row(number)
        let different = PageText(page: 3, header: [line, OCRLine("JZ-05-03-C2-026")], full: []).row(number)
        precondition(same.local == sample && different.issue == "多个匹配")
        var unique = UniqueResults()
        unique.append(first)
        unique.append(same)
        unique.append(different)
        precondition(unique.rows.count == 3 && different.local == sample)
        precondition(unique.rows[1].match.displayed == "同第 1 页")
        for index in samples.indices {
            let lines = samples[index...].reversed().map { OCRLine($0) }
            let input = PageText(page: 1, header: lines, full: lines)
            precondition(input.firstMatch(presets)?.value == samples[index])
        }
        let mixed = PageText(page: 1, header: [OCRLine(samples[1])], full: [OCRLine(sample)])
        precondition(mixed.firstMatch(presets)?.value == sample)
        let empty = PageText(page: 1, header: [], full: [])
        precondition(empty.firstMatch(presets)?.status == "未匹配")
        let removed = UniqueResults.duplicates(in: [first, same, different], rule: id.id)
        precondition(removed.map(\.id) == [2] && removed.first?.first == 1)
        precondition(PageText(page: 1, header: [OCRLine(sample, confidence: 0.4)], full: []).row(number).issue == "置信度低")
        var mismatch = first
        mismatch.pc = "JZ-05-03-C2-026"
        precondition(mismatch.pending && mismatch.value == sample)
        mismatch.confirmed = mismatch.pc
        precondition(!mismatch.pending && mismatch.value == mismatch.pc)
        let samplePath = ProcessInfo.processInfo.environment["READER_SAMPLE"]
        let data = try makePDF(sample: samplePath)
        if samplePath == nil, let path = ProcessInfo.processInfo.environment["READER_FIXTURE"] {
            try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        let reader = try PageReader(document: PDFDocument(data: data))
        let result = try await reader.local(page: 1)
        let row = result.row(number)
        guard row.region == .header, row.local == sample else { throw ReaderError("右上角识别失败") }
        guard let position = row.hits.first?.line.box, position.midY < 0.5, position.width > 0.28 else {
            throw ReaderError("页面内容未按预期放大或右上角位置有误")
        }
        guard result.row(date).local == "2026-12-24 11:03:09" else { throw ReaderError("整页识别失败") }
        let jpeg = try await reader.jpeg(row.areaID)
        let part = NSBitmapImageRep(data: jpeg)!
        precondition(part.pixelsWide < 1000 && part.pixelsHigh < 820)
        let missing = try await reader.local(page: 2)
        let outside = try await reader.local(page: 3)
        precondition(missing.firstMatch(presets)?.local == "JZ-06-00-C2-009")
        precondition(outside.row(number).issue == "整页补查")
        if samplePath == nil {
            try await checkExport(reader, number, date)
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: output) }
            let saved = RecognitionOutput(folder: output.deletingPathExtension())
            defer { try? FileManager.default.removeItem(at: saved.folder) }
            let rows = [result, missing, outside].map { PageResult(id: $0.page, match: $0.row(number)) }
            try await reader.save(rows, to: saved)
            precondition(PDFDocument(url: saved.pdf)?.pageCount == 3)
            var reviewed = rows[0].match
            reviewed.pc = String(repeating: "泳池设计变更<&>", count: 10)
            try await reader.save([PageResult(id: 1, match: reviewed), rows[2]], to: saved)
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = ["-p", saved.xlsx.path, "xl/worksheets/sheet1.xml"]
            let pipe = Pipe()
            unzip.standardOutput = pipe
            try unzip.run()
            let xml = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            unzip.waitUntilExit()
            precondition(xml.contains(#"r="B3" s="3"><v>3</v>"#) && xml.contains("JZ-05-03-C2-027"))
            precondition(xml.contains(#"<row r="2" ht="90""#) && xml.contains("&lt;&amp;&gt;"))
            if let path = ProcessInfo.processInfo.environment["READER_TEST_XLSX"] {
                try FileManager.default.copyItem(atPath: saved.xlsx.path, toPath: path)
            }
            precondition(PDFDocument(url: saved.pdf)?.pageCount == 2)
            try FileManager.default.removeItem(at: saved.xlsx)
            try FileManager.default.createDirectory(at: saved.xlsx, withIntermediateDirectories: false)
            do {
                try await reader.save([rows[0]], to: saved)
                preconditionFailure("Excel 路径冲突应阻止删除")
            } catch {
                precondition(PDFDocument(url: saved.pdf)?.pageCount == 2)
            }
            try await reader.exportCopy(excluding: [2], to: output)
            let copy = try PageReader(document: PDFDocument(url: output))
            let last = try await copy.local(page: 2)
            precondition(copy.count == 2 && last.row(number).local == "JZ-05-03-C2-027")
            let original = try await reader.local(page: 2)
            precondition(original.firstMatch(presets)?.local == "JZ-06-00-C2-009")
            print("列表去重、重复页筛选、副本页序及原文保留通过。")
        }
        print("本机 OCR、右上角裁切、整页补查、时间、正则、待核对标记及人工确认通过。")
    }

    static func checkExport(_ source: PageReader, _ id: CompiledRule, _ date: CompiledRule) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        let input = try await source.preview(RegionID(page: 1, region: .full))
        let photo = input.cropping(to: CGRect(x: 0, y: 0, width: input.width, height: input.width * 4 / 3))!
        let taken = Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 2026, month: 12, day: 24, hour: 17, minute: 21, second: 33))!
        try A4PDF.write(to: file, count: 1, photo: { _ in A4PDF.Photo(image: photo, takenAt: taken) })
        let exported = try PageReader(document: PDFDocument(url: file))
        let page = try await exported.local(page: 1)
        guard page.row(id).local == "JZ-05-03-C2-025", page.row(date).local == A4PDF.timestamp(taken) else {
            throw ReaderError("ApplePhotoA4 导出后未正确读回资料编号或照片时间。")
        }
        print("ApplePhotoA4 导出后读回资料编号和拍摄时间通过。")
    }

    static func makePDF(sample: String?) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595.276, height: 841.89)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat) {
            let value = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 16, weight: .medium), .foregroundColor: NSColor.black])
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(value), ctx)
        }
        for index in 1...3 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor.white)
            ctx.fill(box)
            label("2026-12-24 11:03:09", 205, 20)
            if index == 1, let sample {
                guard let image = NSImage(contentsOfFile: sample)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                else { throw ReaderError("无法打开测试样图") }
                ctx.draw(image, in: CGRect(x: 306, y: 693, width: 264, height: 264 * CGFloat(image.height) / CGFloat(image.width)))
            } else if index == 1 {
                label("JZ-05-03-C2-025", 340, 747)
            } else if index == 3 {
                label("JZ-05-03-C2-027", 36, 448)
            } else {
                label("DOCUMENT", 360, 747)
                label("JZ-06-00-C2-", 340, 680)
                label("009", 385, 658)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
