#!/bin/sh
# Public entry point shared by Windows delivery and Termius.
set +x
umask 077
PATH=/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH
action=${1:-}
src=${2:-}
app=/opt/etc/expc-rci-recovery
files='rci-recovery.sh bounded-run.sh manager.sh install.sh uninstall.sh backup.sh rollback.sh check.sh S04expc-rci S05zexpc-rci-post'
area=

refuse() {
    printf 'EXPC-RCI [ERROR] action=%s step=%s path=%s expected=%s actual=%s\n' "$action" "$1" "$2" "$3" "$4" >&2
    exit 23
}

# BusyBox terse stat, including builds without FEATURE_STAT_FORMAT.
# Output: type:permissions:uid:gid:links:device
expc_stat() {
    case "$1" in /*|[A-Za-z]:/*) ;; *) return 1 ;; esac
    expc_stat_row=$(LC_ALL=C stat -t "$1" 2>/dev/null) || return 1
    case "$expc_stat_row" in "$1 "*) ;; *) return 1 ;; esac
    printf '%s\n' "${expc_stat_row#"$1 "}" | LC_ALL=C awk '
        function hex(s, n, i, digit) {
            for (i = 1; i <= length(s); i++) {
                digit = index("0123456789abcdef", substr(s, i, 1)) - 1
                if (digit < 0) return -1
                n = n * 16 + digit
            }
            return n
        }
        NR == 1 && NF >= 14 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ &&
          $3 ~ /^[[:xdigit:]]+$/ && length($3) <= 4 &&
          $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/ && $6 ~ /^[[:xdigit:]]+$/ &&
          $7 ~ /^[0-9]+$/ && $8 ~ /^[0-9]+$/ {
            mode = hex(tolower($3))
            kind = int(mode / 4096)
            if      (kind == 8) type = "file"
            else if (kind == 4) type = "directory"
            else if (kind == 10) type = "symlink"
            else if (kind == 1) type = "fifo"
            else if (kind == 2) type = "character"
            else if (kind == 6) type = "block"
            else if (kind == 12) type = "socket"
            if (type != "") metadata = sprintf("%s:%o:%s:%s:%s:%s", type, mode % 4096, $4, $5, $8, tolower($6))
        }
        END { if (NR != 1 || metadata == "") exit 1; print metadata }' 2>/dev/null
}

expc_expect_stat() {
    expc_actual=$(expc_stat "$1") || { expc_actual=unavailable-or-unsupported-stat-t; return 1; }
    # Callers pass trusted glob patterns to allow unspecified metadata fields.
    # shellcheck disable=SC2254
    case "$expc_actual" in $2) return 0 ;; *) return 1 ;; esac
}

case "$action" in install|backup) ;; *) action=unknown; refuse arguments install-observe.sh install-or-backup invalid-action ;; esac
[ "$(id -u 2>/dev/null):$(id -g 2>/dev/null)" = 0:0 ] || refuse owner install-observe.sh uid:gid=0:0 not-root
case "$src" in /opt|/opt/*) ;; *) refuse source /opt directory-under-opt invalid-path ;; esac
[ -d "$src" ] && [ ! -L "$src" ] || refuse source "$src" directory-without-link missing-or-unsafe
src=$(CDPATH='' cd -P "$src" && pwd -P) || refuse source /opt resolvable-directory inaccessible
case "$src" in /opt|/opt/*) ;; *) refuse source /opt directory-under-opt resolved-outside-opt ;; esac
[ -d "$src/package" ] && [ ! -L "$src/package" ] || refuse source "$src/package" directory-without-link missing-or-unsafe
area=$(mktemp -d /tmp/expc-rci-1.5.XXXXXX 2>/dev/null) || refuse mktemp /tmp private-directory "exit:$?"
cleanup() {
    cd /
    for name in $files; do rm -f "$area/package/$name"; done
    rm -f "$area/PACKAGE-SHA256SUMS.txt"
    rmdir "$area/package" "$area" 2>/dev/null || :
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
expc_expect_stat "$area" 'directory:700:0:0:*:*' || refuse snapshot-stat "$area" directory:700:0:0 "$expc_actual"
mkdir "$area/package" 2>/dev/null || refuse snapshot-mkdir "$area/package" created "exit:$?"
cd "$area" || refuse snapshot-cd "$area" accessible "exit:$?"

copy_public() {
    [ -f "$src/$1" ] && [ ! -L "$src/$1" ] || refuse snapshot-source "$src/$1" regular-file missing-or-unsafe
    cp -P "$src/$1" "$1" 2>/dev/null || refuse snapshot-copy "$1" copied-without-following-link "exit:$?"
    [ -f "$1" ] && [ ! -L "$1" ] || refuse snapshot-type "$1" regular-file unsafe-copy
}

copy_public PACKAGE-SHA256SUMS.txt
printf '%s  PACKAGE-SHA256SUMS.txt\n' '13aa5ee087fab773d474951a62fee04356f92f675af3572ecfd9cadc843df5f1' | sha256sum -c - >/dev/null 2>&1 ||
    refuse manifest-pin PACKAGE-SHA256SUMS.txt trusted-digest mismatch-or-unsupported-sha256sum
for name in $files; do copy_public "package/$name"; done
sha256sum -c PACKAGE-SHA256SUMS.txt || refuse snapshot-sha PACKAGE-SHA256SUMS.txt all-package-hashes-match "exit:$?"
chmod 700 package/* 2>/dev/null || refuse executable-mode "$area/package" 700 "exit:$?"

if [ "$action" = backup ]; then
    ./package/backup.sh
    exit "$?"
fi
"./package/install.sh" || exit "$?"
"$app/manager.sh" --verify
