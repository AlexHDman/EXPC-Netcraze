#!/bin/sh
# EXPC RCI Recovery 1.5. BusyBox /bin/sh; never enables xtrace.
set +x
umask 077
LC_ALL=C
export LC_ALL
PATH=/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH

MODE=${1:-}
case "$MODE" in --check|--debug-check|--dry-run|--recover|--boot-recover|--status|--journal|--post-check) ;; *) exit 64 ;; esac
[ "$#" -eq 1 ] || exit 64
DEBUG=0
[ "$MODE" != --debug-check ] || DEBUG=1
debug() {
    [ "$DEBUG" -eq 0 ] || printf 'EXPC-RCI DEBUG %s %s\n' "$1" "$2" >&2
}
debug start 'profile=1.5'

    if [ "$(id -u 2>/dev/null):$(id -g 2>/dev/null)" != 0:0 ]; then
        debug result 'state=REFUSED rc=77 reason=ROOT_UID_GID_REQUIRED'
        exit 77
    fi
    OPT=/opt

CONFIG=$OPT/etc/xkeen/xkeen.json
CONFIG_DIR=$OPT/etc/xkeen
HOOK=$OPT/etc/ndm/netfilter.d/proxy.sh
INIT=$OPT/etc/init.d
S05=$INIT/S05xkeen
APP=$OPT/etc/expc-rci-recovery
STATUS=$APP/last-status
ARMED=$APP/recovery-enabled
RUNTIME=/tmp/expc-rci-recovery
LOCK=$RUNTIME/lock
ATTEMPT=$RUNTIME/attempt
CONFIG_TMP=
LOCKED=0
POST_LOCKED=0
WRITE_STATUS=0
POST_LIMIT=24

say() { printf 'EXPC-RCI [%s] %s\n' "$1" "$2"; }
finish() {
    rc=$1; state=$2; message=$3
    if [ "$WRITE_STATUS" = 1 ]; then status_write "$state" || :; fi
    journal_end "$state" "$rc" "${REASON:-${CLASS:-UNCLASSIFIED}}"
    debug result "state=$state rc=$rc reason=${REASON:-${CLASS:-UNCLASSIFIED}}"
    say "$state" "$message"
    exit "$rc"
}
recovery_failure() { REASON=$2; finish "$1" RECOVERY_FAILED "$3"; }
check_failure() {
    case "$MODE" in --recover|--boot-recover) recovery_failure "$1" "$REASON" "$2" ;; esac
    finish "$1" CHECK_FAILED "$2"
}
chmod() {
    command chmod "$@"
}
stat() {
    command stat "$@"
}
mv() {
    command mv "$@"
}
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
directory() { [ -d "$1" ] && [ ! -L "$1" ]; }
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
# Two root-only slots: current transaction and latest failed transaction.
WRITE_JOURNAL=0
uptime_seconds() {
    IFS=' ' read -r clock rest 2>/dev/null </proc/uptime || clock=0
    clock=${clock%%.*}
    case "$clock" in ''|*[!0-9]*) clock=0 ;; esac
    printf '%s\n' "$clock"
}
journal_archive() {
    # Never replace an unknown or linked object.
    if [ -e "$FAILED_JOURNAL" ] || [ -L "$FAILED_JOURNAL" ]; then
        stage_secure "$FAILED_JOURNAL" || return 1
    fi
    scratch=$(mktemp "$APP/.journal.XXXXXX" 2>/dev/null) || return 1
    if stage_secure "$scratch" && cat "$CURRENT_JOURNAL" > "$scratch" 2>/dev/null &&
       mv -f "$scratch" "$FAILED_JOURNAL" 2>/dev/null; then return 0; fi
    rm -f "$scratch" 2>/dev/null || :
    return 1
}
journal_event() {
    [ "$WRITE_JOURNAL" = 1 ] || return 0
    case "$1" in begin|end|ndmc|ready|registry|http|attempt|generate|reconcile|new_auth|config|stock|post|defer|state) ;; *) return 0 ;; esac
    case "$2" in *[!A-Za-z0-9_=:.\ -]*) return 0 ;; esac
    [ "${#2}" -le 224 ] || return 0
    length=$(wc -c < "$CURRENT_JOURNAL" 2>/dev/null) || return 0
    case "$length" in ''|*[!0-9]*) return 0 ;; esac
    [ "$length" -lt 12000 ] || return 0
    printf 'uptime=%s event=%s %s\n' "$(uptime_seconds)" "$1" "$2" >> "$CURRENT_JOURNAL" 2>/dev/null || :
}
journal_open() {
    expc_expect_stat "$APP" 'directory:700:0:0:*:*' || return 1
    # Recover only this program's staging files left by an uncatchable stop.
    for leftover in "$APP"/.journal.*; do
        [ -e "$leftover" ] || [ -L "$leftover" ] || continue
        case "${leftover##*.}" in
            [A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9]) ;;
            *) return 1 ;;
        esac
        stage_secure "$leftover" && rm -f "$leftover" 2>/dev/null || return 1
    done
    CURRENT_JOURNAL=$APP/last-recovery.log
    FAILED_JOURNAL=$APP/last-failure.log
    if [ -e "$CURRENT_JOURNAL" ] || [ -L "$CURRENT_JOURNAL" ]; then
        stage_secure "$CURRENT_JOURNAL" || return 1
        length=$(wc -c < "$CURRENT_JOURNAL" 2>/dev/null) || return 1
        case "$length" in ''|*[!0-9]*) return 1 ;; esac
        [ "$length" -le 12300 ] || return 1
        if [ "$length" -gt 0 ] && ! grep -q ' event=end ' "$CURRENT_JOURNAL"; then journal_archive || return 1; fi
    fi
    journal_boot=$(read_boot_id) || return 1
    case "$journal_boot" in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
    [ "${#journal_boot}" -le 64 ] || return 1
    scratch=$(mktemp "$APP/.journal.XXXXXX" 2>/dev/null) || return 1
    if ! stage_secure "$scratch" || ! mv -f "$scratch" "$CURRENT_JOURNAL" 2>/dev/null; then
        rm -f "$scratch" 2>/dev/null || :
        return 1
    fi
    journal_started=$(uptime_seconds)
    WRITE_JOURNAL=1
    journal_event begin "boot_id=$journal_boot started=$journal_started mode=$MODE"
}
journal_end() {
    [ "$WRITE_JOURNAL" = 1 ] || return 0
    journal_now=$(uptime_seconds)
    elapsed=$((journal_now - journal_started))
    journal_event end "result=$1 rc=$2 reason=$3 duration_s=$elapsed"
    case "$1" in
        HEALTHY|POSTCHECK_OK|MISSING_TOKEN|RECOVERY_PENDING_S05) ;;
        *) journal_archive || : ;;
    esac
    WRITE_JOURNAL=0
}
config_dir_secure() {
    directory "$CONFIG_DIR" && expc_expect_stat "$CONFIG_DIR" 'directory:700:0:0:*:*'
}
stage_secure() {
    regular "$1" && expc_expect_stat "$1" 'file:600:0:0:1:*'
}
recovery_armed() {
    stage_secure "$ARMED" && [ "$(cat "$ARMED" 2>/dev/null)" = 'EXPC-RCI-RECOVERY-1.5' ]
}
hash_file() {
    result=$(sha256sum "$1" 2>/dev/null) || return 1
    printf '%s\n' "${result%% *}"
}
read_boot_id() {
        cat /proc/sys/kernel/random/boot_id 2>/dev/null
}
load_status() {
    saved=NOT_RUN
    if regular "$STATUS"; then
        boot_ref=$(read_boot_id) || { saved=UNKNOWN; return 1; }
        status_record=$(cat "$STATUS" 2>/dev/null) || { saved=UNKNOWN; return 1; }
        case "$status_record" in
            "$boot_ref:"*) saved=${status_record#*:} ;;
            *:*) return 0 ;;
            *) saved=UNKNOWN; return 1 ;;
        esac
        case "$saved" in
            HEALTHY|RECOVERY_PENDING_S05|MISSING_TOKEN|CHECK_FAILED|POSTCHECK_OK|POSTCHECK_RULES_UNPROVEN|POSTCHECK_FAILED|POSTCHECK_TIMEOUT|ATTEMPT_USED|RECOVERY_FAILED) ;;
            *) saved=UNKNOWN; return 1 ;;
        esac
    fi
    return 0
}
status_write() {
    case "$1" in HEALTHY|RECOVERY_PENDING_S05|MISSING_TOKEN|CHECK_FAILED|POSTCHECK_OK|POSTCHECK_RULES_UNPROVEN|POSTCHECK_FAILED|POSTCHECK_TIMEOUT|ATTEMPT_USED|RECOVERY_FAILED) ;; *) return 1 ;; esac
    directory "$APP" || return 1
    boot_ref=$(read_boot_id) || return 1
    tmp=$(mktemp "$APP/.status.XXXXXX" 2>/dev/null) || return 1
    printf '%s:%s\n' "$boot_ref" "$1" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
        chown 0:0 "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
        chmod 600 "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$STATUS" 2>/dev/null || { rm -f "$tmp"; return 1; }
}
# EXIT and signal traps call this function indirectly.
# shellcheck disable=SC2329
cleanup() {
    rc=$?
    trap - EXIT HUP INT TERM
    if [ "$WRITE_JOURNAL" = 1 ]; then
        if [ "$WRITE_STATUS" = 1 ]; then status_write RECOVERY_FAILED || :; fi
        journal_end RECOVERY_FAILED "$rc" INTERRUPTED
    fi
    [ -z "$CONFIG_TMP" ] || rm -f "$CONFIG_TMP" 2>/dev/null || :
    [ "$LOCKED" = 0 ] || rmdir "$LOCK" 2>/dev/null || :
    [ "$POST_LOCKED" = 0 ] || rmdir "$RUNTIME/post-lock" 2>/dev/null || :
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 32' HUP INT TERM

if [ "$MODE" = --journal ]; then
    expc_expect_stat "$APP" 'directory:700:0:0:*:*' || exit 23
    for journal in "$APP/last-recovery.log" "$APP/last-failure.log"; do
        stage_secure "$journal" || continue
        size=$(wc -c < "$journal" 2>/dev/null) || continue
        case "$size" in ''|*[!0-9]*) continue ;; esac
        [ "$size" -le 12300 ] || continue
        printf 'EXPC-RCI [JOURNAL] %s\n' "${journal##*/}"
        cat "$journal"
    done
    exit 0
