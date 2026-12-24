import AppKit
import Vision
import PDFKit

actor PageReader {
    private let document: PDFDocument
    nonisolated let count: Int

    init(document pdf: PDFDocument?) throws {
        guard let pdf else { throw ReaderError("无法打开这个 PDF。") }
        guard !pdf.isLocked else { throw ReaderError("PDF 已加密，请先解锁。") }
        guard pdf.pageCount > 0 else { throw ReaderError("PDF 没有可读页面。") }
        document = pdf
        count = pdf.pageCount
    }

    // PDF 页可能同时包含照片和可选文字（例如照片下方的拍摄时间），始终渲染完整页面。
    private func raster(_ index: Int) throws -> CGImage {
        guard let page = document.page(at: index)?.pageRef else { throw ReaderError("无法加载页面。") }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { throw ReaderError("页面尺寸异常。") }
        let scale = min(3, 2200 / max(box.width, box.height))
        let rotated = page.rotationAngle % 180 != 0
        let bounds = CGRect(x: 0, y: 0, width: rotated ? box.height : box.width,
                            height: rotated ? box.width : box.height)
        let w = max(1, Int((bounds.width * scale).rounded()))
        let h = max(1, Int((bounds.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ReaderError("页面渲染内存不足。")
        }
        let area = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(CGColor.white)
        ctx.fill(area)
        ctx.interpolationQuality = .high
        // getDrawingTransform 不保证放大页面。先把点换算成像素，再校正 PDF 的旋转和偏移。
        ctx.scaleBy(x: area.width / bounds.width, y: area.height / bounds.height)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage() else { throw ReaderError("页面渲染失败。") }
        return image
    }

    private func crop(_ image: CGImage, to region: Region) throws -> CGImage {
        if region == .full { return image }
        let box = region.area.applying(CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
        guard let part = image.cropping(to: box.integral) else { throw ReaderError("无法截取页面右上角。") }
        return part
    }

    private func recognize(_ image: CGImage) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US", "zh-Hans"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.006
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { item in
            guard let text = item.topCandidates(1).first else { return nil }
            let box = item.boundingBox
            return OCRLine(text.string, confidence: text.confidence,
                           box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
    }

    func local(page: Int) throws -> PageText {
        try autoreleasepool {
            try Task.checkCancellation()
            let image = try raster(page - 1)
            let header = try recognize(crop(image, to: .header))
            try Task.checkCancellation()
            let full = try recognize(image)
            return PageText(page: page, header: header, full: full)
        }
    }

    func preview(_ target: RegionID) throws -> CGImage {
        try autoreleasepool {
            try crop(raster(target.page - 1), to: target.region)
        }
    }

    func jpeg(_ target: RegionID) throws -> Data {
        try autoreleasepool {
            let bitmap = NSBitmapImageRep(cgImage: try preview(target))
            guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
            else { throw ReaderError("页面图像转换失败。") }
            return jpeg
        }
    }
}
