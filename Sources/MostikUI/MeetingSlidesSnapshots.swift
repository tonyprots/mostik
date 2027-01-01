import AppKit
import SwiftUI
import MostikCore

/// Снимки ленты слайдов и слайда крупно. Слайды нарисованы здесь же, содержание вымышленное.
extension Snapshots {
    /// Готовая встреча `m2` со слайдами, записанными во временную папку.
    @MainActor
    static func demoSlidesModel() -> AppModel {
        let m = demoModel()
        m.selectedTab = .meetings
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-demo-slides", isDirectory: true)
        let frames = folder.appendingPathComponent(FrameDelta.folderName, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        let titles = [L("План на квартал", "Quarter plan"), L("Что уже готово", "What is done"), L("Сроки", "Timeline"),
                      L("Бюджет", "Budget"), L("Риски", "Risks"), L("Следующие шаги", "Next steps")]
        for (index, title) in titles.enumerated() {
            let renderer = ImageRenderer(content: DemoSlide(title: title, index: index).frame(width: 1280, height: 800))
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]) else { continue }
            try? data.write(to: frames.appendingPathComponent(FrameDelta.fileName(at: Double(4 + index * 290))))
        }
        m.meetingAssist.slides["m2"] = MeetingSlides.load(folder: folder)
        m.meetingLive.playerAudio["m2"] = 1820
        return m
    }

    @MainActor
    static func renderMeetingSlides(to dir: URL) {
        let model = demoSlidesModel()
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            model.openSlide = nil
            write(MainWindowView(model: model, entry: nil, meeting: "m2"), "main-meetings-slides" + suffix, dir,
                  width: 1080, height: 760, dark: dark)
            if let slide = model.meetingAssist.slides["m2"]?.dropFirst(2).first {
                model.openSlide = OpenSlide(meeting: "m2", url: slide.url)
            }
            write(MainWindowView(model: model, entry: nil, meeting: "m2"), "main-meetings-slide-open" + suffix, dir,
                  width: 1080, height: 760, dark: dark)
        }
    }
}

private struct DemoSlide: View {
    let title: String
    let index: Int

    // Отдельно от `body`: Xcode 26.3 не успевает вывести типы длинного выражения.
    private static func opacity(_ bar: Int) -> Double { 0.35 + Double(bar) * 0.15 }
    private func height(_ bar: Int) -> CGFloat {
        let shift: Int = (bar * 83 + index * 131) % 300
        return CGFloat(120 + shift)
    }

    var body: some View {
        let tone = Palette.speakers[index % Palette.speakers.count]
        VStack(alignment: .leading, spacing: 48) {
            Text(title).font(.system(size: 84, weight: .semibold)).foregroundStyle(Color(hex: 0x1A1D1C))
            HStack(alignment: .bottom, spacing: 36) {
                ForEach(0..<5, id: \.self) { bar in
                    RoundedRectangle(cornerRadius: 10).fill(tone.opacity(Self.opacity(bar)))
                        .frame(height: height(bar))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.white)
    }
}
