# shellcheck shell=sh
# Tests for files/offsite-autopower (fuzzy).
# shellcheck disable=SC2016  # stub bodies expand $T when they run

AP="$ROLE/files/offsite-autopower"
printf 'isab0@pci0:0:31:0:\tclass=0x060100 rev=0x04 hdr=0x00 vendor=0x8086 device=0x9c43 subvendor=0x8086 subdevice=0x7270\n' > "$T/lspci"
echo 09 > "$T/reg"
mkstub logger ':'
mkstub pciconf '
case "$1" in
  -l) cat "$T/lspci" ;;
  -r) printf "%s \n" "$(cat "$T/reg")" ;;
  -w) [ ! -e "$T/write_ignored" ] || exit 0
      printf "%02x\n" "$(($5))" > "$T/reg" ;;
esac'

test_autopower_clears_afterg3_bit() {
  out=$("$AP")
  assert_eq 0 $? "exit"
  assert_contains "$(cat "$CALLS")" "pciconf -w -b pci0:0:31:0 0xa4 0x08" "write"
  assert_eq 08 "$(cat "$T/reg")" "register"
  assert_contains "$out" "enabled" "reports change"
}

test_autopower_leaves_status_bits_alone() {
  echo 0b > "$T/reg"  # AFTERG3_EN plus PWR_FLR (write-1-to-clear)
  "$AP" > /dev/null
  assert_contains "$(cat "$CALLS")" "0xa4 0x08" "PWR_FLR written as 0"
}

test_autopower_noop_when_already_on() {
  echo 08 > "$T/reg"
  out=$("$AP")
  assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "pciconf -w" "no write"
  assert_not_contains "$out" "enabled" "no change reported"
}

test_autopower_refuses_unknown_chipset() {
  sed_i 's/device=0x9c43/device=0xa143/' "$T/lspci"
  "$AP" > /dev/null 2>&1
  assert_eq 1 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "pciconf -w" "no write"
}

test_autopower_fails_if_write_does_not_stick() {
  touch "$T/write_ignored"
  "$AP" > /dev/null 2>&1
  assert_eq 1 $? "exit"
}
