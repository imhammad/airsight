#!/usr/bin/env bash
# Nightly database backups for production (ADR 0014, issue #167).
#
# Runs as the backup service in docker-compose.prod.yml, in the same image as the database so
# pg_dump always matches the server. Every 10 minutes it checks the newest dump; once that is
# older than BACKUP_EVERY_HOURS (or there is none), it makes a new one. Checking often instead
# of at a fixed time means a Mac that slept through the night backs up soon after it wakes.
#
# Each dump is written inside the container first, checked with pg_restore --list, and only
# then copied into /backups (iCloud Drive on the Mac) under a temporary name and renamed, so a
# half-written file never looks like a backup. The newest BACKUP_KEEP dumps are kept.
#
# MLflow (the registered models and their runs) is backed up the same way, but only when
# something in its volume changed since the last copy, because it only changes when a model is
# trained. Its SQLite file is copied with SQLite's backup API, so the copy is consistent even if
# the server writes during it. The newest BACKUP_KEEP_MLFLOW copies are kept.
set -euo pipefail

dir=/backups
every_hours="${BACKUP_EVERY_HOURS:-24}"
keep="${BACKUP_KEEP:-14}"
keep_mlflow="${BACKUP_KEEP_MLFLOW:-5}"

log() {
  printf '{"time":"%s","level":"%s","msg":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2"
}

newest() {
  find "$dir" -maxdepth 1 -name 'airsight-*.dump' -type f | sort | tail -n 1
}

# Every step ends in `|| return 1`: the loop calls these functions as `backup || log error`, and
# bash ignores set -e inside a command on the left of ||, so without it a failed pg_dump would
# carry on and save an empty file as the newest backup.
backup() {
  local stamp tmp name size
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  name="airsight-$stamp.dump"
  tmp="/tmp/$name"
  rm -f "$tmp"
  # Custom format: compressed, and pg_restore can restore all of it or single tables
  pg_dump --format=custom --file="$tmp" || return 1
  # A dump pg_restore can't read is not a backup
  pg_restore --list "$tmp" >/dev/null || return 1
  cp "$tmp" "$dir/.$name.partial" || return 1
  mv "$dir/.$name.partial" "$dir/$name" || return 1
  rm -f "$tmp"
  size="$(du -h "$dir/$name" | cut -f1)"
  log info "backup written: $name ($size)"
  prune 'airsight-*.dump' "$keep"
}

newest_mlflow() {
  find "$dir" -maxdepth 1 -name 'mlflow-*.tar.gz' -type f | sort | tail -n 1
}

# Keep the newest $2 files matching $1; the names sort by time
prune() {
  find "$dir" -maxdepth 1 -name "$1" -type f | sort | head -n -"$2" | while read -r old; do
    rm -f "$old"
    log info "old backup removed: $(basename "$old")"
  done
}

backup_mlflow() {
  local stamp work name size
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  name="mlflow-$stamp.tar.gz"
  work="$(mktemp -d)" || return 1
  python3 -c 'import sqlite3, sys; src = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True); dst = sqlite3.connect(sys.argv[2]); src.backup(dst); dst.close(); src.close()' \
    /mlflow/mlflow.db "$work/mlflow.db" || { rm -rf "$work"; return 1; }
  tar -czf "$work/$name" -C "$work" mlflow.db -C /mlflow artifacts || { rm -rf "$work"; return 1; }
  # An archive tar can't list is not a backup
  tar -tzf "$work/$name" >/dev/null || { rm -rf "$work"; return 1; }
  cp "$work/$name" "$dir/.$name.partial" || { rm -rf "$work"; return 1; }
  mv "$dir/.$name.partial" "$dir/$name" || { rm -rf "$work"; return 1; }
  rm -rf "$work"
  size="$(du -h "$dir/$name" | cut -f1)"
  log info "mlflow backup written: $name ($size)"
  prune 'mlflow-*.tar.gz' "$keep_mlflow"
}

log info "backups every ${every_hours}h into $dir, keeping $keep, and MLflow after each change, keeping $keep_mlflow"
while true; do
  latest="$(newest)"
  # find -mmin +N matches when the file is older than N minutes
  if [[ -z "$latest" ]] || [[ -n "$(find "$latest" -mmin +"$((every_hours * 60))")" ]]; then
    backup || log error "backup failed; trying again in 10 minutes"
  fi
  if [[ -f /mlflow/mlflow.db ]]; then
    latest="$(newest_mlflow)"
    if [[ -z "$latest" ]] || [[ -n "$(find /mlflow -newer "$latest" -print -quit)" ]]; then
      backup_mlflow || log error "mlflow backup failed; trying again in 10 minutes"
    fi
  fi
  sleep "${BACKUP_CHECK_SECONDS:-600}"
done
