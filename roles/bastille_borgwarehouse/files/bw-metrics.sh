#!/bin/sh
# Export BorgWarehouse repo state from repo.json as Prometheus text for the
# node_exporter textfile collector. Written atomically (tmp + mv).
# Usage: bw-metrics.sh REPO_JSON OUTFILE
set -eu
in=${1:?usage: bw-metrics.sh REPO_JSON OUTFILE}
out=${2:?usage: bw-metrics.sh REPO_JSON OUTFILE}
tmp="$out.tmp"
[ -s "$in" ] || in=/dev/stdin  # no repo.json yet: read [] below

# storageUsed is du -s KiB; storageSize is borg --storage-quota GB (10^9).
jq -r '
  def esc: tostring | gsub("\\\\"; "\\\\\\\\") | gsub("\""; "\\\"") | gsub("\n"; "\\n");
  def lbl: "{repo=\"\(.repositoryName | esc)\",alias=\"\(.alias // "" | esc)\"}";
  def metric(name; help; f):
    "# HELP \(name) \(help)", "# TYPE \(name) gauge",
    (.[] | "\(name)\(lbl) \(f)");
  metric("borgwarehouse_repo_last_backup_timestamp_seconds";
         "Unix time of the last backup (0 = never)"; .lastSave // 0),
  metric("borgwarehouse_repo_alert_window_seconds";
         "Configured stale-backup alert window (0 = disabled)"; .alert // 0),
  metric("borgwarehouse_repo_storage_used_bytes";
         "Repository size on disk"; (.storageUsed // 0) * 1024),
  metric("borgwarehouse_repo_storage_quota_bytes";
         "Repository storage quota"; (.storageSize // 0) * 1000000000),
  "# HELP borgwarehouse_repos Number of repositories",
  "# TYPE borgwarehouse_repos gauge",
  "borgwarehouse_repos \(length)"
' "$in" >"$tmp" <<'EMPTY'
[]
EMPTY
chmod 0644 "$tmp"
mv -f "$tmp" "$out"
