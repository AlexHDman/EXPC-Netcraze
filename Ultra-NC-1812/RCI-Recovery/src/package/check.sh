#!/bin/sh
set +x
HERE=$(CDPATH='' cd -P "$(dirname "$0")" 2>/dev/null && pwd -P) || exit 64
case "$#:${1:-}" in
    0:) exec "$HERE/rci-recovery.sh" --check ;;
    1:--debug-check) exec "$HERE/rci-recovery.sh" --debug-check ;;
    *) exit 64 ;;
esac
