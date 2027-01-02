import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import MostikCore

/// Кадры окна звонка (W26) через ScreenCaptureKit. Снимается только окно звонка, не весь экран
/// и не курсор; какое окно — звонок, решает `CallWindow` (MostikCore). Разрешение «Запись экрана» запрашивается
/// только по действию пользователя (`Permissions.openScreenCapture`); `permissionGranted` лишь проверяет.
/// Решения «снимать ли» и «новый ли кадр» — в MostikCore (`FrameDecision`, `FrameDelta`).
public enum MeetingFrameCapture {
    /// Проверка без запроса.
    public static var permissionGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// Панель «Запись экрана» в Системных настройках — по кнопке пользователя; выдаёт разрешение он сам.
    /// Через `openScreenCapture`: без системного запроса Mostik не появляется в списке панели,
    /// и включить там нечего.
    public static func openPermissionSettings() { Permissions.openScreenCapture() }

    /// Окно звонка и как его искали — для журнала: «не снимается» без причины не разобрать (2026-10-21).
    public struct WindowLookup: @unchecked Sendable {  // SCWindow — неизменяемый снимок
        public var window: SCWindow?
        /// Приложение звонка (`CallWindow.app`); nil — звонка не слышно.
        public var app: CallWindow.App?
        /// Сколько окон у этого приложения, подходящих и нет.
        public var candidates: Int
        /// В кадр может попасть переписка (`CallWindow.showsChats`).
        public var chats = false
    }

    /// `current` и `remembered` — приложение и окно, которые уже снимали в этой встрече. Окна берём и
    /// с других рабочих столов: человек ушёл из полноэкранного звонка в почту, а слайды идут дальше.
    public static func findCallWindow(current: String?, remembered: CGWindowID?) async throws -> WindowLookup {
        guard let app = CallWindow.app(MeetingDetector.callApps(), current: current) else {
            return WindowLookup(window: nil, app: nil, candidates: 0)
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let own = content.windows.filter {
            $0.windowLayer == 0 && $0.frame.width >= 320 && $0.frame.height >= 200
                && $0.owningApplication.flatMap { MeetingDetector.displayName(forBundleID: $0.bundleIdentifier) } == app.name
        }
        let picked = CallWindow.pick(own.map {
            CallWindow.Window(id: $0.windowID, app: app.name, title: $0.title ?? "",
                              area: $0.frame.width * $0.frame.height, onScreen: $0.isOnScreen)
        }, app: app, remembered: remembered)
        return WindowLookup(window: own.first { $0.windowID == picked?.id }, app: app, candidates: own.count,
                            chats: picked.map { CallWindow.showsChats($0, app: app) } ?? false)
    }

    /// Снимок одного окна, не шире `maxWidth` пикселей, без курсора.
    public static func capture(_ window: SCWindow, maxWidth: Int = 1600) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let pixels = CGSize(width: filter.contentRect.width * CGFloat(filter.pointPixelScale),
                            height: filter.contentRect.height * CGFloat(filter.pointPixelScale))
        let scale = min(1, CGFloat(maxWidth) / max(1, pixels.width))
        config.width = max(1, Int(pixels.width * scale))
        config.height = max(1, Int(pixels.height * scale))
        config.showsCursor = false
        // Окно на другом рабочем столе снимок не отдаёт — берём кадр потоком.
        guard window.isOnScreen else { return try await WindowFrameGrabber.grab(filter: filter, configuration: config) }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Уменьшенная копия в оттенках серого — вход `FrameDelta`.
    public static func thumbnail(_ image: CGImage, width: Int = FrameDelta.thumbWidth,
                                 height: Int = FrameDelta.thumbHeight) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? bytes : []
    }

    /// JPEG в папку кадров встречи. Ничего никуда не отправляется.
    @discardableResult
    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.8) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
