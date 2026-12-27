import AuroraCore
import CoreGraphics
import Foundation
import ImageIO
import MediaImageEngine
import Testing
import UniformTypeIdentifiers

private enum TestImageFactory {
    static func makeSolidImage(width: Int, height: Int, color: (CGFloat, CGFloat, CGFloat, CGFloat) = (0.2, 0.5, 0.85, 1.0)) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ImageEngineError.imageDecodeFailed(path: "<memory>")
        }
        ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw ImageEngineError.imageDecodeFailed(path: "<memory>")
        }
        return image
    }

    static func writeImage(
        _ image: CGImage,
        to url: URL,
        type: UTType,
        properties: [CFString: Any]? = nil
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ImageEngineError.destinationCreationFailed(path: url.path)
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary?)
        guard CGImageDestinationFinalize(dest) else {
            throw ImageEngineError.exportFinalizeFailed(path: url.path)
        }
    }

    static func writeMultiPageTIFF(images: [CGImage], to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, images.count, nil) else {
            throw ImageEngineError.destinationCreationFailed(path: url.path)
        }
        for image in images {
            CGImageDestinationAddImage(dest, image, nil)
        }
        guard CGImageDestinationFinalize(dest) else {
            throw ImageEngineError.exportFinalizeFailed(path: url.path)
        }
    }

    static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aurora-photo-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

@Test func formatRegistryClassifiesTier1Tier2AndDefersSVG() {
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/photo.JPG")) == .tier1)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/photo.png")) == .tier1)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/photo.heic")) == .tier1)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/photo.tiff")) == .tier1)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/anim.gif")) == .tier1)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/photo.webp")) == .tier1)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/photo.bmp")) == .tier1)

    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/photo.avif")) == .tier2)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/raw.dng")) == .tier2)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/raw.cr3")) == .tier2)
    #expect(ImageFormatRegistry.tier(for: URL(fileURLWithPath: "/a/raw.arw")) == .tier2)

    let svgURL = URL(fileURLWithPath: "/a/vector.svg")
    #expect(ImageFormatRegistry.tier(for: svgURL) == .deferred)
    #expect(ImageFormatRegistry.isDeferredFormat(svgURL) == true)
    #expect(ImageFormatRegistry.isSupportedImageURL(svgURL) == false)

    #expect(ImageFormatRegistry.isSupportedImageURL(URL(fileURLWithPath: "/a/clip.mp4")) == false)
    #expect(!ImageFormatRegistry.allowedContentTypes().isEmpty)
}

@Test func orientationTransformRotatesFlipsAndResetsNonDestructively() {
    var transform = ImageOrientationTransform.identity
    #expect(transform.isIdentity)
    #expect(!transform.swapsDimensions)

    transform.rotateRight()
    #expect(transform.quarterTurns == 1)
    #expect(transform.rotationDegrees == 90)
    #expect(transform.swapsDimensions)

    transform.rotateLeft()
    #expect(transform.isIdentity)

    transform.rotateLeft()
    #expect(transform.quarterTurns == 3)
    #expect(transform.rotationDegrees == 270)
    #expect(transform.swapsDimensions)

    transform.toggleFlipHorizontal()
    transform.toggleFlipVertical()
    #expect(!transform.isIdentity)
    #expect(transform.summaryLabel.contains("270°"))
    #expect(transform.summaryLabel.contains("Flip H"))
    #expect(transform.summaryLabel.contains("Flip V"))

    transform.reset()
    #expect(transform.isIdentity)
    #expect(transform.summaryLabel == "Original")
}

