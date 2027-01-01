import Combine
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Держит папку `meetings-by-title` в согласии со списком встреч: новая встреча, новое название, удаление.
@MainActor
final class MeetingTitleLinksController {
    private var cancellable: AnyCancellable?
    private let queue = DispatchQueue(label: "mostik.meeting-title-links", qos: .utility)

    init(model: AppModel, paths: MostikPaths) {
        cancellable = model.$meetings
            .dropFirst()
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)  // ход расшифровки меняет список часто
            .map { meetings in
                // Импортируемая встреча в списке раньше, чем её папка на диске: появление папки — тоже перемена.
                meetings.filter { FileManager.default.fileExists(atPath: $0.folder.path) }.map { meeting in
                    // Запасное название уже содержит дату и время: в имени ссылки они были бы дважды.
                    let fallback = meeting.title == AppController.meetingTitle(meeting.startedAt)
                    return MeetingTitleLinks.Item(id: meeting.id, title: fallback ? nil : meeting.title,
                                                  startedAt: meeting.startedAt)
                }
            }
            .removeDuplicates()
            .sink { [queue] items in
                queue.async {
                    do { try MeetingTitleLinks.sync(items, paths: paths) } catch {
                        // Без текста ошибки: в нём путь с названием встречи.
                        AppLog.shared.event("meeting", "title links failed: \((error as NSError).code)")
                    }
                }
            }
    }
}
