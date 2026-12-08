#!/usr/bin/env python3
"""Strict dual-arch (arm64 + arm64e) ObjC++/C++ syntax audit against iPhoneOS SDK."""
from pathlib import Path
import json
import shutil
import subprocess
import sys

P = Path(__file__).resolve().parents[1]
SDK = Path("/var/minis/shared/sdks/iPhoneOS16.5.sdk")


def find_clang():
    for cand in ["clang++", "clang++-19", "clang++-18", "clang++-17", "clang++-16"]:
        p = shutil.which(cand)
        if p:
            return p
    raise SystemExit("clang++ not found")


def main():
    if not SDK.is_dir():
        raise SystemExit(f"Missing iPhoneOS SDK at {SDK}")
    clang = find_clang()
    sources = sorted(P.glob("common/*.cpp")) + sorted(P.glob("frontend/*.mm")) + sorted(P.glob("prefs/*.mm"))
    assert sources, "No sources found"

    report = {"clang": clang, "sdk": str(SDK), "results": []}
    for arch in ["arm64", "arm64e"]:
        for src in sources:
            cmd = [
                clang,
                "-target", f"{arch}-apple-ios15.0",
                "-isysroot", str(SDK),
                "-std=c++17", "-fblocks", "-fsyntax-only",
                "-Wall", "-Wextra", "-Werror", "-Wno-deprecated-declarations",
            ]
            if src.suffix == ".mm":
                cmd += ["-fobjc-arc", "-x", "objective-c++"]
            else:
                cmd += ["-x", "c++"]
            cmd.append(str(src))
            res = subprocess.run(cmd, capture_output=True, text=True, cwd=P)
            rel = str(src.relative_to(P))
            if res.returncode != 0:
                print(f"FAIL [{arch}] {rel}:\n{res.stderr}", file=sys.stderr)
                raise SystemExit(res.returncode)
            print(f"OK   [{arch}] {rel}", flush=True)
            report["results"].append({"arch": arch, "file": rel, "ok": True})

    ev = P / "evidence"
    ev.mkdir(exist_ok=True)
    (ev / "syntax.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"ALL_SYNTAX_OK total={len(report['results'])}")


if __name__ == "__main__":
    main()
