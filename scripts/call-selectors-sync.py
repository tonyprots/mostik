#!/usr/bin/env python3
"""Встроенная копия реестра селекторов ВКС из Resources/call-selectors.json (docs/call-selectors.md).

Правка реестра — в JSON; этот скрипт переписывает Sources/MostikCore/CallSelectorsBuiltIn.swift.
`--check` — только сверить (выход 1, если копия отстала или файл не проходит проверку); его зовёт
scripts/bundle.sh. `--validate <файл>` — только проверить файл.

Проверка повторяет `CallSelectors.decode` (те же правила; поля и номер схемы читаются из
Sources/MostikCore/CallSelectors.swift), чтобы файл, который приложение отвергнет, не уехал в бандл
и не попал во встроенную копию. Swift-тест runCallSelectorsTests сверяет, что обе проверки отвергают
одно и то же.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "Resources" / "call-selectors.json"
TARGET = ROOT / "Sources" / "MostikCore" / "CallSelectorsBuiltIn.swift"
SWIFT = ROOT / "Sources" / "MostikCore" / "CallSelectors.swift"
STATUSES = {"verified", "unverified", "empty"}


def swift_rules() -> tuple[int, dict[str, dict[str, dict[str, bool]]]]:
    """Номер схемы и поля, которые читает код: {клиент: {поле: {"lowercase", "all_of"}}}."""
    text = SWIFT.read_text(encoding="utf-8")
    schema = int(re.search(r"static let schemaVersion = (\d+)", text).group(1))
    raw = dict(re.findall(r'case (\w+) = "([\w-]+)"', text))
    keys: dict[str, dict[str, dict[str, bool]]] = {}
    for client, name, flags in re.findall(r'Key\(\.(\w+), "(\w+)"((?:, \w+: true)*)\)', text):
        keys.setdefault(raw.get(client, client), {})[name] = {
            "lowercase": "lowercase: true" in flags, "all_of": "allOf: true" in flags,
        }
    if not keys:
        raise SystemExit("не нашёл полей CallSelectors.Key в CallSelectors.swift")
    return schema, keys


def validate(text: str) -> list[str]:
    """Замечания к реестру, как у `CallSelectors.decode`; пусто — файл примут."""
    schema, keys = swift_rules()
    try:
        root = json.loads(text)
    except ValueError:
        return ["not a JSON object"]
    if not isinstance(root, dict):
        return ["not a JSON object"]
    number = root.get("schema_version")
    if not isinstance(number, int) or isinstance(number, bool):
        return ["schema_version missing"]
    if number != schema:
        return [f"schema_version {number} unsupported (expected {schema})"]
    version = root.get("version")
    if not isinstance(version, str) or not version.strip():
        return ["version missing"]
    clients = root.get("clients")
    if not isinstance(clients, dict):
        return ["clients missing"]
    problems: list[str] = []
    values: dict[str, list[str]] = {}

    def strings(client: str, value, path: str, locale: bool) -> bool:
        if value is None:
            return False
        if not isinstance(value, dict):
            problems.append(f"{path}: not an object")
            return False
        filled = False
        for field, items in value.items():
            key = keys.get(client, {}).get(field)
            if key is None:
                problems.append(f"{path}.{field}: unknown field")
                continue
            if key["all_of"] and locale:
                problems.append(f"{path}.{field}: all-of field, allowed only in selectors")
                continue
            if not isinstance(items, list) or not all(isinstance(item, str) for item in items):
                problems.append(f"{path}.{field}: not a list of strings")
                continue
            for item in items:
                if not item or item.strip() != item:
                    problems.append(f'{path}.{field}: empty or padded value "{item}"')
                if key["lowercase"] and item != item.lower():
                    problems.append(f'{path}.{field}: must be lowercase "{item}"')
            values.setdefault(f"{client}.{field}", []).extend(items)
            filled = filled or bool(items)
        return filled

    for name, entry in clients.items():
        if name not in keys:
            continue  # клиент, которого код не читает, пропускается
        if not isinstance(entry, dict):
            problems.append(f"{name}: not an object")
            continue
        strings(name, entry.get("selectors"), f"{name}.selectors", locale=False)
        locales = entry.get("locales")
        if locales is None:
            continue
        if not isinstance(locales, dict):
            problems.append(f"{name}.locales: not an object")
            continue
        for language, locale in locales.items():
            path = f"{name}.locales.{language}"
            if len(language) < 2 or not all(c.isascii() and (c.islower() or c == "-") for c in language):
                problems.append(f"{path}: bad language code")
                continue
            if not isinstance(locale, dict):
                problems.append(f"{path}: not an object")
                continue
            if locale.get("status") not in STATUSES:
                problems.append(f"{path}.status: expected one of {sorted(STATUSES)}")
                continue
            filled = strings(name, locale.get("fields"), f"{path}.fields", locale=True)
            if locale["status"] == "empty" and filled:
                problems.append(f"{path}: status empty, but fields have values")
            if locale["status"] != "empty" and not filled:
                problems.append(f"{path}: no values, status must be empty")
    for client, fields in keys.items():
        for field in fields:
            if not values.get(f"{client}.{field}"):
                problems.append(f"{client}.{field}: no values")
    return sorted(problems)


def render(text: str) -> str:
    problems = validate(text)
    if problems:  # файл, который приложение отвергнет, не встраиваем
        raise SystemExit("call-selectors.json не проходит проверку:\n  " + "\n  ".join(problems))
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
    if sys.argv[1:2] == ["--validate"]:
        problems = validate(Path(sys.argv[2]).read_text(encoding="utf-8"))
        for problem in problems:
            print(problem)
        return 1 if problems else 0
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
