"""Стенд встреч (ASR-8): синтетические звонки из открытой русской речи, прогон настоящего
конвейера встреч движка и счёт DER, cpWER, точности имён, коротких реплик и утечки эха.

Модули:
- `sources` — индекс FLEURS ru_ru и Common Voice 17 ru из кэша Hugging Face, извлечение клипов;
- `scenario` — детерминированный план встречи (кто, когда, что говорит) без звука;
- `render` — звук и файлы папки встречи (mic.wav, system.wav, manifest.json, sync.jsonl, лента);
- `reference` — эталон встречи и импорт ручной разметки настоящих звонков;
- `score` — метрики; `runner` — прогон движка с кэшем; `report` — таблицы и сравнение.

Вход — `engine/bench/meeting_bench.py`. Описание и цифры — `docs/bench-meetings.md`.
"""

REFERENCE_SCHEMA = "mostik.bench.reference"
RESULT_SCHEMA = "mostik.bench.result"
