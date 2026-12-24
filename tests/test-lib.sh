#!/usr/bin/env bash
# tests/test-lib.sh — behavioural tests for system/lib.sh, lib/conf.sh and
# the argument plumbing of install.sh / uninstall.sh.
#
# Run with `make test`, or `sudo make test` to include the tests that need root
# (install_conf writes root-owned files). CI runs it under sudo so nothing is
# skipped. Deliberately no test framework: this has to run on a fresh machine
# before anything is installed, so bash and coreutils are the whole dependency
# list.
#
# Why it exists: `cmd | grep -q` under pipefail returns 141 on a big enough
# writer, so a successful match reads as a failure. shellcheck passes on it,
# the script exits 0 and logs a plausible reason. That bug shipped twice in the
# repo this one was split from. These are tests of the helpers it lived in.

set -uo pipefail   # NOT -e: an assertion failure must be recorded, not fatal

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=../system/lib.sh
source ./system/lib.sh
# shellcheck source=../lib/conf.sh
source ./lib/conf.sh
set +e

PASSED=0 FAILED=0 SKIPPED=0
ok()   { PASSED=$((PASSED + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no()   { FAILED=$((FAILED + 1)); printf '  \033[31m✗\033[0m %s\n' "$1"; }
skip() { SKIPPED=$((SKIPPED + 1)); printf '  \033[33m–\033[0m %s (skipped: %s)\n' "$1" "$2"; }
group(){ printf '\n\033[1m%s\033[0m\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else no "$1 — want '$3', got '$2'"; fi; }
succeeds() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else no "$name — expected exit 0, got $?"; fi; }
fails()    { local name="$1"; shift; if "$@" >/dev/null 2>&1; then no "$name — expected non-zero, got 0"; else ok "$name"; fi; }

# ── out_matches ──────────────────────────────────────────────────────────────
group "out_matches"
succeeds "matches a plain substring"            out_matches $'alpha\nbeta\ngamma' beta
fails    "reports no match"                     out_matches $'alpha\nbeta' delta
succeeds "-E extended regex"                    out_matches $'  Candidate: 1.1.2-3' -E '^[[:space:]]+Candidate: [^([:space:]]'
fails    "-E rejects Candidate: (none)"         out_matches $'  Candidate: (none)' -E '^[[:space:]]+Candidate: [^([:space:]]'
succeeds "-x whole-line match"                  out_matches $'docker\nsudo' -x docker
fails    "empty text never matches"             out_matches '' -E '.'

group "out_matches — the pipefail/SIGPIPE regression"
big="$(seq 1 200000)"
succeeds "matches line 1 of 200k without SIGPIPE" out_matches "$big" -E '^1$'
succeeds "matches the last line too"              out_matches "$big" -E '^200000$'
naive_pipeline_status() { ( set -euo pipefail; printf '%s\n' "$big" | grep -qE '^1$' ); echo $?; }
naive="$(naive_pipeline_status)"
# What the naive pipeline returns depends on the parent's SIGPIPE disposition:
#   141  printf was killed by SIGPIPE (a terminal, a plain shell)
#     1  SIGPIPE is ignored, so the write fails with EPIPE and printf exits 1.
#        GitHub's runner starts every job that way (measured 2026-09-05: the
#        first two CI runs on main failed here with "returned 1").
# Both are the hazard — a successful match reported as failure. Only 0 means
# this bash/grep never hit it, which makes the helper merely unnecessary here.
case "$naive" in
  141) ok "the naive 'printf | grep -q' pipeline returns 141 — SIGPIPE (why this helper exists)" ;;
  1)   ok "the naive 'printf | grep -q' pipeline returns 1 — EPIPE with SIGPIPE ignored (why this helper exists)" ;;
  0)   skip "naive pipeline fails under pipefail" "this bash/grep did not hit SIGPIPE or EPIPE; helper is still correct" ;;
  *)   no "naive pipeline returned $naive — expected 141, 1 or 0" ;;
esac

# ── feature_on / hardware ────────────────────────────────────────────────────
group "feature_on"
unset ZENDUO_TESTFEAT
succeeds "unset + default 1 is on"   feature_on TESTFEAT 1
fails    "unset + default 0 is off"  feature_on TESTFEAT 0
ZENDUO_TESTFEAT=1; succeeds "=1 is on"                    feature_on TESTFEAT 0
ZENDUO_TESTFEAT=0; fails    "=0 is off even with default 1" feature_on TESTFEAT 1
# shellcheck disable=SC2034  # read by feature_on through indirect expansion
ZENDUO_TESTFEAT=yes; fails  "anything but 1 is off"       feature_on TESTFEAT 1
unset ZENDUO_TESTFEAT