@Test func metadataExtractionAndSubsampledDecodeWorkWithImageIO() throws {
    let dir = try TestImageFactory.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let url = dir.appendingPathComponent("sample.png")
    let source = try TestImageFactory.makeSolidImage(width: 240, height: 160)
    try TestImageFactory.writeImage(source, to: url, type: .png)

    let metadata = try ImageDecoder.extractMetadata(from: url)
    #expect(metadata.width == 240)
    #expect(metadata.height == 160)
    #expect(metadata.dimensionsLabel == "240 × 160")
    #expect(metadata.fileSizeBytes > 0)
    #expect(metadata.frameCount == 1)

    let full = try ImageDecoder.decodeImage(from: url, maxPixelSize: nil)
    #expect(!full.isSubsampled)
    #expect(full.cgImage.width == 240)
    #expect(full.cgImage.height == 160)

    let subsampled = try ImageDecoder.decodeImage(from: url, maxPixelSize: 64)
    #expect(subsampled.isSubsampled)
    #expect(max(subsampled.cgImage.width, subsampled.cgImage.height) <= 64)
}

@Test func multiPageTIFFDecodesEachFrameAndRejectsOutOfBoundsIndex() throws {
    let dir = try TestImageFactory.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let url = dir.appendingPathComponent("pages.tiff")
    let page1 = try TestImageFactory.makeSolidImage(width: 120, height: 80, color: (0.9, 0.2, 0.2, 1.0))
    let page2 = try TestImageFactory.makeSolidImage(width: 120, height: 80, color: (0.1, 0.7, 0.3, 1.0))
    try TestImageFactory.writeMultiPageTIFF(images: [page1, page2], to: url)

    let meta = try ImageDecoder.extractMetadata(from: url)
    #expect(meta.frameCount == 2)

    let frame1 = try ImageDecoder.decodeImage(from: url, frameIndex: 1, maxPixelSize: nil)
    #expect(frame1.frameIndex == 1)
    #expect(frame1.frameDurations.count == 2)

    #expect(throws: ImageEngineError.frameOutOfBounds(index: 2, frameCount: 2)) {
        _ = try ImageDecoder.decodeImage(from: url, frameIndex: 2, maxPixelSize: nil)
    }
}

@Test func nonDestructiveExportAppliesRotationWithoutModifyingSource() throws {
    let dir = try TestImageFactory.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let srcURL = dir.appendingPathComponent("original.png")
    let originalImage = try TestImageFactory.makeSolidImage(width: 160, height: 90)
    try TestImageFactory.writeImage(originalImage, to: srcURL, type: .png)
    let originalBytes = try Data(contentsOf: srcURL)

    var transform = ImageOrientationTransform.identity
    transform.rotateRight()

    for format in [ImageExportFormat.jpeg, .png, .tiff] {
        let outURL = dir.appendingPathComponent("exported.\(format.fileExtension)")
        try ImageDecoder.exportImage(from: srcURL, to: outURL, format: format, transform: transform, quality: 0.9)

        let exportedMeta = try ImageDecoder.extractMetadata(from: outURL)
        #expect(exportedMeta.width == 90)
        #expect(exportedMeta.height == 160)
    }

    let afterBytes = try Data(contentsOf: srcURL)
    #expect(afterBytes == originalBytes)
}

@Test func exportRejectsOriginalAndLinkedDestinations() throws {
    let dir = try TestImageFactory.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("original.png")
    let hardLink = dir.appendingPathComponent("linked.png")
    let symlink = dir.appendingPathComponent("symbolic.png")
    let image = try TestImageFactory.makeSolidImage(width: 16, height: 12)
    try TestImageFactory.writeImage(image, to: source, type: .png)
    try FileManager.default.linkItem(at: source, to: hardLink)
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: source)
    let before = try Data(contentsOf: source)
    for target in [source, hardLink, symlink] {
        #expect(throws: ImageEngineError.exportWouldReplaceSource) {
            try ImageDecoder.exportImage(from: source, to: target, format: .jpeg)
        }
    }
    let after = try Data(contentsOf: source)
    #expect(before == after)
}

