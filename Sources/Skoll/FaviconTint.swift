import AppKit
import SwiftUI

/// Over a Grain Gradient, site icons are drawn in one ink: a dark tint of the gradient's colour in
/// light mode, a light one in dark mode, with some of their own colour let through. Other backgrounds
/// keep the icons as they are.
nonisolated enum FaviconTint {
    /// Settings ▸ Appearance ▸ Favicon Tint.
    enum Level: String, CaseIterable {
        case off, slightly, full

        static let key = "settings.faviconTint"

        var title: String {
            switch self {
            case .off: "Off"
            case .slightly: "Slightly"
            case .full: "Full"
            }
        }
        /// From 0 (the icons' own colours) to 1 (only the ink).
        var strength: Double {
            switch self {
            case .off: 0
            case .slightly: 0.25
            case .full: 1
            }
        }
    }

    /// An icon taken apart: `shape` is the stencil the ink is poured through, `color` the colourful
    /// parts of that shape in the icon's own colours, to lay over it.
    struct Layers<Image> {
        let shape: Image
        let color: Image
    }

    /// The gradient's overall colour, as dark (or light) as it takes to read well on it.
    static func ink(for palette: GrainGradients.Palette, dark: Bool) -> NSColor {
        var a = 0.0, b = 0.0
        for hex in [palette.base] + palette.colors {
            let lab = oklab(hex)
            a += lab.a
            b += lab.b
        }
        let hue = atan2(b, a)
        let (lightness, chroma) = dark ? (0.86, 0.065) : (0.36, 0.075)
        return color(lightness, chroma * cos(hue), chroma * sin(hue))
    }

    private static func oklab(_ hex: UInt32) -> (a: Double, b: Double) {
        let rgb = [16, 8, 0].map { shift -> Double in
            let v = Double((hex >> UInt32(shift)) & 0xFF) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let l = cbrt(0.4122214708 * rgb[0] + 0.5363325363 * rgb[1] + 0.0514459929 * rgb[2])
        let m = cbrt(0.2119034982 * rgb[0] + 0.6806995451 * rgb[1] + 0.1073969566 * rgb[2])
        let s = cbrt(0.0883024619 * rgb[0] + 0.2817188376 * rgb[1] + 0.6299787005 * rgb[2])
        return (1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    private static func color(_ lightness: Double, _ a: Double, _ b: Double) -> NSColor {
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        func encode(_ v: Double) -> Double {
            let v = min(max(v, 0), 1)
            return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return NSColor(srgbRed: encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                       green: encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                       blue: encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha: 1)
    }

    /// Pixels per side of a stencil: an icon's 16 pt with room to spare on a Retina screen.
    private static let side = 64

    /// The icon as a stencil to pour the ink through. Filling in its outline would make a blank tile of
    /// every icon with a background, so white and pale parts are left open and the rest filled:
    /// a red tile with a white arrow becomes an ink tile with the arrow cut out.
    static func layers(of image: CGImage) -> Layers<CGImage>? {
        let count = side * side
        var pixels = [UInt8](repeating: 0, count: count * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            let scale = Double(side) / Double(max(image.width, image.height))
            let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
            context.draw(image, in: CGRect(x: (Double(side) - size.width) / 2, y: (Double(side) - size.height) / 2,
                                           width: size.width, height: size.height))
            return true
        }
        guard drawn else { return nil }

        // How far each pixel is from white (0) to black (1). Counting the weakest channel as well as
        // the brightness keeps strong but bright colours, like yellow, well away from white.
        var depth = [Double](repeating: 0, count: count)
        var histogram = [Double](repeating: 0, count: 101)
        var total = 0.0
        for i in 0..<count {
            let alpha = Double(pixels[i * 4 + 3])
            guard alpha > 0 else { continue }
            let r = min(Double(pixels[i * 4]) / alpha, 1), g = min(Double(pixels[i * 4 + 1]) / alpha, 1),
                b = min(Double(pixels[i * 4 + 2]) / alpha, 1)
            depth[i] = 1 - (min(r, g, b) + 0.2126 * r + 0.7152 * g + 0.0722 * b) / 2
            histogram[Int(depth[i] * 100)] += alpha
            total += alpha
        }
        guard total > 0 else { return nil }
        func level(_ share: Double) -> Double {
            var sum = 0.0
            for (step, weight) in histogram.enumerated() {
                sum += weight
                if sum >= total * share { return Double(step) / 100 }
            }
            return 1
        }
        // The darkest parts get full ink, others less the paler they are than those. Colours of much the
        // same depth (Google's four) all stay; an icon that's white all over is filled in whole.
        let darkest = level(0.97)
        var cover = depth.map { min(max(1 - (darkest - $0) * 1.7, 0), 1) }
        let filled = (0..<count).reduce(0.0) { $0 + cover[$1] * Double(pixels[$1 * 4 + 3]) } / total
        // A pale shape with a small dark detail: the shape is the icon. (On a pale tile, it's the detail.)
        if filled < 0.1, total < 0.6 * 255 * Double(count) { cover = cover.map { 1 - $0 } }

        var shape = pixels
        for i in 0..<count {
            let rgb = pixels[(i * 4)..<(i * 4 + 3)]
            let alpha = Double(pixels[i * 4 + 3])
            // Black, gray and white aren't colours that tell icons apart, and black would only dull
            // the light ink of dark mode: those parts stay pure ink.
            let saturation = alpha > 0 ? Double(rgb.max()! - rgb.min()!) / alpha : 0
            let colorful = cover[i] * min(saturation * 2, 1)
            for channel in 0..<4 {
                shape[i * 4 + channel] = channel == 3 ? UInt8((cover[i] * alpha).rounded()) : 0
                pixels[i * 4 + channel] = UInt8((colorful * Double(pixels[i * 4 + channel])).rounded())
            }
        }
        guard let shape = picture(shape), let color = picture(pixels) else { return nil }
        return Layers(shape: shape, color: color)
    }

    private static func picture(_ pixels: [UInt8]) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private final class Made {
        let layers: Layers<NSImage>
        init(_ layers: Layers<NSImage>) { self.layers = layers }
    }
    /// Layers already made, for as long as their icon is around.
    @MainActor private static let made = NSMapTable<NSImage, Made>.weakToStrongObjects()

    @MainActor static func layers(of icon: NSImage) -> Layers<NSImage>? {
        if let made = made.object(forKey: icon) { return made.layers }
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let drawn = layers(of: source) else { return nil }
        let size = NSSize(width: side / 4, height: side / 4)
        let layers = Layers(shape: NSImage(cgImage: drawn.shape, size: size), color: NSImage(cgImage: drawn.color, size: size))
        made.setObject(Made(layers), forKey: icon)
        return layers
    }
}

/// A site's icon in the sidebar: in the window's ink over a gradient, otherwise as the site made it.
struct SiteIcon: View {
    @Environment(WindowState.self) private var state
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(FaviconTint.Level.key) private var level = FaviconTint.Level.slightly
    let image: NSImage
    private var strength: Double { level.strength }

    var body: some View {
        Group {
            if level == .slightly, colorScheme == .dark, let ink = state.iconInk {
                // The whole icon under a veil of ink: cut out, a deep blue tile's white letters
                // would be as dark as the tile.
                ZStack {
                    picture(image)
                    picture(image, .template).foregroundStyle(Color(nsColor: ink)).opacity(strength)
                }
            } else if level != .off, let ink = state.iconInk, let layers = FaviconTint.layers(of: image) {
                ZStack {
                    picture(layers.shape, .template).foregroundStyle(Color(nsColor: ink))
                    picture(layers.color).opacity(1 - strength)
                    // A weak tint keeps a hint of the whole icon, pale parts included.
                    if strength < 0.4 { picture(image).opacity(1 - strength / 0.4) }
                }
            } else {
                picture(image)
            }
        }
        .clipShape(.rect(cornerRadius: 3, style: .continuous))
    }

    private func picture(_ image: NSImage, _ mode: Image.TemplateRenderingMode = .original) -> some View {
        Image(nsImage: image)
            .renderingMode(mode)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
    }
}

/// The colour of the symbols that stand in for a site icon (Skoll's own pages, a site without one).
private struct SiteSymbolStyle: ViewModifier {
    @Environment(WindowState.self) private var state
    @AppStorage(FaviconTint.Level.key) private var level = FaviconTint.Level.slightly

    func body(content: Content) -> some View {
        if level != .off, let ink = state.iconInk {
            content.foregroundStyle(Color(nsColor: ink))
        } else {
            content.foregroundStyle(.secondary)
        }
    }
}

extension View {
    func siteSymbolStyle() -> some View { modifier(SiteSymbolStyle()) }
}
