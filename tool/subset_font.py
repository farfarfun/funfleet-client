"""Rebuild from the client root with fonttools[woff] 4.69.1.

Extract npm package @fontsource/noto-sans-sc 6.0.1 and run
python3 tool/subset_font.py path/to/package
"""

from pathlib import Path
import sys

from fontTools import subset
from fontTools.ttLib import TTFont


def main(source):
    font = TTFont(
        source / "files/noto-sans-sc-chinese-simplified-400-normal.woff2",
        recalcTimestamp=False,
    )
    # Include labels and common Chinese text without bundling every weight.
    chars = {
        ord(char)
        for path in Path("lib").rglob("*.dart")
        for char in path.read_text(encoding="utf-8")
        if ord(char) > 127
    }
    for high in range(0xB0, 0xD8):
        for low in range(0xA1, 0xFF):
            chars.update(map(ord, bytes((high, low)).decode("gb2312", errors="ignore")))
    builder = subset.Subsetter()
    builder.populate(unicodes=chars)
    builder.subset(font)
    font.flavor = None
    dest = Path("assets/fonts")
    dest.mkdir(exist_ok=True, parents=True)
    font.save(dest / "FleetSC.ttf")
    lines = (source / "LICENSE").read_text(encoding="utf-8").splitlines()
    (dest / "OFL.txt").write_text(
        "".join(line.rstrip() + "\n" for line in lines), encoding="utf-8"
    )


if __name__ == "__main__":
    main(Path(sys.argv[1]))
