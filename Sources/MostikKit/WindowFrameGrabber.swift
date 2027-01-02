import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox

/// Один кадр окна через короткий `SCStream`. Нужен окнам на другом рабочем столе: `SCScreenshotManager`
/// для них отвечает ошибкой -3811, а поток отдаёт живую картинку (проверено на macOS 26, 2027-01-02).
final class WindowFrameGrabber: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct NoFrame: LocalizedError { var errorDescription: String? { "no frame from the window" } }

    private let lock = NSLock()
    private var waiter: CheckedContinuation<CGImage, Error>?
    private var early: Result<CGImage, Error>?

    static func grab(filter: SCContentFilter, configuration: SCStreamConfiguration, timeout: Double = 2) async throws -> CGImage {
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let grabber = WindowFrameGrabber()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: grabber)
        try stream.addStreamOutput(grabber, type: .screen, sampleHandlerQueue: DispatchQueue(label: "mostik.window.frame"))
        try await stream.startCapture()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { grabber.finish(.failure(NoFrame())) }
        let result: Result<CGImage, Error>
        do { result = .success(try await grabber.first()) } catch { result = .failure(error) }
        try? await stream.stopCapture()
        return try result.get()
    }

    private func first() async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<CGImage, Error>? = lock.withLock {
                if early == nil { waiter = continuation }
                return early
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    /// Засчитывается только первый исход: кадр, остановка потока или истёкшее время.
    private func finish(_ result: Result<CGImage, Error>) {
        let continuation: CheckedContinuation<CGImage, Error>? = lock.withLock {
            guard early == nil else { return nil }
            early = result
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume(with: result)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        // Пустые и «без изменений» кадры картинки не несут.
        guard type == .screen, let pixels = sample.imageBuffer else { return }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        if let image { finish(.success(image)) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { finish(.failure(error)) }
}
