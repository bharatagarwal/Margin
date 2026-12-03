import SwiftUI
import UIKit

private enum AmbienceTextures {
    private static var cache: [Bool: UIImage] = [:]
    private static let lock = NSLock()

    /// A seamless-by-construction noise tile (random per-pixel, so no seams).
    /// Light: warm brown specks of varying alpha, meant for normal blending.
    /// Dark: faint cool-grey specks.
    static func grain(dark: Bool) -> UIImage {
        lock.lock(); defer { lock.unlock() }
        if let img = cache[dark] { return img }
        let px = 256
        var data = [UInt8](repeating: 0, count: px * px * 4)
        var seed: UInt64 = dark ? 0x9E3779B97F4A7C15 : 0xD1B54A32D192ED03
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
        }
        // Premultiplied RGBA.
        func put(_ i: Int, r: Double, g: Double, b: Double, a: Double) {
            data[i] = UInt8(max(0, min(255, r * a * 255)))
            data[i + 1] = UInt8(max(0, min(255, g * a * 255)))
            data[i + 2] = UInt8(max(0, min(255, b * a * 255)))
            data[i + 3] = UInt8(max(0, min(255, a * 255)))
        }
        for y in 0..<px {
            for x in 0..<px {
                let i = (y * px + x) * 4
                let n = next()
                if dark {
                    let a = n > 0.55 ? (n - 0.55) * 0.075 : 0
                    put(i, r: 0.78, g: 0.84, b: 0.95, a: a)
                } else {
                    let a = n * n * 0.085
                    put(i, r: 0.36, g: 0.27, b: 0.18, a: a)
                }
            }
        }
        if !dark {
            for _ in 0..<110 {
                var x = Int(next() * Double(px)), y = Int(next() * Double(px))
                let len = 3 + Int(next() * 7)
                let dy = next() < 0.5 ? 0 : (next() < 0.5 ? 1 : -1)
                for _ in 0..<len {
                    x = (x + 1) % px; y = (y + dy + px) % px
                    put((y * px + x) * 4, r: 0.40, g: 0.30, b: 0.20, a: 0.045)
                }
            }
        }
        let provider = CGDataProvider(data: Data(data) as CFData)!
        let cg = CGImage(width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: px * 4,
                         space: CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let img = UIImage(cgImage: cg, scale: 2, orientation: .up)
        cache[dark] = img
        return img
    }
}

struct PaperTextureOverlay: View {
    let theme: ReaderTheme
    @ObservedObject private var conditions = DeviceConditions.shared

    var body: some View {
        if conditions.prefersReducedResources {
            Color.clear.allowsHitTesting(false)
        } else {
            content
        }
    }