group "is_duo_hardware"
dmi="$(mktemp)"
printf 'Zenbook Duo UX8406MA_UX8406MA\n' > "$dmi"
ZENDUO_DMI_PRODUCT="$dmi" succeeds "matches the UX8406MA" is_duo_hardware
printf 'ROG Zephyrus G14\n' > "$dmi"
ZENDUO_DMI_PRODUCT="$dmi" fails "rejects another ASUS" is_duo_hardware
ZENDUO_DMI_PRODUCT=/nonexistent fails "rejects a machine with no DMI" is_duo_hardware
rm -f "$dmi"

# ── GRUB helpers on a scratch file ───────────────────────────────────────────
group "ensure_grub_param / remove_grub_param"
GRUB_FILE="$(mktemp)"
printf 'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet splash"\n' > "$GRUB_FILE"
# shellcheck disable=SC2034  # both are read inside lib.sh
DRY_RUN=0 GRUB_CHANGED=0
ensure_grub_param i915.enable_psr=0 >/dev/null
is "adds the param"            "$(grep GRUB_CMDLINE_LINUX_DEFAULT "$GRUB_FILE")" 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash i915.enable_psr=0"'
is "flags the change"          "$GRUB_CHANGED" 1
GRUB_CHANGED=0
ensure_grub_param i915.enable_psr=0 >/dev/null
is "does not add it twice"     "$(grep -c 'enable_psr' "$GRUB_FILE")" 1
is "no change flagged when present" "$GRUB_CHANGED" 0
remove_grub_param i915.enable_psr=0 >/dev/null
is "removes the param"         "$(grep GRUB_CMDLINE_LINUX_DEFAULT "$GRUB_FILE")" 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"'
printf 'GRUB_CMDLINE_LINUX_DEFAULT=""\n' > "$GRUB_FILE"
ensure_grub_param i915.enable_psr=0 >/dev/null
is "adds to an empty cmdline without a leading space" "$(cat "$GRUB_FILE")" 'GRUB_CMDLINE_LINUX_DEFAULT="i915.enable_psr=0"'
# /etc/default/grub is a shell file, so all of these are legal. The edit only
# knew double quotes: on the others it changed nothing and said it had.
grub_case() { # <file content> [remove]
  printf '%s\n' "$1" > "$GRUB_FILE"
  GRUB_CHANGED=0
  "${2:-ensure}_grub_param" i915.enable_psr=0 >/dev/null 2>&1
  local first="$GRUB_CHANGED"
  GRUB_CHANGED=0
  "${2:-ensure}_grub_param" i915.enable_psr=0 >/dev/null 2>&1
  printf '%s|%s%s' "$(tail -n1 "$GRUB_FILE")" "$first" "$GRUB_CHANGED"
}
is "single quotes stay single"      "$(grub_case "GRUB_CMDLINE_LINUX_DEFAULT='quiet a=\"b c\"'")" "GRUB_CMDLINE_LINUX_DEFAULT='quiet a=\"b c\" i915.enable_psr=0'|10"
is "an unquoted word gets quotes"   "$(grub_case 'GRUB_CMDLINE_LINUX_DEFAULT=quiet')" 'GRUB_CMDLINE_LINUX_DEFAULT="quiet i915.enable_psr=0"|10'
is "a comment after it is kept"     "$(grub_case 'GRUB_CMDLINE_LINUX_DEFAULT="quiet" # mine')" 'GRUB_CMDLINE_LINUX_DEFAULT="quiet i915.enable_psr=0" # mine|10'
is "a missing line is added"        "$(grub_case 'GRUB_DEFAULT=0')" 'GRUB_CMDLINE_LINUX_DEFAULT="i915.enable_psr=0"|10'
is "special characters survive"     "$(grub_case 'GRUB_CMDLINE_LINUX_DEFAULT="a=x&y|z\1"')" 'GRUB_CMDLINE_LINUX_DEFAULT="a=x&y|z\1 i915.enable_psr=0"|10'
is "the last line is the one GRUB uses" "$(grub_case $'GRUB_CMDLINE_LINUX_DEFAULT="i915.enable_psr=0"\nGRUB_CMDLINE_LINUX_DEFAULT="quiet"')" 'GRUB_CMDLINE_LINUX_DEFAULT="quiet i915.enable_psr=0"|10'
is "a line it cannot read is left alone, and said so" "$(grub_case 'GRUB_CMDLINE_LINUX_DEFAULT="a"b')" 'GRUB_CMDLINE_LINUX_DEFAULT="a"b|00'
is "removes from single quotes"     "$(grub_case "GRUB_CMDLINE_LINUX_DEFAULT='quiet i915.enable_psr=0'" remove)" "GRUB_CMDLINE_LINUX_DEFAULT='quiet'|10"
rm -f "$GRUB_FILE"
GRUB_FILE=/etc/default/grub

