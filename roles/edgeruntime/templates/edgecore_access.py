# Copyright 2026 Kube AI Hub.
"""Point an edge node's edgeStream and metaServer at the forwarded ports.

Rewrites only those two keys. Leaves the rest of edgecore.yaml untouched, and
prints "changed" or "unchanged" so the caller can skip a restart.
"""
import sys
from pathlib import Path

PATH = Path("/etc/kubeedge/config/edgecore.yaml")


def patch(text, section, updates):
    lines = text.splitlines(keepends=True)
    changed = False
    for i, raw in enumerate(lines):
        if raw.strip() != section + ":":
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        for j in range(i + 1, len(lines)):
            line = lines[j]
            if line.strip() == "":
                continue
            child = len(line) - len(line.lstrip(" "))
            if child <= indent:
                break
            key = line.strip().split(":", 1)[0]
            if key not in updates:
                continue
            new = "{}{}: {}\n".format(line[:child], key, updates[key])
            if not line.endswith("\n"):
                new = new[:-1]
            if line != new:
                lines[j] = new
                changed = True
    return "".join(lines), changed


def main():
    edge_server, meta_server = sys.argv[1], sys.argv[2]
    text = PATH.read_text()
    text, stream_changed = patch(text, "edgeStream", {
        "enable": "true",
        "server": edge_server,
    })
    text, meta_changed = patch(text, "metaServer", {
        "enable": "true",
        "server": meta_server,
    })
    if stream_changed or meta_changed:
        PATH.write_text(text)
        print("changed")
    else:
        print("unchanged")


if __name__ == "__main__":
    main()
