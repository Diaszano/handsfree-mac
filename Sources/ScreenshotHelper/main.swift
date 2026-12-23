/// Standalone screenshot helper — runs in a subprocess so that ReplayKit
/// (loaded as a side-effect of the window capture) dies with the process
/// instead of spinning forever in the parent MCP server.
///
/// Usage: screenshot-helper <windowID> <outputPath> [--click <x>,<y> --bounds <x>,<y>,<w>,<h>]

import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Captura uma janela via ScreenCaptureKit (CGWindowListCreateImage não existe mais a partir do macOS 15).
func captureWindow(_ windowID: CGWindowID) -> CGImage? {
    let done = DispatchSemaphore(value: 0)
    var result: CGImage?
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, _ in
        guard let window = content?.windows.first(where: { $0.windowID == windowID }) else {
            done.signal()
            return
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        // Resolução nativa (Retina), como o antigo .bestResolution.
        config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        config.showsCursor = false
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
            result = image
            done.signal()
        }
    }
    done.wait()
    return result
}

func scaled(_ image: CGImage, toWidth width: Int) -> CGImage? {
    let height = max(1, image.height * width / image.width)
    guard
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()
}

func main() -> Int32 {
    let args = CommandLine.arguments
    guard args.count >= 3,
        let windowID = CGWindowID(args[1])
    else {
        fputs(
            "usage: screenshot-helper <windowID> <outputPath> [--click <x>,<y> --bounds <x>,<y>,<w>,<h>] [--max-width <px>]\n",
            stderr)
        return 1
    }

    let outputPath = args[2]

    // Parse optional click point and window bounds
    var clickPoint: CGPoint?
    var windowRect: CGRect?
    var maxWidth: Int?

    var i = 3
    while i < args.count {
        if args[i] == "--click", i + 1 < args.count {
            let parts = args[i + 1].split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                clickPoint = CGPoint(x: parts[0], y: parts[1])
            }
            i += 2
        } else if args[i] == "--bounds", i + 1 < args.count {
            let parts = args[i + 1].split(separator: ",").compactMap { Double($0) }
            if parts.count == 4 {
                windowRect = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
            }
            i += 2
        } else if args[i] == "--max-width", i + 1 < args.count {
            maxWidth = Int(args[i + 1])
            i += 2
        } else {
            i += 1
        }
    }

    // A command-line process has no window server connection until AppKit opens one, and ScreenCaptureKit aborts
    // without it (CGS_REQUIRE_INIT)
    _ = NSApplication.shared

    // Capture the window image
    guard let image = captureWindow(windowID) else {
        fputs("error: window capture failed for window \(windowID)\n", stderr)
        return 1
    }

    // Draw click point crosshair if provided
    var finalImage = image
    if let clickPoint = clickPoint, let windowRect = windowRect {
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let scaleX = imageWidth / windowRect.width
        let scaleY = imageHeight / windowRect.height
        let localX = (clickPoint.x - windowRect.origin.x) * scaleX
        let localY = (clickPoint.y - windowRect.origin.y) * scaleY

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))

            // Flip Y for CoreGraphics drawing (origin is bottom-left)
            let drawX = localX
            let drawY = imageHeight - localY

            // Red crosshair
            ctx.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            ctx.setLineWidth(2.0 * max(scaleX, scaleY))

            let armLength: CGFloat = 15 * max(scaleX, scaleY)
            ctx.move(to: CGPoint(x: drawX - armLength, y: drawY))
            ctx.addLine(to: CGPoint(x: drawX + armLength, y: drawY))
            ctx.move(to: CGPoint(x: drawX, y: drawY - armLength))
            ctx.addLine(to: CGPoint(x: drawX, y: drawY + armLength))
            ctx.strokePath()

            // Circle around crosshair
            ctx.setLineWidth(1.5 * max(scaleX, scaleY))
            let radius: CGFloat = 10 * max(scaleX, scaleY)
            ctx.addEllipse(in: CGRect(x: drawX - radius, y: drawY - radius, width: radius * 2, height: radius * 2))
            ctx.strokePath()

            if let annotatedImage = ctx.makeImage() {
                finalImage = annotatedImage
            }
        }
    }

    // Write PNG
    let bitmapRep = NSBitmapImageRep(cgImage: finalImage)
    guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
        fputs("error: failed to create PNG data\n", stderr)
        return 1
    }

    do {
        try pngData.write(to: URL(fileURLWithPath: outputPath))
        if let maxWidth, maxWidth > 0, finalImage.width > maxWidth,
            let small = scaled(finalImage, toWidth: maxWidth),
            let smallData = NSBitmapImageRep(cgImage: small).representation(using: .png, properties: [:])
        {
            let smallPath = (outputPath as NSString).deletingPathExtension + ".small.png"
            try smallData.write(to: URL(fileURLWithPath: smallPath))
        }
        // Print the path to stdout so the parent can confirm success
        print(outputPath)
        return 0
    } catch {
        fputs("error: failed to write screenshot: \(error)\n", stderr)
        return 1
    }
}

exit(main())