# ── ensure_line ──────────────────────────────────────────────────────────────
group "ensure_line"
tmpf="$(mktemp)"
printf 'existing\n' > "$tmpf"
ensure_line "$tmpf" 'added' >/dev/null 2>&1
is "appends a missing line"        "$(grep -c '^added$' "$tmpf")" "1"
ensure_line "$tmpf" 'added' >/dev/null 2>&1
is "does not append it twice"      "$(grep -c '^added$' "$tmpf")" "1"
rm -f "$tmpf"

# ── install_conf ─────────────────────────────────────────────────────────────
group "install_conf"
if [ "$(id -u)" != 0 ]; then
  skip "install_conf writes a new file"    "needs root (run: sudo make test)"
  skip "install_conf is idempotent"        "needs root"
  skip "install_conf honours DRY_RUN"      "needs root"
else
  confdir="$(mktemp -d)"
  target="$confdir/nested/dir/test.conf"
  DRY_RUN=0
  if install_conf "$target" "first" >/dev/null 2>&1; then ok "install_conf writes a new file (returns 0 = changed)"; else no "install_conf writes a new file"; fi
  is "content is correct" "$(cat "$target" 2>/dev/null)" "first"
  if install_conf "$target" "first" >/dev/null 2>&1; then no "install_conf is idempotent (should return 1)"; else ok "install_conf is idempotent (returns 1 = unchanged)"; fi
  if install_conf "$target" "second" >/dev/null 2>&1; then ok "install_conf rewrites when content differs"; else no "install_conf rewrites when content differs"; fi
  DRY_RUN=1
  install_conf "$confdir/dry.conf" "x" >/dev/null 2>&1
  is "DRY_RUN writes nothing" "$([ -e "$confdir/dry.conf" ] && echo created || echo absent)" "absent"
  # shellcheck disable=SC2034  # read by install_conf inside lib.sh
  DRY_RUN=0
  rm -rf "$confdir"
fi

# ── conf.sh ──────────────────────────────────────────────────────────────────
group "conf_get / conf_set (lib/conf.sh)"
ZENDUO_CONF="$(mktemp -d)/zenduo.conf"
export ZENDUO_CONF
is "missing file -> built-in default"     "$(conf_get APPLY_METHOD)" "temporary"
is "missing file -> empty default"        "$(conf_get BATTERY_LIMIT)" ""
is "explicit default wins over built-in"  "$(conf_get BATTERY_LIMIT 80)" "80"
cat > "$ZENDUO_CONF" <<'CONF'
# a comment
APPLY_METHOD=persistent   # trailing comment
BATTERY_LIMIT = 75
BACKLIGHT_TARGET="card1-eDP-2-backlight"
DOCK_POLICY=0; rm -rf /
CONF
is "reads a plain value"                  "$(conf_get APPLY_METHOD)" "persistent"
is "tolerates spaces around ="            "$(conf_get BATTERY_LIMIT)" "75"
is "strips surrounding quotes"            "$(conf_get BACKLIGHT_TARGET)" "card1-eDP-2-backlight"
is "rejects a value with shell metacharacters (falls back to default)" "$(conf_get DOCK_POLICY 2>/dev/null)" "1"
conf_set BATTERY_LIMIT 80
is "conf_set rewrites in place"           "$(conf_get BATTERY_LIMIT)" "80"
is "conf_set keeps one line for the key"  "$(grep -c '^BATTERY_LIMIT' "$ZENDUO_CONF")" "1"
conf_set NEW_KEY value
is "conf_set appends an unknown key"      "$(conf_get NEW_KEY)" "value"
# "/" is a legal value character (conf_get's allow-list) and was also the sed
# delimiter, so this used to fail with "unknown option to `s'".
conf_set BACKLIGHT_TARGET card1/eDP-2
is "conf_set accepts a value with a slash" "$(conf_get BACKLIGHT_TARGET)" "card1/eDP-2"
# `duo config set` checks the key and the value before it writes.
config_set() { ZENDUO_CONF="$ZENDUO_CONF" ./bin/duo-cli config set "$@" >/dev/null 2>&1; echo $?; }
is "config set takes a good value"         "$(config_set BATTERY_LIMIT 60)$(conf_get BATTERY_LIMIT)" 060
is "config set refuses an unknown key"     "$(config_set BATERY_LIMIT 80)$(grep -c BATERY "$ZENDUO_CONF")" 640
is "config set refuses 500%"               "$(config_set BATTERY_LIMIT 500)$(conf_get BATTERY_LIMIT)" 6460
is "config set refuses 5%"                 "$(config_set BATTERY_LIMIT 5)" 64
is "config set refuses a switch that is not 0 or 1" "$(config_set DOCK_POLICY no)" 64
is "config set refuses an unknown apply method"     "$(config_set APPLY_METHOD fast)" 64
is "config set empties a key that may be empty"     "$(config_set BATTERY_LIMIT '')$(conf_get BATTERY_LIMIT)" 0
is "config set does not empty one that may not"     "$(config_set DOCK_POLICY '')" 64
is "config set without a value is a usage error"    "$(config_set BATTERY_LIMIT)" 64
fails "conf_set refuses metacharacters"   conf_set APPLY_METHOD 'x;y'
rm -f "$ZENDUO_CONF"
conf_set APPLY_METHOD temporary
is "conf_set creates the file from defaults" "$(grep -c '^APPLY_METHOD=temporary' "$ZENDUO_CONF")" "1"
rm -rf "$(dirname "$ZENDUO_CONF")"

