#!/bin/sh
# EXPC RCI Recovery 1.5 installer and lifecycle manager.
set +x
umask 077
LC_ALL=C
export LC_ALL
PATH=/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH

ACTION=${1:-}
case "$ACTION" in --install|--backup|--preflight|--verify|--verify-boot|--status|--journal|--arm|--disarm|--uninstall|--rollback) ;; *) printf 'EXPC-RCI [ERROR] action=unknown step=arguments path=manager.sh expected=supported-action actual=invalid-argument\n' >&2; exit 64 ;; esac
problem() {
    printf 'EXPC-RCI [ERROR] action=%s step=%s path=%s expected=%s actual=%s\n' "$ACTION" "$1" "$2" "$3" "$4" >&2
    return 1
}
HERE=$(CDPATH='' cd -P "$(dirname "$0")" 2>/dev/null && pwd -P) || { problem resolve-package manager.sh accessible-directory "exit:$?"; exit 64; }
    identity=$(id -u 2>/dev/null):$(id -g 2>/dev/null)
    case "$identity" in *[!0-9:]*) identity=invalid ;; esac
    [ "$identity" = 0:0 ] || { problem owner "$HERE" uid:gid=0:0 "$identity"; exit 77; }
    OPT=/opt

INIT=$OPT/etc/init.d
APP=$OPT/etc/expc-rci-recovery
BACKUP_DIR=$OPT/var/backups/expc-rci-recovery
RUNTIME=/tmp/expc-rci-recovery
MANIFEST=$APP/.manifest.sha256
OWNED=$APP/.owned-1.5
BRAND=EXPC-RCI-RECOVERY-1.5
ARMED=$APP/recovery-enabled
PRE=$INIT/S04expc-rci
POST=$INIT/S05zexpc-rci-post
LOCK=/tmp/expc-rci-manager.lock
LOCKED=0
CORE_LOCKED=0
TEMP=
PROBE_DIR=
INSTALL_IN_PROGRESS=0
UPGRADE_NEW=
UPGRADE_OLD=
UPGRADE_COMMITTED=0

