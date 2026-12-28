"""Parakeet иногда приклеивает «x» к последней точке и пишет `<unk>`: в текст они не попадают."""
from __future__ import annotations

import numpy as np
import pytest

from mostik_engine import models
from audio_transcription.backends import clean_onnx_text


@pytest.mark.parametrize(
    ("raw", "clean"),
    [
        ("Der Bericht ist fertig.x", "Der Bericht ist fertig."),
        ("Ist der Bericht fertig?x ", "Ist der Bericht fertig?"),
        ("Er kam am 16<unk> Platz an.", "Er kam am 16 Platz an."),
        ("<unk>", ""),
        ("Wir nutzen Version 2.x", "Wir nutzen Version 2.x"),
        ("Das ist Mac OS X", "Das ist Mac OS X"),
        ("Der Wert ist x.", "Der Wert ist x."),
        ("Встреча завтра.", "Встреча завтра."),
    ],
)
def test_clean_onnx_text(raw: str, clean: str) -> None:
    assert clean_onnx_text(raw) == clean


def test_dictation_window_is_cleaned(monkeypatch: pytest.MonkeyPatch) -> None:
    class Model:
        def recognize(self, waveform, sample_rate):
            return "Der Bericht ist fertig.x"

    pool = models.ModelPool()
    monkeypatch.setattr(pool, "primary", lambda language: Model())
    assert pool.recognize(np.zeros(16000, np.float32), "de") == "Der Bericht ist fertig."
