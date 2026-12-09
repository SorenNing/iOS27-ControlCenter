"""Verify Sileo icon assets and control Icon field are completely removed."""
import hashlib
import json
from pathlib import Path
from package import ROOT, BASELINES, deb_members, archive
from sileo_icon import remove_icon_field, verify


def main():
    assert not (ROOT / "Resources/SileoIcon").exists(), "Resources/SileoIcon must be deleted"
    source = (ROOT / "tools/package.py").read_text(encoding="utf-8")
    assert "remove_icon_field" in source
    assert "verify_sileo_icon(data, prefix, new_control)" in source
    reports = []
    for arch, prefix, digest in BASELINES:
        baseline = (ROOT / f"Vendor/baseline-{arch}.deb").read_bytes()
        assert hashlib.sha256(baseline).hexdigest() == digest
        members = deb_members(baseline)
        data = archive(next(v for k, v in members.items() if k.startswith("data.tar")))
        control = archive(next(v for k, v in members.items() if k.startswith("control.tar")))
        old = control["control"][1]
        cleaned = remove_icon_field(old)
        assert remove_icon_field(cleaned) == cleaned
        rep = verify(data, prefix, cleaned)
        assert rep["icon_removed"] is True
        reports.append({"arch": arch, **rep})
    print("SILEO_ICON_REMOVED_OK", json.dumps(reports))


if __name__ == "__main__":
    main()
