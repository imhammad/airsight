#!/usr/bin/env bash
# Proves an MLflow backup can be used, without touching the running MLflow. Run it in the
# backup service:
#
#   prod exec backup check-mlflow.sh                                    # the newest backup
#   prod exec backup check-mlflow.sh mlflow-20261127T140510Z.tar.gz     # a chosen one
#
# It unpacks the archive into a temporary folder, runs SQLite's integrity check on the tracking
# database, lists every registered model version, and checks that each one's model files are in
# the archive. Prompts have no files, so they are skipped. docs/RUNBOOK.md ("Restore MLflow") puts a backup back into the live volume.
set -euo pipefail

dir=/backups
file="${1:-$(find "$dir" -maxdepth 1 -name 'mlflow-*.tar.gz' -type f | sort | tail -n 1)}"
[[ -n "$file" ]] || { echo "no MLflow backups in $dir" >&2; exit 1; }
[[ "$file" == /* ]] || file="$dir/$file"
[[ -f "$file" ]] || { echo "not found: $file" >&2; exit 1; }
echo "checking $(basename "$file")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
tar -xzf "$file" -C "$work"

python3 - "$work" <<'PY'
import sqlite3
import sys
from pathlib import Path

root = Path(sys.argv[1])
db = sqlite3.connect(root / "mlflow.db")
status = db.execute("PRAGMA integrity_check").fetchone()[0]
print(f"integrity: {status}")
aliases = {}
for name, alias, version in db.execute("SELECT name, alias, version FROM registered_model_aliases"):
    aliases.setdefault((name, int(version)), []).append(alias)
# Prompts (MLflow's own demo data, for example) are stored as registered models with no files
prompts = {name for (name,) in db.execute(
    "SELECT name FROM registered_model_tags WHERE key = 'mlflow.prompt.is_prompt' AND value = 'true'"
)}
versions = db.execute(
    "SELECT name, version, storage_location FROM model_versions ORDER BY name, version"
).fetchall()
versions = [v for v in versions if v[0] not in prompts]
if prompts:
    print(f"skipped {len(prompts)} prompt{'s' * (len(prompts) != 1)}: prompts have no model files")
missing = 0
for name, version, location in versions:
    # The server stores model files under /mlflow/artifacts; mlflow-artifacts:/ URIs point there
    relative = location.split("artifacts", 1)[-1].lstrip(":/") if location else ""
    found = bool(relative) and any((root / "artifacts" / relative).rglob("*"))
    missing += not found
    tag = f" @{', @'.join(aliases[(name, version)])}" if (name, version) in aliases else ""
    print(f"  {name} v{version}{tag}: {'model files present' if found else 'MODEL FILES MISSING'}")
files = sum(1 for p in (root / "artifacts").rglob("*") if p.is_file())
print(f"{len(versions)} model versions, {files} artifact files")
if status != "ok" or missing or not versions:
    sys.exit("mlflow backup check FAILED")
print("mlflow backup check passed")
PY