# ── the root helper's argument handling ──────────────────────────────────────
# The helper is the only code that runs as root, so every verb has to refuse
# before it writes. The content validation of login-layout (element whitelist,
# size, ownership) needs a root write target and is exercised by installing;
# what is testable here is that no argument shape reaches the write at all.
group "zenduo-helper arguments"
helper_rc() { ( unset SUDO_UID; "$@" ) >/dev/null 2>&1; echo $?; }
is "no verb is a usage error (64)"              "$(helper_rc ./helper/zenduo-helper)" 64
is "an unknown verb is a usage error"           "$(helper_rc ./helper/zenduo-helper bogus)" 64
is "backlight with no device is a usage error"  "$(helper_rc ./helper/zenduo-helper backlight)" 64
is "batlimit out of range is a usage error"     "$(helper_rc ./helper/zenduo-helper batlimit 5)" 64
is "login-layout outside sudo is refused"       "$(helper_rc ./helper/zenduo-helper login-layout)" 64
is "login-layout rejects a non-numeric uid"     "$(SUDO_UID=nobody ./helper/zenduo-helper login-layout >/dev/null 2>&1; echo $?)" 64
# 4294967295 is (uid_t)-1: getent never resolves it, on any machine.
is "login-layout needs a uid with a home"       "$(SUDO_UID=4294967295 ./helper/zenduo-helper login-layout >/dev/null 2>&1; echo $?)" 66

# login-layout end to end, with getent and setpriv stubbed so it runs without
# root. The fake setpriv cannot switch accounts, so it logs the account each
# command was meant to run as. The fake gdm is uid 4242.
group "zenduo-helper login-layout"
ll="$(mktemp -d)"
mkdir -p "$ll/bin" "$ll/home/.config" "$ll/gdm"
me_uid="$(id -u)"
cat > "$ll/bin/getent" <<EOF
#!/usr/bin/env bash
case "\$2" in
  gdm) echo "gdm:x:4242:4242::$ll/gdm:/bin/false" ;;
  $me_uid) echo "me:x:$me_uid:$(id -g)::$ll/home:/bin/bash" ;;
  *) exit 2 ;;
esac
EOF
cat > "$ll/bin/setpriv" <<EOF
#!/usr/bin/env bash
as="\${1#--reuid=}"
while [ "\$1" != -- ]; do shift; done
shift
echo "\$as \$1" >> "$ll/setpriv.log"
# A file swapped right after the caller's read, to show what gets installed.
if [ "\$1" = cat ] && [ -e "$ll/swap" ]; then
  "\$@"; rc=\$?; cp "$ll/swap" "$ll/home/.config/monitors.xml"; exit \$rc
fi
exec "\$@"
EOF
chmod +x "$ll/bin/getent" "$ll/bin/setpriv"
src="$ll/home/.config/monitors.xml" dst="$ll/gdm/.config/monitors.xml"
good='<monitors version="2"><configuration><logicalmonitor><x>0</x></logicalmonitor></configuration></monitors>'
# The helper sets its own PATH, so the copy under test gets one that finds
# the stubs first.
sed "s|^PATH=/usr/sbin:|PATH=$ll/bin:/usr/sbin:|" helper/zenduo-helper > "$ll/zenduo-helper"
chmod +x "$ll/zenduo-helper"
is "the copy under test finds the stubs" "$(grep -c "^PATH=$ll/bin:" "$ll/zenduo-helper")" 1
login_layout() { ( SUDO_UID="$me_uid" "$ll/zenduo-helper" login-layout ) >/dev/null 2>&1; echo $?; }

