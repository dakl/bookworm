import AppKit
import Testing

@testable import Glowworm

@Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
func printIsReadableOnTheDesk(name: NSAppearance.Name) throws {
    try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
        // Not underPage: only PDF pages lie on it. In the dark the bar has its colour, and is checked here.
        for desk in [Desk.top, Desk.bar, Desk.row] {
            #expect(contrast(Desk.text, desk) >= 7)
            #expect(contrast(Desk.secondary, desk) >= 4.5)
        }
        for desk in [Desk.top, Desk.bar] {
            #expect(contrast(Desk.accent, blend(Desk.track, over: desk)) >= 3)
        }
    }
}

/// The WCAG contrast of two colours, as they are now.
private func contrast(_ one: NSColor, _ other: NSColor) -> Double {
    let light = [blend(one, over: other), other].map { color -> Double in
        let rgb = color.usingColorSpace(.sRGB)!
        let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
            $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }.sorted()
    return (light[1] + 0.05) / (light[0] + 0.05)
}

/// The system's labels and fills are see-through.
private func blend(_ color: NSColor, over desk: NSColor) -> NSColor {
    let color = color.usingColorSpace(.sRGB)!
    let alpha = color.alphaComponent
    return desk.usingColorSpace(.sRGB)!.blended(withFraction: alpha, of: color.withAlphaComponent(1))!
}
