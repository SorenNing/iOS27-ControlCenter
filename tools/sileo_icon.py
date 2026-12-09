"""Sileo package icon is intentionally removed per user request."""


def remove_icon_field(metadata: bytes) -> bytes:
    lines = []
    dropping = False
    for line in metadata.splitlines():
        if line.startswith((b" ", b"\t")):
            if not dropping:
                lines.append(line)
            continue
        dropping = line.split(b":", 1)[0].lower() == b"icon" and b":" in line
        if not dropping:
            lines.append(line)
    return b"\n".join(lines) + b"\n"


def verify(entries, prefix, metadata):
    icon_files = [
        name for name, (info, _) in entries.items()
        if info.isfile() and (
            name.startswith(prefix + "usr/share/icons/") or
            "/usr/share/icons/" in ("/" + name)
        )
    ]
    assert not icon_files, f"Sileo icon files must be deleted: {icon_files}"
    fields = [
        line for line in metadata.splitlines()
        if b":" in line and line.split(b":", 1)[0].lower() == b"icon"
    ]
    assert not fields, f"Icon control field must be deleted: {fields}"
    return {"icon_removed": True, "scope": "deleted"}