fi
if [ "$MODE" = --status ]; then
    load_status || { say STATUS UNKNOWN; exit 23; }
    say STATUS "$saved"
    exit 0
fi

case "$MODE" in --recover|--boot-recover)
    directory "$APP" || recovery_failure 20 APP_UNSAFE 'Каталог пакета недоступен.'
    if [ ! -e "$RUNTIME" ] && [ ! -L "$RUNTIME" ]; then
        mkdir "$RUNTIME" 2>/dev/null || recovery_failure 20 RUNTIME_CREATE_FAILED 'Временный runtime недоступен.'
        chown 0:0 "$RUNTIME" 2>/dev/null || recovery_failure 20 RUNTIME_OWNER_FAILED 'Не удалось защитить временный runtime.'
        chmod 700 "$RUNTIME" || recovery_failure 20 RUNTIME_MODE_FAILED 'Не удалось защитить временный runtime.'
    fi
    expc_expect_stat "$RUNTIME" 'directory:700:0:0:*:*' || recovery_failure 20 RUNTIME_UNSAFE 'Временный runtime небезопасен.'
    mkdir "$LOCK" 2>/dev/null || recovery_failure 24 RECOVERY_LOCK_BUSY 'Другая проверка уже выполняется.'
    LOCKED=1
    if [ "$MODE" = --boot-recover ]; then
        mkdir "$RUNTIME/boot-worker" 2>/dev/null || exit 24
    fi
    WRITE_STATUS=1
    journal_open || recovery_failure 23 JOURNAL_UNAVAILABLE 'Не удалось открыть защищённый журнал восстановления.'
    ;;
esac

deps='awk grep jq sha256sum stat mktemp mv chmod mkdir rmdir rm sleep wc'
    deps="$deps curl chown pidof cat"
missing=no
tool_exists() {
        case "$1" in chmod|stat|mv) (unset -f "$1"; command -v "$1") >/dev/null 2>&1; return "$?" ;; esac
    command -v "$1" >/dev/null 2>&1
}
for dependency in $deps; do
    if tool_exists "$dependency"; then
        debug command "name=$dependency status=present"
    else
        debug command "name=$dependency status=missing"
        missing=yes
    fi
done
if [ "$missing" = yes ]; then
    REASON=REQUIRED_COMMAND_MISSING
    check_failure 20 'Не найдена необходимая системная утилита.'
fi

