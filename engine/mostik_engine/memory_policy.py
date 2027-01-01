"""Память: что выгружать и что разрешать во время расшифровки встречи (ARCH-4, ARCH-5) и в простое.

Чистые функции от объёма памяти Mac — их проверяют тесты; движок зовёт их из полосы встреч.

Замер холодного старта (2026-12-21, Mac 16 ГБ, синтетический звук, модели из кэша HF,
`ModelPool` движка в отдельном процессе):

- русская (GigaAM v4 + Silero VAD): загрузка в новом процессе 1,6 с при прогретом дисковом кэше,
  до 4,9 с при холодном; повторная загрузка в том же процессе после выгрузки — 1,0 с;
- английская (Whisper large-v3-turbo, MLX, отдельный процесс): загрузка 4,7 с плюс 1,9 с первое
  окно; повторная загрузка после выгрузки — 5,2 с.

Для английского это заметная задержка первой диктовки, поэтому пул выгружаем только на Mac
с памятью до 16 ГБ включительно — там transcriber рядом с моделями диктовки и локальной LLM
упирается в своп и `diarization_memory`. После полосы встреч пул поднимается в фоне.
"""
from __future__ import annotations

import ctypes
import os
import sys

GIB = 1024 ** 3
# Граница «маленького» Mac: 8 и 16 ГБ — выгружаем и не держим проверяющую рядом с transcriber.
SMALL_MAC_BYTES = 16 * GIB
# Mac, где и одна прогретая модель речи заметна всей системе. То же число — `MemoryProfile.lowLimit` в приложении.
LOW_MEMORY_BYTES = 8 * GIB
# Уровни `kern.memorystatus_vm_pressure_level`: 1 — норма, 2 — предупреждение, 4 — критический.
PRESSURE_WARNING = 2
# «Простой» для принудительной выгрузки: sweep(now + FAR_FUTURE_S) выгружает всё, что не занято.
FAR_FUTURE_S = 1e9


def total_ram_bytes() -> int | None:
    """Физическая память Mac в байтах; не удалось узнать — None (считаем Mac маленьким)."""
    try:
        pages = os.sysconf("SC_PHYS_PAGES")
        size = os.sysconf("SC_PAGE_SIZE")
    except (ValueError, OSError, AttributeError):
        return None
    if not isinstance(pages, int) or not isinstance(size, int) or pages <= 0 or size <= 0:
        return None
    return pages * size


def small_mac(ram_bytes: int | None) -> bool:
    """До 16 ГБ включительно. Неизвестный объём — тоже маленький: безопасная сторона."""
    return ram_bytes is None or ram_bytes <= SMALL_MAC_BYTES


def memory_pressure_level() -> int | None:
    """Нехватка памяти по оценке самой macOS: 1, 2 или 4; узнать не удалось или не macOS — None."""
    if sys.platform != "darwin":
        return None
    try:
        libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        value, size = ctypes.c_int(0), ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        failed = libc.sysctlbyname(b"kern.memorystatus_vm_pressure_level", ctypes.byref(value), ctypes.byref(size),
                                   None, ctypes.c_size_t(0))
    except (OSError, AttributeError):
        return None
    return None if failed else value.value


def release_unused_early(ram_bytes: int | None) -> bool:
    """Отпускать ли раньше срока модель, прогретую заранее и ни разу не понадобившуюся.

    Только на Mac до 8 ГБ и только пока macOS сообщает о нехватке памяти. Объём или уровень неизвестен —
    нет: ранняя выгрузка стоит ожидания на следующей диктовке.
    """
    if ram_bytes is None or ram_bytes > LOW_MEMORY_BYTES:
        return False
    return (memory_pressure_level() or 0) >= PRESSURE_WARNING


def unload_dictation_for_meeting(ram_bytes: int | None) -> bool:
    """ARCH-5: выгружать ли пул диктовки и локальную LLM в начале полосы встреч."""
    return small_mac(ram_bytes)


def reload_dictation_after_meeting(ram_bytes: int | None, *, unloaded: bool, queue_empty: bool) -> bool:
    """Поднимать ли пул в фоне после встречи: только если выгружали и следующей встречи в очереди нет."""
    return unloaded and queue_empty and small_mac(ram_bytes)


def verifier_during_meeting(ram_bytes: int | None) -> bool:
    """ARCH-4: можно ли включить проверяющую для диктовки, начатой посреди расшифровки встречи.

    На маленьком Mac — нет: вторая модель распознавания рядом с transcriber и диаризацией ведёт
    к свопу и `diarization_memory` (ради этого проверяющую и выключали). На большем — да.
    """
    return not small_mac(ram_bytes)
