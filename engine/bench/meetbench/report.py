"""Таблицы стенда: итог прогона (markdown + json) и сравнение «база против кандидата»."""
from __future__ import annotations

from typing import Any, Callable, Mapping

# (подпись, извлечение из свода, «меньше — лучше», доля ли это). Доля печатается в процентах при
# любой величине: DER плохой встречи бывает и больше 100 %.
METRICS: tuple[tuple[str, Callable[[Mapping[str, Any]], Any], bool, bool], ...] = (
    ("DER системной дорожки", lambda a: a["der_system"]["der"], True, True),
    ("  пропуск", lambda a: a["der_system"]["miss"], True, True),
    ("  ложная речь", lambda a: a["der_system"]["false_alarm"], True, True),
    ("  путаница", lambda a: a["der_system"]["confusion"], True, True),
    ("DER слитной шкалы", lambda a: a["der_merged"]["der"], True, True),
    ("  путаница", lambda a: a["der_merged"]["confusion"], True, True),
    ("cpWER", lambda a: a["cpwer"], True, True),
    ("WER по дорожкам (без «кто сказал»)", lambda a: a["wer"], True, True),
    ("  WER моей речи (микрофон)", lambda a: a.get("wer_owner"), True, True),
    ("  WER собеседников (система)", lambda a: a.get("wer_remote"), True, True),
    ("Имя верное (доля речи собеседников)", lambda a: a["names"]["accuracy"], False, True),
    ("Подписано именем", lambda a: a["names"]["named_share"], False, True),
    ("Точность подписанного", lambda a: a["names"]["precision"], False, True),
    ("«Я» на моей речи", lambda a: a["owner_accuracy"], False, True),
    ("Короткие < 1 с: верный говорящий", lambda a: a["short_turns"]["lt1"]["accuracy"], False, True),
    ("Короткие < 2 с: верный говорящий", lambda a: a["short_turns"]["lt2"]["accuracy"], False, True),
    ("Поддакивания поверх чужой речи: верный говорящий", lambda a: a["short_turns"]["backchannel"]["accuracy"], False, True),
    ("Утечка эха в «Я» (доля слов собеседников)", lambda a: a["echo"]["leak_rate"], True, True),
    ("Реплик-эха «Я»", lambda a: a["echo"]["echo_turns"], True, False),
    ("«Один собеседник на всех», встреч", lambda a: a["one_speaker_for_all"], True, False),
    ("Число голосов угадано", lambda a: a["speaker_count_exact"], False, True),
    ("На проверку: доля реплик", lambda a: a["review"]["flagged_share"], True, True),
    ("На проверку: полнота по неверным репликам", lambda a: a["review"]["recall"], False, True),
    ("На проверку: точность", lambda a: a["review"]["precision"], False, True),
    ("Голоса слились, очередь пуста, встреч", lambda a: a["review"]["merged_silent"], True, False),
)


def fmt(value: Any, share: bool = True) -> str:
    """Доля — в процентах при любой величине, счётчик — как есть."""
    if value is None:
        return "—"
    if share and isinstance(value, (int, float)) and not isinstance(value, bool):
        return f"{value * 100:.1f} %"
    return str(value)


def table(groups: Mapping[str, Mapping[str, Any]]) -> str:
    keys = list(groups)
    lines = ["| Метрика | " + " | ".join(f"{k} ({groups[k]['meetings']})" for k in keys) + " |",
             "|---|" + "---|" * len(keys)]
    for label, get, _, share in METRICS:
        lines.append(f"| {label} | " + " | ".join(fmt(_safe(get, groups[k]), share) for k in keys) + " |")
    return "\n".join(lines)


def sources_table(aggregate: Mapping[str, Any]) -> str:
    rows = aggregate["names"]["by_source"]
    if not rows:
        return "Имён не поставлено ни разу."
    lines = ["| Источник имени | Секунд речи | Доля речи собеседников | Точность |", "|---|---|---|---|"]
    for src, value in rows.items():
        lines.append(f"| `{src}` | {value['seconds']:.0f} | {fmt(value['share_of_remote'])} | {fmt(value['precision'])} |")
    return "\n".join(lines)


def per_meeting(rows: list[Mapping[str, Any]]) -> str:
    lines = ["| Встреча | Участн. | Эхо | Лента | DER сист. | DER слитн. | cpWER | Имя верное | Голосов эт./гип. | WER моей речи | Утечка эха |",
             "|---|---|---|---|---|---|---|---|---|---|---|"]
    for row in rows:
        sc = row.get("scenario") or {}
        lines.append(
            f"| {row['meeting']} | {sc.get('participants', '—')} | {'да' if sc.get('echo') else 'нет'} | "
            f"{sc.get('ribbon', '—')} | {fmt(row['der_system']['der'])} | {fmt(row['der_merged']['der'])} | "
            f"{fmt(row['cpwer']['cpwer'])} | {fmt(row['names']['accuracy'])} | "
            f"{row['speakers']['reference_remote']}/{row['speakers']['hypothesis_system']} | "
            f"{fmt(row['wer'].get('owner'))} | {fmt(row['echo']['leak_rate'])} |")
    return "\n".join(lines)


def compare(base: Mapping[str, Any], cand: Mapping[str, Any], group: str = "все") -> str:
    a, b = base["groups"][group], cand["groups"][group]
    lines = [f"| Метрика ({group}) | {base['label']} | {cand['label']} | Разница |", "|---|---|---|---|"]
    for label, get, lower_better, share in METRICS:
        x, y = _safe(get, a), _safe(get, b)
        delta = "—"
        if isinstance(x, (int, float)) and isinstance(y, (int, float)):
            d = y - x
            better = (d < 0) if lower_better else (d > 0)
            mark = "" if abs(d) < 1e-9 else (" лучше" if better else " хуже")
            delta = (f"{d * 100:+.1f} п.п." if share else f"{d:+g}") + mark
        lines.append(f"| {label} | {fmt(x, share)} | {fmt(y, share)} | {delta} |")
    return "\n".join(lines)


def _safe(get: Callable[[Mapping[str, Any]], Any], data: Mapping[str, Any]) -> Any:
    try:
        return get(data)
    except (KeyError, TypeError):
        return None
