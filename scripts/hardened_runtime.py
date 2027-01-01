"""Включён ли hardened runtime: бит CS_RUNTIME (0x10000) в каждом CodeDirectory каждой архитектуры Mach-O.

  python3 -I scripts/hardened_runtime.py <файл>...

Читает сам файл, а не вывод `codesign -dv`: его вид меняется между версиями macOS, и на macOS 27 проверка по
тексту остановила выпуск с верной подписью. Саму подпись проверяет `codesign --verify`. Код: 0 — включён у всех, 1 — нет.
"""
import struct
import sys

CS_RUNTIME = 0x10000
LC_CODE_SIGNATURE = 0x1D


def slices(data):
    magic = data[:4]
    if magic in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
        wide = magic[3] == 0xBF
        step, fmt = (32, ">IIQQII") if wide else (20, ">5I")
        for i in range(struct.unpack_from(">I", data, 4)[0]):
            yield struct.unpack_from(fmt, data, 8 + step * i)[2]
    else:
        yield 0


def flags(data, base):
    """Флаги всех CodeDirectory (основного и запасных) одной архитектуры."""
    magic = data[base:base + 4]
    if magic not in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
        raise ValueError("не Mach-O")
    pos = base + (32 if magic[0] == 0xCF else 28)
    found = []
    for _ in range(struct.unpack_from("<I", data, base + 16)[0]):
        cmd, size = struct.unpack_from("<II", data, pos)
        if cmd == LC_CODE_SIGNATURE:
            blob = base + struct.unpack_from("<I", data, pos + 8)[0]
            for i in range(struct.unpack_from(">I", data, blob + 8)[0]):
                slot, offset = struct.unpack_from(">II", data, blob + 12 + 8 * i)
                if slot == 0 or 0x1000 <= slot < 0x1005:
                    found.append(struct.unpack_from(">I", data, blob + offset + 12)[0])
        pos += size
    return found


def problem(path):
    with open(path, "rb") as file:
        data = file.read()
    try:
        for base in slices(data):
            found = flags(data, base)
            if not found:
                return "нет подписи"
            if not all(value & CS_RUNTIME for value in found):
                return "подписан без hardened runtime, флаги " + ", ".join(map(hex, found))
    except (ValueError, struct.error) as error:
        return f"подпись не читается: {error}"
    return None


if __name__ == "__main__":
    bad = [(path, why) for path in sys.argv[1:] if (why := problem(path))]
    for path, why in bad:
        print(f"{path}: {why}", file=sys.stderr)
    sys.exit(1 if bad or len(sys.argv) < 2 else 0)
