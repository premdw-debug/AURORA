import AuroraCore
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// `@unchecked Sendable` wrapper so `CIContext` (thread-safe per Apple docs) compiles cleanly on both macOS 15 and newer SDKs.
private final class CIContextBox: @unchecked Sendable {
    let context = CIContext(options: [.useSoftwareRenderer: false])
}

/// Non-destructive Core Image adjustment, crop, and optional RAW tuning engine.
/// Never mutates original files on disk.
public enum ImageAdjustmentEngine {
    private static let ciContextBox = CIContextBox()
    private static var ciContext: CIContext { ciContextBox.context }

    /// Returns `true` when the URL has a recognized Camera RAW extension.
    public static func isRAWURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw"].contains(ext)
    }

    /// Applies an `EditRecipe` (crop + exposure, contrast, saturation, temperature, vignette) to a `CGImage`.
    /// Returns the input image unchanged when `recipe.isIdentity` is true.
    public static func apply(recipe: EditRecipe, to cgImage: CGImage) -> CGImage {
        guard !recipe.isIdentity else { return cgImage }
        return renderPipeline(recipe: recipe, baseImage: CIImage(cgImage: cgImage)) ?? cgImage
    }

    /// Non-destructively develops a Camera RAW file via `CIRAWFilter` (when available) and then applies
    /// standard crop/color adjustments from `recipe`. Falls back to `fallback` for non-RAW or unsupported files.
    public static func applyRAW(recipe: EditRecipe, url: URL, fallback: CGImage) -> CGImage {
        guard isRAWURL(url), recipe.hasRAWAdjustments else {
            return apply(recipe: recipe, to: fallback)
        }

        if let rawFilter = CIRAWFilter(imageURL: url) {
            rawFilter.exposure = Float(min(max(recipe.rawExposureEV, -3.0), 3.0))
            rawFilter.boostAmount = Float(min(max(recipe.rawBoostAmount, 0.0), 1.0))
            rawFilter.luminanceNoiseReductionAmount = Float(min(max(recipe.rawNoiseReduction, 0.0), 1.0))
            rawFilter.sharpnessAmount = Float(min(max(recipe.rawSharpness, 0.0), 1.0))

            if let rawOutput = rawFilter.outputImage {
                if let rendered = renderPipeline(recipe: recipe, baseImage: rawOutput) {
                    return rendered
                }
            }
        }

        return apply(recipe: recipe, to: fallback)
    }

    private static func renderPipeline(recipe: EditRecipe, baseImage: CIImage) -> CGImage? {
        var image = baseImage
        let extent = image.extent

        // 1. Normalized crop (origin bottom-left in Core Image coordinates)
        if recipe.hasCrop {
            let clampedX = min(max(recipe.cropX, 0.0), 0.95)
            let clampedY = min(max(recipe.cropY, 0.0), 0.95)
            let clampedW = min(max(recipe.cropWidth, 0.05), 1.0 - clampedX)
            let clampedH = min(max(recipe.cropHeight, 0.05), 1.0 - clampedY)

            let cropRect = CGRect(
                x: extent.origin.x + extent.width * clampedX,
                y: extent.origin.y + extent.height * clampedY,
                width: extent.width * clampedW,
                height: extent.height * clampedH
            ).integral

            if cropRect.width >= 2 && cropRect.height >= 2 {
                image = image.cropped(to: cropRect)
                image = image.transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
            }
        }

        // 2. Exposure adjustment (EV)
        if abs(recipe.exposure) > 0.001 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = image
            filter.ev = Float(min(max(recipe.exposure, -3.0), 3.0))
            if let out = filter.outputImage { image = out }
        }

        // 3. Contrast & Saturation
        if abs(recipe.contrast - 1.0) > 0.001 || abs(recipe.saturation - 1.0) > 0.001 {
            let filter = CIFilter.colorControls()
            filter.inputImage = image
            filter.contrast = Float(min(max(recipe.contrast, 0.25), 2.0))
            filter.saturation = Float(min(max(recipe.saturation, 0.0), 2.0))
            filter.brightness = 0.0
            if let out = filter.outputImage { image = out }
        }

        // 4. Temperature shift
        if abs(recipe.temperature) > 0.001 {
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = image
            filter.neutral = CIVector(x: 6500, y: 0)
            let targetKelvin = 6500.0 + (recipe.temperature * 2000.0)
            filter.targetNeutral = CIVector(x: CGFloat(min(max(targetKelvin, 2500.0), 10500.0)), y: 0)
            if let out = filter.outputImage { image = out }
        }

        // 5. Vignette
        if recipe.vignette > 0.001 {
            let filter = CIFilter.vignette()
            filter.inputImage = image
            filter.intensity = Float(min(max(recipe.vignette, 0.0), 2.0))
            filter.radius = 1.6
            if let out = filter.outputImage { image = out }
        }

        let outputExtent = image.extent.integral
        guard outputExtent.width > 0 && outputExtent.height > 0 else {
            return nil
        }
        return ciContext.createCGImage(image, from: outputExtent)
    }

    /// Computes a centered normalized crop rectangle for common aspect ratios.
    public static func centeredCrop(aspectRatio: Double?, sourceWidth: Int, sourceHeight: Int) -> (x: Double, y: Double, w: Double, h: Double) {
        guard let targetRatio = aspectRatio,
              targetRatio > 0,
              sourceWidth > 0,
              sourceHeight > 0
        else {
            return (0.0, 0.0, 1.0, 1.0)
        }
        let sourceRatio = Double(sourceWidth) / Double(sourceHeight)
        if sourceRatio > targetRatio {
            let w = targetRatio / sourceRatio
            return ((1.0 - w) / 2.0, 0.0, w, 1.0)
        } else {
            let h = sourceRatio / targetRatio
            return (0.0, (1.0 - h) / 2.0, 1.0, h)
        }
    }
}
