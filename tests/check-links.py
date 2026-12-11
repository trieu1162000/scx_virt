#!/usr/bin/env python3
"""Check relative Markdown links in the repository."""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LINK_RE = re.compile(r"\]\(([^)]+)\)")
BAD = []

for md in ROOT.rglob("*.md"):
    parts = set(md.parts)
    if ".git" in parts or ".research" in parts or "third_party" in parts:
        continue
    text = md.read_text(errors="replace")
    for target in LINK_RE.findall(text):
        target = target.strip()
        if target.startswith(("http://", "https://", "mailto:", "#")):
            continue
        path = target.split("#", 1)[0]
        if not path:
            continue
        if not (md.parent / path).exists():
            BAD.append(f"{md.relative_to(ROOT)}: {target}")

if BAD:
    print("broken relative links:", file=sys.stderr)
    print("\n".join(BAD), file=sys.stderr)
    raise SystemExit(1)
print("documentation links: ok")