is "a missing file is 'nothing remembered' (66)"     "$(login_layout)" 66
printf '%s\n' "$good" > "$src"
is "a good file is installed"                         "$(login_layout)" 0
is "the greeter's copy is the caller's file"          "$(cmp -s "$src" "$dst" && echo same)" same
is "the greeter's copy is world-readable (0644)"      "$(stat -c %a "$dst")" 644
is "a first install leaves the 'ours' marker"         "$([ -e "$dst.zenduo-installed" ] && echo yes)" yes
is "a second run with the same file changes nothing"  "$(login_layout)" 0
is "the caller's file is read as the caller"         "$(grep -c "^$me_uid cat\$" "$ll/setpriv.log")" 2
is "the greeter's files are only written as gdm"      "$(grep -c '^4242 bash$' "$ll/setpriv.log")" 2
is "root ran nothing else through setpriv"            "$(grep -vcE "^($me_uid (test|cat)|4242 bash)\$" "$ll/setpriv.log")" 0
printf '%s\n' '<monitors version="2"><evil/></monitors>' > "$src"
is "an unknown element is refused (65)"               "$(login_layout)" 65
printf '%s\n' '<monitors version="2"><!-- x --></monitors>' > "$src"
is "a comment is refused"                             "$(login_layout)" 65
# Each of these got past a check that read only the leading letters of a name.
for bad in '<monitor-x/>' '<x:y/>' '<x1/>' '<_x/>' '<*/>' '< x/>'; do
  printf '%s\n' "<monitors version=\"2\">$bad</monitors>" > "$src"
  is "the element $bad is refused"                    "$(login_layout)" 65
done
printf '<monitors version="2">\0<evil/></monitors>\n' > "$src"
is "a NUL byte is refused (grep would see no elements)" "$(login_layout)" 65
{ printf '%s\n' '<monitors version="2">'; head -c 70000 /dev/zero | tr '\0' ' '; } > "$src"
is "a file over 64 KiB is refused"                    "$(login_layout)" 65
is "a refused file leaves the greeter's copy alone"   "$(grep -c '<x>0</x>' "$dst")" 1
# The old helper checked the path, then opened it again to copy. A swap in
# between installed bytes nobody checked, or a symlink to a root-only file.
printf '%s\n' "${good/0<\/x>/1<\/x>}" > "$src"
printf '%s\n' '<monitors version="2"><evil/></monitors>' > "$ll/swap"
is "a file swapped after the read still installs"     "$(login_layout)" 0
is "what is installed is what was checked"            "$(grep -c '<x>1</x>' "$dst")" 1
rm -f "$ll/swap"
rm -rf "$ll"

# ── the amp reporter, extracted from the script that installs it ─────────────
# Its verdict feeds `duo doctor`. A user outside the adm group gets no kernel
# journal, and counting zero hits in nothing used to read as "clean".
group "duo-cs35l41-check"
chk_dir="$(mktemp -d)"
sed -n "/^cat > \"\$tmp_check\" <<'CHECK'\$/,/^CHECK\$/p" system/46-speaker-amp.sh | sed '1d;$d' > "$chk_dir/duo-cs35l41-check"
chmod +x "$chk_dir/duo-cs35l41-check"
is "the reporter was extracted" "$(grep -c '^PATTERN=' "$chk_dir/duo-cs35l41-check")" 1
fake_kernel_journal() { # <fail|clean|bad>: what `journalctl -k -b` will do
  printf '#!/usr/bin/env bash\ncase %s in fail) exit 1 ;; clean) echo "usb 1-1: new device" ;; bad) echo "cs35l41-hda: Failed waiting for CS35L41_PUP_DONE_MASK: -110" ;; esac\n' "$1" > "$chk_dir/journalctl"
  chmod +x "$chk_dir/journalctl"
}
check_rc() { ( PATH="$chk_dir:$PATH" duo-cs35l41-check >/dev/null 2>&1 ); echo $?; }
fake_kernel_journal fail;  is "an unreadable kernel journal is 'cannot tell' (2), not clean" "$(check_rc)" 2
fake_kernel_journal clean; is "a clean boot exits 0"                                        "$(check_rc)" 0
fake_kernel_journal bad;   is "the PUP_DONE timeout exits 1"                                "$(check_rc)" 1
# At boot the fault comes before the login, so the first try has no session to
# notify. The once-per-boot marker must wait for a notification that was sent.
sed -i "s|^NOTIFIED=.*|NOTIFIED=$chk_dir/notified|; s|@TARGET_USER@|$(id -un)|; s|/run/user/\$uid/bus|$chk_dir/bus|; s|\[ -S |[ -e |" "$chk_dir/duo-cs35l41-check"
# shellcheck disable=SC2016  # the stub expands it, not this script
printf '#!/usr/bin/env bash\nexit "$(cat %s/notify_rc)"\n' "$chk_dir" > "$chk_dir/notify-send"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nwhile [ "$1" != -- ]; do shift; done; shift; exec "$@"\n' > "$chk_dir/runuser"
chmod +x "$chk_dir/notify-send" "$chk_dir/runuser"
marked() { [ -e "$chk_dir/notified" ] && echo sent || echo pending; }
check_rc >/dev/null
is "no session bus yet leaves the notification pending"  "$(marked)" pending
: > "$chk_dir/bus"; echo 1 > "$chk_dir/notify_rc"; check_rc >/dev/null
is "a notification nobody took stays pending"            "$(marked)" pending
echo 0 > "$chk_dir/notify_rc"; check_rc >/dev/null
is "a notification that was shown is marked as sent"     "$(marked)" sent
rm -rf "$chk_dir"

