#!/bin/sh
set +x
expc_event=startup
expc_reported=no
expc_reason=UNEXPECTED_SHELL_EXIT
expc_exit() {
    expc_rc=$?
    trap - EXIT
    if [ "$expc_reported" != yes ]; then
        printf 'EXPC-RCI DEBUG result state=CHECK_FAILED rc=%s reason=%s stage=%s\n' \
            "$expc_rc" "$expc_reason" "$expc_event" >&2
    fi
    printf 'EXPC-RCI EXIT rc=%s\n' "$expc_rc"
    exit "$expc_rc"
}
trap expc_exit EXIT
trap 'expc_reason=SIGNAL_HUP; exit 129' HUP
trap 'expc_reason=SIGNAL_INT; exit 130' INT
trap 'expc_reason=SIGNAL_TERM; exit 143' TERM
set -- --debug-check
# EXPC RCI Recovery 1.5. BusyBox /bin/sh; never enables xtrace.
set +x
umask 077
LC_ALL=C
export LC_ALL
PATH=/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH

MODE=${1:-}
[ "$MODE" = --debug-check ] || exit 64
[ "$#" -eq 1 ] || exit 64
DEBUG=0
[ "$MODE" != --debug-check ] || DEBUG=1
debug() {
    expc_event=$1
    [ "$1" != result ] || expc_reported=yes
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
INIT=$OPT/etc/init.d
S05=$INIT/S05xkeen

say() { printf 'EXPC-RCI [%s] %s\n' "$1" "$2"; }
finish() {
    rc=$1; state=$2; message=$3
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
journal_event() { :; }
journal_end() { :; }
hash_file() {
    result=$(sha256sum "$1" 2>/dev/null) || return 1
    printf '%s\n' "${result%% *}"
}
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

set +x

# Read the process start time as well as the PID. The final ") " terminates
# the comm field, even when the process name contains parentheses and spaces.
expc_process_identity() {
    IFS= read -r expc_stat < "/proc/$1/stat" || return 1
    case "$expc_stat" in *') '*) ;; *) return 1 ;; esac
    expc_pid=${expc_stat%% *}
    case $- in *f*) expc_restore_glob=no ;; *) expc_restore_glob=yes; set -f ;; esac
    # shellcheck disable=SC2086
    set -- ${expc_stat##*) }
    if [ "$expc_restore_glob" = yes ]; then set +f; fi
    [ "$#" -ge 20 ] || return 1
    expc_birth=${20}
    case "$expc_pid:$expc_birth" in :*|*:|*[!0-9:]*) return 1 ;; esac
}

# Also invoked from signal and exit traps.
# shellcheck disable=SC2329
expc_signal_owned() {
    [ -n "$2" ] &&
        expc_process_identity "$1" 2>/dev/null &&
        [ "$expc_pid:$expc_birth" = "$2" ] || return 1
    kill -s "$3" "$1" 2>/dev/null
}

# Invoked from signal traps.
# shellcheck disable=SC2329
expc_bounded_stop() {
    trap '' USR1 HUP INT TERM
    if [ "$grace" -gt 0 ] && expc_signal_owned "$worker" "$worker_key" TERM; then
        sleep "$grace"
    fi
    expc_signal_owned "$worker" "$worker_key" KILL || :
    exit "$1"
}

expc_bounded() (
    [ "$#" -ge 3 ] || exit 125
    limit=$1 grace=$2
    shift 2
    case "$limit" in ''|0|*[!0-9]*) exit 125 ;; esac
    case "$grace" in ''|*[!0-9]*) exit 125 ;; esac
    command -v sleep >/dev/null 2>&1 || exit 125
    expc_process_identity self 2>/dev/null || exit 125
    supervisor=$expc_pid supervisor_key=$expc_pid:$expc_birth
    worker='' worker_key='' timer='' timer_key=''
    trap 'expc_bounded_stop 124' USR1 || exit 125
    trap 'expc_bounded_stop 125' HUP INT TERM
    trap 'expc_signal_owned "$timer" "$timer_key" TERM || :' EXIT
    "$@" </dev/null &
    worker=$!
    if ! expc_process_identity "$worker" 2>/dev/null; then
        # Fast children may have exited before their stat could be read.
        kill -0 "$worker" 2>/dev/null && exit 125
        wait "$worker"
        exit "$?"
    fi
    worker_key=$expc_pid:$expc_birth
    (
        sleeper='' sleeper_key=''
        trap 'expc_signal_owned "$sleeper" "$sleeper_key" TERM || :; exit 0' TERM
        sleep "$limit" &
        sleeper=$!
        if expc_process_identity "$sleeper" 2>/dev/null; then sleeper_key=$expc_pid:$expc_birth; fi
        wait "$sleeper" || :
        if expc_process_identity "$supervisor" && [ "$expc_pid:$expc_birth" = "$supervisor_key" ]; then
            kill -s USR1 "$supervisor"
        fi
    ) </dev/null >/dev/null 2>&1 &
    timer=$!
    if expc_process_identity "$timer" 2>/dev/null; then timer_key=$expc_pid:$expc_birth; fi
    wait "$worker"
    exit "$?"
)


watchdog_available() { :; }
run_limited() { expc_bounded "$@"; }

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
json_rejection_detail() {
    shape=$(jq -rs '
        if length!=1 then "document_count"
        elif (.[0]|type)!="object" then "xkeen_object"
        elif (.[0].xkeen|type)!="object" then "xkeen_object"
        elif (.[0].xkeen|has("rci_token")|not) then "token_absent"
        elif (.[0].xkeen.rci_token|type)!="string" then "token_not_string"
        else "unknown_schema"
        end' "$1" 2>/dev/null) || shape=invalid_json
    case "$shape" in
        invalid_json) REASON=JSON_INVALID ;;
        document_count) REASON=JSON_DOCUMENT_COUNT ;;
        xkeen_object) REASON=XKEEN_OBJECT_MISSING ;;
        token_not_string) REASON=TOKEN_NOT_STRING ;;
        *) ;;
    esac
    debug json "schema=rejected detail=$REASON"
}

validate_json() {
    if ! jq -es 'length==1 and (.[0]|type=="object" and (.xkeen|type)=="object" and
        ((.xkeen|has("rci_token")|not) or (.xkeen.rci_token|type=="string")))' "$1" >/dev/null 2>&1; then
        REASON=JSON_PARSE_OR_SCHEMA_REJECTED
        json_rejection_detail "$1"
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
