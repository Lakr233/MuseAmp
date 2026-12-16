import Testing
import UIKit

/// Puts `controller` into a window of the test host's scene for `body`, so
/// layout, cell dequeuing and presentation behave as they do in the app.
@MainActor
func withWindow<T>(
    showing controller: UIViewController,
    size: CGSize = CGSize(width: 400, height: 800),
    _ body: @MainActor (UIWindow) async throws -> T,
) async throws -> T {
    let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
    )
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: size)
    window.rootViewController = controller
    window.isHidden = false
    defer {
        window.isHidden = true
        window.rootViewController = nil
    }
    window.layoutIfNeeded()
    return try await body(window)
}

/// Waits until `condition` holds, or records a failure after `timeout`.
///
/// Returns as soon as the condition holds; the long cap is for CI, where
/// the whole suite runs in parallel on a few cores and a page's first
/// library read can wait several seconds for a thread.
@MainActor
func waitUntil(
    _ what: Comment,
    timeout: Duration = .seconds(30),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () throws -> Bool,
) async rethrows {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try condition() {
            return
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    let holds = try condition()
    #expect(holds, what, sourceLocation: sourceLocation)
}

extension UIImage {
    typealias Pixel = (red: UInt8, green: UInt8, blue: UInt8)

    static func solid(_ color: UIColor, size: CGSize = CGSize(width: 20, height: 20)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// The colour at `point`, or at the centre.
    func pixel(at point: CGPoint? = nil) -> Pixel {
        let point = point ?? CGPoint(x: size.width / 2, y: size.height / 2)
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &bytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        )!
        UIGraphicsPushContext(context)
        // Flipped, so the point counts from the top as in UIKit.
        context.translateBy(x: 0, y: 1)
        context.scaleBy(x: 1, y: -1)
        draw(at: CGPoint(x: -point.x, y: -point.y))
        UIGraphicsPopContext()
        return (bytes[0], bytes[1], bytes[2])
    }

    func isRed(at point: CGPoint? = nil) -> Bool {
        let pixel = pixel(at: point)
        return pixel.red > 200 && pixel.green < 80 && pixel.blue < 80
    }
}

extension UIView {
    /// Every text shown by a label in this view, hidden views left out.
    var labelTexts: [String] {
        guard !isHidden else { return [] }
        let own = (self as? UILabel)?.text
        return [own].compactMap(\.self) + subviews.flatMap(\.labelTexts)
    }
}
