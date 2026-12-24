import AppKit
import PDFKit
import CoreText

@main
struct ReaderTests {
    static func main() async throws {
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
        precondition(PageText(page: 1, header: [line,line], full: []).row(number).issue == "多个匹配")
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
        precondition(missing.row(number).issue == "未匹配")
        precondition(outside.row(number).issue == "整页补查")
        if samplePath == nil {
            try await checkExport(reader, number, date)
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
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
