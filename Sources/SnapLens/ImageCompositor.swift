import AppKit
import CoreGraphics
import CoreImage
import Foundation

/// High-DPI image renderer and CoreImage mosaic/blur generator.
/// Draws both live canvas annotations and final exported Retina images with identical geometry.
enum ImageCompositor {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Pre-generates pixelated and blurred full-screen textures once lazily when user activates Mosaic tool.
    static func makeFilteredImage(from source: CGImage, style: MosaicStyle, scale: CGFloat) -> CGImage? {
        let ciImage = CIImage(cgImage: source)
        let extent = ciImage.extent

        let output: CIImage?
        switch style {
        case .pixelate:
            let filter = CIFilter(name: "CIPixellate")
            filter?.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(max(10.0, 12.0 * scale), forKey: kCIInputScaleKey)
            output = filter?.outputImage?.cropped(to: extent)
        case .blur:
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(max(10.0, 11.0 * scale), forKey: kCIInputRadiusKey)
            output = filter?.outputImage?.cropped(to: extent)
        }

        guard let finalCI = output else { return nil }
        return ciContext.createCGImage(finalCI, from: extent)
    }

    /// Renders a single annotation into a top-left-origin (flipped) CGContext.
    /// `offset` shifts display-local coordinates into cropped coordinates (pass `.zero` on live canvas).
    static func draw(
        annotation: AnnotationItem,
        in ctx: CGContext,
        offset: CGPoint,
        pixelatedImage: CGImage?,
        blurredImage: CGImage?,
        fullDisplaySize: CGSize
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch annotation {
        case .rectangle(_, let rect, let color, let lineWidth):
            let r = rect.standardized.offsetBy(dx: -offset.x, dy: -offset.y)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            let cornerRadius = min(4, min(r.width, r.height) * 0.12)
            let path = CGPath(roundedRect: r, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()

        case .ellipse(_, let rect, let color, let lineWidth):
            let r = rect.standardized.offsetBy(dx: -offset.x, dy: -offset.y)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: r)

        case .arrow(_, let start, let end, let color, let lineWidth):
            let p1 = CGPoint(x: start.x - offset.x, y: start.y - offset.y)
            let p2 = CGPoint(x: end.x - offset.x, y: end.y - offset.y)
            drawWeChatArrow(in: ctx, from: p1, to: p2, color: color.cgColor, lineWidth: lineWidth)

        case .pen(_, let points, let color, let lineWidth):
            guard points.count >= 2 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let shifted = points.map { CGPoint(x: $0.x - offset.x, y: $0.y - offset.y) }
            ctx.beginPath()
            ctx.move(to: shifted[0])
            if shifted.count == 2 {
                ctx.addLine(to: shifted[1])
            } else {
                for i in 1..<(shifted.count - 1) {
                    let mid = CGPoint(
                        x: (shifted[i].x + shifted[i + 1].x) * 0.5,
                        y: (shifted[i].y + shifted[i + 1].y) * 0.5
                    )
                    ctx.addQuadCurve(to: mid, control: shifted[i])
                }
                if let last = shifted.last {
                    ctx.addLine(to: last)
                }
            }
            ctx.strokePath()

        case .mosaic(_, let points, let brushWidth, let style):
            guard !points.isEmpty else { return }
            let sourceImg = (style == .pixelate ? pixelatedImage : blurredImage) ?? pixelatedImage ?? blurredImage
            guard let texture = sourceImg else { return }

            let path = CGMutablePath()
            let shifted = points.map { CGPoint(x: $0.x - offset.x, y: $0.y - offset.y) }
            if shifted.count == 1 {
                let p = shifted[0]
                path.addEllipse(in: CGRect(
                    x: p.x - brushWidth * 0.5,
                    y: p.y - brushWidth * 0.5,
                    width: brushWidth,
                    height: brushWidth
                ))
            } else {
                path.move(to: shifted[0])
                for p in shifted.dropFirst() {
                    path.addLine(to: p)
                }
            }

            let stroked = shifted.count == 1
                ? path
                : path.copy(
                    strokingWithWidth: brushWidth,
                    lineCap: .round,
                    lineJoin: .round,
                    miterLimit: 4
                )
            ctx.addPath(stroked)
            ctx.clip()

            // Draw the full display texture in flipped context by temporarily un-flipping the draw rect.
            let destRect = CGRect(
                x: -offset.x,
                y: -offset.y,
                width: fullDisplaySize.width,
                height: fullDisplaySize.height
            )
            ctx.saveGState()
            ctx.translateBy(x: 0, y: destRect.minY + destRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(texture, in: destRect)
            ctx.restoreGState()

        case .text(_, let origin, let text, let color, let fontSize):
            guard !text.isEmpty else { return }
            let drawPoint = CGPoint(x: origin.x - offset.x, y: origin.y - offset.y)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2.0

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: color.nsColor,
                .shadow: shadow
            ]

            let nsContext = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            (text as NSString).draw(at: drawPoint, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .emoji(_, let center, let emoji, let size):
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size)
            ]
            let measured = (emoji as NSString).size(withAttributes: attrs)
            let drawPoint = CGPoint(
                x: center.x - offset.x - measured.width * 0.5,
                y: center.y - offset.y - measured.height * 0.5
            )
            let nsContext = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            (emoji as NSString).draw(at: drawPoint, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Tapered filled arrow matching WeChat's crisp signature arrow style.
    private static func drawWeChatArrow(
        in ctx: CGContext,
        from start: CGPoint,
        to end: CGPoint,
        color: CGColor,
        lineWidth: CGFloat
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux

        let headLength = min(length * 0.48, max(14, lineWidth * 4.2))
        let headHalfWidth = max(6.5, lineWidth * 2.1)
        let shaftTailHalfWidth = max(1.0, lineWidth * 0.28)
        let shaftHeadHalfWidth = max(2.2, lineWidth * 0.72)

        let headBase = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)
        let notch = CGPoint(x: end.x - ux * (headLength * 0.78), y: end.y - uy * (headLength * 0.78))

        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x + px * shaftTailHalfWidth, y: start.y + py * shaftTailHalfWidth))
        path.addLine(to: CGPoint(x: notch.x + px * shaftHeadHalfWidth, y: notch.y + py * shaftHeadHalfWidth))
        path.addLine(to: CGPoint(x: headBase.x + px * headHalfWidth, y: headBase.y + py * headHalfWidth))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: headBase.x - px * headHalfWidth, y: headBase.y - py * headHalfWidth))
        path.addLine(to: CGPoint(x: notch.x - px * shaftHeadHalfWidth, y: notch.y - py * shaftHeadHalfWidth))
        path.addLine(to: CGPoint(x: start.x - px * shaftTailHalfWidth, y: start.y - py * shaftTailHalfWidth))
        path.closeSubpath()

        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
    }

    /// Produces the final full-Retina composited CGImage for clipboard copy, file save, share, OCR, or Multimodal AI.
    static func compositeSelection(
        snapshot: DisplayCaptureSnapshot,
        selectionRect: CGRect,
        annotations: [AnnotationItem],
        pixelatedImage: CGImage?,
        blurredImage: CGImage?
    ) -> CGImage? {
        let clamped = selectionRect.standardized.intersection(
            CGRect(origin: .zero, size: snapshot.displaySizePoints)
        )
        guard clamped.width >= 1, clamped.height >= 1 else { return nil }

        guard let baseCrop = snapshot.croppedCGImage(for: clamped) else { return nil }
        if annotations.isEmpty {
            return baseCrop
        }

        let pixelW = baseCrop.width
        let pixelH = baseCrop.height
        let colorSpace = baseCrop.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!

        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return baseCrop
        }

        ctx.interpolationQuality = .high
        ctx.draw(baseCrop, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        // Flip into top-left point coordinates scaled to full Retina pixel resolution.
        let scaleX = CGFloat(pixelW) / clamped.width
        let scaleY = CGFloat(pixelH) / clamped.height
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: scaleX, y: -scaleY)

        // Draw mosaic/blur privacy strokes first so vector shapes/text always appear crisply on top.
        let mosaics = annotations.filter {
            if case .mosaic = $0 { return true }
            return false
        }
        let vectors = annotations.filter {
            if case .mosaic = $0 { return false }
            return true
        }

        for item in mosaics + vectors {
            draw(
                annotation: item,
                in: ctx,
                offset: clamped.origin,
                pixelatedImage: pixelatedImage,
                blurredImage: blurredImage,
                fullDisplaySize: snapshot.displaySizePoints
            )
        }

        return ctx.makeImage() ?? baseCrop
    }

    /// Encodes a CGImage to PNG Data.
    static func pngData(from cgImage: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    /// Downscales large Retina crops before base64 upload to Multimodal AI APIs to keep latency fast & token cost low.
    static func jpegDataForAI(from cgImage: CGImage, maxDimension: Int = 1600, compressionQuality: CGFloat = 0.86) -> Data? {
        let w = cgImage.width
        let h = cgImage.height
        let longest = max(w, h)
        let targetImage: CGImage

        if longest > maxDimension, maxDimension > 0 {
            let ratio = CGFloat(maxDimension) / CGFloat(longest)
            let newW = max(1, Int(round(CGFloat(w) * ratio)))
            let newH = max(1, Int(round(CGFloat(h) * ratio)))
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            if let ctx = CGContext(
                data: nil,
                width: newW,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
                targetImage = ctx.makeImage() ?? cgImage
            } else {
                targetImage = cgImage
            }
        } else {
            targetImage = cgImage
        }

        let rep = NSBitmapImageRep(cgImage: targetImage)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}
