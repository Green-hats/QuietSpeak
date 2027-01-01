import AppKit

enum QuietSpeakIcon {
    static func draw(in bounds: NSRect, color: NSColor, activeBars: Bool = false) {
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
        }
        color.setStroke()
        color.setFill()
        let outline = NSBezierPath(
            roundedRect: NSRect(
                x: bounds.minX + bounds.width * 0.08, y: bounds.minY + bounds.height * 0.18,
                width: bounds.width * 0.76, height: bounds.height * 0.76),
            xRadius: bounds.width * 0.22, yRadius: bounds.height * 0.22)
        outline.lineWidth = bounds.width * 0.075
        outline.stroke()
        let tail = NSBezierPath()
        tail.move(to: point(0.65, 0.24))
        tail.line(to: point(0.90, 0.06))
        tail.lineWidth = bounds.width * 0.075
        tail.lineCapStyle = .round
        tail.stroke()
        let heights: [CGFloat] = activeBars ? [0.36, 0.50, 0.40] : [0.24, 0.42, 0.30]
        let barWidth: CGFloat = activeBars ? 0.085 : 0.065
        for (index, height) in heights.enumerated() {
            NSBezierPath(
                roundedRect: NSRect(
                    x: bounds.minX + (0.27 + CGFloat(index) * 0.16) * bounds.width,
                    y: bounds.minY + (0.56 - height / 2) * bounds.height,
                    width: bounds.width * barWidth, height: bounds.height * height),
                xRadius: bounds.width * (barWidth / 2), yRadius: bounds.width * (barWidth / 2)
            ).fill()
        }
    }

    static let template = image(size: 18)
    static let homepage = image(size: 56)
    static let menuBarArmed = menuBarVariant(speaking: false, deafened: false, micEnabled: true)
    static let menuBarSpeaking = menuBarVariant(speaking: true, deafened: false, micEnabled: true)
    static let menuBarDeafened = menuBarVariant(speaking: false, deafened: true, micEnabled: false)

    static func menuBar(speaking: Bool, deafened: Bool, micEnabled: Bool) -> NSImage {
        if deafened { return menuBarDeafened }
        if speaking { return menuBarSpeaking }
        if micEnabled { return menuBarArmed }
        return template
    }

    private static func image(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(in: rect.insetBy(dx: size / 18, dy: size / 18), color: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "轻语"
        return image
    }

    private static func menuBarVariant(speaking: Bool, deafened: Bool, micEnabled: Bool) -> NSImage
    {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 1, dy: 1)
            draw(in: inset, color: .black, activeBars: speaking)
            if deafened {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: rect.minX + 2.5, y: rect.maxY - 2.5))
                slash.line(to: NSPoint(x: rect.maxX - 2.5, y: rect.minY + 2.5))
                slash.lineWidth = 1.6
                slash.lineCapStyle = .round
                NSColor.black.setStroke()
                slash.stroke()
            } else if speaking || micEnabled {
                let dotSize: CGFloat = speaking ? 4.4 : 3.2
                let dotRect = NSRect(
                    x: rect.maxX - dotSize - 0.5, y: rect.maxY - dotSize - 0.5,
                    width: dotSize, height: dotSize)
                NSColor.black.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "轻语"
        return image
    }
}