say() { printf 'EXPC-RCI [MANAGER] %s\n' "$1"; }
finish() { say "$2"; exit "$1"; }
chmod() {
    command chmod "$@"
}
stat() {
    command stat "$@"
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
is_file() { [ -f "$1" ] && [ ! -L "$1" ]; }
is_dir() { [ -d "$1" ] && [ ! -L "$1" ]; }
same() { is_file "$1" && cmp -s "$1" "$2"; }
path_kind() {
    if [ -L "$1" ]; then printf symlink
    elif [ -d "$1" ]; then printf directory
    elif [ -f "$1" ]; then printf file
    elif [ -e "$1" ]; then printf other
    else printf missing
    fi
}
require_kind() {
    actual_kind=$(path_kind "$2")
    [ "$actual_kind" = "$3" ] || problem "$1" "$2" "$3" "$actual_kind"
}
require_meta() {
    expc_expect_stat "$2" "$3" || problem "$1" "$2" "$3" "$expc_actual"
}
protect_path() {
        chown 0:0 "$2" 2>/dev/null || { problem "$1" "$2" uid:gid=0:0 "chown-exit:$?"; return 1; }
    chmod "$3" "$2" 2>/dev/null || problem "$1" "$2" "mode:$3" "chmod-exit:$?"
}
clear_probe() {
    [ -n "$PROBE_DIR" ] || return 0
    rm -f "$PROBE_DIR/input" "$PROBE_DIR/copy" "$PROBE_DIR/moved" "$PROBE_DIR/probe.tar.gz" 2>/dev/null || return 1
    rmdir "$PROBE_DIR" 2>/dev/null || return 1
    PROBE_DIR=
}
cleanup() {
    rc=$?
    trap - EXIT HUP INT TERM
    [ -z "$TEMP" ] || rm -f "$TEMP" 2>/dev/null || :
    clear_probe || :
    cleanup_upgrade || rc=23
    if [ "$INSTALL_IN_PROGRESS" = 1 ]; then
        for target in "$PRE" "$POST"; do
            if [ -e "$target" ] || [ -L "$target" ]; then
                [ ! -L "$target" ] && same "$target" "$APP/${target##*/}" && rm -f "$target" 2>/dev/null || :
            fi
        done
        for name in $package_names; do
            if [ -e "$APP/$name" ] || [ -L "$APP/$name" ]; then
                [ ! -L "$APP/$name" ] && same "$APP/$name" "$HERE/$name" && rm -f "$APP/$name" 2>/dev/null || :
            fi
        done
        [ ! -L "$APP/backup-file" ] && [ "$(cat "$APP/backup-file" 2>/dev/null)" = "${BACKUP_RESULT##*/}" ] && rm -f "$APP/backup-file" 2>/dev/null || :
        [ ! -L "$OWNED" ] && [ "$(cat "$OWNED" 2>/dev/null)" = "$BRAND" ] && rm -f "$OWNED" 2>/dev/null || :
        [ ! -L "$MANIFEST" ] && rm -f "$MANIFEST" 2>/dev/null || :
        for status_tmp in "$APP"/.status.* "$APP"/.manifest.tmp.*; do
            [ -e "$status_tmp" ] && [ ! -L "$status_tmp" ] && rm -f "$status_tmp" 2>/dev/null || :
        done
        rmdir "$APP" 2>/dev/null || :
    fi
    [ "$LOCKED" = 0 ] || rmdir "$LOCK" 2>/dev/null || :
    [ "$CORE_LOCKED" = 0 ] || rmdir "$RUNTIME/lock" 2>/dev/null || :
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 32' HUP INT TERM

common_names='rci-recovery.sh manager.sh install.sh uninstall.sh backup.sh rollback.sh check.sh S04expc-rci S05zexpc-rci-post'
package_names="$common_names bounded-run.sh"
verify_package() {
    for name in $package_names; do require_kind package "$HERE/$name" file || return 1; done
}
test_core() {
    "$HERE/rci-recovery.sh" --check
}
secure_backup_dir() {
    for dir in "$OPT/var" "$OPT/var/backups" "$BACKUP_DIR"; do
        if [ -e "$dir" ] || [ -L "$dir" ]; then require_kind backup-directory "$dir" directory || return 1; fi
    done
    if [ ! -d "$BACKUP_DIR" ]; then
        mkdir -p "$BACKUP_DIR" 2>/dev/null || { problem backup-mkdir "$BACKUP_DIR" directory "exit:$?"; return 1; }
        chmod 700 "$BACKUP_DIR" 2>/dev/null || { problem backup-chmod "$BACKUP_DIR" 700 "exit:$?"; return 1; }
    fi
    require_meta backup-directory "$BACKUP_DIR" 'directory:700:0:0:*:*'
}
next_backup_path() {
    stamp=$(date +%Y%m%d-%H%M%S 2>/dev/null) || { problem backup-date date YYYYMMDD-HHMMSS "exit:$?"; return 1; }
    case "$stamp" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) problem backup-date date YYYYMMDD-HHMMSS unexpected-format; return 1 ;; esac
    n=0
    while :; do
        if [ "$n" -eq 0 ]; then suffix=
        else suffix="-$n"
        fi
        candidate=$BACKUP_DIR/xkeen-2.2-$stamp$suffix.tar.gz
        [ ! -e "$candidate" ] && [ ! -L "$candidate" ] && [ ! -e "$candidate.sha256" ] && [ ! -L "$candidate.sha256" ] && break
        n=$((n + 1))
        [ "$n" -lt 100 ] || { problem backup-name "$BACKUP_DIR" free-name slots-exhausted; return 1; }
    done
}
create_backup() {
    for path in "$OPT/sbin/xkeen" "$INIT/S05xkeen" "$OPT/etc/xkeen/xkeen.json" "$OPT/etc/ndm/netfilter.d/proxy.sh"; do
        require_kind backup-input "$path" file || return 1
    done
    require_kind backup-input "$OPT/sbin/.xkeen" directory || return 1
    secure_backup_dir && next_backup_path || return 1
    TEMP=$(mktemp "$BACKUP_DIR/.backup.XXXXXX" 2>/dev/null) || { problem backup-mktemp "$BACKUP_DIR" private-file "exit:$?"; return 1; }
    chmod 600 "$TEMP" 2>/dev/null || { problem backup-chmod "$TEMP" 600 "exit:$?"; return 1; }
    require_meta backup-temp "$TEMP" 'file:600:0:0:1:*' || return 1
    tar -czf "$TEMP" -C "$OPT" sbin/xkeen sbin/.xkeen etc/init.d/S05xkeen etc/xkeen/xkeen.json etc/ndm/netfilter.d/proxy.sh >/dev/null 2>&1 ||
        { problem backup-tar "$OPT" tar-czf-success "exit:$?"; return 1; }
    tar -tzf "$TEMP" >/dev/null 2>&1 || { problem backup-tar-read "$TEMP" valid-gzip-tar "exit:$?"; return 1; }
    mv -f "$TEMP" "$candidate" 2>/dev/null || { problem backup-publish "$candidate" archive-written "exit:$?"; return 1; }
    TEMP=
    checksum_tmp="$BACKUP_DIR/.checksum.$$"
    TEMP=$checksum_tmp
    (cd "$BACKUP_DIR" && sha256sum "${candidate##*/}" > "${checksum_tmp##*/}") 2>/dev/null ||
        { problem backup-sha "$candidate" sha256-written "exit:$?"; return 1; }
    chmod 600 "$checksum_tmp" 2>/dev/null || { problem backup-sha-mode "$checksum_tmp" 600 "exit:$?"; return 1; }
    mv -f "$checksum_tmp" "$candidate.sha256" 2>/dev/null || { problem backup-sha-publish "$candidate.sha256" checksum-written "exit:$?"; return 1; }
    TEMP=
    BACKUP_RESULT=$candidate
    return 0
}
verify_backup() {
    require_meta backup-verify "$1" 'file:600:0:0:1:*' &&
        require_meta backup-verify "$1.sha256" 'file:600:0:0:1:*' || return 1
    (cd "${1%/*}" && sha256sum -c "${1##*/}.sha256" >/dev/null 2>&1) ||
        { problem backup-sha-check "$1" matching-sha256 "exit:$?"; return 1; }
    tar -tzf "$1" >/dev/null 2>&1 || problem backup-tar-check "$1" readable-gzip-tar "exit:$?"
}
write_manifest() {
    manifest_dir=${1:-$APP}
    TEMP=$manifest_dir/.manifest.tmp.$$
    (
        cd "$manifest_dir" || exit 1
        # package_names is a fixed, trusted whitespace-delimited list of basenames.
        # shellcheck disable=SC2086
        sha256sum $package_names backup-file > "${TEMP##*/}"
    ) 2>/dev/null || return 1
    protect_path install-manifest "$TEMP" 600 || return 1
    mv -f "$TEMP" "$manifest_dir/.manifest.sha256" 2>/dev/null || return 1
    TEMP=
}
verify_owned_package() {
    checked_owner=${1:-$OWNED}
    checked_brand=${2:-$BRAND}
    require_meta installed-directory "$APP" 'directory:700:0:0:*:*' || return 1
    for path in "$checked_owner" "$MANIFEST" "$APP/backup-file"; do
        require_meta installed-metadata "$path" 'file:600:0:0:1:*' || return 1
    done
    [ "$(cat "$checked_owner" 2>/dev/null)" = "$checked_brand" ] || { problem owner-marker "$checked_owner" "$checked_brand" unexpected-marker; return 1; }
    for name in $package_names; do require_meta installed-file "$APP/$name" 'file:700:0:0:1:*' || return 1; done
    awk -v "names=$package_names backup-file" '
        BEGIN { split(names, files, " "); for (k in files) expected[files[k]]=1 }
        NF!=2 || length($1)!=64 || $1 !~ /^[a-fA-F0-9]+$/ || !($2 in expected) || seen[$2]++ { bad=1 }
        END { for (k in expected) if (!seen[k]) bad=1; exit bad }' "$MANIFEST" 2>/dev/null ||
        { problem manifest-format "$MANIFEST" exact-owned-file-list invalid-or-unreadable; return 1; }
    (cd "$APP" && sha256sum -c .manifest.sha256 >/dev/null 2>&1) || {
        for name in $package_names backup-file; do
            wanted=$(awk -v "name=$name" '$2==name{print $1}' "$MANIFEST")
            got=$(sha256sum "$APP/$name" 2>/dev/null) || got=
            [ "${got%% *}" = "$wanted" ] || { problem manifest-check "$APP/$name" matching-sha256 mismatch-or-unreadable; return 1; }
        done
        problem manifest-check "$MANIFEST" sha256sum-c-success unsupported-or-failed
        return 1
    }
    for target in "$PRE" "$POST"; do
        require_meta startup-hook "$target" 'file:700:0:0:1:*' || return 1
        same "$target" "$APP/${target##*/}" || { problem startup-hook "$target" matching-package-hook different-content; return 1; }
    done
}
verify_installed() {
    verify_owned_package "$@" || return 1
    backup_name=$(cat "$APP/backup-file" 2>/dev/null) || { problem backup-reference "$APP/backup-file" readable-reference unreadable; return 1; }
    case "$backup_name" in xkeen-2.2-*.tar.gz) ;; *) problem backup-reference "$APP/backup-file" xkeen-2.2-archive invalid-name; return 1 ;; esac
    case "$backup_name" in *[!A-Za-z0-9.-]*) problem backup-reference "$APP/backup-file" local-basename invalid-name; return 1 ;; esac
    verify_backup "$BACKUP_DIR/$backup_name" || return 1
}
preflight() {
    verify_package || return 1
    for path in "$OPT/sbin/.xkeen" "$OPT/etc/xkeen" "$OPT/etc/ndm/netfilter.d"; do
        require_kind preflight "$path" directory || return 1
    done
    for path in "$OPT/sbin/xkeen" "$OPT/etc/xkeen/xkeen.json" "$OPT/etc/ndm/netfilter.d/proxy.sh" "$INIT/rc.unslung" "$INIT/S05xkeen" "$INIT/S51dropbear"; do
        require_kind preflight "$path" file || return 1
    done
    for path in "$INIT/rc.unslung" "$INIT/S05xkeen" "$INIT/S51dropbear" "$HERE/bounded-run.sh"; do
        [ -x "$path" ] || { problem preflight "$path" executable not-executable; return 1; }
    done
    require_meta preflight-stat "$OPT/etc/xkeen" 'directory:700:0:0:*:*' &&
        require_meta preflight-stat "$OPT/etc/xkeen/xkeen.json" 'file:600:0:0:1:*' || return 1
        machine=$(uname -m 2>/dev/null) || machine=unavailable
        [ "$machine" = aarch64 ] || { problem preflight-architecture uname aarch64 "$machine"; return 1; }
        for dependency in jq curl awk grep sha256sum stat mktemp tar chown chmod pidof sleep cat cmp cp date id mkdir mv rm rmdir uname dirname wc; do
            command -v "$dependency" >/dev/null 2>&1 || { problem preflight-command "$dependency" available missing; return 1; }
        done
        [ -x /bin/ndmc ] || { problem preflight-command /bin/ndmc executable missing-or-not-executable; return 1; }
        "$HERE/bounded-run.sh" 2 0 /bin/sh -c ':' >/dev/null 2>&1 ||
            { problem preflight-runner "$HERE/bounded-run.sh" shell-c-exit-0 "exit:$?"; return 1; }
    for target in "$PRE" "$POST"; do
        if [ -e "$target" ] || [ -L "$target" ]; then
            same "$target" "$APP/${target##*/}" || { problem preflight-hook "$target" absent-or-owned-hook occupied-or-different; return 1; }
        fi
    done
    return 0
}
probe_tools() {
    PROBE_DIR=$(mktemp -d "$LOCK/.options.XXXXXX" 2>/dev/null) || { problem flags-mktemp "$LOCK" supported-mktemp-d "exit:$?"; return 1; }
    require_meta flags-stat "$PROBE_DIR" 'directory:700:0:0:*:*' || return 1
    printf 'EXPC compatibility probe\n' > "$PROBE_DIR/input" || { problem flags-write "$PROBE_DIR/input" writable "exit:$?"; return 1; }
    cp -P "$PROBE_DIR/input" "$PROBE_DIR/copy" 2>/dev/null || { problem flags-cp "$PROBE_DIR/copy" supported-cp-P "exit:$?"; return 1; }
        chown 0:0 "$PROBE_DIR/copy" 2>/dev/null || { problem flags-chown "$PROBE_DIR/copy" supported-chown-0:0 "exit:$?"; return 1; }
    chmod 600 "$PROBE_DIR/copy" 2>/dev/null || { problem flags-chmod "$PROBE_DIR/copy" supported-chmod-600 "exit:$?"; return 1; }
    require_meta flags-stat "$PROBE_DIR/copy" 'file:600:0:0:1:*' || return 1
    mv -f "$PROBE_DIR/copy" "$PROBE_DIR/moved" 2>/dev/null || { problem flags-mv "$PROBE_DIR/moved" supported-mv-f "exit:$?"; return 1; }
    cmp -s "$PROBE_DIR/input" "$PROBE_DIR/moved" 2>/dev/null || { problem flags-cmp "$PROBE_DIR/moved" supported-cmp-s-and-equal "exit:$?"; return 1; }
    (cd "$PROBE_DIR" && sha256sum input > copy && sha256sum -c - < copy) >/dev/null 2>&1 ||
        { problem flags-sha256sum "$PROBE_DIR/input" supported-sha256sum-c-stdin "exit:$?"; return 1; }
    tar -czf "$PROBE_DIR/probe.tar.gz" -C "$PROBE_DIR" input >/dev/null 2>&1 ||
        { problem flags-tar "$PROBE_DIR" supported-tar-czf-C "exit:$?"; return 1; }
    tar -tzf "$PROBE_DIR/probe.tar.gz" >/dev/null 2>&1 || { problem flags-tar "$PROBE_DIR/probe.tar.gz" supported-tar-tzf "exit:$?"; return 1; }
    clear_probe || problem flags-cleanup "$PROBE_DIR" removed "exit:$?"
}
install_hook() {
    src=$1
    dest=$2
    TEMP=$(mktemp "$INIT/.expc-rci-install.XXXXXX" 2>/dev/null) || { problem hook-mktemp "$INIT" temporary-file "exit:$?"; return 1; }
    cp "$src" "$TEMP" 2>/dev/null || { problem hook-copy "$dest" copy-of-installed-hook "exit:$?"; return 1; }
        chown 0:0 "$TEMP" 2>/dev/null || { problem hook-owner "$TEMP" 0:0 "exit:$?"; return 1; }
    chmod 700 "$TEMP" 2>/dev/null || { problem hook-mode "$TEMP" 700 "exit:$?"; return 1; }
    mv -f "$TEMP" "$dest" 2>/dev/null || { problem hook-publish "$dest" atomic-replace "exit:$?"; return 1; }
    TEMP=
}
select_removal_profile() {
    if [ -e "$OWNED" ] || [ -L "$OWNED" ]; then return 0; fi
    found=
    for suffix in 1.4 1.3 1.2 1.1 1.0 0.3 0.2 0.1-rc; do
        if [ ! -e "$APP/.owned-$suffix" ] && [ ! -L "$APP/.owned-$suffix" ]; then continue; fi
        [ -z "$found" ] || { problem legacy-marker "$APP" unique-known-marker multiple-markers; return 1; }
        found=$suffix
    done
    case "$found" in
        1.4|1.3|1.2|1.1|1.0|0.3|0.2) BRAND=EXPC-RCI-RECOVERY-$found ;;
        0.1-rc) BRAND=EXPC-RCI-RECOVERY-0.1-RC ;;
        *) problem legacy-marker "$APP" owner-marker-for-known-release missing; return 1 ;;
    esac
    OWNED=$APP/.owned-$found
    case "$found" in 0.*) package_names=$common_names ;; esac
}
remove_installed() {
    select_removal_profile || return 1
    verify_owned_package || return 1
    for run_lock in "$RUNTIME/lock" "$RUNTIME/post-lock"; do
        [ ! -e "$run_lock" ] && [ ! -L "$run_lock" ] || { problem remove-lock "$run_lock" absent occupied; return 1; }
    done
    if [ -e "$ARMED" ] || [ -L "$ARMED" ]; then
        require_meta remove-marker "$ARMED" 'file:600:0:0:1:*' || return 1
        [ "$(cat "$ARMED" 2>/dev/null)" = "$BRAND" ] || { problem remove-marker "$ARMED" "$BRAND" unexpected-marker; return 1; }
    fi
    for extra in "$APP"/* "$APP"/.[!.]* "$APP"/..?*; do
        [ -e "$extra" ] || [ -L "$extra" ] || continue
        name=${extra##*/}
        case "$name" in "${OWNED##*/}"|backup-file|.manifest.sha256|last-status|recovery-enabled|last-recovery.log|last-failure.log|.journal.*|.status.*|.manifest.tmp.*) ;;
            *) case " $package_names " in *" $name "*) ;; *) problem remove-inventory "$extra" owned-file unexpected-entry; return 1 ;; esac ;;
        esac
        require_kind remove-inventory "$extra" file || return 1
    done
    for target in "$PRE" "$POST"; do
        rm -f "$target" 2>/dev/null || { problem remove-hook "$target" removed "exit:$?"; return 1; }
    done
    for name in $package_names backup-file .manifest.sha256 "${OWNED##*/}" last-status recovery-enabled last-recovery.log last-failure.log; do
        rm -f "$APP/$name" 2>/dev/null || { problem remove-file "$APP/$name" removed "exit:$?"; return 1; }
    done
    for extra in "$APP"/.status.* "$APP"/.manifest.tmp.* "$APP"/.journal.*; do
        [ ! -e "$extra" ] && continue
        rm -f "$extra" 2>/dev/null || { problem remove-temp "$extra" removed "exit:$?"; return 1; }
    done
    rmdir "$APP" 2>/dev/null || { problem remove-directory "$APP" empty-directory-removed "exit:$?"; return 1; }
    # Preserve an attempt marker across uninstall/reinstall until the next boot.
    if is_dir "$RUNTIME"; then rmdir "$RUNTIME" 2>/dev/null || :; fi
    return 0
}

