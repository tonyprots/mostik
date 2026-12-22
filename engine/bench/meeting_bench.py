"""Стенд встреч (ASR-8): сборка синтетических звонков, прогон движка, счёт и сравнение.

Запуск из engine/ (Python движка, например ~/.venvs/transcriber-v4/bin/python):

    python bench/meeting_bench.py build                      # корпус в bench/out/meeting-bench/corpus
    python bench/meeting_bench.py run --variant none         # прогон + счёт → results/none.{json,md}
    python bench/meeting_bench.py run --variant exact --variant max
    python bench/meeting_bench.py compare results/none.json results/exact.json
    python bench/meeting_bench.py run --label raw --option echo_cancel=false   # REC-4 без вычитания эха
    python bench/meeting_bench.py score <папка встречи> <папка прогона>   # одна встреча
    python bench/meeting_bench.py labels <папка с reference.tsv>          # проверить ручную разметку

`run --corpus <папка>` принимает и папку постановочных звонков (у каждой встречи — reference.json
или reference.tsv). Подробности и цифры — docs/bench-meetings.md.
"""
from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from meetbench import RESULT_SCHEMA, build, reference, report, runner, score  # noqa: E402

BASE = HERE / "out" / "meeting-bench"


def cmd_build(args: argparse.Namespace) -> int:
    only = {int(x) for x in args.only.split(",")} if args.only else None
    out = Path(args.out)
    if args.clean and out.exists():
        shutil.rmtree(out)
    build.build(out, seed=args.seed, count=args.count, only=only, echo_profile=args.echo_profile)
    return 0


def _meetings(corpus: Path, only: str | None) -> list[Path]:
    folders = sorted(p for p in corpus.iterdir() if p.is_dir() and (p / "manifest.json").is_file()
                     and ((p / reference.FILE).is_file() or (p / reference.TSV).is_file()))
    if only:
        wanted = set(only.split(","))
        folders = [p for p in folders if p.name in wanted or str(folders.index(p)) in wanted]
    return folders


def _score_rows(folders: list[Path], run_dirs: dict[str, Path]) -> list[dict]:
    rows = []
    for folder in folders:
        run_dir = run_dirs.get(folder.name)
        if run_dir is None:
            continue
        rows.append(score.score_meeting(reference.load(folder), score.load_hypothesis(run_dir)))
    return rows


def write_result(label: str, rows: list[dict], out_dir: Path, meta: dict) -> Path:
    groups = score.groups(rows)
    data = {"schema": RESULT_SCHEMA, "version": 1, "label": label, **meta, "groups": groups, "meetings": rows}
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{label}.json"
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    md = [f"# Стенд встреч: {label}", "", f"Версия кода `{meta.get('code_version')}`, встреч {len(rows)}.", "",
          report.table(groups), "", "## Источники имён", "", report.sources_table(groups["все"]), "",
          "## По встречам", "", report.per_meeting(rows), ""]
    (out_dir / f"{label}.md").write_text("\n".join(md), encoding="utf-8")
    return path


def cmd_room(args: argparse.Namespace) -> int:
    from meetbench import room

    room.build(Path(args.corpus), Path(args.out), cache=BASE / "clips")
    return 0


def cmd_run(args: argparse.Namespace) -> int:
    corpus = Path(args.corpus)
    folders = _meetings(corpus, args.only)
    if not folders:
        print(f"в {corpus} нет встреч с эталоном", file=sys.stderr)
        return 2
    fluid = runner.find_fluidaudio()
    if fluid is None:
        print("нет fluidaudiocli (vendor/fluidaudio/ или MOSTIK_BENCH_FLUIDAUDIO)", file=sys.stderr)
        return 2
    runner.prepare_env(BASE, fluid)
    version = runner.code_version(fluid)
    runs = Path(args.runs)
    options = runner.parse_options(args.option)
    for variant in args.variant or ["none"]:
        run_dirs = {}
        for folder in folders:
            run_dirs[folder.name] = runner.run_one(folder, variant, runs, version, tracks_from=args.tracks_from,
                                                   options=options, label=args.label if options else None,
                                                   reuse_from=args.reuse_from)
        rows = _score_rows(folders, run_dirs)
        label = f"{args.label}-{variant}" if args.label else variant
        path = write_result(label, rows, Path(args.results), {"variant": variant, "code_version": version,
                                                                  "corpus": str(corpus), "options": options})
        print(report.table({"все": score.aggregate(rows)}))
        print(f"→ {path}")
    return 0


