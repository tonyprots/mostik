#!/usr/bin/env python3
"""Встроенная копия реестра селекторов ВКС из Resources/call-selectors.json (docs/call-selectors.md).

Правка реестра — в JSON; этот скрипт переписывает Sources/MostikCore/CallSelectorsBuiltIn.swift.
`--check` — только сверить (выход 1, если копия отстала). Swift-тест runCallSelectorsTests сверяет то же.
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "Resources" / "call-selectors.json"
TARGET = ROOT / "Sources" / "MostikCore" / "CallSelectorsBuiltIn.swift"


def render(text: str) -> str:
    json.loads(text)  # битый JSON не встраиваем
    body = text.rstrip("\n")
    if '"""#' in body:
        raise SystemExit("call-selectors.json содержит \"\"\"# — не встраивается в сырую строку Swift")
    return (
        "// Создано из Resources/call-selectors.json — правится вместе с ним (тест runCallSelectorsTests сверяет).\n"
        "\n"
        "extension CallSelectors {\n"
        "    /// Встроенная копия реестра на случай, если файла в бандле нет или он не прошёл проверку.\n"
        '    public static let builtInJSON = #"""\n'
        f"{body}\n"
        '"""#\n'
        "}\n"
    )


def main() -> int:
    wanted = render(SOURCE.read_text(encoding="utf-8"))
    current = TARGET.read_text(encoding="utf-8") if TARGET.exists() else ""
    if "--check" in sys.argv[1:]:
        if current != wanted:
            print(f"{TARGET.relative_to(ROOT)} отстала от {SOURCE.relative_to(ROOT)}: scripts/call-selectors-sync.py", file=sys.stderr)
            return 1
        return 0
    if current != wanted:
        TARGET.write_text(wanted, encoding="utf-8")
        print(f"обновлён {TARGET.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
