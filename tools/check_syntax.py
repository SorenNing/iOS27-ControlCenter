#!/usr/bin/env python3
"""Dual-arch (arm64 + arm64e) strict clang++ -fsyntax-only check against iPhoneOS16.5.sdk."""
from pathlib import Path
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SDK_CANDIDATES = [
    Path("/var/minis/shared/sdks/iPhoneOS16.5.sdk"),
    Path("/opt/theos/sdks/iPhoneOS16.5.sdk"),
]


def find_sdk() -> Path:
    for p in SDK_CANDIDATES:
        if p.is_dir():
            return p
    raise SystemExit("iPhoneOS16.5.sdk not found")


def main() -> int:
    sdk = find_sdk()
    sources = (
        sorted((ROOT / "backboard").glob("*.mm"))
        + sorted((ROOT / "frontend").glob("*.mm"))
        + sorted((ROOT / "prefs").glob("*.mm"))
    )
    results = []
    for arch in ("arm64", "arm64e"):
        for src in sources:
            rel = str(src.relative_to(ROOT))
            cmd = [
                "clang++",
                "-target", f"{arch}-apple-ios15.0",
                "-isysroot", str(sdk),
                "-std=c++17", "-stdlib=libc++",
                "-fobjc-arc", "-fblocks",
                "-fsyntax-only",
                "-Wall", "-Wextra", "-Werror", "-Wno-deprecated-declarations",
                str(src),
            ]
            print(f"[SYNTAX] {arch:6s} {rel}", flush=True)
            r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
            results.append({"arch": arch, "source": rel, "rc": r.returncode, "output": r.stdout})
            if r.returncode != 0:
                print(r.stdout)

    passed = all(x["rc"] == 0 for x in results)
    ok_cnt = sum(1 for x in results if x["rc"] == 0)
    print(f"SYNTAX_SUMMARY: {ok_cnt}/{len(results)} passed (passed={passed})")
    (ROOT / "evidence").mkdir(exist_ok=True)
    (ROOT / "evidence/syntax.json").write_text(json.dumps({"sdk": str(sdk), "passed": passed, "results": results}, indent=2) + "\n")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
