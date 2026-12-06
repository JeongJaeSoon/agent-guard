#!/bin/sh
# mask_allow_source reads each node with one ls. The test-only reference
# (tests/helpers/mask-allow-source-reference.sh) is the earlier check with an
# ACL subshell, uname, ls and stat per node: on every fixture both give the
# same status and message, and the key fixtures give the expected verdict. A
# stubbed ls then shows that output the parser cannot read fails closed, and
# exercises both ACL forms on either system.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
SOURCE=${AGENT_GUARD_UNIT_SOURCE:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-mask-allow-source.XXXXXX") || exit 1
CASE=$(CDPATH= cd -P -- "$CASE" && pwd -P)
cleanup() {
  [ "$(uname -s)" != Darwin ] || chmod -R -N "$CASE" 2>/dev/null
  chmod -R u+rwx "$CASE" 2>/dev/null
  rm -rf "$CASE"
}
trap cleanup 0 HUP INT TERM
mkdir "$CASE/fn" "$CASE/work" "$CASE/stub"
sh "$ROOT/tests/helpers/extract-functions.sh" "$SOURCE" "$CASE/fn" \
  mask_allow_source resolve_path file_stat || exit 1
for f in "$CASE"/fn/*.sh; do . "$f"; done
. "$ROOT/tests/helpers/mask-allow-source-reference.sh"
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }
UID_NOW=$(id -u)
OS=$(uname -s)
LABEL='the personal settings file'

# same LABEL STATUS EXPECTED FILE [tree-only]: both checks give one status and
# message, STATUS is that status and the message contains EXPECTED.
same() {
  sm_label=$1 sm_status=$2 sm_expect=$3
  shift 3
  sm_new=$(cd "$CASE/work" && mask_allow_source "$1" . "$LABEL" ${2:-}); sm_ns=$?
  sm_old=$(cd "$CASE/work" && mask_allow_source_reference "$1" . "$LABEL" ${2:-}); sm_os=$?
  if [ "$sm_ns:$sm_new" != "$sm_os:$sm_old" ]; then
    bad "$sm_label: new $sm_ns '$sm_new', reference $sm_os '$sm_old'"
  elif [ "$sm_ns" != "$sm_status" ]; then
    bad "$sm_label: status $sm_ns '$sm_new', expected $sm_status"
  else
    case $sm_new in
      *"$sm_expect"*) ok "$sm_label" ;;
      *) bad "$sm_label: '$sm_new' lacks '$sm_expect'" ;;
    esac
  fi
}
# private DIR...: directories with mode 700.
private() { for p_dir do mkdir -p "$p_dir" && chmod 700 "$p_dir"; done; }
# settings FILE [MODE]: a settings file with mode MODE (600).
settings() { : >"$1" && chmod "${2:-600}" "$1"; }

H=$CASE/home
private "$H" "$H/cfg"
settings "$H/cfg/settings"
same "a private file in a private directory is used" 0 "$H/cfg/settings" "$H/cfg/settings" tree-only
same "without tree-only the workdir rule still holds" 0 "$H/cfg/settings" "$H/cfg/settings"
settings "$H/cfg/group-read" 640
same "a file the group may read is used" 0 "$H/cfg/group-read" "$H/cfg/group-read" tree-only
for mode in 620 602 660 666; do
  settings "$H/cfg/f$mode" "$mode"
  same "a file with mode $mode is refused" 1 'is writable by group or others' "$H/cfg/f$mode" tree-only
done
for mode in 770 730 707 703 1777; do
  private "$H/d$mode"
  settings "$H/d$mode/settings"
  chmod "$mode" "$H/d$mode"
  same "a directory with mode $mode is refused" 1 'is writable by group or others' "$H/d$mode/settings" tree-only
done
private "$H/d750" && settings "$H/d750/settings" && chmod 750 "$H/d750"
same "a directory the group may read is used" 0 "$H/d750/settings" "$H/d750/settings" tree-only

for mode in 777 770 707; do
  private "$CASE/up$mode/cfg"
  settings "$CASE/up$mode/cfg/settings"
  chmod "$mode" "$CASE/up$mode"
  same "a directory above with mode $mode and no sticky bit is refused" 1 \
    'a directory above' "$CASE/up$mode/cfg/settings" tree-only
done
private "$CASE/sticky/cfg"
settings "$CASE/sticky/cfg/settings"
chmod 1777 "$CASE/sticky"
same "a sticky directory above that others may write is used" 0 \
  "$CASE/sticky/cfg/settings" "$CASE/sticky/cfg/settings" tree-only

if [ "$UID_NOW" != 0 ]; then
  for root_file in /etc/hosts /etc/passwd; do
    [ -f "$root_file" ] || continue
    root_real=$(resolve_path "$root_file")
    same "a file another user owns is refused ($root_file)" 1 'not owned by the current user' "$root_real" tree-only
    break
  done
fi

private "$H/real/cfg"
settings "$H/real/cfg/settings"
ln -s "$H/real" "$H/linked"
same "a symlinked parent resolves to the physical path" 0 "$H/real/cfg/settings" "$H/linked/cfg/settings" tree-only
ln -s settings "$H/real/cfg/link"
same "a symlinked file resolves to its target" 0 "$H/real/cfg/settings" "$H/real/cfg/link" tree-only

nl='
'
for name in 'with space' "with$nl newline" '* [glob]?' ' 1 0 0 lead'; do
  private "$CASE/n/$name"
  settings "$CASE/n/$name/settings"
  same "a path with an unusual name is read the same: $(printf '%s' "$name" | tr '\n' '|')" 0 \
    "$CASE/n/$name/settings" "$CASE/n/$name/settings" tree-only
done
chmod 700 "$CASE/n"
# A name that reads as a macOS allow entry after a newline is refused there,
# as before: fail closed.
private "$CASE/n/x$nl 0: y allow write"
settings "$CASE/n/x$nl 0: y allow write/settings"
if [ "$OS" = Darwin ]; then
  same "a name that reads as an allow entry is refused" 1 'access control list' \
    "$CASE/n/x$nl 0: y allow write/settings" tree-only
else
  same "a name that reads as an allow entry is used" 0 "$CASE/n/x$nl 0: y allow write/settings" \
    "$CASE/n/x$nl 0: y allow write/settings" tree-only
fi

same "a missing file cannot be checked" 1 'could not be checked' "$H/cfg/absent" tree-only
same "a file under a missing directory cannot be checked" 1 'could not be checked' "$H/missing/settings" tree-only
private "$CASE/locked/in"
settings "$CASE/locked/in/settings"
chmod 000 "$CASE/locked"
if [ "$UID_NOW" != 0 ]; then
  same "a file under a directory that cannot be searched cannot be checked" 1 'could not be checked' \
    "$CASE/locked/in/settings" tree-only
fi
chmod 700 "$CASE/locked"

if command -v git >/dev/null 2>&1; then
  private "$CASE/repo/cfg"
  git init -q "$CASE/repo"
  settings "$CASE/repo/cfg/settings"
  same "a file inside a Git work tree is refused" 1 'inside the repository' "$CASE/repo/cfg/settings" tree-only
fi

for locale in de_DE.UTF-8 ja_JP.UTF-8 fr_FR.ISO8859-1; do
  (
    export LANG="$locale" LC_ALL="$locale" LC_TIME="$locale"
    same "verdicts do not depend on the locale ($locale): used" 0 "$H/cfg/settings" "$H/cfg/settings" tree-only
    same "verdicts do not depend on the locale ($locale): refused" 1 'is writable by group or others' "$H/cfg/f602" tree-only
    printf '%s %s\n' "$pass" "$fail" >"$CASE/locale-count"
  )
  read -r pass fail <"$CASE/locale-count"
done

case $OS in
  Darwin)
    private "$H/acl" "$H/acl-dir" "$H/acl-up/cfg" "$H/acl-deny"
    settings "$H/acl/settings"
    settings "$H/acl-dir/settings"
    settings "$H/acl-up/cfg/settings"
    settings "$H/acl-deny/settings"
    chmod +a "everyone allow write" "$H/acl/settings"
    chmod +a "everyone allow add_file" "$H/acl-dir"
    chmod +a "everyone allow delete_child" "$H/acl-up"
    chmod +a "everyone deny execute" "$H/acl-deny/settings"
    same "an ACL that lets others write the file is refused" 1 'access control list' "$H/acl/settings" tree-only
    same "an ACL on its directory is refused" 1 'access control list' "$H/acl-dir/settings" tree-only
    same "an ACL on a directory above is refused" 1 'access control list' "$H/acl-up/cfg/settings" tree-only
    same "a deny-only ACL is used" 0 "$H/acl-deny/settings" "$H/acl-deny/settings" tree-only
    ;;
  *)
    if command -v setfacl >/dev/null 2>&1; then
      private "$H/acl"
      settings "$H/acl/settings"
      if setfacl -m "u:$UID_NOW:r" "$H/acl/settings" 2>/dev/null; then
        same "a POSIX ACL on the file is refused" 1 'access control list' "$H/acl/settings" tree-only
      fi
    fi
    ;;
esac

# The stubbed ls prints STUB_LS for the file and a private directory line for
# every other node, and uname prints STUB_OS, so both systems' forms run
# anywhere. Only the new check runs here: the reference reads stat as well.
cat >"$CASE/stub/ls" <<EOF
#!/bin/sh
for last do :; done
if [ "\$last" = "$H/cfg/settings" ]; then printf '%s\n' "\$STUB_LS"; exit "\${STUB_LS_STATUS:-0}"; fi
printf 'drwx------  3 %s  0  96 Dec  6 13:54 %s\n' "$UID_NOW" "\$last"
EOF
cat >"$CASE/stub/uname" <<'EOF'
#!/bin/sh
printf '%s\n' "$STUB_OS"
EOF
chmod 755 "$CASE/stub/ls" "$CASE/stub/uname"
# parsed LABEL STATUS EXPECTED OS LS [LS_STATUS]
parsed() {
  ps_out=$(cd "$CASE/work" && PATH="$CASE/stub:$PATH" STUB_OS=$4 STUB_LS=$5 STUB_LS_STATUS=${6:-0} \
    mask_allow_source "$H/cfg/settings" . "$LABEL" tree-only); ps_status=$?
  if [ "$ps_status" = "$2" ]; then
    case $ps_out in *"$3"*) ok "$1"; return ;; esac
  fi
  bad "$1: status $ps_status '$ps_out'"
}
line="-rw-------  1 $UID_NOW  0  0 Dec  6 13:54 $H/cfg/settings"
for os in Darwin Linux; do
  parsed "$os: a readable line is used" 0 "$H/cfg/settings" "$os" "$line"
  parsed "$os: ls that fails cannot be checked" 1 'could not be checked' "$os" "$line" 2
  parsed "$os: empty output cannot be checked" 1 'could not be checked' "$os" ''
  parsed "$os: a named owner cannot be checked" 1 'could not be checked' "$os" \
    "-rw-------  1 someone  staff  0 Dec  6 13:54 $H/cfg/settings"
  parsed "$os: an unknown permission character cannot be checked" 1 'could not be checked' "$os" \
    "-rw-------X 1 $UID_NOW  0  0 Dec  6 13:54 $H/cfg/settings"
  parsed "$os: a short permission string cannot be checked" 1 'could not be checked' "$os" \
    "-rw------ 1 $UID_NOW  0  0 Dec  6 13:54 $H/cfg/settings"
  parsed "$os: a missing owner cannot be checked" 1 'could not be checked' "$os" "-rw-------  1"
  parsed "$os: the group write bit is read" 1 'is writable by group or others' "$os" \
    "-rw--w----  1 $UID_NOW  0  0 Dec  6 13:54 $H/cfg/settings"
  parsed "$os: the others write bit is read" 1 'is writable by group or others' "$os" \
    "-rw-----w-  1 $UID_NOW  0  0 Dec  6 13:54 $H/cfg/settings"
  parsed "$os: another owner is read" 1 'not owned by the current user' "$os" \
    "-rw-------  1 $((UID_NOW + 1))  0  0 Dec  6 13:54 $H/cfg/settings"
done
parsed "Darwin: an allow entry is an ACL" 1 'access control list' Darwin "$line$nl 0: user:someone allow write"
parsed "Darwin: a deny entry is not" 0 "$H/cfg/settings" Darwin "$line$nl 0: user:someone deny delete"
parsed "Linux: a + after the permissions is an ACL" 1 'access control list' Linux \
  "-rw-------+ 1 $UID_NOW  0  0 Dec  6 13:54 $H/cfg/settings"
parsed "Linux: a SELinux context mark is not" 0 "$H/cfg/settings" Linux \
  "-rw-------. 1 $UID_NOW  0  0 Dec  6 13:54 $H/cfg/settings"

printf 'passed: %s failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
