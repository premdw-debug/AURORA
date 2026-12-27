import CoreGraphics
import Foundation
import ImageIO
import MediaImageEngine
import Testing
import UniformTypeIdentifiers

private func makeSolidPNG(at url: URL, width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let img = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    #expect(CGImageDestinationFinalize(dest))
}

@Test("Phase 6: BatchConvertEngine converts, resizes, and avoids overwriting")
func phase6BatchConvertEngine() throws {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory.appendingPathComponent("aurora-batch-convert-\(UUID().uuidString)")
    let outDir = tempDir.appendingPathComponent("out")
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    let imgA = tempDir.appendingPathComponent("sampleA.png")
    let imgB = tempDir.appendingPathComponent("sampleB.png")
    try makeSolidPNG(at: imgA, width: 400, height: 200, r: 220, g: 80, b: 60)
    try makeSolidPNG(at: imgB, width: 300, height: 300, r: 40, g: 160, b: 220)

    let opts = BatchConvertOptions(format: .jpeg, quality: 0.85, maxPixelSize: 160, suffix: "_web")
    let first = BatchConvertEngine.convert(urls: [imgA, imgB], destinationFolder: outDir, options: opts)
    #expect(first.convertedURLs.count == 2)
    #expect(first.failures.isEmpty)

    // Verify resized dimension <= 160
    let meta = try ImageDecoder.extractMetadata(from: first.convertedURLs[0])
    #expect(max(meta.width, meta.height) <= 160)

    // Second run must NOT overwrite existing files
    let second = BatchConvertEngine.convert(urls: [imgA], destinationFolder: outDir, options: opts)
    #expect(second.convertedURLs.count == 1)
    #expect(second.convertedURLs[0].lastPathComponent == "sampleA_web 2.jpg")
}

@Test("Phase 6: ContactSheetGenerator produces valid multi-page PDF and PNG")
func phase6ContactSheetGenerator() throws {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory.appendingPathComponent("aurora-contact-sheet-\(UUID().uuidString)")
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    var urls: [URL] = []
    for i in 0..<5 {
        let u = tempDir.appendingPathComponent("img_\(i).png")
        try makeSolidPNG(at: u, width: 120, height: 90, r: UInt8(i * 45), g: 120, b: 200)
        urls.append(u)
    }

    let pdfURL = tempDir.appendingPathComponent("sheet.pdf")
    let opts = ContactSheetOptions(title: "Test Sheet", columns: 2, rows: 2, paper: .a4Landscape, background: .dark)
    let pageCount = try ContactSheetGenerator.generatePDF(urls: urls, destinationURL: pdfURL, options: opts)
    #expect(pageCount == 2)
    let pdfData = try Data(contentsOf: pdfURL)
    #expect(pdfData.count > 1000)

    let pngURL = tempDir.appendingPathComponent("sheet.png")
    try ContactSheetGenerator.generatePNG(urls: urls, destinationURL: pngURL, options: opts, scale: 1.0)
    let pngData = try Data(contentsOf: pngURL)
    #expect(pngData.count > 500)
}

@Test("Phase 6: ImageAdjustmentEngine recognizes RAW extensions")
func phase6RAWExtensionRecognition() {
    #expect(ImageAdjustmentEngine.isRAWURL(URL(fileURLWithPath: "/tmp/shot.dng")))
    #expect(ImageAdjustmentEngine.isRAWURL(URL(fileURLWithPath: "/tmp/shot.CR3")))
    #expect(ImageAdjustmentEngine.isRAWURL(URL(fileURLWithPath: "/tmp/shot.arw")))
    #expect(!ImageAdjustmentEngine.isRAWURL(URL(fileURLWithPath: "/tmp/shot.jpg")))
}

@Test("Phase 6: HDRCapabilityInfo returns valid headroom values")
@MainActor
func phase6HDRCapabilityProbe() {
    let info = HDRCapabilityInfo.current()
    #expect(info.potentialEDRHeadroom >= 1.0)
    #expect(info.currentEDRHeadroom >= 1.0)
    #expect(!info.displayName.isEmpty)
}