def cmd_rescore(args: argparse.Namespace) -> int:
    """Пересчитать метрики готовых прогонов (папка `runs/<версия>/<вариант>`) текущим кодом счёта."""
    corpus = Path(args.corpus)
    runs_dir = Path(args.runs_dir)
    folders = [f for f in _meetings(corpus, args.only) if (runs_dir / f.name / "transcript.json").is_file()]
    rows = _score_rows(folders, {f.name: runs_dir / f.name for f in folders})
    path = write_result(args.label, rows, Path(args.results), {"variant": runs_dir.name,
                                                               "code_version": runs_dir.parent.name,
                                                               "corpus": str(corpus), "rescored": True})
    print(report.table({"все": score.aggregate(rows)}))
    print(f"→ {path}")
    return 0


def cmd_score(args: argparse.Namespace) -> int:
    row = score.score_meeting(reference.load(Path(args.meeting)), score.load_hypothesis(Path(args.run)))
    print(json.dumps(row, ensure_ascii=False, indent=2))
    return 0


def cmd_compare(args: argparse.Namespace) -> int:
    base = json.loads(Path(args.base).read_text(encoding="utf-8"))
    cand = json.loads(Path(args.candidate).read_text(encoding="utf-8"))
    for group in args.group or ["все"]:
        if group in base["groups"] and group in cand["groups"]:
            print(report.compare(base, cand, group))
            print()
    return 0


def cmd_labels(args: argparse.Namespace) -> int:
    folder = Path(args.folder)
    data = reference.from_tsv(folder / reference.TSV, meeting=folder.name)
    if args.write:
        reference.write(folder, data)
    remote = [s["name"] for s in data["speakers"] if s["role"] == "remote"]
    print(f"реплик {len(data['turns'])}, собеседники: {', '.join(remote)}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("build", help="собрать синтетический корпус")
    p.add_argument("--out", default=str(BASE / "corpus"))
    p.add_argument("--seed", default=build.DEFAULT_SEED)
    p.add_argument("--count", type=int)
    p.add_argument("--only", help="номера встреч через запятую")
    p.add_argument("--clean", action="store_true")
    p.add_argument("--echo-profile", default="normal", choices=("normal", "hard", "off"),
                   help="hard — громкие колонки ноутбука: насыщение динамика и смена пути эха; "
                        "off — те же встречи без эха, контроль для моей речи (REC-4)")
    p.set_defaults(func=cmd_build)
    p = sub.add_parser("run", help="прогнать корпус через движок и посчитать")
    p.add_argument("--corpus", default=str(BASE / "corpus"))
    p.add_argument("--runs", default=str(BASE / "runs"))
    p.add_argument("--results", default=str(BASE / "results"))
    p.add_argument("--variant", action="append", choices=runner.VARIANTS)
    p.add_argument("--label")
    p.add_argument("--only", help="id встреч или номера через запятую")
    p.add_argument("--tracks-from", help="версия кода, чьи расшифровки дорожек взять (меряется только постобработка)")
    p.add_argument("--option", action="append",
                   help="добавка к команде meeting, ключ=значение (JSON), например echo_cancel=false")
    p.add_argument("--reuse-from", help="версия кода, у прогона которой взять готовые дорожки "
                                        "(движок примет их, только если совпали параметры прогона)")
    p.set_defaults(func=cmd_run)
    p = sub.add_parser("room", help="собрать очные встречи из корпуса звонков (ASR-5)")
    p.add_argument("--corpus", default=str(BASE / "corpus"))
    p.add_argument("--out", default=str(BASE / "corpus-room"))
    p.set_defaults(func=cmd_room)
    p = sub.add_parser("rescore", help="пересчитать метрики готовых прогонов текущим кодом счёта")
    p.add_argument("runs_dir", help="папка runs/<версия>/<вариант>")
    p.add_argument("--label", required=True)
    p.add_argument("--corpus", default=str(BASE / "corpus"))
    p.add_argument("--results", default=str(BASE / "results"))
    p.add_argument("--only")
    p.set_defaults(func=cmd_rescore)
    p = sub.add_parser("score", help="посчитать одну встречу")
    p.add_argument("meeting")
    p.add_argument("run")
    p.set_defaults(func=cmd_score)
    p = sub.add_parser("compare", help="сравнить два итога")
    p.add_argument("base")
    p.add_argument("candidate")
    p.add_argument("--group", action="append")
    p.set_defaults(func=cmd_compare)
    p = sub.add_parser("labels", help="проверить reference.tsv и записать reference.json")
    p.add_argument("folder")
    p.add_argument("--write", action="store_true")
    p.set_defaults(func=cmd_labels)
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
