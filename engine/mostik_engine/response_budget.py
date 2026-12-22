"""Бюджет размера ответа агенту (MCP-2): один на все инструменты и ресурсы MCP.

Claude Code по умолчанию обрезает вывод MCP-инструмента на ~25 тыс. токенов
(`MAX_MCP_OUTPUT_TOKENS`) и сообщает агенту только об ошибке. Русский текст в JSON
занимает примерно 1,6–2,5 знака на токен, поэтому потолок — 40 тыс. знаков сериализованного
конверта: даже при худшей плотности это меньше 25 тыс. токенов, и остаётся место
на служебные поля протокола.

Если ответ больше, `fit` не режет JSON посередине, а:
1. если остальная часть ответа (сводка, заметки) сама съедает больше половины бюджета —
   сначала укорачивает её длинные строки, чтобы главному списку осталось место;
2. укорачивает главный список ответа (реплики встречи, `items`) — оставляет столько
   элементов, сколько влезает, но не меньше одного, и кладёт курсор на первый невлезший.
   Курсор поэтому всегда дальше начала страницы: повторный запрос по нему не зацикливается;
3. если всё ещё не влезает — вдвое укорачивает самые тяжёлые прочие списки на любой глубине
   (другие списки сводки, упоминания внутри темы), не трогая их последний элемент;
4. затем режет самые длинные строки, в том числе в оставшемся элементе главного списка;
5. крайний случай — прочие списки укорачиваются до пустых.
В `data.truncated` пишется, что и почему отрезано и где продолжить.
"""
from __future__ import annotations

import copy
import json
from dataclasses import dataclass
from typing import Any, Callable

RESPONSE_BUDGET_CHARS = 40_000
# Строку короче не режем: обрезанная до пары слов цитата хуже, чем её отсутствие.
MIN_STRING_CHARS = 200
_MISSING = object()
STRING_CUT_MARK = " …[обрезано]"


@dataclass(frozen=True)
class Pager:
    """Как укорачивать ответ инструмента.

    `path` — ключи до списка внутри `data`. `anchor` — индекс элемента, который должен остаться
    (реплика из `around_turn`). `cursor_of(item)` — курсор продолжения с этого элемента; он
    кладётся в `data[cursor_field]`. Без `cursor_of` курсора нет — агенту советуют сузить запрос.
    """
    path: tuple[str, ...] = ("items",)
    anchor: int | None = None
    cursor_field: str = "next_cursor"
    cursor_of: Callable[[Any], Any] | None = None


def size(value: Any) -> int:
    return len(json.dumps(value, ensure_ascii=False, default=str))


def _get(data: Any, path: tuple[str, ...]) -> Any:
    for key in path:
        if not isinstance(data, dict):
            return None
        data = data.get(key)
    return data


def _set(data: dict[str, Any], path: tuple[str, ...], value: Any) -> None:
    for key in path[:-1]:
        data = data[key]
    data[path[-1]] = value


def _largest_list(data: Any) -> tuple[str, ...] | None:
    """Путь к самому тяжёлому списку на первых двух уровнях `data` — для ответов без своего пейджера."""
    best: tuple[int, tuple[str, ...]] | None = None
    if not isinstance(data, dict):
        return None
    for key, value in data.items():
        candidates = [((key,), value)]
        if isinstance(value, dict):
            candidates += [((key, inner), item) for inner, item in value.items()]
        for path, item in candidates:
            if isinstance(item, list) and item:
                weight = size(item)
                if best is None or weight > best[0]:
                    best = (weight, path)
    return best[1] if best else None


def _lists(value: Any, path: tuple[Any, ...] = ()) -> list[tuple[int, tuple[Any, ...]]]:
    """Все непустые списки внутри `value` на любой глубине (кроме пометки `truncated`) с их весом."""
    found: list[tuple[int, tuple[Any, ...]]] = []
    if isinstance(value, dict):
        for key, item in value.items():
            if key != "truncated":
                found += _lists(item, path + (key,))
    elif isinstance(value, list):
        if value and path:
            found.append((size(value), path))
        for index, item in enumerate(value):
            found += _lists(item, path + (index,))
    return found


def _dotted(path: tuple[Any, ...]) -> str:
    return ".".join(str(key) for key in path)


