import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Paper size presets for PDF/PNG contact sheet output.
public enum ContactSheetPaper: String, CaseIterable, Identifiable, Sendable {
    case a4Landscape
    case a4Portrait
    case letterLandscape
    case letterPortrait
    case square

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .a4Landscape: return "A4 Landscape"
        case .a4Portrait: return "A4 Portrait"
        case .letterLandscape: return "US Letter Landscape"
        case .letterPortrait: return "US Letter Portrait"
        case .square: return "Square (1200×1200)"
        }
    }

    /// Page size in points (72 pt = 1 inch).
    public var pageSize: CGSize {
        switch self {
        case .a4Landscape: return CGSize(width: 842, height: 595)
        case .a4Portrait: return CGSize(width: 595, height: 842)
        case .letterLandscape: return CGSize(width: 792, height: 612)
        case .letterPortrait: return CGSize(width: 612, height: 792)
        case .square: return CGSize(width: 1200, height: 1200)
        }
    }
}

/// Visual theme for contact sheet pages.
public enum ContactSheetBackground: String, CaseIterable, Identifiable, Sendable {
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// Configuration for generating a PDF or PNG contact sheet.
public struct ContactSheetOptions: Sendable, Equatable {
    public var title: String
    public var columns: Int
    public var rows: Int
    public var paper: ContactSheetPaper
    public var background: ContactSheetBackground
    public var showFileNames: Bool
    public var margin: CGFloat
    public var spacing: CGFloat

    public init(
        title: String = "AURORA Contact Sheet",
        columns: Int = 4,
        rows: Int = 3,
        paper: ContactSheetPaper = .a4Landscape,
        background: ContactSheetBackground = .dark,
        showFileNames: Bool = true,
        margin: CGFloat = 32,
        spacing: CGFloat = 14
    ) {
        self.title = title
        self.columns = max(1, min(columns, 8))
        self.rows = max(1, min(rows, 10))
        self.paper = paper
        self.background = background
        self.showFileNames = showFileNames
        self.margin = margin
        self.spacing = spacing
    }
}

/// Generates printable multi-page PDF and single-page PNG contact sheets using CoreGraphics.
public enum ContactSheetGenerator: Sendable {
    /// Writes a multi-page PDF contact sheet containing `urls` to `destinationURL`.
    /// Returns the number of pages generated.
    @discardableResult
    public static func generatePDF(
        urls: [URL],
        destinationURL: URL,
        options: ContactSheetOptions
    ) throws -> Int {
        guard !urls.isEmpty else {
            throw ImageEngineError.destinationCreationFailed(path: destinationURL.path)
        }

        let pageSize = options.paper.pageSize
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(destinationURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw ImageEngineError.destinationCreationFailed(path: destinationURL.path)
        }

        let perPage = max(1, options.columns * options.rows)
        let totalPages = Int(ceil(Double(urls.count) / Double(perPage)))

        for pageIndex in 0..<totalPages {
            let start = pageIndex * perPage
            let end = min(start + perPage, urls.count)
            let slice = Array(urls[start..<end])

            context.beginPDFPage(nil)
            drawPage(
                in: context,
                pageSize: pageSize,
                urls: slice,
                pageNumber: pageIndex + 1,
                totalPages: totalPages,
                options: options
            )
            context.endPDFPage()
        }

        context.closePDF()
        return totalPages
    }