# BEGIN WATCHDOG WIRING
case "$0" in */*) runner=${0%/*}/bounded-run.sh ;; *) runner=./bounded-run.sh ;; esac
watchdog_available() { [ -x "$runner" ]; }
run_limited() { "$runner" "$@"; }
# END WATCHDOG WIRING

    for prerequisite in ndmc watchdog proc_stat; do
        if case "$prerequisite" in
                ndmc) [ -x /bin/ndmc ] ;;
                watchdog) watchdog_available ;;
                proc_stat) [ -r /proc/self/stat ] ;;
            esac
        then
            debug prerequisite "name=$prerequisite status=present"
        else
            debug prerequisite "name=$prerequisite status=missing"
            missing=yes
        fi
    done
    if [ "$missing" = yes ]; then
        REASON=NDMC_OR_WATCHDOG_PREREQUISITE_MISSING
        check_failure 20 'Недоступен NDMS CLI или локальный ограничитель времени.'
    fi
    if [ "$DEBUG" -eq 1 ]; then
        run_limited 2 0 /bin/sh -c 'exit 37' >/dev/null 2>&1
        fast_rc=$?
        run_limited 1 0 /bin/sh -c 'exec sleep 3' >/dev/null 2>&1
        deadline_rc=$?
        debug watchdog "fast_rc=$fast_rc deadline_rc=$deadline_rc expected=37,124"
        if [ "$fast_rc" -ne 37 ] || [ "$deadline_rc" -ne 124 ]; then
            REASON=WATCHDOG_SELF_TEST_FAILED
            finish 20 CHECK_FAILED 'Локальный ограничитель времени не прошёл самопроверку.'
        fi
    fi
if ! directory "$CONFIG_DIR" || ! regular "$CONFIG" || ! regular "$S05"; then
    if directory "$CONFIG_DIR"; then debug path 'name=xkeen_dir status=ok'; else debug path 'name=xkeen_dir status=missing_or_unsafe'; fi
    if regular "$CONFIG"; then debug path 'name=xkeen_json status=ok'; else debug path 'name=xkeen_json status=missing_or_unsafe'; fi
    if regular "$S05"; then debug path 'name=s05xkeen status=ok'; else debug path 'name=s05xkeen status=missing_or_unsafe'; fi
    REASON=XKEEN_PATH_MISSING_OR_UNSAFE
    check_failure 20 'Файлы XKeen или Entware init недоступны.'
fi
debug path 'xkeen_dir=ok xkeen_json=ok s05xkeen=ok'
if ! expc_expect_stat "$CONFIG_DIR" 'directory:*'; then
    REASON=STAT_TERSE_UNSUPPORTED
    debug metadata "path=$CONFIG_DIR expected=directory-mode-uid-gid-links-device actual=$expc_actual"
    check_failure 20 'stat -t не вернул совместимые метаданные каталога XKeen.'
fi
debug metadata 'stat_t=verified'

ndmc_execute() {
        run_limited "$2" 0 /bin/ndmc -c "$1"
}
ndmc_capture() {
    if [ "$1" = 'show version' ]; then query=version; else query=generate; fi
    ndmc_execute "$1" "$2" 2>/dev/null
    ndmc_rc=$?
    journal_event ndmc "query=$query rc=$ndmc_rc budget_s=$2"
    debug ndmc "query=$query rc=$ndmc_rc budget_s=$2"
    return "$ndmc_rc"
}
probe_result() {
    # Read one literal HTTP header from stdin, without interpreting curl config syntax.
    response=$(
        if [ -n "$1" ]; then printf 'X-NDMA-TKN: %s\n' "$1"; fi |
            curl -q --header @- --noproxy '*' --silent --connect-timeout 1 --max-time 1 \
            --dump-header - --output /dev/null --write-out '\nEXPC_HTTP=%{http_code}\n' http://127.0.0.1:79/rci/show/version
    )
    curl_rc=$?
    outcome=$(printf '%s\n' "$response" | awk '
        BEGIN { code="000"; detail="none" }
        /^HTTP\// { detail="none" }
        tolower($0) ~ /^x-detail:/ {
            raw=tolower($0); sub(/^x-detail:[ \t]*/, "", raw)
            if (raw ~ /^0x[0-9a-f][0-9a-f][0-9a-f][0-9a-f]([, \t\r]|$)/) next_detail=substr(raw,1,6)
            else next_detail="other"
            if (detail != "none" && detail != next_detail) detail="conflict"
            else detail=next_detail
        }
        /^EXPC_HTTP=[1-5][0-9][0-9]$/ {code=substr($0,11)}
        END { print code ":" detail }')
    unset response
    [ "$curl_rc" -eq 0 ] || outcome=000:none
    code=${outcome%%:*}
    detail=${outcome#*:}
    if [ -z "$1" ]; then probe_kind=anonymous; else probe_kind=${2:-configured}; fi
    debug http "request=$probe_kind curl_rc=$curl_rc code=$code"
    journal_event http "request=$probe_kind curl_rc=$curl_rc code=$code detail=$detail seq=${registry_seq:-0}"
    # A foreign denial or contradictory success can signal unavailable RCI,
    # but does not establish that generating a token would help.
    case "$code:$detail" in
        401:none|403:none|401:0x2312|403:0x2312|401:0x1218|403:0x1218) ;;
        401:*|403:*|200:0x2312|200:0x1218|200:conflict) code=000 ;;
    esac
    printf '%s:%s\n' "$code" "$detail"
}
probe() {
    result=$(probe_result "$@")
    printf '%s\n' "${result%%:*}"
}

