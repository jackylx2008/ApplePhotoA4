import AppKit
import Photos

struct PhotoBatch {
    let assets: PHFetchResult<PHAsset>
    var count: Int { assets.count }

    static func fetch(_ dates: Range<Date>) throws -> PhotoBatch {
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard access == .authorized || access == .limited else {
            throw ExportError("请在系统设置中允许访问照片。")
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                         dates.lowerBound as NSDate, dates.upperBound as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = false
        return PhotoBatch(assets: PHAsset.fetchAssets(with: .image, options: options))
    }

    func thumbnail() -> NSImage? {
        guard let asset = assets.firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .fastFormat
        options.version = .current
        var thumbnail: NSImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 480, height: 480),
                                              contentMode: .aspectFit, options: options) { image, _ in
            thumbnail = image
        }
        return thumbnail
    }

    // 在后台线程逐张读取，下载 iCloud 原件期间也能取消。
    func photo(at index: Int, allowCloud: Bool) throws -> A4PDF.Photo {
        let asset = assets.object(at: index)
        guard let takenAt = asset.creationDate else { throw ExportError("缺少拍摄时间。") }
        let manager = PHImageManager.default()
        let options = PHImageRequestOptions()
        options.version = .current
        options.isNetworkAccessAllowed = allowCloud
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        let ready = DispatchSemaphore(value: 0)
        var result: NSImage?
        var failure: Error?
        // 长图按纸宽获取足够像素，横图则完整读取。
        let tall = asset.pixelHeight * 3 > asset.pixelWidth * 4
        let id = manager.requestImage(for: asset, targetSize: A4PDF.pixels,
                                      contentMode: tall ? .aspectFill : .aspectFit, options: options) { image, info in
            let degraded = info?[PHImageResultIsDegradedKey] as? Bool == true
            let offline = !allowCloud && info?[PHImageResultIsInCloudKey] as? Bool == true
            if degraded && !offline && info?[PHImageErrorKey] == nil { return }
            result = degraded ? nil : image
            failure = info?[PHImageErrorKey] as? Error
            ready.signal()
        }
        let deadline = DispatchTime.now() + 180
        while ready.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if Task.isCancelled || DispatchTime.now() >= deadline {
                manager.cancelImageRequest(id)
                try Task.checkCancellation()
                throw ExportError("读取超时，请检查网络或先在「照片」中下载原件。")
            }
        }
        try Task.checkCancellation()
        if let failure { throw failure }
        guard let image = result?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ExportError(allowCloud ? "请检查网络及 iCloud 同步状态后重试。" : "请允许从 iCloud 下载或先下载原件。")
        }
        return A4PDF.Photo(image: image, takenAt: takenAt)
    }
}
