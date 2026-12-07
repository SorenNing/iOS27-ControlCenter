#!/usr/bin/env python3
"""Generate backboard/CC27GlassShader.inc from backboard/CC27GlassShader.metal."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "backboard" / "CC27GlassShader.metal"
DST = ROOT / "backboard" / "CC27GlassShader.inc"


def render_inc(raw: bytes) -> str:
    lines = ["// Auto-generated from backboard/CC27GlassShader.metal by tools/gen_shader_inc.py"]
    for i in range(0, len(raw), 16):
        chunk = raw[i:i + 16]
        lines.append("    " + ", ".join(f"0x{b:02x}" for b in chunk) + ",")
    return "\n".join(lines) + "\n"


def main() -> int:
    raw = SRC.read_bytes()
    expected = render_inc(raw)
    if "--check" in sys.argv:
        if not DST.exists() or DST.read_text() != expected:
            print("FAIL: CC27GlassShader.inc is out of sync with CC27GlassShader.metal")
            return 1
        print(f"OK: CC27GlassShader.inc matches CC27GlassShader.metal ({len(raw)} bytes)")
        return 0
    DST.write_text(expected)
    print(f"Generated {DST.relative_to(ROOT)} ({len(raw)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