registry_event() {
    journal_event registry "seq=$registry_seq state=$1 rc=$query_rc stdout=$stdout_bytes stderr=$stderr_bytes lines=$line_count headers=$header_count rows=${registry_rows:-0} ansi=$has_ansi rmm=${rmm_total:-0} xkeen=${label_total:-0} basis=$2"
    debug registry "state=$1 rc=$query_rc stdout=$stdout_bytes stderr=$stderr_bytes lines=$line_count headers=$header_count rows=${registry_rows:-0} ansi=$has_ansi basis=$2"
}
read_registry() {
    registry_seq=$((${registry_seq:-0} + 1))
    # The command's output stays in shell memory. The inner fd sends only stderr
    # to the byte counter; the result footer preserves trailing stdout newlines.
    packet=$( {
        {
            ndmc_execute 'show authentication token' 1 2>&1 >&3
            printf '\n%s\n' "$?" >&3
        } | wc -c
    } 3>&1 )
    nl='
'
    stderr_bytes=${packet##*"$nl"}
    packet=${packet%"$nl"*}
    query_rc=${packet##*"$nl"}
    raw=${packet%"$nl"*}
    unset packet
    registry_rows=0
    rmm_total=0
    label_total=0
    stdout_bytes=${#raw}
    # shellcheck disable=SC2046
    set -- $(printf '%s' "$raw" | awk '
        {
            if ($0 ~ /\033\[[0-?]*[ -\/]*[@-~]/) ansi=1
            gsub(/\033\[[0-?]*[ -\/]*[@-~]/, "")
            if (tolower($0) ~ /^[[:space:]]*token[[:space:]]*:/) head++
        }
        END {print NR+0, head+0, ansi ? "yes" : "no"}')
    line_count=$1 header_count=$2 has_ansi=$3
    case "$query_rc:$stderr_bytes" in :*|*:|*[!0-9:]*)
        query_rc=255 stderr_bytes=0 ;;
    esac
    debug ndmc "query=registry rc=$query_rc budget_s=1"
    if [ "$query_rc" -ne 0 ]; then
        REASON=REGISTRY_NOT_READY
        REGISTRY_STATE=REGISTRY_NOT_READY
        registry_event "$REGISTRY_STATE" command_not_confirmed
        unset raw
        return 1
    fi
    # A structured, explicit empty token array differs from blank CLI output.
    explicit_empty=no
    if [ "$stderr_bytes" -eq 0 ]; then
        if printf '%s' "$raw" | awk '
            { data=data $0 "\n" }
            END { exit !(data ~ /^[[:space:]]*\{[[:space:]]*"token"[[:space:]]*:[[:space:]]*\[[[:space:]]*\][[:space:]]*\}[[:space:]]*$/) }'; then
            explicit_empty=yes
        fi
    fi
    summary=$({
        printf '%s\n' "${token:-}"
        printf '%s\n' "$raw" | awk '
            {
                gsub(/\r/, "")
                gsub(/\033\[[0-?]*[ -\/]*[@-~]/, "")
                sub(/^[ \t]+/, "")
                sub(/[ \t]+$/, "")
                if ($0 == "") next
                if (!match($0, /^[A-Za-z][A-Za-z0-9_-]*[ \t]*:/)) { print "!"; next }
                stop = RLENGTH
                key = substr($0, 1, stop - 1)
                value = substr($0, stop + 1)
                sub(/[ \t]+$/, "", key)
                sub(/^[ \t]+/, "", value)
                print tolower(key) ":" value
            }'
    } | jq -Rrs --arg empty "$explicit_empty" '
        def norm: (. // "")|ascii_downcase;
        def user_label: .["user-data"]|norm;
        def member: (.local|norm)=="yes" and (.user|norm)=="admin" and (.service|norm)=="core::security::authenticator" and (.expires|norm)=="never" and user_label=="xkeen";
        def rmm_service: (.service|norm)=="rmm.netcraze.ru";
        def rmm: rmm_service and (.local|norm)=="no" and (.user|norm)=="admin" and (.expires|norm)=="never";
        def endrow: if .row==null then . else .rows += [.row] | .row=null end;
        def frag:
          (.["truncated-value"] // "" | split("\u2026") | join("...") | split("...")) as $f |
          if ($f|length)==2 and ($f|all(.[]; length>0)) then $f else [] end;
        def fragment_ok: (frag|length)==2;
        def edge_match($t):
          frag as $f | if ($f|length)!=2 or $t=="" then false
          else ($t|startswith($f[0]) and endswith($f[1])) end;
        def decimal($max): length>0 and length<=$max and (explode|all(.[]; .>=48 and .<=57));
        def age: (.["last-access"]|norm) as $a | if $a=="never" or ($a|decimal(9)) then $a else "unknown" end;
        def digestible: map([.id,user_label,(.service|norm),(.local|norm),(.user|norm),(.expires|norm),frag])|tojson;
        def field_status(test_field): if length==0 then "unknown" elif all(.[];test_field) then "ok" else "invalid_or_missing" end;
        split("\n") as $lines | $lines[0] as $configured |
        reduce $lines[1:][] as $line
          ({rows:[],row:null,grammar:"ok"};
           if $line=="" then .
           elif $empty=="yes" then .
           elif $line=="token:" then endrow | .row={}
           elif $line|startswith("token:") then .grammar="token_header_has_value"
           elif .row!=null and ($line|contains(":")) then
             ($line|index(":")) as $sep | ($line[:$sep]) as $key |
             if (["id","fingerprint","truncated-value","service","local","user","user-data","expires","last-access"]|index($key))==null then .
             elif (.row|has($key)) then .grammar="duplicate_field"
             else .row[$key]=$line[$sep+1:] end
           else .grammar="unrecognized_line" end) | endrow |
        (if $empty=="yes" then "empty"
         elif .grammar!="ok" then .grammar
         elif (.rows|length)==0 then "blank"
         elif (.rows|length)>64 then "row_count"
         elif ((.rows|map(.id)|length) != (.rows|map(.id)|unique|length)) then "duplicate_id"
         elif (all(.rows[]; .id|type=="string" and decimal(8))|not) then "id_format"
         elif (all(.rows[]; (.local|norm) as $l | ($l=="yes" or $l=="no") and
             all(.service,.user,.expires; type=="string" and length>0))|not) then "incomplete_row"
         else "ok" end) as $shape |
        $shape, (.rows|length), (if (.rows|length)>0 and all(.rows[]; (.fingerprint // "")!="") then "present" else "missing_in_some_rows" end),
        (.rows|field_status(fragment_ok)),
        (if $shape=="ok" or $shape=="empty" then (.rows|sort_by(.id)) as $all |
          ($all|map(select(member))) as $own |
          ($all|map(select(user_label=="xkeen"))|length),
          ($own|length), ($all|map(select(rmm))|length),
          ($all|map(select(rmm_service))|length),
          (if ($own|length)!=1 then "unknown"
           elif ($own[0]|edge_match($configured)) then "match"
           elif ($own[0]|fragment_ok) then "mismatch" else "unknown" end),
          ($own[0]|age),
          ($all|map(select(user_label!="xkeen" and edge_match($configured)))|length),
          ($all|map(select(user_label!="xkeen" and (fragment_ok|not)))|length),
          ($all|map(select((.local|norm)!="no" and (has("user-data")|not)))|length),
          ($all|digestible), ($all|map(select(user_label!="xkeen"))|digestible)
         else empty end)
    ' 2>/dev/null) || {
        unset raw
        REASON=REGISTRY_PARSER_EXEC_FAILED
        REGISTRY_STATE=REGISTRY_PARSE_ERROR
        registry_event "$REGISTRY_STATE" parser_exit
        debug registry 'status=failed reason=REGISTRY_PARSER_EXEC_FAILED'
        return 1
    }
    unset raw
    {
        IFS= read -r registry_shape
        IFS= read -r registry_rows
        IFS= read -r fingerprint_format
        IFS= read -r fragment_format
        IFS= read -r label_total
        IFS= read -r own_total
        IFS= read -r rmm_total
        IFS= read -r rmm_service_total
        IFS= read -r fragment_match
        IFS= read -r last_access
        IFS= read -r other_matches
        IFS= read -r other_opaque
        IFS= read -r unknown_labels
        IFS= read -r stable
        IFS= read -r other_rows
    } <<EOF
$summary
EOF
    unset summary
    debug registry "shape=$registry_shape rows=$registry_rows fingerprint=$fingerprint_format truncated_value=$fragment_format"
    case "$registry_shape" in
        ok) REGISTRY_STATE=REGISTRY_READY ;;
        empty) REGISTRY_STATE=REGISTRY_EMPTY ;;
        blank)
            REASON=REGISTRY_NOT_READY
            REGISTRY_STATE=REGISTRY_NOT_READY
            registry_event "$REGISTRY_STATE" blank_output
            return 1 ;;
        *)
            REASON=REGISTRY_PARSE_ERROR
            REGISTRY_STATE=REGISTRY_PARSE_ERROR
            registry_event "$REGISTRY_STATE" "$registry_shape"
            return 1 ;;
    esac
    registry_event "$REGISTRY_STATE" "$registry_shape"
    debug identity "xkeen_label_count=$label_total xkeen_exact_count=$own_total rmm_exact_count=$rmm_total"
    [ -n "$stable" ] && [ -n "$other_rows" ]
}
# C0, DEL and C1 are control characters. Reject before decoding to a shell value.
token_filter='def safe_token: type=="string" and (explode | all(.[]; .>=32 and (. < 127 or . > 159)));'
validate_json() {
    if ! jq -es 'length==1 and (.[0]|type=="object" and (.xkeen|type)=="object" and
        ((.xkeen|has("rci_token")|not) or (.xkeen.rci_token|type=="string")))' "$1" >/dev/null 2>&1; then
        REASON=JSON_PARSE_OR_SCHEMA_REJECTED
        debug json 'schema=rejected token=not_validated'
        return 1
    fi
    if ! jq -e "$token_filter"' (.xkeen.rci_token // "") | safe_token' "$1" >/dev/null 2>&1; then
        REASON=TOKEN_CONTROL_OR_UNREADABLE
        debug token 'format=rejected reason=TOKEN_CONTROL_OR_UNREADABLE'
        return 1
    fi
    debug json 'schema=ok'
    if ! jq -e --stream -s 'map(if length==2 then .[0] else .[0][:-1] end)|group_by(.)|all(.[];length==1)' "$1" >/dev/null 2>&1; then
        REASON=JSON_STREAM_VALIDATION_REJECTED
        debug json 'stream_validation=rejected token=not_validated'
        return 1
    fi
    debug json 'stream_validation=ok'
}
read_config() {
    regular "$CONFIG" || { REASON=JSON_NOT_REGULAR; return 1; }
    config_hash=$(hash_file "$CONFIG") || { REASON=JSON_READ_FAILED; debug json 'read=failed'; return 1; }
    debug json 'read=ok'
    validate_json "$CONFIG" || return 1
    token=$(jq -r '.xkeen.rci_token // ""' "$CONFIG" 2>/dev/null) || { REASON=TOKEN_READ_FAILED; return 1; }
    if [ -n "$token" ]; then debug token 'presence=present format=ok'
    else debug token 'presence=absent_or_empty'
    fi
    [ "$(hash_file "$CONFIG")" = "$config_hash" ] || { REASON=JSON_CHANGED_OR_UNREADABLE; return 1; }
}
owner_link() {
    [ "$own_total:$label_total:$other_matches" = 1:1:0 ] || return 1
    case "$fragment_match" in
        match) return 0 ;;
        unknown) [ "$other_opaque" -eq 0 ] ;;
        *) return 1 ;;
    esac
}
rmm_consistent() {
    case "$rmm_total:$rmm_service_total" in 0:0|1:1) return 0 ;; *) return 1 ;; esac
}
absence_is_unambiguous() {
    [ "$label_total:$own_total:$unknown_labels" = 0:0:0 ] && rmm_consistent || return 1
    [ -z "$token" ] || [ "$other_matches:$other_opaque" = 0:0 ]
}
prove_auth() {
    owner_link || { REASON=TOKEN_OWNERSHIP_UNPROVEN; return 11; }
    age_before=$last_access
    rows_before=$stable
    proof_requires_age=yes
    case "$anonymous:$fragment_match" in 401:match|403:match) proof_requires_age=no ;; esac
    if [ "$fragment_match" = unknown ] && [ "$anonymous" = 200 ]; then
        # One fixed negative control for RCI profiles that allow a bare request.
        negative='!EXPC-RCI-INVALID!'
        [ "$1" != "$negative" ] || negative='!EXPC-RCI-INVALID-ALTERNATE!'
        case "$(probe "$negative" negative-control)" in
            401|403) ;;
            *) REASON=NO_INDEPENDENT_AUTH_EVIDENCE; return 12 ;;
        esac
    fi
    debug last_access "phase=initial value=$age_before"
    if [ "$proof_requires_age" = yes ]; then
        [ "$age_before" != unknown ] || { REASON=LAST_ACCESS_UNSUPPORTED; return 12; }
        if [ "$age_before" != never ] && [ "$age_before" -lt 2 ]; then
            debug last_access 'phase=refresh wait_s=2'
            sleep 2
        fi
        read_registry || return 21
        if [ "$stable" != "$rows_before" ] || ! owner_link; then
            REASON=REGISTRY_CHANGED_BEFORE_PROBE
            return 21
        fi
        if [ "$last_access" = unknown ]; then REASON=LAST_ACCESS_UNSUPPORTED; return 12; fi
        if [ "$age_before" = never ]; then
            [ "$last_access" = never ] || { REASON=CONCURRENT_ACCESS_BEFORE_PROBE; return 12; }
        elif [ "$last_access" = never ] || [ "$last_access" -lt "$age_before" ]; then
            REASON=CONCURRENT_ACCESS_BEFORE_PROBE
            return 12
        fi
        age_before=$last_access
        if [ "$age_before" != never ] && [ "$age_before" -lt 2 ]; then
            REASON=LAST_ACCESS_BASELINE_TOO_RECENT
            return 12
        fi
    fi
    debug last_access "phase=before_configured value=$age_before"
    auth_code=$(probe "$1")
    case "$auth_code" in
        401|403) REASON=CONFIGURED_HTTP_REJECTED; debug last_access 'phase=after_configured status=skipped'; return 11 ;;
        200) ;;
        *) REASON=CONFIGURED_HTTP_UNEXPECTED; debug last_access 'phase=after_configured status=skipped'; return 20 ;;
    esac
    read_registry || return 21
    if [ "$stable" != "$rows_before" ] || ! owner_link; then
        REASON=REGISTRY_CHANGED_AFTER_PROBE
        debug last_access 'phase=after_configured status=unattributable'
        return 21
    fi
    debug last_access "phase=after_configured value=$last_access"
    if [ "$proof_requires_age" = no ]; then REASON=HTTP_AUTH_CONFIRMED; return 0; fi
    case "$last_access" in 0|1) ;; *) REASON=LAST_ACCESS_NOT_UPDATED; return 12 ;; esac
    if [ "$age_before" = never ] || [ "$age_before" -ge 2 ]; then
        REASON=REGISTRY_AND_RCI_CONFIRMED
        return 0
    fi
    REASON=LAST_ACCESS_BASELINE_TOO_RECENT
    return 12
}
debug_release() {
    [ "$DEBUG" -eq 1 ] || return 0
    safe_release=$(printf '%s\n' "$1" | awk '
        /^[[:space:]]*release:/ {
          sub(/^[[:space:]]*release:[[:space:]]*/,""); sub(/[[:space:]]+$/,"")
          if (length($0)<=24 && $0 ~ /^[0-9]+\.[0-9]+(\.[A-Za-z0-9]+)+(-[0-9]+)?$/) print $0
          exit
        }' 2>/dev/null)
    debug ndms "release=${safe_release:-unavailable_or_unrecognized} profile=$2"
}
ready() {
    ready_count=0
    version_ok=0
    polls=3
    [ "$MODE" != --boot-recover ] || polls=1
    REGISTRY_STATE=REGISTRY_NOT_READY
    while [ "$ready_count" -lt "$polls" ]; do
        ready_count=$((ready_count + 1))
        if [ "$version_ok" -eq 0 ]; then
            version=$(ndmc_capture 'show version' 1)
            version_rc=$?
            REASON=VERSION_NDMC_FAILED
            if [ "$version_rc" -eq 0 ]; then
                REASON=NDMS_RELEASE_MISSING
                if printf '%s\n' "$version" | grep -Eq '^[[:space:]]*release:[[:space:]]*5[.]0?2[.]'; then
                    version_ok=1
                    journal_event ready 'ndms=ready profile=supported'
                    debug_release "$version" accepted
                elif [ -n "$version" ]; then
                    REASON=NDMS_RELEASE_UNSUPPORTED
                    journal_event ready 'ndms=present profile=unsupported'
                    debug_release "$version" rejected
                    return 1
                fi
            fi
            if [ "$version_ok" -eq 0 ]; then
                journal_event ready "state=NDMS_UNAVAILABLE rc=$version_rc"
                debug_release '' unavailable
            fi
        fi
        if [ "$version_ok" -eq 1 ] && read_registry; then return 0; fi
        [ "$ready_count" -ge "$polls" ] || sleep 1
    done
    return 1
}

# One credential probe for each stable config/RCI profile while the registry is
# uncertain. Definite denials are cached to avoid repeated invalid-token traffic.
probe_existing() {
    OLD_AUTH=TOKEN_AUTH_UNPROVEN
    [ -n "$token" ] || return 0
    key="$config_hash:$anonymous"
    if [ "${auth_key:-}" != "$key" ] || [ "${configured_result%%:*}" = 000 ]; then
        configured_result=$(probe_result "$token")
        auth_key=$key
    fi
    case "$anonymous:$configured_result" in
        401:200:*|403:200:*) OLD_AUTH=TOKEN_PRESENT ;;
        200:*|401:*|403:*)
            case "$configured_result" in
                401:0x2312|403:0x2312|401:0x1218|403:0x1218) OLD_AUTH=TOKEN_REJECTED ;;
            esac ;;
    esac
    journal_event state "state=$OLD_AUTH evidence=independent_http"
}