# ── the copied CLI ───────────────────────────────────────────────────────────
# config/ holds files the copy leaves out, and comparing the folders whole made
# every run reinstall it (2026-12-20, on 24.04 and 26.04).
group "40-cli.sh copy mode"
if [ "$(id -u)" != 0 ]; then
  skip "a second run says the CLI is up to date" "needs root (run: sudo make test)"
  skip "a changed file is installed again" "needs root"
else
  cli_dir="$(mktemp -d)"
  cli_run() { ZENDUO_PREFIX="$cli_dir" ZENDUO_DEV=0 DRY_RUN=0 bash system/40-cli.sh 2>&1; }
  cli_run >/dev/null
  mkdir -p "$cli_dir/lib/zenduo/lib/__pycache__"
  is "a second run says the CLI is up to date" "$(cli_run | grep -c 'CLI up to date')" 1
  echo '# old' >> "$cli_dir/lib/zenduo/lib/dock.py"
  is "a changed file is installed again"       "$(cli_run | grep -c 'installing the CLI')" 1
  is "the copied CLI runs"                     "$("$cli_dir/bin/duo-cli" version)" "$(cat VERSION)"
  rm -rf "$cli_dir"
fi

# ── system_unit_state, extracted from bin/duo-cli ────────────────────────────
# systemctl prints a word AND exits non-zero for a unit that is off or missing,
# so `systemctl ... || echo absent` printed two lines into the table.
group "system_unit_state"
eval "$(sed -n '/^system_unit_state() {/,/^}/p' bin/duo-cli)"
# shellcheck disable=SC2317,SC2329  # system_unit_state calls the stub
unit_says() { ( systemctl() { [ -z "$word" ] || echo "$word"; return 1; }; word="$1"; system_unit_state is-enabled x.service ); }
is "a missing unit is one word"      "$(unit_says not-found 2>/dev/null)" absent
is "a disabled unit is one word"     "$(unit_says disabled 2>/dev/null)" disabled
is "no answer at all is absent too"  "$(unit_says '' 2>/dev/null)" absent

# ── nvme_stalls, extracted from bin/duo-cli ──────────────────────────────────
# Its count feeds `duo doctor`. The lines are real ones from a 7.0 kernel and
# from the 2024 VMD patch (an older kernel's wording).
group "nvme_stalls"
eval "$(sed -n '/^nvme_stalls() {/,/^}/p' bin/duo-cli)"
is "the function was extracted"             "$(type -t nvme_stalls)" function
is "a 7.0 kernel's line counts"             "$(nvme_stalls 'nvme nvme0: I/O tag 131 (c083) QID 9 timeout, completion polled')" 1
is "the older wording counts"               "$(nvme_stalls 'nvme nvme0: I/O 259 QID 2 timeout, completion polled')" 1
is "a dmesg timestamp in front still counts" "$(nvme_stalls '[  65.123456] nvme nvme0: I/O tag 768 (3300) QID 2 timeout, completion polled')" 1
is "every line is counted"                  "$(nvme_stalls $'nvme nvme0: I/O tag 1 (0001) QID 4 timeout, completion polled\nusb 1-1: new device\nnvme nvme0: I/O tag 64 (f040) QID 1 timeout, completion polled')" 2
is "an aborted request is not a lost interrupt" "$(nvme_stalls 'nvme nvme0: I/O tag 5 (0005) QID 1 timeout, aborting')" 0
is "an empty log is zero"                   "$(nvme_stalls '')" 0