def _halve_lists(envelope: dict[str, Any], budget: int, skip: tuple[Any, ...] | None, floor: int,
                 log: dict[str, dict[str, int]]) -> None:
    """Вдвое укорачивает самый тяжёлый список (не короче `floor`), пока ответ не влезет.

    `skip` — главный список: он уже подобран поиском, его не трогаем (вложенные в него — можно).
    Сколько оставлено и отброшено — в `log` по точечному пути списка."""
    data = envelope["data"]
    for _ in range(400):  # каждый шаг укорачивает список вдвое — хватает с запасом
        if size(envelope) <= budget:
            return
        candidates = [(weight, path) for weight, path in _lists(data)
                      if path != skip and len(_get_any(data, path)) > floor]
        if not candidates:
            return
        _, path = max(candidates, key=lambda item: item[0])
        items = _get_any(data, path)
        keep = max(floor, len(items) // 2)
        entry = log.setdefault(_dotted(path), {"returned": len(items), "omitted": 0})
        entry["omitted"] += len(items) - keep
        entry["returned"] = keep
        _set_any(data, path, items[:keep])


def _get_any(data: Any, path: tuple[Any, ...]) -> Any:
    for key in path:
        data = data[key]
    return data


def _set_any(data: Any, path: tuple[Any, ...], value: Any) -> None:
    _get_any(data, path[:-1])[path[-1]] = value


def _window(total: int, keep: int, anchor: int | None) -> tuple[int, int]:
    if anchor is None:
        return 0, keep
    start = max(0, min(anchor - keep // 2, total - keep))
    return start, start + keep


def _strings(value: Any, path: tuple[Any, ...] = ()) -> list[tuple[int, tuple[Any, ...]]]:
    found: list[tuple[int, tuple[Any, ...]]] = []
    if isinstance(value, str):
        found.append((len(value), path))
    elif isinstance(value, dict):
        for key, item in value.items():
            if key != "truncated":
                found += _strings(item, path + (key,))
    elif isinstance(value, list):
        for index, item in enumerate(value):
            found += _strings(item, path + (index,))
    return found


def _cut_strings(envelope: dict[str, Any], budget: int) -> bool:
    """Режет самые длинные строки `data` пополам, пока ответ не влезет. True — что-то резали."""
    cut = False
    for _ in range(200):  # каждая итерация уменьшает самую длинную строку вдвое — хватает с запасом
        if size(envelope) <= budget:
            break
        strings = [item for item in _strings(envelope["data"]) if item[0] > MIN_STRING_CHARS]
        if not strings:
            break
        length, path = max(strings, key=lambda item: item[0])
        target: Any = envelope["data"]
        for key in path[:-1]:
            target = target[key]
        target[path[-1]] = target[path[-1]][: max(MIN_STRING_CHARS, length // 2)].rstrip() + STRING_CUT_MARK
        cut = True
    return cut


def fit(envelope: dict[str, Any], pager: Pager | None = None, budget: int = RESPONSE_BUDGET_CHARS) -> dict[str, Any]:
    """Конверт `{ok, data, …}`, который при сериализации не длиннее `budget` знаков (если это возможно).

    Исходный конверт не меняется. Ошибки и ответы без `data`-словаря возвращаются как есть.
    """
    if size(envelope) <= budget or not isinstance(envelope.get("data"), dict):
        return envelope
    result = copy.deepcopy(envelope)
    data = result["data"]
    pager = pager or Pager()
    path = pager.path if isinstance(_get(data, pager.path), list) else _largest_list(data)
    note: dict[str, Any] = {"reason": "response_budget", "budget_chars": budget}
    data["truncated"] = note
    strings_cut = False
    if path is not None:
        full = _get(data, path)
        cursor_of = pager.cursor_of if path == pager.path else None
        anchor = pager.anchor if path == pager.path else None
        if anchor is not None and not 0 <= anchor < len(full):
            anchor = None

        native_cursor = data.get(pager.cursor_field, _MISSING)

        def apply(keep: int) -> int:
            """Оставляет `keep` элементов и дописывает пометку и курсор; возвращает размер ответа."""
            start, end = _window(len(full), keep, anchor)
            _set(data, path, full[start:end])
            for key in ("next_cursor", "hint"):
                note.pop(key, None)
            if native_cursor is _MISSING:
                data.pop(pager.cursor_field, None)
            else:
                data[pager.cursor_field] = native_cursor
            note.update({"list": ".".join(path), "returned": keep, "omitted": len(full) - keep})
            if end < len(full) and cursor_of is not None:
                cursor = cursor_of(full[end])
                data[pager.cursor_field] = cursor
                note["next_cursor"] = cursor
                note["hint"] = f"ответ укорочен по размеру: продолжение — с {pager.cursor_field}"
            elif keep < len(full):
                note["hint"] = "ответ укорочен по размеру: уменьши limit или сузь запрос"
            return size(result)

        # Сводка или заметки сами больше половины бюджета: сначала режем их, иначе поиск ниже
        # выбросит весь список ради текста, который потом всё равно укоротится.
        if apply(0) > budget // 2:
            strings_cut = _cut_strings(result, budget // 2)
        low, high = 0, len(full)  # наибольшее keep, при котором влезает
        while low < high:
            middle = (low + high + 1) // 2
            if apply(middle) <= budget:
                low = middle
            else:
                high = middle - 1
        # Хотя бы один элемент: иначе курсор указывает на начало этой же страницы и агент зацикливается.
        # Слишком большой элемент укорачивается ниже — по вложенным спискам и строкам.
        apply(max(low, 1 if full else 0))
    trimmed: dict[str, dict[str, int]] = {}
    _halve_lists(result, budget, path, 1, trimmed)
    if size(result) > budget:
        strings_cut = _cut_strings(result, budget) or strings_cut
    _halve_lists(result, budget, path, 0, trimmed)
    if trimmed:
        note["lists_trimmed"] = trimmed
        note.setdefault("hint", "ответ укорочен по размеру: уменьши limit или сузь запрос")
    if strings_cut:
        note["strings_cut"] = True
        note.setdefault("hint", "длинные тексты укорочены по размеру ответа")
    return result