absence_permission() {
    absence_is_unambiguous || return 1
    case "$anonymous" in 200|401|403) ;; *) return 1 ;; esac
    if [ "$REGISTRY_STATE" = REGISTRY_EMPTY ] || [ "$rmm_total" -eq 0 ]; then
        [ "$OLD_AUTH" = TOKEN_REJECTED ] || return 1
    elif [ -n "$token" ]; then
        case "$anonymous:${configured_result%%:*}" in
            200:200|*:401|*:403) ;;
            *) return 1 ;;
        esac
    fi
    [ "$OLD_AUTH" != TOKEN_PRESENT ]
}

configured_result=000:none
classify() {
    REASON=
    HTTP_ONLY=no
    read_config || { CLASS=CONFIG_INVALID; return 22; }
    ready
    readiness_rc=$?
    observe_reason=$REASON
    anonymous=$(probe '')
    [ "$observe_reason" != NDMS_RELEASE_UNSUPPORTED ] ||
        { CLASS=NDMS_UNAVAILABLE; return 20; }
    if [ "$readiness_rc" -ne 0 ]; then
        probe_existing
        REASON=$observe_reason
        if [ "$OLD_AUTH" = TOKEN_PRESENT ]; then
            HTTP_ONLY=yes
            CLASS=HEALTHY
            REASON=DIFFERENTIAL_HTTP_CONFIRMED
            return 0
        fi
        if [ "$version_ok" -eq 1 ]; then CLASS=$REGISTRY_STATE; else CLASS=NDMS_UNAVAILABLE; fi
        return 20
    fi
    case "$anonymous" in 200|401|403) ;; *)
        CLASS=NDMS_UNAVAILABLE; REASON=ANONYMOUS_HTTP_UNEXPECTED; return 20 ;;
    esac
    rmm_consistent || { CLASS=REGISTRY_AMBIGUOUS; REASON=RMM_PROFILE_AMBIGUOUS; return 21; }
    if [ "$label_total" -eq 0 ]; then
        probe_existing
        if ! absence_permission; then
            CLASS=REGISTRY_AMBIGUOUS
            if [ "$REGISTRY_STATE" = REGISTRY_EMPTY ] || [ "$rmm_total" -eq 0 ]; then
                REASON=REGISTRY_ABSENCE_UNCORROBORATED
            elif ! absence_is_unambiguous; then
                REASON=XKEEN_ABSENCE_UNPROVEN
            else
                REASON=OLD_TOKEN_NOT_EXPLICITLY_REJECTED
            fi
            return 21
        fi
        CLASS=MISSING_TOKEN
        REASON=XKEEN_LABEL_ABSENT
        config_hash_before=$config_hash
        baseline_other_rows=$other_rows
        baseline_registry_state=$REGISTRY_STATE
        journal_event state "state=TOKEN_MISSING registry=$REGISTRY_STATE rmm=$rmm_total"
        return 10
    fi
    [ "$label_total" -eq 1 ] && [ "$own_total" -eq 1 ] || { CLASS=REGISTRY_AMBIGUOUS; REASON=XKEEN_LABEL_OR_FIELDS_AMBIGUOUS; return 21; }
    [ -n "$token" ] || { CLASS=CONFIG_TOKEN_MISSING; REASON=CONFIG_TOKEN_ABSENT; return 11; }
    if ! owner_link; then
        debug match "token_fragment=$fragment_match conflicting_rows=$other_matches"
        CLASS=TOKEN_MISMATCH; REASON=TOKEN_OWNERSHIP_UNPROVEN
        return 11
    fi
    debug match "token_fragment=$fragment_match"
    prove_auth "$token"
    auth_rc=$?
    case "$auth_rc" in
        0) journal_event state 'state=TOKEN_PRESENT evidence=registry_and_http'; CLASS=HEALTHY; return 0 ;;
        11) journal_event state "state=TOKEN_REJECTED basis=$REASON"; CLASS=TOKEN_REJECTED; return 11 ;;
        12) journal_event state "state=TOKEN_AUTH_UNPROVEN basis=$REASON"; CLASS=TOKEN_AUTH_UNPROVEN; return 12 ;;
        20) CLASS=NDMS_UNAVAILABLE; return 20 ;;
        *) CLASS=REGISTRY_CHANGED; return 21 ;;
    esac
}

