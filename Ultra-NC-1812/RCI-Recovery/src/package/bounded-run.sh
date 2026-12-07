#!/bin/sh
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

# EXECUTABLE ENTRY POINT
expc_bounded "$@"
