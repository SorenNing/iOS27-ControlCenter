#!/usr/bin/env python3
"""Explicit macOS candidate path. Never dispatches CI, installs, or uploads.

Run only after the normal companion, Settings, helper and glyph artifacts have
been built from the same checkout. Use a separate, clean build worktree. The
regular build path is unchanged and never opts into this provider.
"""
import hashlib
import json
import platform
import subprocess
from pathlib import Path

from verify_repository import (BASELINES, CURRENT, LEGACY, ROOT, SUFFIX, baseline,
                               data_entries, executable_code, require, verify)
import package
import prepare_core


def compile_provider(out):
    sdk = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
    source = ROOT / 'Rewrite/Modules/C27ModuleRepository.m'
    edit = ['xcrun', 'clang', '-isysroot', sdk, '-include', 'stdbool.h', '-I', str(ROOT),
            '-fobjc-arc', '-fblocks', '-Oz', '-Wall', '-Wextra', '-Werror', '-dynamiclib',
            '-framework', 'Foundation', '-framework', 'CoreFoundation', '-Wl,-dead_strip',
            '-Wl,-undefined,dynamic_lookup', f'-Wl,-install_name,@rpath/{CURRENT}.dylib']
    thin = {arch: out / f'{CURRENT}-thin-{arch}.dylib' for arch in ('arm64', 'arm64e')}
    for arch, path in thin.items():
        subprocess.run(edit + ['-target', f'{arch}-apple-ios15.0', str(source), '-o', str(path)], check=True)
        subprocess.run(['xcrun', 'strip', '-x', str(path)], check=True)
    fat = out / f'{CURRENT}-fat.dylib'
    subprocess.run(['xcrun', 'lipo', '-create', *(str(p) for p in thin.values()), '-output', str(fat)], check=True)
    products = {'arm64': fat, 'arm64e': thin['arm64e']}
    for path in products.values():
        subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', '--identifier',
                        f'{CURRENT}.dylib', str(path)], check=True)
        subprocess.run(['codesign', '--verify', '--strict', str(path)], check=True)
    return products


def main():
    require(platform.system() == 'Darwin', 'requires macOS with Xcode; no fallback to a precompiled module core')
    require(not list((ROOT / 'dist').glob('*.deb')), 'use a fresh worktree with no output packages')
    out = ROOT / 'build/source-module-repository'
    out.mkdir(parents=True, exist_ok=False)
    products = compile_provider(out)
    legacy_code = {d for a, *_ in BASELINES for d in executable_code(baseline(a)[1]).values()}
    expected_codes = {'arm64': {0, 0x80000002}, 'arm64e': {0x80000002}}
    for arch, path in products.items():
        code = executable_code(path.read_bytes())
        require(code.keys() == expected_codes[arch], f'{arch}: invalid compiled architectures')
        require(not legacy_code.intersection(code.values()), f'{arch}: precompiled code reused')
    legacy_paths = {prefix + SUFFIX + LEGACY + '.dylib' for _, prefix, _ in BASELINES}
    drop = prepare_core.should_drop_baseline_entry
    try:
        # Do not prepare/re-sign the legacy module object at all. Keep the
        # original filter and every unrelated module or resource untouched.
        prepare_core.should_drop_baseline_entry = lambda name: name in legacy_paths or drop(name)
        prepare_core.prepare()
    finally:
        prepare_core.should_drop_baseline_entry = drop
    report = ROOT / 'build/core-signing.json'
    rows = json.loads(report.read_text())
    require(not any(r['orig_name'] in legacy_paths for r in rows), 'legacy module prepared unexpectedly')
    for arch, prefix, _ in BASELINES:
        path = products[arch]
        rows.append({'arch': arch, 'orig_name': prefix + SUFFIX + LEGACY + '.dylib',
                     'new_name': prefix + SUFFIX + CURRENT + '.dylib',
                     'file': str(path.relative_to(ROOT / 'build')),
                     'signed_sha256': hashlib.sha256(path.read_bytes()).hexdigest(),
                     'macos_codesign_strict': True, 'source': 'Rewrite/Modules/C27ModuleRepository.m'})
    report.write_text(json.dumps(rows, indent=2) + '\n')
    # Distinguish a test build from the shipped version in dpkg/Sileo.
    package.VERSION += '+repository1'
    package.main()
    for arch, _, _ in BASELINES:
        deb = ROOT / 'dist' / f'{package.PACKAGE_ID}_{package.VERSION}_iphoneos-{arch}.deb'
        code = verify(data_entries(deb.read_bytes()), arch, products[arch].read_bytes(), legacy_code)
        print('MODULE_REPOSITORY_CANDIDATE_OK', arch, code)
    import verify_delivery
    verify_delivery.VERSION = package.VERSION
    verify_delivery.verify()


if __name__ == '__main__':
    main()
