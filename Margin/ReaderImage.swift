import SwiftUI
import UIKit
import ImageIO

struct ReaderImageView: View {
    let bookID: String
    let source: String
    let caption: String
    let theme: ReaderTheme

    @State private var uiImage: UIImage?
    @State private var failed = false
    @State private var isZoomed = false

    private var displayCaption: String? {
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        // Auto-generated alt text such as "img-24.jpeg" is noise, not a caption.
        if trimmed.range(of: #"^(img|image|figure)[-_ ]?\d*[\w.-]*\.(png|jpe?g|gif|webp)$"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        return trimmed
    }

    private var footprint: ImageFootprint { ImageFootprint.of(bookID: bookID, source: source) }

    var body: some View {
        VStack(spacing: 10) {
            figureFrame
            if let displayCaption {
                Text(inlineMarkdown(displayCaption))
                    .font(.system(size: 13, design: .serif).italic())
                    .foregroundStyle(theme.caption)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: source) { await load() }
        .fullScreenCover(isPresented: $isZoomed) {
            if let uiImage {
                ImageViewer(image: uiImage, caption: displayCaption, theme: theme) { isZoomed = false }
            }
        }
    }

    /// Local images take their exact aspect-ratio frame from the file header
    /// before decoding, so synchronous pagination measures the final height.
    @ViewBuilder
    private var figureFrame: some View {
        switch footprint {
        case .local(let size):
            Color.clear
                .aspectRatio(size, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    if let uiImage {
                        figure(uiImage)
                    } else if failed {
                        missing
                    }
                }
        case .unreadable:
            missing.frame(height: 120)
        case .remote:
            if let uiImage {
                figure(uiImage)
            } else if failed {
                missing.frame(height: 120)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    private func figure(_ uiImage: UIImage) -> some View {
        let image = Image(uiImage: uiImage)
            .resizable()
            .scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.hairline, lineWidth: 0.5))
            .onTapGesture { isZoomed = true }
            .accessibilityLabel(caption)
            .accessibilityAddTraits(.isButton)
        return Group {
            if #available(iOS 26, *), wantsExtension(uiImage) {
                // Sit inside a safe-area inset equal to the reader margin, then
                // let the image's mirrored blur fill the margins edge to edge.
                let margin = Self.readerMargin
                image
                    .safeAreaPadding(.horizontal, margin)
                    .backgroundExtensionEffect()
                    .padding(.horizontal, -margin)
            } else {
                image
            }
        }
    }

    private static var readerMargin: CGFloat {
        if UIDevice.current.userInterfaceIdiom == .pad { return 52 }
        return UIScreen.main.bounds.width <= 375 ? 20 : 22
    }

    /// Wide, column-filling photographic figures only. Near-white images
    /// (diagrams on white) would just smear grey/white into the margins.
    private func wantsExtension(_ image: UIImage) -> Bool {
        let size = image.size
        guard size.width >= 600, size.width / max(size.height, 1) >= 1.25 else { return false }
        return Self.averageLuminance(of: image) < 0.82
    }

    private static func averageLuminance(of image: UIImage) -> CGFloat {
        guard let cg = image.cgImage else { return 1 }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0.299 * CGFloat(px[0]) + 0.587 * CGFloat(px[1]) + 0.114 * CGFloat(px[2])) / 255
    }

    private func load() async {
        if case .unreadable = footprint { return }
        guard let url = ContentLoader.assetURL(bookID: bookID, path: source) else { failed = true; return }
        if ["http", "https"].contains(url.scheme?.lowercased()) {
            if let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) {
                uiImage = image
            } else {
                failed = true
            }
        } else {
            let path = url.path
            let image = await Task.detached(priority: .userInitiated) { UIImage(contentsOfFile: path) }.value
            if let image { uiImage = image } else { failed = true }   // SVG is not supported by UIImage
        }
    }

    private var missing: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 26, weight: .regular))
            Text("Image unavailable")
                .font(.system(size: 12, weight: .semibold))
            Text(source)
                .font(.system(size: 10, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(theme.secondary)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.codeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct ImageViewer: View {
    let image: UIImage
    let caption: String?
    let theme: ReaderTheme
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            ZoomableImage(image: image)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(theme.text, theme.panel)
                            .padding(16)
                    }
                    .accessibilityLabel("Close")
                }
                Spacer()
                if let caption {
                    Text(inlineMarkdown(caption))
                        .font(.system(size: 14, design: .serif).italic())
                        .foregroundStyle(theme.caption)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                        .background(theme.background.opacity(0.88))
                }
            }
        }
        .statusBarHidden(true)
        .preferredColorScheme(theme.isDark ? .dark : .light)
    }
}

/// Pinch-to-zoom, pan and double-tap zoom, backed by UIScrollView.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomScrollView {
        ZoomScrollView(image: image)
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {}
}

private final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()

    init(image: UIImage) {
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        contentInsetAdjustmentBehavior = .never
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1 {
            imageView.frame = bounds
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.01 {
            setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}

/// What a figure occupies before its pixels are decoded.
enum ImageFootprint {
    case remote
    case local(CGSize)
    case unreadable

    private final class Entry {
        let footprint: ImageFootprint
        init(_ footprint: ImageFootprint) { self.footprint = footprint }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 2_000
        return cache
    }()

    static func of(bookID: String, source: String) -> ImageFootprint {
        let key = "\(bookID)\u{0}\(source)" as NSString
        if let hit = cache.object(forKey: key) { return hit.footprint }
        let footprint = resolve(bookID: bookID, source: source)
        cache.setObject(Entry(footprint), forKey: key)
        return footprint
    }

    private static func resolve(bookID: String, source: String) -> ImageFootprint {
        guard let url = ContentLoader.assetURL(bookID: bookID, path: source) else { return .unreadable }
        if ["http", "https"].contains(url.scheme?.lowercased()) { return .remote }
        return pixelSize(at: url).map(ImageFootprint.local) ?? .unreadable
    }

    /// Reads dimensions from the image header without decoding, in display
    /// orientation (EXIF 5–8 are rotated a quarter turn).
    static func pixelSize(at url: URL) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}
