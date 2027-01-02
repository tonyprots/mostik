import ImageIO
import MostikCore
import SwiftUI

// Слайды на странице встречи: лента снятых кадров по времени записи, щелчок открывает кадр крупно,
// оттуда — к этому месту в записи и в расшифровке. Картинки читаются с диска и никуда не уходят;
// отбор кадров и время из имени файла — `MeetingSlides` (MostikCore).

/// Слайд, открытый поверх окна.
public struct OpenSlide: Equatable {
    public var meeting: String
    public var url: URL
    public init(meeting: String, url: URL) { self.meeting = meeting; self.url = url }
}

/// Лента слайдов встречи. Слайдов нет — ленты нет, но в «Итоге» сказано почему, если их ждали.
struct MeetingSlidesStrip: View {
    @ObservedObject var model: AppModel
    @ObservedObject var assist: MeetingAssistModel
    @ObservedObject var live: MeetingLiveModel
    let meeting: AppModel.MeetingItem
    /// В «Итоге» лента — свой блок с заголовком, над расшифровкой — строка при ней.
    let titled: Bool
    /// Слайд, который был на экране в звучащую секунду записи.
    @State private var current: URL?
    @Environment(\.mostikSnapshot) private var snapshot

    init(model: AppModel, meeting: AppModel.MeetingItem, titled: Bool = false) {
        self.titled = titled
        self.model = model
        self.assist = model.meetingAssist
        self.live = model.meetingLive
        self.meeting = meeting
    }

    var body: some View {
        let slides = assist.slides[meeting.id] ?? []
        // Причину говорим один раз: в «Итоге», а пока сводки нет — над расшифровкой.
        let note = titled || !model.meetingAI.hasSummary(meeting.id) ? MeetingAssistModel.missedLine(assist.slidesMissed[meeting.id], none: slides.isEmpty) : nil
        if !slides.isEmpty || note != nil {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                    if titled {
                        MeetingBlockTitle(L("Слайды", "Slides"))
                        Spacer(minLength: 0)
                    } else if !slides.isEmpty {
                        GroupLabel(text: Self.count(slides.count))
                    }
                    if let first = slides.first {
                        Button { model.onRevealInFinder(first.url) } label: {
                            Label(L("Папка слайдов", "Slides folder"), systemImage: "folder")
                        }
                        .buttonStyle(.mostik(.quiet, compact: true))
                    }
                }
                if slides.isEmpty {
                    EmptyView()
                } else if snapshot {
                    // `ImageRenderer` прокрутку не рисует: видимая часть ленты.
                    Color.clear.frame(height: MeetingSlideThumb.height)
                        .overlay(alignment: .leading) {
                            HStack(alignment: .top, spacing: DS.Space.s) { thumbs(slides) }.fixedSize()
                        }
                        .clipped()
                } else {
                    strip(slides)
                }
                if !slides.isEmpty, let app = assist.slidesChatApp[meeting.id] {
                    Text(MeetingAssistModel.chatLine(app)).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let note {
                    Text(note).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func strip(_ slides: [MeetingSlide]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                // Ленивая: за долгий звонок кадров до трёхсот, картинки читаются только у видимых.
                LazyHStack(alignment: .top, spacing: DS.Space.s) { thumbs(slides) }
                    .padding(.bottom, DS.Space.xs)
            }
            // С мышью полоса прокрутки видна всегда и занимает место: без запаса она закрывала время под слайдами.
            .frame(height: MeetingSlideThumb.height + DS.Space.xs + (NSScroller.preferredScrollerStyle == .legacy ? 16 : 0))
            // Позиция приходит десять раз в секунду; лента перерисовывается, только когда сменился слайд.
            .onReceive(live.playerClock.$position) { position in
                let playing = live.player?.meeting == meeting.id && (position > 0 || live.isPlaying(meeting.id))
                let url = playing ? MeetingSlides.index(at: position, in: slides).map { slides[$0].url } : nil
                guard url != current else { return }
                current = url
                guard let url, live.playerFollows, live.isPlaying(meeting.id) else { return }
                withAnimation(Motion.scroll) { proxy.scrollTo(url, anchor: .center) }
            }
        }
    }

    private func thumbs(_ slides: [MeetingSlide]) -> some View {
        ForEach(slides) { slide in
            Button { model.openSlide = OpenSlide(meeting: meeting.id, url: slide.url) } label: {
                MeetingSlideThumb(slide: slide, current: slide.url == current)
            }
            .buttonStyle(PressScale())
            .iconHelp(L("Слайд, ", "Slide at ") + Fmt.clock(slide.at))
            .id(slide.url)
        }
    }

    static func count(_ n: Int) -> String {
        L10n.plural(n, ru: "слайд", "слайда", "слайдов", en: "slide", "slides")
    }
}

/// Миниатюра слайда и его время в записи.
private struct MeetingSlideThumb: View {
    static let size = CGSize(width: 144, height: 90)
    static let height: CGFloat = size.height + DS.Space.xxs + 16