@Test func thumbnailServiceCachesAndClearsCleanly() async throws {
    let dir = try TestImageFactory.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let url = dir.appendingPathComponent("thumb.jpg")
    let image = try TestImageFactory.makeSolidImage(width: 200, height: 150)
    try TestImageFactory.writeImage(image, to: url, type: .jpeg)

    let service = ThumbnailService(countLimit: 10, totalCostLimitBytes: 10 * 1024 * 1024,
                                   diskCacheDirectory: dir.appendingPathComponent("thumbnails"))
    let first = try await service.thumbnail(for: url, maxPixelSize: 64)
    let second = try await service.thumbnail(for: url, maxPixelSize: 64)

    #expect(max(first.width, first.height) <= 64)
    #expect(max(second.width, second.height) <= 64)
    #expect(await service.missCount == 1)
    #expect(await service.hitCount == 1)

    // Equal-size edits within a second must not hit the previous thumbnail.
    for offset in [0.1, 0.6] {
        let modified = Date(timeIntervalSince1970: 1_700_000_000 + offset)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        _ = try await service.thumbnail(for: url, maxPixelSize: 64)
    }
    #expect(await service.missCount == 3)
    await service.clearCache()
    #expect(await service.trackedKeyCount == 0)
}

@Test func photoPrefetcherStaysBoundedAcross100Opens() async throws {
    let dir = try TestImageFactory.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var urls: [URL] = []
    for i in 0..<8 {
        let url = dir.appendingPathComponent("photo_\(i).png")
        let img = try TestImageFactory.makeSolidImage(width: 160, height: 120)
        try TestImageFactory.writeImage(img, to: url, type: .png)
        urls.append(url)
    }

    let prefetcher = PhotoPrefetcher(maxCachedItems: 4, maxDisplayPixelSize: 512)
    for step in 0..<100 {
        let index = step % urls.count
        _ = try await prefetcher.image(for: urls[index])
        #expect(await prefetcher.cachedCount <= 4)
    }

    await prefetcher.releaseAll()
    #expect(await prefetcher.cachedCount == 0)
}

@Test func malformedAndDeferredFilesFailGracefully() throws {
    let dir = try TestImageFactory.makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let svgURL = dir.appendingPathComponent("icon.svg")
    try Data("<svg></svg>".utf8).write(to: svgURL)
    #expect(throws: ImageEngineError.deferredFormat(extension: "svg")) {
        _ = try ImageDecoder.extractMetadata(from: svgURL)
    }

    let badPNG = dir.appendingPathComponent("corrupt.png")
    try Data("not-a-real-png-header".utf8).write(to: badPNG)
    do {
        _ = try ImageDecoder.decodeImage(from: badPNG)
        Issue.record("Expected corrupt PNG to throw an error.")
    } catch is ImageEngineError {
        // Expected graceful failure
    }
}

@Test("Phase 5: ImageAdjustmentEngine identity fast-path and centered crop")
func phase5ImageAdjustmentEngine() throws {
    let width = 80
    let height = 40
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        throw NSError(domain: "Test", code: 1)
    }
    ctx.setFillColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let baseImage = try #require(ctx.makeImage())

    // Identity returns unchanged dimensions
    let unchanged = ImageAdjustmentEngine.apply(recipe: .identity, to: baseImage)
    #expect(unchanged.width == width)
    #expect(unchanged.height == height)

    // Centered 1:1 crop produces square output
    let crop = ImageAdjustmentEngine.centeredCrop(aspectRatio: 1.0, sourceWidth: width, sourceHeight: height)
    let recipe = EditRecipe(
        exposure: 0.5,
        contrast: 1.2,
        saturation: 0.8,
        cropX: crop.x,
        cropY: crop.y,
        cropWidth: crop.w,
        cropHeight: crop.h
    )
    let adjusted = ImageAdjustmentEngine.apply(recipe: recipe, to: baseImage)
    #expect(adjusted.width == 40)
    #expect(adjusted.height == 40)
}
