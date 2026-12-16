import AppKit
import Foundation

/// Active annotation tool in the screenshot toolbar.
enum AnnotationTool: Equatable, Sendable {
    case none
    case rectangle
    case ellipse
    case arrow
    case pen
    case text
    case mosaic
    case emoji
}

/// Mosaic / privacy blur rendering style.
enum MosaicStyle: String, CaseIterable, Identifiable, Sendable {
    case pixelate
    case blur

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pixelate: return "马赛克"
        case .blur: return "高斯模糊"
        }
    }
}

/// Curated WeChat-style annotation color palette.
struct AnnotationColor: Equatable, Identifiable, Sendable {
    let id: String
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    static let palette: [AnnotationColor] = [
        AnnotationColor(id: "red", red: 0.96, green: 0.25, blue: 0.24),
        AnnotationColor(id: "orange", red: 0.98, green: 0.58, blue: 0.14),
        AnnotationColor(id: "yellow", red: 0.98, green: 0.82, blue: 0.14),
        AnnotationColor(id: "green", red: 0.08, green: 0.78, blue: 0.36),
        AnnotationColor(id: "blue", red: 0.14, green: 0.54, blue: 0.98),
        AnnotationColor(id: "purple", red: 0.65, green: 0.34, blue: 0.96),
        AnnotationColor(id: "white", red: 1.0, green: 1.0, blue: 1.0),
        AnnotationColor(id: "black", red: 0.12, green: 0.12, blue: 0.14)
    ]

    static let defaultRed = palette[0]
}

/// Three clean stroke width tiers (small / medium / large) matching WeChat Screenshot.
enum StrokeWeight: Int, CaseIterable, Identifiable, Sendable {
    case thin = 0
    case medium = 1
    case thick = 2

    var id: Int { rawValue }

    var lineWidth: CGFloat {
        switch self {
        case .thin: return 2.5
        case .medium: return 4.5
        case .thick: return 7.5
        }
    }

    var mosaicBrushWidth: CGFloat {
        switch self {
        case .thin: return 14
        case .medium: return 24
        case .thick: return 38
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .thin: return 15
        case .medium: return 20
        case .thick: return 28
        }
    }

    var emojiSize: CGFloat {
        switch self {
        case .thin: return 32
        case .medium: return 44
        case .thick: return 60
        }
    }

    var dotDiameter: CGFloat {
        switch self {
        case .thin: return 6
        case .medium: return 10
        case .thick: return 14
        }
    }
}

/// Quick emoji sticker catalog for WeChat-style emoji stamping.
enum EmojiStickerCatalog {
    static let items: [String] = [
        "😀", "😂", "🥳", "😍", "🤔", "😎",
        "👍", "👏", "🔥", "✨", "❤️", "💯",
        "✅", "❌", "⚠️", "❗️", "❓", "💡",
        "👀", "🎯", "🚀", "📌", "🎉", "🙏"
    ]
}

/// Vector/brush annotation stored in display-local top-left point coordinates.
enum AnnotationItem: Equatable, Sendable {
    case rectangle(id: UUID, rect: CGRect, color: AnnotationColor, lineWidth: CGFloat)
    case ellipse(id: UUID, rect: CGRect, color: AnnotationColor, lineWidth: CGFloat)
    case arrow(id: UUID, start: CGPoint, end: CGPoint, color: AnnotationColor, lineWidth: CGFloat)
    case pen(id: UUID, points: [CGPoint], color: AnnotationColor, lineWidth: CGFloat)
    case text(id: UUID, origin: CGPoint, text: String, color: AnnotationColor, fontSize: CGFloat)
    case mosaic(id: UUID, points: [CGPoint], brushWidth: CGFloat, style: MosaicStyle)
    case emoji(id: UUID, center: CGPoint, emoji: String, size: CGFloat)

    var id: UUID {
        switch self {
        case .rectangle(let id, _, _, _),
             .ellipse(let id, _, _, _),
             .arrow(let id, _, _, _, _),
             .pen(let id, _, _, _),
             .text(let id, _, _, _, _),
             .mosaic(let id, _, _, _),
             .emoji(let id, _, _, _):
            return id
        }
    }