    let slide: MeetingSlide
    let current: Bool
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            MeetingSlideImage(url: slide.url, maxPixel: 360)
                .frame(width: Self.size.width, height: Self.size.height)
                .background(Palette.sunken)
                .clipShape(shape)
                .overlay(shape.strokeBorder(current ? Palette.accent : (hovering ? Palette.inkTertiary : Palette.edgeStrong),
                                            lineWidth: current ? 2 : 1))
            Text(Fmt.clock(slide.at))
                .font(TType.figure(11, current ? .medium : .regular))
                .foregroundStyle(current ? Palette.accent : Palette.inkSecondary)
                .frame(height: 16)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Картинка с диска: читается в фоне и сразу уменьшенной, чтобы сотни кадров не занимали память.
private struct MeetingSlideImage: View {
    let url: URL
    let maxPixel: Int
    @State private var loaded: (url: URL, image: CGImage?)?
    @Environment(\.mostikSnapshot) private var snapshot

    var body: some View {
        let image = snapshot ? MeetingSlideLoader.read(url, maxPixel: maxPixel) : loaded?.image
        ZStack {
            Color.clear
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else if loaded?.url == url {
                // Файл удалили или он не дописан.
                Image(systemName: "photo").font(.system(size: 20)).foregroundStyle(Palette.inkTertiary)
            }
        }
        .task(id: url) {
            guard !snapshot else { return }
            let image = await MeetingSlideLoader.load(url, maxPixel: maxPixel)
            // Листают быстрее, чем читается диск: опоздавшая картинка не встаёт на место новой.
            if !Task.isCancelled { loaded = (url, image) }
        }
    }
}

private enum MeetingSlideLoader {
    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    /// Только миниатюры: крупный кадр нужен один за раз.
    nonisolated(unsafe) private static let thumbs: NSCache<NSURL, Box> = {
        let cache = NSCache<NSURL, Box>()
        cache.countLimit = 100
        return cache
    }()

    static func load(_ url: URL, maxPixel: Int) async -> CGImage? {
        let small = maxPixel <= 400
        if small, let hit = thumbs.object(forKey: url as NSURL) { return hit.image }
        let image = await Task.detached(priority: .userInitiated) { read(url, maxPixel: maxPixel) }.value
        if small, let image { thumbs.setObject(Box(image), forKey: url as NSURL) }
        return image
    }

    static func read(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as [CFString: Any] as CFDictionary)
    }
}

/// Слайд крупно поверх окна: листать стрелками, слушать с этого места, найти его в расшифровке.
/// Закрывают щелчок мимо, Esc, крестик и ⌘W — как окно вопроса.
struct MeetingSlideOverlay: View {
    @ObservedObject var model: AppModel
    @ObservedObject var assist: MeetingAssistModel
    let open: OpenSlide
    @FocusState private var focused: Bool

    init(model: AppModel, open: OpenSlide) {
        self.model = model
        self.assist = model.meetingAssist
        self.open = open
    }

    private var slides: [MeetingSlide] { assist.slides[open.meeting] ?? [] }
    private var index: Int? { slides.firstIndex { $0.url == open.url } }
    private var hasAudio: Bool { (model.meetingLive.playerAudio[open.meeting] ?? 0) > 0 }
    private var lines: [AppModel.TranscriptLine] { model.meetingTranscripts[open.meeting] ?? [] }

