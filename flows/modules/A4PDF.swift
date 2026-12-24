import AppKit
import CoreText

enum A4PDF {
    struct Photo {
        let image: CGImage
        let takenAt: Date
    }

    static let mm = 72.0 / 25.4
    static let paper = CGRect(x: 0, y: 0, width: 210 * mm, height: 297 * mm)
    static let captionHeight = 17 * mm
    static let maxHeight = paper.height - captionHeight
    static let pixels = CGSize(width: ceil(paper.width * 300 / 72), height: ceil(maxHeight * 300 / 72))

    static func photoFrame(_ size: CGSize) -> CGRect {
        let height = min(maxHeight, paper.width * size.height / size.width)
        return CGRect(x: 0, y: paper.height - height, width: paper.width, height: height)
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private static func drawTime(_ date: Date, below photo: CGRect, in pdf: CGContext) {
        let label = NSAttributedString(string: timestamp(date), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .medium),
            .foregroundColor: NSColor(white: 0.12, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(label)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        pdf.textMatrix = .identity
        pdf.textPosition = CGPoint(x: paper.midX - bounds.midX,
                                   y: photo.minY - captionHeight / 2 - bounds.midY)
        CTLineDraw(line, pdf)
    }

    // 统一色彩空间，透明区域用白色填充，避免截图、PNG 打印出黑底。
    private static func printable(_ source: CGImage) throws -> CGImage {
        let width = min(source.width, Int(pixels.width))
        let scaledHeight = CGFloat(width) * CGFloat(source.height) / CGFloat(source.width)
        let height = max(1, Int(min(scaledHeight, CGFloat(width) * maxHeight / paper.width).rounded()))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ExportError("图像处理内存不足。")
        }
        bitmap.setFillColor(CGColor.white)
        bitmap.fill(rect)
        bitmap.interpolationQuality = .high
        // 超长照片在编码前居中裁切，PDF 中不保留画面外的像素。
        bitmap.draw(source, in: CGRect(x: 0, y: rect.midY - scaledHeight / 2,
                                       width: rect.width, height: scaledHeight))
        guard let rendered = bitmap.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: rendered).representation(
                using: .jpeg, properties: [.compressionFactor: 0.92]),
              let data = CGDataProvider(data: jpeg as CFData),
              let photo = CGImage(jpegDataProviderSource: data, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else {
            throw ExportError("无法转换照片格式。")
        }
        return photo
    }

    static func write(to output: URL, count: Int, photo: (Int) throws -> Photo,
                      progress: (Int) -> Void = { _ in }) throws {
        guard count > 0 else { throw ExportError("没有可以导出的照片。") }
        let files = FileManager.default
        let temp = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pdf")
        defer { try? files.removeItem(at: temp) }
        var mediaBox = paper
        guard let pdf = CGContext(temp as CFURL, mediaBox: &mediaBox, nil) else {
            throw ExportError("无法创建 PDF，请检查保存位置的写入权限。")
        }
        do {
            defer { pdf.closePDF() }
            for index in 0..<count {
                try Task.checkCancellation()
                try autoreleasepool {
                    let frame: CGRect
                    let image: CGImage
                    let takenAt: Date
                    do {
                        let item = try photo(index)
                        takenAt = item.takenAt
                        frame = photoFrame(CGSize(width: item.image.width, height: item.image.height))
                        image = try printable(item.image)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        throw ExportError("第 \(index + 1) 张照片处理失败。\(error.localizedDescription)")
                    }
                    pdf.beginPDFPage(nil)
                    pdf.setFillColor(CGColor.white)
                    pdf.fill(paper)
                    pdf.draw(image, in: frame)
                    drawTime(takenAt, below: frame, in: pdf)
                    pdf.endPDFPage()
                }
                progress(index + 1)
            }
        }
        try Task.checkCancellation()
        guard let document = CGPDFDocument(temp as CFURL), document.numberOfPages == count else {
            throw ExportError("PDF 写入不完整，请检查可用磁盘空间。")
        }
        // 与目标同目录，完整写完才原子替换用户在保存面板确认的文件。
        try Task.checkCancellation()
        if rename(temp.path, output.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
