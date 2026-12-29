"""Протокол движка: номер версии и снимок настроек в `hello` (ARCH-3, ARCH-8).

Описание для людей — `docs/engine-protocol.md`. Здесь только чистая логика без
состояния движка: разбор снимка настроек и сверка версии протокола. Применяет
снимок `server.Engine.apply_settings`.
"""
from __future__ import annotations

from typing import Any

# Версия протокола JSON-строк. Растёт, когда меняется смысл существующей команды или события;
# новые необязательные поля и новые команды версию не меняют. Та же константа в приложении —
# `EngineProtocol.version` (Sources/MostikCore/EngineProtocol.swift).
# 2 — движок единственный писатель манифеста (`manifest_patch`), отменённая встреча — `transcript.status:
# cancelled` вместо `failed` + `code: cancelled`.
PROTOCOL_VERSION = 2

# Сколько полоса встреч ждёт снимок настроек после старта процесса, секунды (ARCH-3). Приложение
# шлёт его первой строкой, так что ждать обычно нечего; это страховка от старого приложения или
# сбоя порядка. Не дождались — встреча идёт с настройками по умолчанию, в журнале предупреждение.
SETTINGS_WAIT_S = 10.0

SNAPSHOT_KEYS = ("voice_memory", "owner_voice", "hidden_terms", "power", "polish_cli", "developer_terms")


def parse_settings(raw: Any) -> dict[str, Any]:
    """Снимок настроек из `hello.settings`: только известные ключи правильного типа.

    Неизвестные ключи и ключи неверного типа отбрасываются молча: новое приложение со старым
    движком не должно ронять рукопожатие. Возвращает словарь с подмножеством `SNAPSHOT_KEYS`.
    """
    if not isinstance(raw, dict):
        return {}
    result: dict[str, Any] = {}
    if isinstance(raw.get("voice_memory"), bool):
        result["voice_memory"] = raw["voice_memory"]
    if isinstance(raw.get("owner_voice"), bool):
        result["owner_voice"] = raw["owner_voice"]
    if isinstance(raw.get("developer_terms"), bool):
        result["developer_terms"] = raw["developer_terms"]
    terms = raw.get("hidden_terms")
    if isinstance(terms, list) and all(isinstance(term, str) for term in terms):
        result["hidden_terms"] = [term for term in terms]
    if isinstance(raw.get("power"), dict):
        result["power"] = dict(raw["power"])
    if isinstance(raw.get("polish_cli"), str):
        result["polish_cli"] = raw["polish_cli"]
    return result


def protocol_warning(client: Any) -> str | None:
    """Предупреждение для журнала, если версия приложения не совпала с нашей; иначе None.

    Нет поля — приложение старее ARCH-8: тоже не ошибка, просто отмечаем. Несовпадение не роняет
    движок — обе стороны работают с тем, что понимают, и пишут предупреждение в журнал.
    """
    if client is None:
        return "client sent no protocol version"
    if isinstance(client, bool) or not isinstance(client, int):
        return f"client protocol version is not an integer: {client!r}"
    if client != PROTOCOL_VERSION:
        return f"protocol mismatch: client {client}, engine {PROTOCOL_VERSION}"
    return None
