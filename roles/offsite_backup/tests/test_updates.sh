# shellcheck shell=sh
# Tests for files/offsite-updates (fuzzy).
# shellcheck disable=SC2016  # stub bodies expand $T when they run

UPD="$ROLE/files/offsite-updates"
printf 'url = "https://discord.com/api/webhooks/x/y"\n' > "$T/curlrc"
OFFSITE_UPDATES_CURLRC="$T/curlrc"
export OFFSITE_UPDATES_CURLRC
printf 'curl-8.1\nsudo-1.9\n' > "$T/pkgs_before"
echo "15.1-RELEASE-p8" > "$T/running"
echo "15.1-RELEASE-p8" > "$T/installed"
mkstub logger ':'
mkstub hostname 'echo fuzzy'
mkstub curl 'cat > "$T/post"; [ ! -e "$T/discord_down" ] || exit 22'
mkstub uname 'cat "$T/running"'
mkstub freebsd-version 'cat "$T/installed"'
mkstub reboot ':'
mkstub shutdown ':'
mkstub pkg '
case "$1" in
  query) if [ -e "$T/upgraded" ]; then cat "$T/pkgs_after"
         else cat "$T/pkgs_before"; fi ;;
  upgrade) [ ! -e "$T/upgrade_fails" ] || exit 3
           [ ! -e "$T/pkgs_after" ] || touch "$T/upgraded" ;;
  audit) if [ -s "$T/vulns" ]; then cat "$T/vulns"; exit 1; fi ;;
esac'

test_updates_quiet_when_nothing_to_report() {
  "$UPD"
  assert_eq 0 $? "exit"
  assert_no_file "$T/post" "no alert"
  assert_contains "$(cat "$CALLS")" "pkg upgrade -y" "upgrade ran"
}

test_updates_reports_upgraded_packages() {
  printf 'curl-8.2\nsudo-1.9\n' > "$T/pkgs_after"
  "$UPD"
  assert_contains "$(cat "$T/post")" "curl-8.2" "new version listed"
  assert_not_contains "$(cat "$T/post")" "sudo-1.9" "unchanged not listed"
}

test_updates_reports_vulnerabilities() {
  echo "zstd-1.5.7_3" > "$T/vulns"
  "$UPD"
  assert_eq 0 $? "exit"
  assert_contains "$(cat "$T/post")" "zstd-1.5.7_3" "vulnerable pkg"
}

test_updates_reports_pending_reboot() {
  echo "15.1-RELEASE-p9" > "$T/installed"
  "$UPD"
  assert_contains "$(cat "$T/post")" "reboot" "reboot pending"
  assert_contains "$(cat "$T/post")" "15.1-RELEASE-p9" "installed kernel"
}

test_updates_reports_failed_upgrade() {
  touch "$T/upgrade_fails"
  echo "zstd-1.5.7_3" > "$T/vulns"
  "$UPD"
  assert_eq 0 $? "exit"
  assert_contains "$(cat "$T/post")" "FAILED" "failure reported"
  assert_contains "$(cat "$T/post")" "zstd-1.5.7_3" "audit still ran"
}

test_updates_never_reboots() {
  echo "15.1-RELEASE-p9" > "$T/installed"
  "$UPD"
  assert_eq 0 "$(grep -cE '^(reboot|shutdown)( |$)' "$CALLS")" \
    "no reboot or shutdown call"
}

test_updates_survives_discord_down() {
  echo "zstd-1.5.7_3" > "$T/vulns"
  touch "$T/discord_down"
  "$UPD"
  assert_eq 0 $? "exit"
}