# ── kernel_log_suspects ──────────────────────────────────────────────────────
group "kernel_log_suspects"
eval "$(sed -n '/^kernel_log_suspects() {/,/^}/p' bin/duo-cli)"
is "the function was extracted"             "$(type -t kernel_log_suspects)" function
is "a fan with no factory curve is left out" "$(kernel_log_suspects 'asus_wmi: fan_curve_get_factory_default (0x00110024) failed: -19')" ""
is "with a dmesg timestamp too"             "$(kernel_log_suspects '[    4.81] asus_wmi: fan_curve_get_factory_default (0x00110032) failed: -19')" ""
is "a fan curve read that broke is kept"    "$(kernel_log_suspects 'asus_wmi: fan_curve_get_factory_default (0x00110024) failed: -5')" "asus_wmi: fan_curve_get_factory_default (0x00110024) failed: -5"
is "an i915 error is kept"                  "$(kernel_log_suspects 'i915 0000:00:02.0: [drm] *ERROR* CPU pipe A FIFO underrun')" "i915 0000:00:02.0: [drm] *ERROR* CPU pipe A FIFO underrun"
is "only the probe lines go"                "$(kernel_log_suspects $'asus_wmi: fan_curve_get_factory_default (0x00110025) failed: -19\nusb 1-1: new device\ncs35l41-hda i2c-CSC3551:00-cs35l41-hda.0: Failed to load firmware')" "cs35l41-hda i2c-CSC3551:00-cs35l41-hda.0: Failed to load firmware"
is "an empty log gives nothing"             "$(kernel_log_suspects '')" ""

# ── nix_managed ──────────────────────────────────────────────────────────────
group "nix_managed"
nm_dir="$(mktemp -d)"
touch "$nm_dir/plain.service"
ln -s /nix/store/0000000000000000000000000000000-home-manager-files/.config/systemd/user/duo-watch-fn.service "$nm_dir/hm.service"
ln -s "$nm_dir/plain.service" "$nm_dir/local-link.service"
fails    "a regular file is not managed"            nix_managed "$nm_dir/plain.service"
succeeds "a symlink into /nix/store is managed"     nix_managed "$nm_dir/hm.service"
fails    "a symlink elsewhere is not managed"       nix_managed "$nm_dir/local-link.service"
fails    "a missing path is not managed"            nix_managed "$nm_dir/none.service"
rm -rf "$nm_dir"

# ── systemd unit templates ────────────────────────────────────────────────────
# Without SyslogIdentifier the daemons' stdout is filed under the executable's
# name ("duo") and `duo log` (-t zenduo) showed none of it (2026-09-05: 600
# watch-fn lines under "duo", zero under "zenduo"). The home-manager module is
# covered by the flake's hm-units check.
group "systemd unit templates"
for f in systemd/user/duo-*.service; do
  is "$(basename "$f") logs under the zenduo identifier" "$(grep -c '^SyslogIdentifier=zenduo$' "$f")" 1
done

# ── the audio files the installer ships ──────────────────────────────────────
# One definition each, read by WirePlumber and systemd, so a typo in the key
# would install cleanly and do nothing.
group "audio config files"
is "the WirePlumber 0.4 policy turns the headset switch off" \
   "$(grep -c '^bluetooth_policy.policy\["media-role.use-headset-profile"\] = false$' config/wireplumber/11-zenduo-bluetooth-stereo.lua)" 1
is "the WirePlumber 0.5 setting says the same" \
   "$(grep -c '^  bluetooth.autoswitch-to-headset-profile = false$' config/wireplumber/zenduo-bluetooth-stereo.conf)" 1
is "the rtkit drop-in asks rtkit before the service starts" \
   "$(grep -c '^ExecStartPre=-busctl --system --quiet --timeout=10 call org.freedesktop.RealtimeKit1 ' config/systemd/user/10-zenduo-rtkit.conf)" 1
is "the rtkit drop-in is a [Service] section" "$(grep -c '^\[Service\]$' config/systemd/user/10-zenduo-rtkit.conf)" 1

