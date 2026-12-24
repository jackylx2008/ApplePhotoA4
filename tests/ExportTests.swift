import AppKit
import PDFKit

@main
struct ExportTests {
    static func main() async throws {
        try checkDates()
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let url = dir.appendingPathComponent("测试 照片.pdf")
        let old = Data("previous".utf8)
        try old.write(to: url)
        let sizes = [(1200, 800), (900, 1200), (900, 900), (2000, 400), (360, 1500), (800, 1200)]
        let start = Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 2026, month: 12, day: 24, hour: 14, minute: 8, second: 55))!
        func makePhoto(_ index: Int) -> A4PDF.Photo {
            A4PDF.Photo(image: makeImage(index), takenAt: start.addingTimeInterval(Double(index) + 0.75))
        }
        func makeImage(_ index: Int) -> CGImage {
            let (w, h) = sizes[index]
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(red: 0.13, green: 0.43, blue: 0.74, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(red: 0.98, green: 0.62, blue: 0.28, alpha: 1)
            ctx.fill(CGRect(x: 0, y: h*3/4, width: w, height: h/4))
            ctx.clear(CGRect(x: w/8, y: h/3, width: min(w,h)/5, height: min(w,h)/5))
            return ctx.makeImage()!
        }

        do {
            try A4PDF.write(to: url, count: 0, photo: makePhoto)
            fatalError("不应写入空文件")
        } catch is ExportError {}
        do {
            try A4PDF.write(to: url, count: 3) { index in
                if index == 1 { throw ExportError("读取失败") }
                return makePhoto(index)
            }
            fatalError("遗漏照片")
        } catch let error as ExportError {
            precondition(error.localizedDescription.contains("第 2 张"))
        }
        let cancelled = Task {
            try A4PDF.write(to: url, count: 3, photo: makePhoto) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await cancelled.value
            fatalError("应取消导出")
        } catch is CancellationError {}
        let remaining = try files.contentsOfDirectory(atPath: dir.path)
        let existing = try Data(contentsOf: url)
        precondition(remaining == [url.lastPathComponent] && old == existing)
        var progress: [Int] = []
        try A4PDF.write(to: url, count: sizes.count, photo: makePhoto) { progress.append($0) }
        precondition(progress == Array(1...sizes.count))
        let pdf = CGPDFDocument(url as CFURL)!
        precondition(pdf.numberOfPages == sizes.count)
        let document = PDFDocument(url: url)!
        let times = ["14:08:55", "14:08:56", "14:08:57", "14:08:58", "14:08:59", "14:09:00"]
        for n in 1...pdf.numberOfPages {
            let page = pdf.page(at: n)!
            let box = page.getBoxRect(.mediaBox)
            precondition(abs(box.width - 595.276) < 0.01 && abs(box.height - 841.89) < 0.01)
            precondition(page.rotationAngle == 0)
            let (w,h) = sizes[n-1]
            let frame = A4PDF.photoFrame(CGSize(width: w, height: h))
            precondition(frame.minX == 0 && abs(frame.maxX - box.width) < 0.01)
            precondition(abs(frame.maxY - box.maxY) < 0.01)
            precondition(abs(frame.height / A4PDF.mm - min(280, 210 * Double(h) / Double(w))) < 0.01)
            let pageText = document.page(at: n-1)!
            let expected = "2026-12-24 " + times[n-1]
            precondition(pageText.string?.trimmingCharacters(in: .whitespacesAndNewlines) == expected)
            let bounds = pageText.selection(for: NSRange(location: 0, length: expected.count))!.bounds(for: pageText)
            precondition(bounds.maxY < frame.minY && bounds.minY > 0 && abs(bounds.midX - box.midX) < 2)
        }
        if let path = ProcessInfo.processInfo.environment["SAMPLE_PDF"] {
            try files.copyItem(at: url, to: URL(fileURLWithPath: path))
        }
        print("时间边界、分页、方向、贴顶满宽、逐页秒级时间和位置、取消、错误清理和文件替换均通过。")
    }

    static func checkDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25), (12, 1, 24)] {
            let date = calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
            let today = TimeRange.recent(ending: date, calendar: calendar)
            let range = try today.bounds(calendar: calendar)
            precondition(range.upperBound.timeIntervalSince(range.lowerBound) == Double(hours * 3600))
            precondition(range.contains(range.lowerBound) && !range.contains(range.upperBound))
            let minute = try TimeRange(start: date, end: date, wholeDays: false).bounds(calendar: calendar)
            precondition(minute.contains(date.addingTimeInterval(59.999)) && !minute.contains(date.addingTimeInterval(60)))
            do {
                _ = try TimeRange(start: date, end: date.addingTimeInterval(-60), wholeDays: false).bounds(calendar: calendar)
                fatalError("倒序时间应被拒绝")
            } catch is ExportError {}
        }
    }
}