upgrade_inventory() {
    for upgrade_file in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ -e "$upgrade_file" ] || [ -L "$upgrade_file" ] || continue
        name=${upgrade_file##*/}
        case "$name" in
            .owned-1.3|.owned-1.4|.owned-1.5|.manifest.sha256|backup-file|recovery-enabled|last-status|last-recovery.log|last-failure.log|.journal.*|.status.*|.manifest.tmp.*) ;;
            *) case " $package_names " in *" $name "*) ;; *) problem upgrade-inventory "$upgrade_file" recognized-file unexpected-entry; return 1 ;; esac ;;
        esac
        require_kind upgrade-inventory "$upgrade_file" file || return 1
    done
}
remove_upgrade_tree() {
    target_dir=$1
    is_dir "$target_dir" && upgrade_inventory "$target_dir" || return 1
    for entry in "$target_dir"/* "$target_dir"/.[!.]* "$target_dir"/..?*; do
        [ ! -e "$entry" ] || rm -f "$entry" || return 1
    done
    rmdir "$target_dir"
}
cleanup_upgrade() {
    [ -n "$UPGRADE_NEW" ] || return 0
    if is_dir "$UPGRADE_OLD"; then
        if [ "$UPGRADE_COMMITTED" = 1 ]; then
            remove_upgrade_tree "$UPGRADE_OLD" || { problem upgrade-cleanup "$UPGRADE_OLD" removed previous-package-retained; return 1; }
        else
            if is_dir "$APP" && [ ! -e "$UPGRADE_NEW" ]; then
                mv "$APP" "$UPGRADE_NEW" || { problem upgrade-restore "$APP" moved-aside recovery-required; return 1; }
            fi
            if ! mv "$UPGRADE_OLD" "$APP" ||
               ! install_hook "$APP/S04expc-rci" "$PRE" ||
               ! install_hook "$APP/S05zexpc-rci-post" "$POST"; then
                problem upgrade-restore "$APP" previous-package-and-hooks-restored recovery-required
                return 1
            fi
        fi
    fi
    if is_dir "$UPGRADE_NEW"; then
        remove_upgrade_tree "$UPGRADE_NEW" || { problem upgrade-cleanup "$UPGRADE_NEW" removed staging-retained; return 1; }
    fi
    return 0
}
upgrade_previous() {
    previous=$1
    UPGRADE_OLD=$OPT/etc/.expc-rci-previous-$previous
    old_brand=EXPC-RCI-RECOVERY-$previous
    [ ! -e "$UPGRADE_OLD" ] && [ ! -L "$UPGRADE_OLD" ] ||
        { problem upgrade-snapshot "$UPGRADE_OLD" absent previous-transaction-retained; return 23; }
    verify_installed "$APP/.owned-$previous" "$old_brand" || return 23
    upgrade_inventory "$APP" || return 23
    lock_recovery || return 24
    if [ -e "$ARMED" ] || [ -L "$ARMED" ]; then
        require_meta upgrade-activation "$ARMED" 'file:600:0:0:1:*' || return 23
        [ "$(cat "$ARMED" 2>/dev/null)" = "$old_brand" ] ||
            { problem upgrade-activation "$ARMED" previous-release-marker unexpected-marker; return 23; }
    fi
    probe_tools || return 23
    test_core
    case "$?" in 0|10) ;; *) problem upgrade-rci "$HERE/rci-recovery.sh" healthy-or-confirmed-missing unsafe-state; return 23 ;; esac
    UPGRADE_NEW=$(mktemp -d "$OPT/etc/.expc-rci-upgrade.XXXXXX" 2>/dev/null) ||
        { problem upgrade-stage "$OPT/etc" private-directory "exit:$?"; return 23; }
    protect_path upgrade-stage "$UPGRADE_NEW" 700 || return 23
    for name in $package_names; do
        cp "$HERE/$name" "$UPGRADE_NEW/$name" 2>/dev/null ||
            { problem upgrade-copy "$UPGRADE_NEW/$name" written "exit:$?"; return 23; }
        protect_path upgrade-mode "$UPGRADE_NEW/$name" 700 || return 23
    done
    if ! cp "$APP/backup-file" "$UPGRADE_NEW/backup-file" ||
       ! protect_path upgrade-reference "$UPGRADE_NEW/backup-file" 600; then
        problem upgrade-reference "$UPGRADE_NEW/backup-file" preserved write-failed
        return 23
    fi
    if [ -f "$ARMED" ]; then
        if ! printf '%s\n' "$BRAND" > "$UPGRADE_NEW/recovery-enabled" ||
           ! protect_path upgrade-activation "$UPGRADE_NEW/recovery-enabled" 600; then
            problem upgrade-activation "$UPGRADE_NEW/recovery-enabled" updated write-failed
            return 23
        fi
    fi
    for history in last-status last-recovery.log last-failure.log; do
        [ -e "$APP/$history" ] || [ -L "$APP/$history" ] || continue
        if ! require_meta upgrade-history "$APP/$history" 'file:600:0:0:1:*' ||
           ! cp "$APP/$history" "$UPGRADE_NEW/$history" ||
           ! protect_path upgrade-history "$UPGRADE_NEW/$history" 600 ||
           ! cmp -s "$APP/$history" "$UPGRADE_NEW/$history"; then
            problem upgrade-history "$APP/$history" preserved unsafe-or-unwritable
            return 23
        fi
    done
    if ! printf '%s\n' "$BRAND" > "$UPGRADE_NEW/${OWNED##*/}" ||
       ! protect_path upgrade-owner "$UPGRADE_NEW/${OWNED##*/}" 600 ||
       ! write_manifest "$UPGRADE_NEW"; then
        problem upgrade-manifest "$UPGRADE_NEW" complete write-failed
        return 23
    fi
    if ! mv "$APP" "$UPGRADE_OLD" || ! mv "$UPGRADE_NEW" "$APP"; then
        problem upgrade-publish "$APP" staged-package-published rename-failed
        return 23
    fi
    install_hook "$APP/S04expc-rci" "$PRE" && install_hook "$APP/S05zexpc-rci-post" "$POST" &&
        verify_installed || return 23
    UPGRADE_COMMITTED=1
    return 0
}

