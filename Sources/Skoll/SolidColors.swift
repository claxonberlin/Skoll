import Foundation

/// The "Solid Colour" New Tab backgrounds: per appearance two neutrals and four tints, in the same
/// order for light and dark.
nonisolated enum SolidColors {
    nonisolated struct Option: Sendable {
        let name: String
        let color: UInt32
    }

    static let light: [Option] = [
        Option(name: "White", color: 0xFFFFFF),
        Option(name: "Off-White", color: 0xF5F5F3),
        Option(name: "Blue", color: 0xE3EDF8),
        Option(name: "Green", color: 0xE3F1E6),
        Option(name: "Rose", color: 0xF8E5E8),
        Option(name: "Sand", color: 0xF5ECDC),
    ]

    static let dark: [Option] = [
        Option(name: "Black", color: 0x000000),
        Option(name: "Off-Black", color: 0x161618),
        Option(name: "Blue", color: 0x14202F),
        Option(name: "Green", color: 0x14251B),
        Option(name: "Rose", color: 0x2C171C),
        Option(name: "Sand", color: 0x282115),
    ]
}
