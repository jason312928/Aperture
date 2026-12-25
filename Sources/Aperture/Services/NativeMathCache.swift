import AppKit
import SwiftMath
import SwiftUI

extension EnvironmentValues {
    @Entry var apertureMathCache: NativeMathCache = .shared
}

final class NativeMathCache: @unchecked Sendable {
    static let shared = NativeMathCache()

    struct Request: Hashable, Sendable {
        let latex: String
        let size: CGFloat
        let display: Bool
        let color: UInt32

        var key: NSString { "\(color):\(display):\(size):\(latex)" as NSString }
    }

    // The image wraps a finished bitmap. All views using it run on the main actor.
    final class Formula: @unchecked Sendable {
        let image: NSImage
        let descent: CGFloat

        init(image: NSImage, descent: CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    private final class Entry {
        let formula: Formula?
        init(_ formula: Formula?) { self.formula = formula }
    }

    // SwiftMath uses shared font and symbol tables, so serialize rendering across workspaces.
    private actor Renderer {
        static let shared = Renderer()

        func prepare(_ requests: [Request], in cache: NativeMathCache) -> [Request: Formula] {
            var result: [Request: Formula] = [:]
            for request in requests {
                guard !Task.isCancelled, cache.isOpen else { break }
                let key = request.key
                if let entry = cache.entries.object(forKey: key) {
                    result[request] = entry.formula
                } else {
                    let (formula, cost) = render(request)
                    cache.lock.withLock {
                        if !cache.closed { cache.entries.setObject(Entry(formula), forKey: key, cost: cost) }
                    }
                    result[request] = formula
                }
            }
            return result
        }

        private func render(_ request: Request) -> (Formula?, Int) {
            guard request.latex.utf8.count <= 8_192 else { return (nil, 0) }
            var renderer = MathImage(latex: request.latex, fontSize: request.size,
                                     textColor: InterfaceStyle.nativeColor(request.color),
                                     labelMode: request.display ? .display : .text)
            let (_, vector, metrics) = renderer.asImage()
            guard let vector else { return (nil, 0) }
            let size = vector.size
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return (nil, 0) }
            let scale = min(3, 4096 / max(size.width, size.height))
            let width = max(1, Int(ceil(size.width * scale)))
            let height = max(1, Int(ceil(size.height * scale)))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (nil, 0) }
            context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            vector.draw(in: CGRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            guard let bitmap = context.makeImage() else { return (nil, 0) }
            return (Formula(image: NSImage(cgImage: bitmap, size: size), descent: metrics?.descent ?? 0),
                    bitmap.bytesPerRow * height)
        }
    }

    private let lock = NSLock()
    private var closed = false
    private var isOpen: Bool { lock.withLock { !closed } }
    private let entries = NSCache<NSString, Entry>()

    init() {
        entries.countLimit = 256
        entries.totalCostLimit = 32 * 1024 * 1024
    }

    func cached(_ request: Request) -> Formula? {
        entries.object(forKey: request.key)?.formula
    }

    func prepare(_ requests: [Request]) async -> [Request: Formula] {
        await Renderer.shared.prepare(requests, in: self)
    }

    func close() {
        lock.withLock {
            closed = true
            entries.removeAllObjects()
        }
    }
}