    var body: some View {
        ZStack {
            Palette.scrim
                .contentShape(Rectangle())
                .onTapGesture { model.openSlide = nil }
                .accessibilityHidden(true)
            if let index {
                card(slides[index], index: index)
                    .padding(DS.Space.l)
            }
        }
        // Слайд пропал с диска, пока был открыт: закрыть, а не держать пустое затемнение.
        .onChange(of: index == nil, initial: true) { _, gone in if gone { model.openSlide = nil } }
        // Фокус забираем себе: иначе стрелки достались бы переключателю вкладок под слайдом.
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in remove(); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private func step(_ delta: Int) {
        guard let index, slides.indices.contains(index + delta) else { return }
        model.openSlide = OpenSlide(meeting: open.meeting, url: slides[index + delta].url)
    }

    /// Слайд — в Корзину, открытым становится соседний: лишние подряд удаляются одной клавишей.
    private func remove() {
        guard let index else { return }
        let slide = slides[index]
        model.openSlide = MeetingSlides.neighbour(of: slide.url, in: slides).map { OpenSlide(meeting: open.meeting, url: $0.url) }
        assist.onDeleteSlide(open.meeting, slide)
    }

    private func card(_ slide: MeetingSlide, index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        return VStack(spacing: 0) {
            MeetingSlideImage(url: slide.url, maxPixel: 3200)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.sunken)
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(L("Слайд, ", "Slide at ") + Fmt.clock(slide.at))
            Hairline()
            HStack(spacing: DS.Space.xs) {
                arrow(-1, from: index, icon: "chevron.left", help: L("Предыдущий слайд (←)", "Previous slide (←)"))
                arrow(1, from: index, icon: "chevron.right", help: L("Следующий слайд (→)", "Next slide (→)"))
                Text(Fmt.clock(slide.at))
                    .font(TType.figure(13, .medium))
                    .foregroundStyle(Palette.ink)
                Text("\(index + 1) " + L("из", "of") + " \(slides.count)")
                    .font(TType.figure(12, .regular))
                    .foregroundStyle(Palette.inkSecondary)
                Spacer(minLength: DS.Space.s)
                icon("folder", help: L("Показать в Finder", "Show in Finder")) { model.onRevealInFinder(slide.url) }
                icon("trash", help: L("Убрать слайд в Корзину (⌫)", "Move slide to Trash (⌫)")) { remove() }
                if lines.contains(where: { !$0.isMark }) {
                    Button { showInTranscript(slide.at) } label: {
                        Label(L("В расшифровке", "In transcript"), systemImage: "text.quote")
                    }
                    .buttonStyle(.mostik(.secondary, compact: true))
                    .help(L("Закрыть слайд и показать, что в этот момент говорили",
                            "Close the slide and show what was being said"))
                }
                if hasAudio {
                    Button {
                        showInTranscript(slide.at)
                        model.meetingLive.onPlayerPlay(open.meeting, slide.at)
                    } label: {
                        Label(L("Слушать с ", "Play from ") + Fmt.clock(slide.at), systemImage: "play.fill")
                    }
                    .buttonStyle(.mostikPrimary)
                }
                icon("xmark", help: L("Закрыть (Esc)", "Close (Esc)")) { model.openSlide = nil }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xs)
        }
        .frame(maxWidth: 1400)
        .background(Palette.surface)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.edgeStrong))
    }

    private func arrow(_ delta: Int, from index: Int, icon name: String, help: String) -> some View {
        let enabled = slides.indices.contains(index + delta)
        return icon(name, help: help) { step(delta) }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
    }

    private func icon(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .frame(width: DS.hit, height: DS.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .iconHelp(help)
    }

    /// Закрыть слайд и прокрутить расшифровку к реплике, звучавшей в эту секунду; до первой реплики — к первой.
    private func showInTranscript(_ at: Double) {
        model.openSlide = nil
        let speech = lines.filter { !$0.isMark }
        guard !speech.isEmpty else { return }
        let id = MeetingPlayback.line(at: at, starts: speech.map { ($0.id, $0.start) })
        let turn = speech.firstIndex { $0.id == id } ?? 0
        // Фильтр по говорящему мог скрыть нужную реплику.
        model.meetingLive.speakerFilter[open.meeting] = nil
        model.meetingAI.scroll(to: turn, in: open.meeting)
    }
}
