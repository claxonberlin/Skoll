import AppKit
import Foundation

/// The "Grain Gradients" New Tab backgrounds: twelve light and twelve dark mesh-like gradients,
/// drawn here (no downloads) as soft colour fields pulled through a domain warp. The film grain
/// isn't baked in: Skoll lays it over the picture at the screen's own resolution (see BackdropView).
nonisolated enum GrainGradients {
    nonisolated struct Palette: Sendable {
        let name: String
        let base: UInt32
        let colors: [UInt32]
    }

    static let light: [Palette] = [
        Palette(name: "Peach Dawn", base: 0xF6E3D6, colors: [0xF9B9A0, 0xF7D9A8, 0xE9C6E6, 0xC9DDF5, 0xFBEDE4]),
        Palette(name: "Seafoam", base: 0xDFF1EC, colors: [0xA8E0D2, 0xCDE7B9, 0xB7D3F0, 0xF2F0D8, 0x9FD6E0]),
        Palette(name: "Lavender Haze", base: 0xE9E3F6, colors: [0xC7B8F0, 0xF2C6DE, 0xB9D4F7, 0xF6E9D7, 0xDCCBF7]),
        Palette(name: "Citrus", base: 0xFBF1D3, colors: [0xF8D98A, 0xF5B98D, 0xD7EBA4, 0xFFF6E5, 0xF9C97A]),
        Palette(name: "Glacier", base: 0xE4EEF7, colors: [0xA9CBEE, 0xC8E8F2, 0xD9D5F4, 0xF4F8FB, 0x9FC2E8]),
        Palette(name: "Rose Quartz", base: 0xF7E2E6, colors: [0xF1B5C4, 0xF5D1BE, 0xDCC8EE, 0xFBEFF1, 0xEBA7BA]),
        Palette(name: "Sage", base: 0xE7EDDF, colors: [0xBFD3AE, 0xE4DDBC, 0xA9CFC2, 0xF3F1E6, 0xCFDDB0]),
        Palette(name: "Sherbet", base: 0xFCE7DA, colors: [0xFFB8A6, 0xFFE0A3, 0xB8E6D8, 0xF8C8E3, 0xFFD0B8]),
        Palette(name: "Lilac Sky", base: 0xECE7FA, colors: [0xB9C6F5, 0xE2BEEA, 0xF7D7C6, 0xCFE9F3, 0xC9B8F2]),
        Palette(name: "Sand Dune", base: 0xF3E9DA, colors: [0xE8C9A4, 0xF1DDBF, 0xD8B7A8, 0xEFE5CF, 0xE3BC94]),
        Palette(name: "Mint Cream", base: 0xE5F6EF, colors: [0xB5EBD4, 0xD3F0B8, 0xBFE0F5, 0xF7F3DC, 0x9EE2CB]),
        Palette(name: "Apricot Sky", base: 0xF4ECE1, colors: [0xF7C59F, 0xA8D0F0, 0xF3E2B3, 0xE7C6DB, 0xF5B48C]),
    ]

    static let dark: [Palette] = [
        Palette(name: "Midnight Aurora", base: 0x0C1424, colors: [0x134E5E, 0x1F7A6B, 0x2B2F77, 0x4A1E5C, 0x0A2238]),
        Palette(name: "Ember", base: 0x1A0E10, colors: [0x6B1E1E, 0x8A3B12, 0x3A1530, 0x24131F, 0x5A2410]),
        Palette(name: "Deep Ocean", base: 0x07141F, colors: [0x0E3A5A, 0x0B5563, 0x1B2850, 0x07263A, 0x125069]),
        Palette(name: "Velvet Plum", base: 0x160C1C, colors: [0x4B1D52, 0x6E2148, 0x2A1C5C, 0x1E0F2A, 0x5A1F45]),
        Palette(name: "Forest Night", base: 0x0B1510, colors: [0x1D4A33, 0x2F5D2A, 0x10362F, 0x3E4A1C, 0x0E2A1E]),
        Palette(name: "Nebula", base: 0x0E0B1F, colors: [0x3B1F73, 0x7A2E6E, 0x1E3C80, 0x12324F, 0x2A1458]),
        Palette(name: "Ink & Copper", base: 0x111214, colors: [0x5A3519, 0x2A3B4D, 0x3D2A1E, 0x1C2630, 0x6A3E1C]),
        Palette(name: "Twilight", base: 0x12122A, colors: [0x3C2D6B, 0x74355F, 0x1D4D73, 0x2A1840, 0x4E2A6A]),
        Palette(name: "Moss & Gold", base: 0x121309, colors: [0x4A4316, 0x23402B, 0x5A3A14, 0x1E2A18, 0x3A4A1A]),
        Palette(name: "Abyss Teal", base: 0x061716, colors: [0x0F4D4A, 0x135E5A, 0x183A57, 0x0A2A2E, 0x0C3F44]),
        Palette(name: "Garnet", base: 0x160A0E, colors: [0x5E1530, 0x3A0F3E, 0x6A2A1A, 0x20101A, 0x4C1028]),
        Palette(name: "Slate Dusk", base: 0x111419, colors: [0x2E3A55, 0x4D3555, 0x2A4A4E, 0x1B2230, 0x3A3050]),
    ]

    nonisolated static var count: Int { 12 }

    /// Bump when the drawing changes, so cached renders are redrawn.
    nonisolated static let version = 1

    nonisolated static func fileName(dark: Bool, index: Int) -> String {
        "\(dark ? "dark" : "light")-\(String(format: "%02d", index + 1))-v\(version).png"
    }

    /// Draws one gradient as a PNG. It's smooth, so a modest size scales up without visible loss.
    @concurrent
    nonisolated static func render(dark: Bool, index: Int, width: Int = 1280, height: Int = 800) async -> Data? {
        let palette = (dark ? Self.dark : Self.light)[index]
        var seed = UInt64(index * 7_919 + (dark ? 104_729 : 15_485_863))
        func rand() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        // Work in linear light so blends stay clean rather than going muddy.
        func linear(_ hex: UInt32) -> SIMD3<Double> {
            let c = SIMD3(Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF)) / 255
            return SIMD3(c.x <= 0.04045 ? c.x / 12.92 : pow((c.x + 0.055) / 1.055, 2.4),
                         c.y <= 0.04045 ? c.y / 12.92 : pow((c.y + 0.055) / 1.055, 2.4),
                         c.z <= 0.04045 ? c.z / 12.92 : pow((c.z + 0.055) / 1.055, 2.4))
        }
        func encode(_ v: Double) -> Double {
            let v = min(max(v, 0), 1)
            return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        }

        struct Point { let x, y, sigma: Double; let color: SIMD3<Double> }
        let base = linear(palette.base)
        let points = palette.colors.map { hex in
            Point(x: rand() * 1.3 - 0.15, y: rand() * 1.3 - 0.15, sigma: 0.16 + rand() * 0.2, color: linear(hex))
        }
        // Two layers of sine warp turn round blobs into folds and ribbons.
        let warp = (0..<8).map { _ in rand() }
        let aspect = Double(width) / Double(height)

        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for py in 0..<height {
            for px in 0..<width {
                var x = Double(px) / Double(width) * aspect, y = Double(py) / Double(height)
                let x1 = x + 0.16 * sin(y * (2.2 + warp[0] * 2.5) + warp[1] * 6.28)
                let y1 = y + 0.16 * sin(x * (1.8 + warp[2] * 2.5) + warp[3] * 6.28)
                x = x1 + 0.08 * sin((x1 + y1) * (3 + warp[4] * 3) + warp[5] * 6.28)
                y = y1 + 0.08 * sin((x1 - y1) * (3 + warp[6] * 3) + warp[7] * 6.28)
                var sum = base * 0.12, weight = 0.12
                for point in points {
                    let dx = x - point.x * aspect, dy = y - point.y
                    let w = exp(-(dx * dx + dy * dy) / (2 * point.sigma * point.sigma))
                    sum += point.color * w
                    weight += w
                }
                let c = sum / weight
                // A whisper of dither against 8-bit banding (the grain on top hides the rest).
                let i = (py * width + px) * 4
                pixels[i] = UInt8(min(255, max(0, (encode(c.x) * 255 + rand() - 0.5).rounded())))
                pixels[i + 1] = UInt8(min(255, max(0, (encode(c.y) * 255 + rand() - 0.5).rounded())))
                pixels[i + 2] = UInt8(min(255, max(0, (encode(c.z) * 255 + rand() - 0.5).rounded())))
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Film grain: mid-grey luminance noise, laid over the picture with an overlay blend.
    /// Drawn one noise grain per device pixel, so it stays crisp at any window size.
    /// Millions of pixels: call it off the main thread (see `grain(atLeast:)`).
    @concurrent
    nonisolated static func grain(width: Int, height: Int) async -> CGImage? {
        let count = width * height
        var bytes = [UInt8](repeating: 0, count: count * 2)
        // Fold uniform noise towards the middle (roughly bell-shaped), like real grain: the average of two.
        var gray = [UInt8](repeating: 128, count: count)
        bytes.withUnsafeMutableBufferPointer { random in
            arc4random_buf(random.baseAddress!, random.count)
            gray.withUnsafeMutableBufferPointer { out in
                for i in 0..<count {
                    out[i] = UInt8((UInt16(random[2 &* i]) &+ UInt16(random[2 &* i &+ 1])) >> 1)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(gray) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// One grain image shared by every window, made once (in the background) as big as needed.
    @MainActor private static var sharedGrain: (image: CGImage, size: CGSize)?
    @MainActor private static var makingGrain: Task<CGImage?, Never>?

    /// The shared grain if it covers `size` (device pixels); otherwise nil, and `ready` runs once
    /// a big enough one has been made.
    @MainActor static func grain(atLeast size: CGSize, ready: @escaping @MainActor (CGImage) -> Void) -> CGImage? {
        if let shared = sharedGrain, shared.size.width >= size.width, shared.size.height >= size.height {
            return shared.image
        }
        let previous = makingGrain
        let target = CGSize(width: max(size.width, sharedGrain?.size.width ?? 0),
                            height: max(size.height, sharedGrain?.size.height ?? 0))
        let task = Task { @MainActor () -> CGImage? in
            _ = await previous?.value
            if let shared = sharedGrain, shared.size.width >= target.width, shared.size.height >= target.height {
                return shared.image
            }
            guard let image = await grain(width: Int(target.width), height: Int(target.height)) else { return nil }
            sharedGrain = (image, target)
            return image
        }
        makingGrain = task
        Task { @MainActor in if let image = await task.value { ready(image) } }
        return nil
    }

    /// Makes the grain for the largest screen ahead of time, so the first New Tab doesn't wait for it.
    @MainActor static func prepareGrain() {
        let size = NSScreen.screens.reduce(CGSize.zero) { size, screen in
            CGSize(width: max(size.width, screen.frame.width * screen.backingScaleFactor),
                   height: max(size.height, screen.frame.height * screen.backingScaleFactor))
        }
        guard size != .zero else { return }
        _ = grain(atLeast: size) { _ in }
    }
}