if [ "$MODE" = --check ] || [ "$MODE" = --debug-check ] || [ "$MODE" = --dry-run ]; then
    classify
    rc=$?
    case "$CLASS" in
        HEALTHY) finish 0 HEALTHY 'Токен подтверждён; конфигурация, службы и реестр не изменялись.' ;;
        MISSING_TOKEN)
            if [ "$MODE" = --dry-run ]; then
                finish 10 DRY_RUN 'Отсутствие подтверждено; имитация завершена без генерации и записи.'
            fi
            finish 10 MISSING_TOKEN 'Валидная запись XKeen отсутствует; проверка ничего не меняла.'
            ;;
        *) finish "$rc" CHECK_FAILED 'Не удалось безопасно подтвердить состояние RCI; восстановление не выполнялось.' ;;
    esac
fi
# END OBSERVATION ENTRY POINT

parse_generated() {
    printf '%s\n' "$1" | awk '
        { sub(/\r$/, ""); gsub(/\033\[[0-?]*[ -\/]*[@-~]/, ""); line = $0 }
        tolower(line) ~ /^[ \t]*value:/ {
            heads++
            sub(/^[ \t]*[Vv][Aa][Ll][Uu][Ee]:[ \t]*/, "", line)
            if (line == "") waiting = 1
            else { value = line; waiting = 0 }
            next
        }
        line ~ /^[ \t]*$/ { if (value != "") closed=1; next }
        waiting {
            sub(/^[ \t]+/, "", line)
            value = line
            waiting = 0
            next
        }
        value != "" && line ~ /^[ \t]*[A-Za-z][A-Za-z0-9_-]*:/ { closed=1; next }
        value != "" && !closed {
            if (line ~ /^[ \t]+[A-Za-z0-9_+\/=-]+[ \t]*$/ && value ~ /^[A-Za-z0-9_+\/=-]+$/) {
                sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line); value=value line
            } else invalid=1
        }
        END { if (heads == 1 && !waiting && !invalid) printf "%s", value }
    ' 2>/dev/null | jq -Rers "$token_filter"' select(length>0 and safe_token)' 2>/dev/null
}
config_without_token_hash() {
    jq -Sc 'del(.xkeen.rci_token)' "$1" 2>/dev/null | sha256sum 2>/dev/null | awk '{print $1}'
}
cleanup_stale_config_stages() {
    for stale in "$CONFIG_DIR"/.xkeen.json.expc-rci.*; do
        [ -e "$stale" ] || [ -L "$stale" ] || continue
        case "${stale#"$CONFIG_DIR/.xkeen.json.expc-rci."}" in
            [A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9]) ;;
            *) return 1 ;;
        esac
        stage_secure "$stale" || return 1
        rm -f "$stale" 2>/dev/null || return 1
    done
}
prepare_config_stage() {
    config_dir_secure && stage_secure "$CONFIG" || return 1
    [ "$(hash_file "$CONFIG")" = "$config_hash_before" ] || return 1
    CONFIG_TMP=$(mktemp "$CONFIG_DIR/.xkeen.json.expc-rci.XXXXXX" 2>/dev/null) || return 1
    stage_secure "$CONFIG_TMP" || return 1
    stage_dev=${expc_actual##*:}
    stage_secure "$CONFIG" && [ "$stage_dev" = "${expc_actual##*:}" ] || return 1
}
publish_config() {
    [ -n "$CONFIG_TMP" ] && stage_secure "$CONFIG_TMP" || return 1
    [ "$(hash_file "$CONFIG")" = "$config_hash_before" ] || return 1
    {
        printf '%s\n' "$token"
        cat "$CONFIG"
    } | jq -Rers "$token_filter"'
        index("\n") as $sep | .[:$sep] as $tok | (.[$sep+1:] | fromjson) as $cfg |
        if (($cfg|type)=="object" and ($cfg.xkeen|type)=="object" and $tok!="" and ($tok|safe_token))
        then ($cfg|.xkeen.rci_token=$tok) else error("invalid") end
    ' > "$CONFIG_TMP" 2>/dev/null || return 1
    validate_json "$CONFIG_TMP" || return 1
    old_shape=$(config_without_token_hash "$CONFIG") || return 1
    new_shape=$(config_without_token_hash "$CONFIG_TMP") || return 1
    [ -n "$old_shape" ] && [ "$old_shape" = "$new_shape" ] || return 1
    tmp_hash=$(hash_file "$CONFIG_TMP") || return 1
    config_dir_secure && stage_secure "$CONFIG_TMP" || return 1
    stage_dev=${expc_actual##*:}
    stage_secure "$CONFIG" && [ "$stage_dev" = "${expc_actual##*:}" ] || return 1
    [ "$(hash_file "$CONFIG")" = "$config_hash_before" ] || return 1
    mv -f "$CONFIG_TMP" "$CONFIG" 2>/dev/null || return 1
    CONFIG_TMP=
    [ "$(hash_file "$CONFIG")" = "$tmp_hash" ] && stage_secure "$CONFIG"
}
mark_attempt() {
    boot=$1
    case "$boot" in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
    [ "${#boot}" -le 64 ] || return 1
    if [ -e "$ATTEMPT" ] || [ -L "$ATTEMPT" ]; then
        stage_secure "$ATTEMPT" || return 1
        previous=$(cat "$ATTEMPT" 2>/dev/null) || return 1
        case "$previous" in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
        [ "${#previous}" -le 64 ] || return 1
        [ "$previous" != "$boot" ] || return 2
    fi
    tmp=$(mktemp "$RUNTIME/.attempt.XXXXXX" 2>/dev/null) || return 1
    if ! stage_secure "$tmp" || ! printf '%s\n' "$boot" > "$tmp" ||
       ! mv -f "$tmp" "$ATTEMPT" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null || :
        return 1
    fi
}
read_hook_token() {
    regular "$HOOK" || return 1
    awk -F"'" '/^rci_token=/{count++; if(NF==3 && $1=="rci_token=" && $3=="") value=$2}
        END {if(count==1 && value!="") print value; else exit 1}' "$HOOK" 2>/dev/null
}
check_network_rules() {
    command -v iptables >/dev/null 2>&1 || return 1
    for table in mangle nat; do
        rules=$(run_limited 2 0 iptables -t "$table" -S 2>/dev/null) || continue
        if printf '%s\n' "$rules" | grep -Eiq '^-A [^[:space:]]+ .*-(j|g) [[:alnum:]_-]*(xkeen|xray)[[:alnum:]_-]*([[:space:]]|$)'; then
            return 0
        fi
    done
    return 1
}
stock_alive() {
        pidof xray >/dev/null 2>&1
}
post_check() {
    tries=0
    proxy_state=stale
    xray_state=stopped
    while [ "$tries" -lt "$POST_LIMIT" ]; do
        tries=$((tries + 1))
        if read_config && [ -n "$token" ]; then
            hook_token=$(read_hook_token)
            if [ -n "$hook_token" ] && [ "$hook_token" = "$token" ]; then
                proxy_state=current
                if stock_alive; then xray_state=running; else xray_state=stopped; fi
                if [ "$xray_state" = running ] && read_registry && rmm_consistent && owner_link; then
                    anonymous=$(probe '')
                    if prove_auth "$token"; then
                        if check_network_rules; then journal_event post 'proxy=current xray=running rules=confirmed'; return 0; fi
                        journal_event post 'proxy=current xray=running rules=unproven'
                        return 2
                    fi
                fi
            fi
        fi
        sleep 1
    done
    journal_event post "proxy=$proxy_state xray=$xray_state result=timed_out"
    return 1
}
finish_postcheck() {
    post_check
    case "$?" in
        0) REASON=STOCK_VERIFIED; finish 0 POSTCHECK_OK 'Подтверждены штатный hook, Xray, авторизация и переход в сетевую цепочку.' ;;
        2) REASON=RULE_JUMP_UNPROVEN; finish 31 POSTCHECK_RULES_UNPROVEN 'Hook, Xray и авторизация подтверждены; сетевое правило не подтверждено.' ;;
    esac
    REASON=STOCK_VERIFICATION_TIMEOUT
    finish 30 POSTCHECK_TIMEOUT 'Проверка hook/Xray завершилась по тайм-ауту.'
}

