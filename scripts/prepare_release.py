#!/usr/bin/env python3
"""Prepare SignatureGate version files without committing or tagging."""
import argparse
import datetime as dt
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import upgrade_database  # noqa: E402
parser = argparse.ArgumentParser()
parser.add_argument("--version", required=True)
parser.add_argument("--release-date", default=dt.date.today().isoformat())
args = parser.parse_args()
if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-[0-9A-Za-z.-]+)?", args.version):
    raise SystemExit(f"Invalid semantic version: {args.version}")
dt.date.fromisoformat(args.release_date)
if subprocess.run(["git", "status", "--porcelain"], cwd=ROOT, text=True, capture_output=True).stdout.strip():
    raise SystemExit("Working tree must be clean before preparing a release.")
# Numbers the active migration transition; refuses before any file changes.
if not upgrade_database.VERSION.match(args.version):
    raise SystemExit("The migration registry records released versions as x.y.z")
try:
    upgrade_database.prepare(ROOT, args.version)
except upgrade_database.Refused as exc:
    raise SystemExit(str(exc))
old = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
(ROOT / "VERSION").write_text(args.version + "\n", encoding="utf-8")
readme_path = ROOT / "README.md"
readme = readme_path.read_text(encoding="utf-8")
readme = re.sub(r"^Current version: \*\*[^*]+\*\*\.$", f"Current version: **{args.version}**.", readme, count=1, flags=re.M)
readme_path.write_text(readme, encoding="utf-8")
notes = ROOT / f"releases/v{args.version}/RELEASE_NOTES.md"
notes.parent.mkdir(parents=True, exist_ok=True)
if not notes.exists():
    notes.write_text(f"# SignatureGate v{args.version}\n\nRelease date: {args.release_date}\n\n## Summary\n\nTODO\n", encoding="utf-8")
print(f"Prepared SignatureGate {old} -> {args.version}. Complete the changelog and notes, then run make release-check.")
