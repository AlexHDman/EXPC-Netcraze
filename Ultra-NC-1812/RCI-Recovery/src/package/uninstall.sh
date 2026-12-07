#!/bin/sh
set +x
HERE=$(CDPATH='' cd -P "$(dirname "$0")" 2>/dev/null && pwd -P) || exit 64
exec "$HERE/manager.sh" --uninstall