run_stock_after_commit() {
    # S05z is called only after rc.unslung has invoked the stock S05 start.
    # A short grace allows an in-flight stock startup to refresh the hook.
    committed_token=$token
    committed_hash=$(hash_file "$CONFIG") || return 1
    for wait_s in 1 1 1; do
        hook_token=$(read_hook_token)
        if [ "$hook_token" = "$committed_token" ] && stock_alive; then
            journal_event stock 'action=none proxy=current xray=running'
            return 0
        fi
        sleep "$wait_s"
    done
    recovery_armed && [ "$(hash_file "$CONFIG")" = "$committed_hash" ] && regular "$S05" && [ -x "$S05" ] || return 1
    if stock_alive; then
        if [ "$(read_hook_token)" = "$committed_token" ]; then
            journal_event stock 'action=none proxy=current xray=running'
            return 0
        fi
        stock_action=restart
    else
        stock_action=start
    fi
    journal_event stock "action=$stock_action phase=begin"
        run_limited 36 1 "$S05" "$stock_action" >/dev/null 2>&1
    stock_rc=$?
    journal_event stock "action=$stock_action rc=$stock_rc"
    [ "$stock_rc" -ne 0 ] || journal_event state 'state=XKEEN_STARTED'
    return "$stock_rc"
}

if [ "$MODE" = --post-check ]; then
    load_status || exit 23
    case "$saved" in
        HEALTHY|RECOVERY_PENDING_S05) ;;
        *) exit 0 ;;
    esac
    WRITE_STATUS=1
    if [ ! -e "$RUNTIME" ] && [ ! -L "$RUNTIME" ]; then
        mkdir "$RUNTIME" 2>/dev/null || finish 20 POSTCHECK_FAILED 'Временный runtime недоступен.'
        chown 0:0 "$RUNTIME" 2>/dev/null || finish 20 POSTCHECK_FAILED 'Не удалось защитить временный runtime.'
        chmod 700 "$RUNTIME" 2>/dev/null || finish 20 POSTCHECK_FAILED 'Не удалось защитить временный runtime.'
    fi
    directory "$RUNTIME" || finish 20 POSTCHECK_FAILED 'Временный runtime имеет небезопасный тип.'
    expc_expect_stat "$RUNTIME" 'directory:700:0:0:*:*' ||
        finish 20 POSTCHECK_FAILED "path=$RUNTIME expected=directory:700:0:0 actual=$expc_actual"
    mkdir "$RUNTIME/post-lock" 2>/dev/null || finish 24 POSTCHECK_FAILED 'Post-check уже запущен.'
    POST_LOCKED=1
    finish_postcheck
fi

if ! config_dir_secure || ! stage_secure "$CONFIG"; then
    recovery_failure 23 CONFIG_METADATA 'Права каталога XKeen или xkeen.json отличаются от ожидаемых.'
fi
if recovery_armed; then
    cleanup_stale_config_stages || recovery_failure 23 STALE_STAGE_UNSAFE 'Обнаружен небезопасный staging-файл.'
fi

confirm_absence() {
    if [ "$MODE" = --boot-recover ]; then
        journal_event defer 'reason=CONFIRM_MISSING wait_s=2'
        sleep 2
    fi
    read_registry && [ "$REGISTRY_STATE" = "$baseline_registry_state" ] &&
        absence_permission && [ "$other_rows" = "$baseline_other_rows" ] &&
        [ "$(hash_file "$CONFIG")" = "$config_hash_before" ]
}

