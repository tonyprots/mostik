"""Имена по обращениям (name_address) на открытых разговорах с подписанными репликами.

Данные скачиваются отдельно и в репозиторий не входят:
- MediaSum, тестовая часть: https://huggingface.co/datasets/ccdv/mediasum (test_data.zip) — интервью NPR и CNN;
- RusDraCor: https://github.com/dracor-org/rusdracor — русские пьесы в TEI, каждая сцена — разговор.

Тот, у кого больше всего реплик, — «Я», остальные — «Собеседник N». Приглашённые — все участники и двое
посторонних. Каждый разговор проходит тот же путь, что в приложении: подсказки → `name_evidence.decide`.

    python engine/bench/name_address_bench.py <test_data.txt> <папка rusdracor/tei> [--half 0|1]
"""
from __future__ import annotations

import argparse
import glob
import json
from pathlib import Path
import random
import re
import sys
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from mostik_engine import name_address, name_evidence  # noqa: E402

TEI = "{http://www.tei-c.org/ns/1.0}"
XML = "{http://www.w3.org/XML/1998/namespace}"
TITLES = r"^(MR|MS|MRS|DR|PROFESSOR|PROF|SEN|REP|SENATOR|GOV|GEN|PRESIDENT|SECRETARY|CAPTAIN|JUDGE|REVEREND|REV|SGT|COL|LT|MAJOR)\.?\s+"


def _clean(speaker: str) -> str:
    speaker = re.sub(r"\(.*?\)", "", speaker).split(",")[0].strip()
    speaker = re.sub(r"^(UNIDENTIFIED|ANNOUNCER).*", "", speaker, flags=re.I)
    for _ in range(2):
        speaker = re.sub(TITLES, "", speaker, flags=re.I)
    return " ".join(word.capitalize() for word in speaker.split())


def _join(speakers: list[str], texts: list[str]) -> list[list[str]]:
    turns: list[list[str]] = []
    for speaker, text in zip(speakers, texts):
        if turns and turns[-1][0] == speaker:
            turns[-1][1] += " " + text
        else:
            turns.append([speaker, text])
    return turns


def interviews(path: str) -> list[list[list[str]]]:
    result = []
    for line in open(path, encoding="utf-8"):
        item = json.loads(line)
        speakers = [_clean(s) for s in item["speaker"]]
        full = [s for s in dict.fromkeys(speakers) if len(s.split()) > 1]
        same = {s: [f for f in full if f.split()[-1] == s] for s in speakers}
        speakers = [same[s][0] if len(same[s]) == 1 else s for s in speakers]
        names = set(speakers)
        if "" in names or not 2 <= len(names) <= 6 or any(len(n.split()) < 2 for n in names) or len(speakers) < 8:
            continue
        result.append(_join(speakers, item["utt"]))
    return result


def plays(folder: str) -> list[list[list[str]]]:
    result = []
    for path in sorted(glob.glob(f"{folder}/*.xml")):
        root = ET.parse(path).getroot()
        cast = [" ".join("".join(item.itertext()).split()) for item in root.iter(TEI + "castItem")]
        names = {}
        for person in root.iter(TEI + "person"):
            name = next((" ".join("".join(x.itertext()).split()) for x in person.iter(TEI + "persName")
                         if not x.get(XML + "lang")), "")
            key = name.split()[0].casefold() if name else ""
            for line in cast:
                match = re.match(r"((?:[А-ЯЁ][а-яёА-ЯЁ-]+\s*)+)", line)
                if match and key and key in match.group(1).casefold().split():
                    name = match.group(1).strip()
                    break
            names[person.get(XML + "id")] = " ".join(word.capitalize() for word in name.split())
        for scene in root.iter(TEI + "div"):
            if scene.find(TEI + "sp") is None or next(scene.iter(TEI + "l"), None) is not None:
                continue  # стихи — не разговор
            speakers, texts = [], []
            for speech in scene.findall(TEI + "sp"):
                who = (speech.get("who") or "").split()
                parts = []
                for part in speech.findall(TEI + "p"):
                    for stage in list(part.iter(TEI + "stage")):
                        tail = stage.tail
                        stage.clear()
                        stage.tail = tail
                    parts.append(" ".join("".join(part.itertext()).split()))
                if len(who) == 1 and " ".join(parts).strip():
                    speakers.append(names.get(who[0].strip("#"), "?"))
                    texts.append(" ".join(parts))
            if 2 <= len(set(speakers)) <= 6 and len(speakers) >= 10:
                result.append(_join(speakers, texts))
    return result


def _first_name(shown: str, full: str) -> bool:
    key = name_address._skeleton(shown.split()[0])
    return any(key == name_address._skeleton(word) or key in map(name_address._skeleton, name_address._HOME.get(
        name_address._skeleton(word), [])) for word in full.split())


def run(talks: list[list[list[str]]], *, two: bool, invited: bool, wrong_labels: float = 0.0, calendar: str = "") -> str:
    """`wrong_labels` — доля реплик, отданных чужой метке. `calendar` — right / wrong: имя из календаря."""
    total = good = bad = 0
    for index, talk in enumerate(talks):
        names = list(dict.fromkeys(name for name, _ in talk))
        if (len(names) == 2) != two:
            continue
        rng = random.Random(index)
        other = [name for name, _ in talks[(index + 7) % len(talks)][:2] if name not in names]
        me = max(names, key=lambda name: sum(speaker == name for speaker, _ in talk))
        rest = [name for name in names if name != me]
        label = {me: "Я", **{name: f"Собеседник {n}" for n, name in enumerate(rest, 1)}}
        turns = [{"label": label[name], "text": text} for name, text in talk]
        if wrong_labels and len(rest) > 1:
            for turn in turns:
                if turn["label"] != "Я" and rng.random() < wrong_labels:
                    turn["label"] = rng.choice([label[name] for name in rest if label[name] != turn["label"]])
        people = [*rest, *other] if invited else []
        clues = []
        if calendar:
            people = [rest[0]] if calendar == "right" else other[:1]
            clues = [name_evidence.evidence("Собеседник 1", name, "calendar") for name in people]
        clues += name_address.clues(turns, invited=people, own=[me])
        decision = name_evidence.decide(clues, attendees=people, own=[me])
        truth = {label[name]: name for name in rest}
        total += len(rest)
        for key, item in decision.named.items():
            right = item.name == truth[key] or item.name not in people and _first_name(item.name, truth[key])
            good += right
            bad += not right
    return (f"{'вдвоём' if two else 'группа'}, приглашённые {'известны' if invited else 'неизвестны'}"
            f"{f', чужих реплик {wrong_labels:.0%}' if wrong_labels else ''}{f', календарь {calendar}' if calendar else ''}: "
            f"голосов {total}, верно {good} ({good / max(1, total):.0%}), неверно {bad}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("interviews")
    parser.add_argument("plays")
    parser.add_argument("--half", type=int, default=1, help="0 — на ней подбирали, 1 — проверка")
    args = parser.parse_args()
    for title, talks in (("Интервью", interviews(args.interviews)), ("Пьесы", plays(args.plays))):
        talks = talks[args.half::2]
        print(title)
        for two, invited, wrong in ((True, True, 0), (False, True, 0), (False, True, 0.1), (True, False, 0), (False, False, 0)):
            print("  " + run(talks, two=two, invited=invited, wrong_labels=wrong))
        for calendar in ("right", "wrong"):
            print("  " + run(talks, two=True, invited=False, calendar=calendar))


if __name__ == "__main__":
    main()