lock_recovery() {
    if [ ! -e "$RUNTIME" ] && [ ! -L "$RUNTIME" ]; then
        mkdir "$RUNTIME" 2>/dev/null || { problem runtime-mkdir "$RUNTIME" private-directory "exit:$?"; return 1; }
        chmod 700 "$RUNTIME" 2>/dev/null || { problem runtime-chmod "$RUNTIME" 700 "exit:$?"; return 1; }
    fi
    require_meta runtime "$RUNTIME" 'directory:700:0:0:*:*' || return 1
    mkdir "$RUNTIME/lock" 2>/dev/null || { problem runtime-lock "$RUNTIME/lock" acquired "exit:$?"; return 1; }
    CORE_LOCKED=1
}

case "$ACTION" in --install|--backup|--arm|--disarm|--uninstall|--rollback)
    mkdir "$LOCK" 2>/dev/null || { problem manager-lock "$LOCK" acquired "exit:$?"; exit 24; }
    LOCKED=1
    require_meta manager-lock "$LOCK" 'directory:700:0:0:*:*' || exit 23
    ;;
esac

case "$ACTION" in
    --status|--journal)
        require_kind status "$APP/rci-recovery.sh" file || exit 23
        exec "$APP/rci-recovery.sh" "$ACTION"
        ;;
    --preflight) preflight || exit 23; finish 0 'Проверены пути, метаданные stat и среда Entware.' ;;
    --verify|--verify-boot)
        verify_installed || exit 23
        if [ "$ACTION" = --verify-boot ]; then
            boot_status=$("$APP/rci-recovery.sh" --status) || { problem boot-status "$APP/last-status" recognized-status "exit:$?"; exit 23; }
            case "$boot_status" in
                'EXPC-RCI [STATUS] POSTCHECK_OK') ;;
                'EXPC-RCI [STATUS] MISSING_TOKEN') finish 10 'В режиме наблюдения обнаружено отсутствие записи XKeen.' ;;
                *) problem boot-status "$APP/last-status" POSTCHECK_OK "${boot_status##* }"; exit 31 ;;
            esac
        fi
        test_core
        rc=$?
        case "$ACTION:$rc" in --verify:0|--verify:10|--verify-boot:0) finish 0 'Пакет, резервная копия и READ-ONLY проверка подтверждены.' ;; *) problem verify-rci "$HERE/rci-recovery.sh" healthy "exit:$rc"; exit "$rc" ;; esac
        ;;
    --backup)
        preflight && probe_tools && create_backup && verify_backup "$BACKUP_RESULT" || exit 23
        finish 0 "Резервная копия создана и проверена: ${BACKUP_RESULT##*/}."
        ;;
    --arm|--disarm)
        verify_owned_package || exit 23
        lock_recovery || exit 24
        if [ -e "$ARMED" ] || [ -L "$ARMED" ]; then
            require_meta arm-marker "$ARMED" 'file:600:0:0:1:*' || exit 23
            [ "$(cat "$ARMED" 2>/dev/null)" = "$BRAND" ] || { problem arm-marker "$ARMED" "$BRAND" unexpected-marker; exit 23; }
        fi
        if [ "$ACTION" = --disarm ]; then
            rm -f "$ARMED" 2>/dev/null || { problem disarm "$ARMED" removed "exit:$?"; exit 23; }
            finish 0 'Автовосстановление отключено, наблюдение сохранено.'
        fi
        verify_installed || exit 23
        "$APP/check.sh" || { rc=$?; problem arm-rci "$APP/check.sh" healthy "exit:$rc"; exit "$rc"; }
        TEMP=$(mktemp "$APP/.activation.XXXXXX" 2>/dev/null) || { problem arm-mktemp "$APP" private-file "exit:$?"; exit 23; }
        if ! { chmod 600 "$TEMP" && printf '%s\n' "$BRAND" > "$TEMP" && mv -f "$TEMP" "$ARMED"; }; then
            problem arm-write "$ARMED" marker-written rejected-or-unwritable
            exit 23
        fi
        TEMP=
        finish 0 'Автовосстановление включено для последующих запусков.'
        ;;
    --install)
        preflight || exit 23
        for previous in 1.4 1.3; do
            [ -e "$APP/.owned-$previous" ] || [ -L "$APP/.owned-$previous" ] || continue
            upgrade_previous "$previous" || exit "$?"
            finish 0 "Версия $previous обновлена. Резервная копия, активация и журнал сохранены."
        done
        if [ -f "$OWNED" ] && verify_installed; then finish 0 'Кандидат уже установлен; повторная запись файлов не нужна.'; fi
        for target in "$APP" "$PRE" "$POST"; do
            [ ! -e "$target" ] && [ ! -L "$target" ] || { problem install-path "$target" absent-or-verified-current-version "$(path_kind "$target")"; exit 23; }
        done
        probe_tools || exit 23
        test_core
        rc=$?
        case "$rc" in 0|10) ;; *) problem install-rci "$HERE/rci-recovery.sh" healthy-or-confirmed-missing "exit:$rc"; exit "$rc" ;; esac
        create_backup && verify_backup "$BACKUP_RESULT" || exit 23
        mkdir "$APP" 2>/dev/null || { problem install-mkdir "$APP" created "exit:$?"; exit 23; }
        INSTALL_IN_PROGRESS=1
        protect_path install-mode "$APP" 700 || exit 23
        for name in $package_names; do
            cp "$HERE/$name" "$APP/$name" 2>/dev/null || { problem install-copy "$APP/$name" copied "exit:$?"; exit 23; }
            protect_path install-mode "$APP/$name" 700 || exit 23
        done
        printf '%s\n' "$BRAND" > "$OWNED" || { problem install-owner-marker "$OWNED" written "exit:$?"; exit 23; }
        protect_path install-owner-marker "$OWNED" 600 || exit 23
        printf '%s\n' "${BACKUP_RESULT##*/}" > "$APP/backup-file" || { problem install-backup-reference "$APP/backup-file" written "exit:$?"; exit 23; }
        protect_path install-backup-reference "$APP/backup-file" 600 || exit 23
        write_manifest || { problem install-manifest "$MANIFEST" written "exit:$?"; exit 23; }
        install_hook "$APP/S04expc-rci" "$PRE" && install_hook "$APP/S05zexpc-rci-post" "$POST" || exit 23
        verify_installed || exit 23
        say "Backup: ${BACKUP_RESULT##*/}; startup hooks: S04expc-rci, S05zexpc-rci-post."
        INSTALL_IN_PROGRESS=0
        finish 0 'Кандидат установлен; токены не создавались, службы не запускались вручную.'
        ;;
    --uninstall|--rollback)
        remove_installed || exit 23
        finish 0 'Hooks и файлы EXPC удалены; backup сохранён, XKeen/NDMS/RMM не менялись.'
        ;;
esac