    private var content: some View {
        ZStack {
            Image(uiImage: AmbienceTextures.grain(dark: theme.isDark))
                .resizable(resizingMode: .tile)
                .opacity(theme.isDark ? 0.9 : 1)
            EllipticalGradient(
                stops: theme.isDark
                    ? [.init(color: .clear, location: 0.0),
                       .init(color: .clear, location: 0.72),
                       .init(color: Color(red: 0.0, green: 0.0, blue: 0.0).opacity(0.10), location: 1.0)]
                    : [.init(color: .clear, location: 0.0),
                       .init(color: .clear, location: 0.70),
                       .init(color: Color(red: 0.45, green: 0.30, blue: 0.14).opacity(0.075), location: 1.0)],
                center: .center)
        }
        .drawingGroup()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ReadingLampOverlay: View {
    let intensity: Double
    @ObservedObject private var conditions = DeviceConditions.shared

    var body: some View {
        if conditions.prefersReducedResources {
            Color.clear.allowsHitTesting(false)
        } else {
            content
        }
    }

    @ViewBuilder private var content: some View {
        let i = max(0, min(1, intensity))
        ZStack {
            Color(red: 1.0, green: 0.70, blue: 0.32).opacity(0.10 * i)
            RadialGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .clear, location: 0.30),
                    .init(color: Color(red: 0.80, green: 0.45, blue: 0.12).opacity(0.07 * i), location: 0.70),
                    .init(color: Color(red: 0.62, green: 0.32, blue: 0.06).opacity(0.20 * i), location: 1.0)],
                center: UnitPoint(x: 0.5, y: 0.0), startRadius: 0, endRadius: 760)
            RadialGradient(
                colors: [Color(red: 1.0, green: 0.88, blue: 0.60).opacity(0.17 * i), .clear],
                center: UnitPoint(x: 0.5, y: 0.0), startRadius: 0, endRadius: 420)
        }
        .drawingGroup()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum NotchGeometry {
    /// The hardware cutout touching the top edge, in screen coordinates, or nil when there is none.
    /// Uses the system's reserved occlusion regions (iOS 27.1+); on earlier systems a notched phone
    /// (top inset 24...55pt) gets a centred 162pt-wide approximation.
    @MainActor
    static func frame(screenWidth: CGFloat) -> CGRect? {
        let top = ScreenRegions.occlusionFrames().filter { $0.minY <= 1 && $0.width > 40 }
        if let f = top.max(by: { $0.width < $1.width }) { return f }
        let inset = ScreenRegions.topOcclusion()
        if ScreenRegions.occlusionFrames().isEmpty, inset > 24, inset <= 55 {
            let w: CGFloat = 162, h: CGFloat = min(inset, 33)
            return CGRect(x: (screenWidth - w) / 2, y: 0, width: w, height: h)
        }
        return nil
    }
}

/// A soft blur behind the notch: text dissolves as it scrolls up into it.
struct NotchBand: View {
    let theme: ReaderTheme

    @ObservedObject private var conditions = DeviceConditions.shared

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let notch = NotchGeometry.frame(screenWidth: w)
            let inset = ScreenRegions.topOcclusion()
            let bandH = max(notch?.maxY ?? 0, inset)
            if bandH > 0 {
                band(width: w, notch: notch, bandH: bandH)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func band(width w: CGFloat, notch: CGRect?, bandH: CGFloat) -> some View {
        let total = notch?.maxY ?? bandH
        let reduced = conditions.prefersReducedResources
        let bg = theme.background
        return ZStack(alignment: .topLeading) {
            if !reduced {
                Rectangle().fill(.ultraThinMaterial)
                    .environment(\.colorScheme, theme.isDark ? .dark : .light)
                    .mask(LinearGradient(colors: [.black, .black.opacity(0.6), .clear],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: w, height: total)
            }
            LinearGradient(colors: [bg.opacity(0.85), bg.opacity(0.4), bg.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: w, height: total)
        }
        .frame(width: w, height: total, alignment: .topLeading)
    }

}

struct AmbienceGallery: View {
    let themeName: ReaderThemeName
    var lamp: Double = 0.8

    private static let lorem = "It was the best of times, it was the worst of times, it was the age of wisdom, it was the age of foolishness, it was the epoch of belief, it was the epoch of incredulity, it was the season of Light, it was the season of Darkness, it was the spring of hope, it was the winter of despair. "

    var body: some View {
        let theme = ReaderTheme.theme(themeName)
        ZStack {
            theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Spacer().frame(height: 70)
                Text("Chapter One").font(.title2.weight(.semibold)).foregroundStyle(theme.heading)
                ForEach(0..<8, id: \.self) { _ in
                    Text(Self.lorem).font(.system(size: 17, design: .serif)).lineSpacing(3)
                        .foregroundStyle(theme.text)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()

            PaperTextureOverlay(theme: theme)
            if lamp > 0 { ReadingLampOverlay(intensity: lamp) }
            NotchBand(theme: theme)
        }
    }
}

#Preview("Light") { AmbienceGallery(themeName: .light) }
#Preview("Sepia") { AmbienceGallery(themeName: .sepia) }
#Preview("Night") { AmbienceGallery(themeName: .night, lamp: 0.5) }