    /// Writes a single-page PNG contact sheet (first page, or up to `columns * rows` items) to `destinationURL`.
    public static func generatePNG(
        urls: [URL],
        destinationURL: URL,
        options: ContactSheetOptions,
        scale: CGFloat = 2.0
    ) throws {
        guard !urls.isEmpty else {
            throw ImageEngineError.destinationCreationFailed(path: destinationURL.path)
        }

        let pageSize = options.paper.pageSize
        let pixelWidth = max(1, Int((pageSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((pageSize.height * scale).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ImageEngineError.destinationCreationFailed(path: destinationURL.path)
        }

        context.scaleBy(x: scale, y: scale)
        let perPage = max(1, options.columns * options.rows)
        let slice = Array(urls.prefix(perPage))
        let totalPages = Int(ceil(Double(urls.count) / Double(perPage)))

        drawPage(
            in: context,
            pageSize: pageSize,
            urls: slice,
            pageNumber: 1,
            totalPages: totalPages,
            options: options
        )

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  destinationURL as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              )
        else {
            throw ImageEngineError.exportFinalizeFailed(path: destinationURL.path)
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageEngineError.exportFinalizeFailed(path: destinationURL.path)
        }
    }

    private static func drawPage(
        in context: CGContext,
        pageSize: CGSize,
        urls: [URL],
        pageNumber: Int,
        totalPages: Int,
        options: ContactSheetOptions
    ) {
        let isDark = options.background == .dark
        let bgColor = isDark ? CGColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0) : CGColor(gray: 1.0, alpha: 1.0)
        let primaryText = isDark ? NSColor(white: 0.94, alpha: 1.0) : NSColor(white: 0.12, alpha: 1.0)
        let secondaryText = isDark ? NSColor(white: 0.65, alpha: 1.0) : NSColor(white: 0.42, alpha: 1.0)
        let cellBG = isDark ? CGColor(red: 0.13, green: 0.13, blue: 0.15, alpha: 1.0) : CGColor(gray: 0.95, alpha: 1.0)
        let borderColor = isDark ? CGColor(gray: 1.0, alpha: 0.10) : CGColor(gray: 0.0, alpha: 0.10)

        context.setFillColor(bgColor)
        context.fill(CGRect(origin: .zero, size: pageSize))

        let margin = options.margin
        let headerHeight: CGFloat = 28
        let footerHeight: CGFloat = 18

        // Header title
        if !options.title.isEmpty {
            drawText(
                options.title,
                in: CGRect(x: margin, y: pageSize.height - margin - 20, width: pageSize.width - margin * 2 - 90, height: 22),
                font: .systemFont(ofSize: 14, weight: .semibold),
                color: primaryText,
                alignment: .left,
                context: context
            )
        }

        // Page counter
        drawText(
            "Page \(pageNumber) of \(totalPages)",
            in: CGRect(x: pageSize.width - margin - 90, y: pageSize.height - margin - 18, width: 90, height: 18),
            font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
            color: secondaryText,
            alignment: .right,
            context: context
        )

        // Grid area
        let gridTop = pageSize.height - margin - headerHeight
        let gridBottom = margin + footerHeight
        let gridWidth = max(10, pageSize.width - margin * 2)
        let gridHeight = max(10, gridTop - gridBottom)

        let cols = CGFloat(options.columns)
        let rows = CGFloat(options.rows)
        let cellWidth = (gridWidth - options.spacing * (cols - 1)) / cols
        let cellHeight = (gridHeight - options.spacing * (rows - 1)) / rows
        let labelHeight: CGFloat = options.showFileNames ? 16 : 0

        for (i, url) in urls.enumerated() {
            let col = i % options.columns
            let row = i / options.columns
            guard row < options.rows else { break }

            let x = margin + CGFloat(col) * (cellWidth + options.spacing)
            let y = gridTop - CGFloat(row + 1) * cellHeight - CGFloat(row) * options.spacing

            let cellRect = CGRect(x: x, y: y, width: cellWidth, height: cellHeight)
            let imageArea = CGRect(
                x: cellRect.minX + 4,
                y: cellRect.minY + labelHeight + 4,
                width: max(4, cellRect.width - 8),
                height: max(4, cellRect.height - labelHeight - 8)
            )

            // Cell background & subtle border
            let cellPath = CGPath(roundedRect: cellRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
            context.addPath(cellPath)
            context.setFillColor(cellBG)
            context.fillPath()
            context.addPath(cellPath)
            context.setStrokeColor(borderColor)
            context.setLineWidth(0.75)
            context.strokePath()

            // Aspect-fit thumbnail
            if let thumb = loadThumbnail(url: url, maxPixelSize: Int(max(imageArea.width, imageArea.height) * 2.5)) {
                let drawRect = aspectFitRect(
                    imageSize: CGSize(width: thumb.width, height: thumb.height),
                    in: imageArea
                )
                context.draw(thumb, in: drawRect)
            }

            if options.showFileNames {
                drawText(
                    url.lastPathComponent,
                    in: CGRect(x: cellRect.minX + 5, y: cellRect.minY + 3, width: cellRect.width - 10, height: labelHeight - 2),
                    font: .systemFont(ofSize: 7.5, weight: .regular),
                    color: secondaryText,
                    alignment: .center,
                    context: context
                )
            }
        }
    }

    private static func loadThumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, min(maxPixelSize, 1024)),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
    }

    private static func aspectFitRect(imageSize: CGSize, in container: CGRect) -> CGRect {
        guard imageSize.width > 0 && imageSize.height > 0 else { return container }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: container.midX - w / 2,
            y: container.midY - h / 2,
            width: w,
            height: h
        )
    }

    private static func drawText(
        _ string: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment,
        context: CGContext
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingMiddle

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        let attrString = NSAttributedString(string: string, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        let truncated: CTLine
        if CTLineGetTypographicBounds(line, nil, nil, nil) > Double(rect.width) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            truncated = CTLineCreateTruncatedLine(line, Double(rect.width), .middle, ellipsis) ?? line
        } else {
            truncated = line
        }

        let lineWidth = CGFloat(CTLineGetTypographicBounds(truncated, nil, nil, nil))
        let x: CGFloat
        switch alignment {
        case .right:
            x = rect.maxX - lineWidth
        case .center:
            x = rect.midX - lineWidth / 2
        default:
            x = rect.minX
        }

        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: rect.minY + 3)
        CTLineDraw(truncated, context)
        context.restoreGState()
    }
}