# The outer hook reserves two seconds to collect a terminate signal.
# A monotonic deadline leaves time to finish and persist the reason normally.
poll_wait=1
empty_since=0
boot_deadline=0
[ "$MODE" != --boot-recover ] || boot_deadline=$(($(uptime_seconds) + 176))
while :; do
    classify
    observed_rc=$?
    if [ "$CLASS:$REGISTRY_STATE" != MISSING_TOKEN:REGISTRY_EMPTY ]; then empty_since=0; fi
    case "$CLASS" in
        HEALTHY) break ;;
        MISSING_TOKEN)
            recovery_armed || finish 10 MISSING_TOKEN 'Запись XKeen отсутствует. Автоматический выпуск выключен.'
            if [ "$MODE:$REGISTRY_STATE" = --boot-recover:REGISTRY_EMPTY ]; then
                now=$(uptime_seconds)
                [ "$empty_since" -ne 0 ] || empty_since=$now
            else
                now=0
            fi
            if [ "$now" -ne 0 ] && [ "$((now - empty_since))" -lt 15 ]; then
                REASON=EXPLICIT_EMPTY_SETTLING
            else
                if confirm_absence; then break; fi
                REASON=BEFORE_GENERATE_CHANGED
            fi
            CLASS=REGISTRY_AMBIGUOUS
            observed_rc=21 ;;
    esac
    [ "$MODE" = --boot-recover ] || break
    case "$REASON" in
        VERSION_NDMC_FAILED|NDMS_RELEASE_MISSING|REGISTRY_NOT_READY|REGISTRY_PARSE_ERROR|REGISTRY_PARSER_EXEC_FAILED|ANONYMOUS_HTTP_UNEXPECTED|REGISTRY_ABSENCE_UNCORROBORATED|XKEEN_ABSENCE_UNPROVEN|OLD_TOKEN_NOT_EXPLICITLY_REJECTED|RMM_PROFILE_AMBIGUOUS|EXPLICIT_EMPTY_SETTLING|BEFORE_GENERATE_CHANGED|REGISTRY_CHANGED_BEFORE_PROBE|REGISTRY_CHANGED_AFTER_PROBE|LAST_ACCESS_BASELINE_TOO_RECENT|CONCURRENT_ACCESS_BEFORE_PROBE|LAST_ACCESS_NOT_UPDATED|CONFIGURED_HTTP_UNEXPECTED) ;;
        *) break ;;
    esac
    remaining=$((boot_deadline - $(uptime_seconds) - 4))
    if [ "$remaining" -le 0 ]; then
        journal_event defer "last=$REASON result=window_expired"
        recovery_failure "$observed_rc" RECOVERY_WINDOW_EXPIRED 'Истекло время ожидания NDMS и реестра.'
    fi
    actual_wait=$poll_wait
    [ "$actual_wait" -le "$remaining" ] || actual_wait=$remaining
    journal_event defer "reason=$REASON wait_s=$actual_wait"
    sleep "$actual_wait"
    [ "$poll_wait" -ge 10 ] || poll_wait=$((poll_wait * 2))
    [ "$poll_wait" -le 10 ] || poll_wait=10
done
case "$CLASS" in
    HEALTHY)
        if [ "$MODE" = --boot-recover ] && [ "$HTTP_ONLY" = no ]; then
            POST_LIMIT=5
            finish_postcheck
        fi
        finish 0 HEALTHY 'Токен подтверждён; запись конфигурации и запуск служб не требуются.'
        ;;
    MISSING_TOKEN) ;;
    *) recovery_failure "$observed_rc" "${REASON:-$CLASS}" 'Готовность или авторизация не подтверждены. Выпуск не выполнялся.' ;;
esac
old_other_rows=$baseline_other_rows
if [ "$MODE" = --boot-recover ] && [ "$((boot_deadline - $(uptime_seconds)))" -lt 16 ]; then
    recovery_failure 20 RECOVERY_WINDOW_EXPIRED 'Оставшегося времени недостаточно для безопасной записи токена.'
fi
prepare_config_stage || recovery_failure 23 CONFIG_STAGE_FAILED 'Не удалось подготовить атомарную замену.'
boot=$(read_boot_id) || recovery_failure 20 BOOT_ID_UNAVAILABLE 'Не удалось определить текущую загрузку.'
recovery_armed || finish 10 MISSING_TOKEN 'Выпуск выключен до начала операции.'
mark_attempt "$boot"
case "$?" in
    0) journal_event attempt 'reserved=yes' ;;
    2) REASON=ATTEMPT_ALREADY_RESERVED; finish 25 ATTEMPT_USED 'Попытка уже использована в этой загрузке.' ;;
    *) recovery_failure 23 ATTEMPT_MARKER_FAILED 'Не удалось безопасно зарезервировать попытку.' ;;
esac

generation=$(ndmc_capture 'authentication token generate XKeen' 6 generate)
generation_rc=$?
value_found=no
if printf '%s
' "$generation" | grep -iq '^[[:space:]]*value:'; then value_found=yes; fi
token=
if [ "$generation_rc" -eq 0 ]; then
    token=$(parse_generated "$generation") || token=
fi
unset generation
if [ -z "$token" ]; then
    journal_event generate "rc=$generation_rc value_field=$value_found parsed=no"
    for settle in 0 1 1; do
        [ "$settle" -eq 0 ] || sleep "$settle"
        if read_registry; then
            journal_event reconcile "xkeen=$label_total confirmed=$own_total rmm=$rmm_total"
        else
            journal_event reconcile 'registry=unconfirmed'
        fi
    done
    if [ "$generation_rc" -ne 0 ]; then
        recovery_failure 26 GENERATOR_EXIT_OR_TIMEOUT 'Генератор не подтвердил результат. Реестр перепроверен; повторного вызова не будет.'
    fi
    recovery_failure 26 GENERATOR_RESPONSE_REJECTED 'Ответ генератора не разобран. Реестр перепроверен; повторного вызова не будет.'
fi
journal_event generate "rc=0 value_field=$value_found parsed=yes"
journal_event state 'state=TOKEN_GENERATED'

confirmed=no
for settle in 0 1 2; do
    [ "$settle" -eq 0 ] || sleep "$settle"
    if read_registry && rmm_consistent &&
       [ "$other_rows" = "$old_other_rows" ] && owner_link; then confirmed=yes; break; fi
done
[ "$confirmed" = yes ] || recovery_failure 26 GENERATED_ROW_OR_RMM_UNPROVEN 'Новая запись и сохранность остальных записей не подтверждены.'
anonymous=$(probe '')
case "$anonymous" in 200|401|403) ;; *) recovery_failure 26 GENERATED_ANONYMOUS_UNEXPECTED 'Не подтверждён режим авторизации RCI.' ;; esac
if ! prove_auth "$token"; then
    journal_event new_auth "result=failed reason=$REASON"
    recovery_failure 26 "NEW_AUTH_${REASON:-UNPROVEN}" 'Авторизация нового токена не подтверждена.'
fi
journal_event new_auth "result=confirmed reason=$REASON"
if ! publish_config; then
    journal_event config 'result=failed'
    recovery_failure 23 CONFIG_ATOMIC_REPLACE_FAILED 'Атомарная запись xkeen.json не прошла проверку.'
fi
journal_event config 'result=committed'
journal_event state 'state=TOKEN_SAVED'
if [ "$MODE" = --boot-recover ]; then
    run_stock_after_commit || recovery_failure 26 STOCK_START_FAILED 'Токен записан. Штатный запуск XKeen не подтверждён.'
    POST_LIMIT=5
    finish_postcheck
fi
REASON=CONFIG_COMMITTED
finish 0 RECOVERY_PENDING_S05 'Токен записан. Требуется штатный запуск S05xkeen для обновления proxy.sh.'