# ── install.sh: flags must survive the runuser round trip ────────────────────
# As root, install.sh re-runs itself under runuser for the user half. Its
# parser starts from the defaults, so the flags have to travel as arguments:
# 2026-09-05 `sudo ./install.sh --dry-run` ran the user half FOR REAL and
# --battery-limit / --speaker-dsp / --prefix never reached it.
group "install.sh argument plumbing"
plan()  { ZENDUO_INSTALL_PLAN=1 ./install.sh "$@" 2>/dev/null; }
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }
p="$(plan --dry-run --dev --prefix /opt/z --no-watch-fn --watch-rotation --battery-limit 80 --apply-method persistent --speaker-dsp --no-audio-buffer-floor --no-bluetooth-stereo --no-audio-realtime --user bob)"
is "--user NAME names the target account"     "$(field "$p" TARGET_USER)" bob
is "--user NAME keeps both halves"            "$(field "$p" DO_SYSTEM),$(field "$p" DO_USER)" "1,1"
is "--dry-run is parsed"                      "$(field "$p" DRY_RUN)" 1
is "system flags exclude the user-only ones"  "$(field "$p" SYSTEM_FLAGS)" "--dry-run --dev --prefix /opt/z"
fwd="$(field "$p" USER_FLAGS)"
is "every user-half flag is forwarded"        "$fwd" "--dry-run --prefix /opt/z --no-watch-fn --watch-rotation --battery-limit 80 --apply-method persistent --speaker-dsp --no-audio-buffer-floor --no-bluetooth-stereo --no-audio-realtime"
# The round trip the root path performs: re-parse exactly what it forwards.
# shellcheck disable=SC2086  # word-splitting the forwarded flags is the point
c="$(plan $fwd --user)"
is "child: user half only"                    "$(field "$c" DO_SYSTEM),$(field "$c" DO_USER)" "0,1"
is "child: dry run survives"                  "$(field "$c" DRY_RUN)" 1
is "child: --prefix survives"                 "$(field "$c" PREFIX)" /opt/z
is "child: --no-watch-fn survives"            "$(field "$c" WATCH_FN)" 0
is "child: --watch-rotation survives"         "$(field "$c" WATCH_ROTATION)" 1
is "child: --battery-limit survives"          "$(field "$c" BATTERY_LIMIT)" 80
is "child: --apply-method survives"           "$(field "$c" APPLY_METHOD)" persistent
is "child: --no-audio-buffer-floor survives"  "$(field "$c" AUDIO_FLOOR)" 0
# The floor is a fix, not a taste: it is on unless it is turned off.
is "the audio buffer floor defaults on"       "$(field "$(plan)" AUDIO_FLOOR)" 1
is "child: --no-bluetooth-stereo survives"    "$(field "$c" BT_STEREO)" 0
is "child: --no-audio-realtime survives"      "$(field "$c" AUDIO_RT)" 0
is "bluetooth stereo defaults on"             "$(field "$(plan)" BT_STEREO)" 1
is "audio realtime defaults on"               "$(field "$(plan)" AUDIO_RT)" 1
is "child: --speaker-dsp survives"            "$(field "$c" SPEAKER_DSP)" 1
is "no flags forwards nothing"                "$(field "$(plan)" USER_FLAGS)" ""
is "--user alone means the user half only"    "$(field "$(plan --user)" DO_SYSTEM)" 0
is "--system alone skips the user half"       "$(field "$(plan --system)" DO_USER)" 0
fails "--battery-limit out of range is refused" plan --battery-limit 10
fails "--apply-method never is refused"        plan --apply-method never
fails "an unknown flag is refused"             plan --bogus
succeeds "--help exits 0"                      ./install.sh --help
# The help is the header comment; a fixed line range printed code once the
# header grew past it (2026-09-16: six lines of bash after the last flag).
is "--help prints the header only, no code"   "$(./install.sh --help | grep -c 'set -euo')" 0

group "uninstall.sh argument plumbing"
is "--prefix without a value is a usage error (64), not an unbound variable" "$(./uninstall.sh --prefix >/dev/null 2>&1; echo $?)" 64
is "an unknown flag is a usage error (64)"     "$(./uninstall.sh --bogus >/dev/null 2>&1; echo $?)" 64
succeeds "--help exits 0"                      ./uninstall.sh --help
is "--help prints the header only, no code"   "$(./uninstall.sh --help | grep -c 'set -euo')" 0

group "bin/duo-cli argument plumbing"
is "help exits 0, not 64"                     "$(./bin/duo-cli --help >/dev/null 2>&1; echo $?)" 0
is "help goes to stdout"                      "$(./bin/duo-cli help 2>/dev/null | grep -c '^usage:')" 1
is "an unknown command is a usage error (64)" "$(./bin/duo-cli bogus >/dev/null 2>&1; echo $?)" 64
is "a usage error goes to stderr, not stdout" "$(./bin/duo-cli bogus 2>/dev/null | grep -c '^usage:')" 0

# ── summary ──────────────────────────────────────────────────────────────────
printf '\n%s\n' "────────────────────────────────────────"
printf '%d passed, %d failed, %d skipped\n' "$PASSED" "$FAILED" "$SKIPPED"
[ "$FAILED" -eq 0 ] || exit 1
printf '\033[32mall good\033[0m\n'