    /// Approximate bounding rect in display-local top-left coordinates for hit-testing / dragging.
    var boundingRect: CGRect {
        switch self {
        case .rectangle(_, let rect, _, let lw), .ellipse(_, let rect, _, let lw):
            return rect.standardized.insetBy(dx: -max(8, lw), dy: -max(8, lw))
        case .arrow(_, let start, let end, _, let lw):
            let minX = min(start.x, end.x)
            let minY = min(start.y, end.y)
            let maxX = max(start.x, end.x)
            let maxY = max(start.y, end.y)
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .insetBy(dx: -max(12, lw * 2), dy: -max(12, lw * 2))
        case .pen(_, let points, _, let lw):
            return Self.bounds(of: points).insetBy(dx: -max(8, lw), dy: -max(8, lw))
        case .mosaic(_, let points, let bw, _):
            return Self.bounds(of: points).insetBy(dx: -bw * 0.5, dy: -bw * 0.5)
        case .text(_, let origin, let text, _, let fontSize):
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            ]
            let measured = (text as NSString).boundingRect(
                with: NSSize(width: 900, height: 900),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            return CGRect(
                x: origin.x - 4,
                y: origin.y - 4,
                width: max(24, ceil(measured.width) + 12),
                height: max(fontSize + 8, ceil(measured.height) + 8)
            )
        case .emoji(_, let center, _, let size):
            return CGRect(x: center.x - size * 0.6, y: center.y - size * 0.6, width: size * 1.2, height: size * 1.2)
        }
    }

    func translated(by delta: CGPoint) -> AnnotationItem {
        switch self {
        case .rectangle(let id, let rect, let color, let lw):
            return .rectangle(id: id, rect: rect.offsetBy(dx: delta.x, dy: delta.y), color: color, lineWidth: lw)
        case .ellipse(let id, let rect, let color, let lw):
            return .ellipse(id: id, rect: rect.offsetBy(dx: delta.x, dy: delta.y), color: color, lineWidth: lw)
        case .arrow(let id, let start, let end, let color, let lw):
            return .arrow(
                id: id,
                start: CGPoint(x: start.x + delta.x, y: start.y + delta.y),
                end: CGPoint(x: end.x + delta.x, y: end.y + delta.y),
                color: color,
                lineWidth: lw
            )
        case .pen(let id, let points, let color, let lw):
            return .pen(
                id: id,
                points: points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) },
                color: color,
                lineWidth: lw
            )
        case .text(let id, let origin, let text, let color, let fontSize):
            return .text(
                id: id,
                origin: CGPoint(x: origin.x + delta.x, y: origin.y + delta.y),
                text: text,
                color: color,
                fontSize: fontSize
            )
        case .mosaic(let id, let points, let bw, let style):
            return .mosaic(
                id: id,
                points: points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) },
                brushWidth: bw,
                style: style
            )
        case .emoji(let id, let center, let emoji, let size):
            return .emoji(
                id: id,
                center: CGPoint(x: center.x + delta.x, y: center.y + delta.y),
                emoji: emoji,
                size: size
            )
        }
    }

    func hitTest(point: CGPoint) -> Bool {
        switch self {
        case .rectangle(_, let rect, _, let lw):
            let r = rect.standardized
            let tol = max(10, lw + 4)
            let outer = r.insetBy(dx: -tol, dy: -tol)
            let inner = r.insetBy(dx: tol, dy: tol)
            return outer.contains(point) && (!inner.contains(point) || inner.isNull || inner.isEmpty)
        case .ellipse(_, let rect, _, let lw):
            let r = rect.standardized
            let rx = max(1, r.width / 2)
            let ry = max(1, r.height / 2)
            let cx = r.midX
            let cy = r.midY
            let norm = pow((point.x - cx) / rx, 2) + pow((point.y - cy) / ry, 2)
            let tol = max(0.22, (lw + 8) / max(1, min(rx, ry)))
            return abs(sqrt(norm) - 1.0) <= tol
        case .arrow(_, let start, let end, _, let lw):
            return Self.distanceFromPoint(point, toSegmentA: start, segmentB: end) <= max(12, lw * 2)
        case .pen(_, let points, _, let lw):
            guard points.count >= 2 else { return false }
            let tol = max(10, lw + 4)
            for i in 0..<(points.count - 1) {
                if Self.distanceFromPoint(point, toSegmentA: points[i], segmentB: points[i + 1]) <= tol {
                    return true
                }
            }
            return false
        case .mosaic:
            return false // Mosaic strokes are painted into the privacy layer rather than dragged
        case .text, .emoji:
            return boundingRect.contains(point)
        }
    }

    private static func bounds(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentA a: CGPoint, segmentB b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 0.001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}
