import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Модели по кнопке (П8, пункт 5): статус из движка, загрузка с ходом и ошибкой, повтор рукопожатия
/// после установки. Движок сам ничего не качает — только эта кнопка.
@MainActor
final class ModelsController {
    private let model: AppModel
    private let engine: () -> EngineClient
    /// Обязательные модели встали — `AppController` повторяет рукопожатие и прогрев.
    var onInstalled: () -> Void = {}
    /// Встали модели разделения по голосам — обновить `hello.diarization`.
    var onDiarizationInstalled: () -> Void = {}

    init(model: AppModel, engine: @escaping () -> EngineClient) {
        self.model = model
        self.engine = engine
        model.models.onDownload = { [weak self] keys in self?.download(keys) }
        model.models.onCancel = { [weak self] in
            guard let self else { return }
            Task { await self.engine().cancelModelDownload() }
        }
    }

    /// Чего не хватает для диктовки на `language`; пусто — можно греть модели.
    /// Старый движок без команды `models` — считаем, что всё на месте (как раньше).
    func refresh(language: String) async -> [ModelRow] {
        model.models.language = language
        guard let rows = try? await engine().models() else { return [] }
        model.models.update(rows)
        resumeAfterRelaunch(rows)
        completeVoiceMemory(rows)
        return model.models.missing
    }

    // MARK: загрузка через перезапуск

    private static let resumeKey = "models.resumeAfterRelaunch"

    /// Mostik перезапускается сам, когда выдан Универсальный доступ, — а загрузку, начатую кнопкой,
    /// онбординг обещал не прерывать. Запоминаем, что качалось; скачанная часть остаётся на диске.
    func rememberForRelaunch() {
        let keys = model.models.queue.unfinished
        guard !keys.isEmpty else { return }
        UserDefaults.standard.set(keys, forKey: Self.resumeKey)
    }

    /// Продолжить один раз: запись убирается сразу, чтобы остановленная потом загрузка не началась снова.
    private func resumeAfterRelaunch(_ rows: [ModelRow]) {
        guard let saved = UserDefaults.standard.stringArray(forKey: Self.resumeKey) else { return }
        UserDefaults.standard.removeObject(forKey: Self.resumeKey)
        let keys = ModelDownloadQueue.resumable(saved, rows: rows)
        if !keys.isEmpty { model.models.start(keys) }
    }

    /// Память на голоса включили до того, как у неё появилась своя модель: докачиваем сами, один раз за запуск.
    /// Пока нет обязательных моделей, не мешаем: их предлагает скачать главный экран.
    private func completeVoiceMemory(_ rows: [ModelRow]) {
        let settings = model.settings
        guard settings.voiceMemory, settings.voiceMemoryConsent, !voiceMemoryCompleted, model.models.missing.isEmpty else { return }
        voiceMemoryCompleted = true
        let keys = ModelCatalog.missingForVoiceMemory(rows).filter { $0.purpose == "voice" }.map(\.key)
        if !keys.isEmpty { model.models.start(keys) }
    }

    private var voiceMemoryCompleted = false

    /// Текст статуса движка, пока моделей нет: что нужно и где скачать.
    func blockedText(_ missing: [ModelRow]) -> String {
        let size = ModelCatalog.size(ModelCatalog.bytesToDownload(missing), russian: L10n.isRussian)
        return L10n.isRussian
            ? "Нужны модели (\(size)) — «Скачать» на главном экране или в Настройках → Распознавание → Модели"
            : "Models needed (\(size)) — press Download on the main screen or in Settings → Recognition → Models"
    }

    /// `models_progress` → полоса; true — событие наше.
    func progress(task: String, done: Int, total: Int) -> Bool {
        guard task.hasPrefix(ModelProgress.taskPrefix) else { return false }
        let key = String(task.dropFirst(ModelProgress.taskPrefix.count))
        model.models.progressed(key: key, done: Int64(done), total: Int64(total))
        return true
    }

    private func download(_ keys: [String]) {
        let wasMissing = !model.models.missing.isEmpty
        Task { [weak self] in
            guard let self else { return }
            do {
                let rows = try await self.engine().downloadModels(keys: keys)
                self.model.models.finished(rows)
                if wasMissing, self.model.models.missing.isEmpty { self.onInstalled() }
                if rows.contains(where: { $0.purpose == "diarization" && $0.installed && keys.contains($0.key) }) {
                    self.onDiarizationInstalled()
                }
            } catch EngineError.engine(let code, let message) {
                self.model.models.failed(ModelCatalog.errorText(code: code, message: message, russian: L10n.isRussian),
                                         cancelled: code == "models_cancelled")
                if let rows = try? await self.engine().models() { self.model.models.update(rows) }
            } catch {
                self.model.models.failed(error.localizedDescription)
            }
        }
    }
}
