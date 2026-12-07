#!/bin/sh
# Executed as init in the network-isolated ARM64 test VM.
set -eu
export PATH=/opt/bin:/bin:/sbin:/usr/bin:/usr/sbin
mount -t proc proc /proc
mount -t devtmpfs devtmpfs /dev
exec </dev/null >/dev/console 2>&1
step=initialize
stop() {
    rc=$?
    printf 'VM RESULT rc=%s step=%s\n' "$rc" "$step"
    /bin/busybox poweroff -f
}
trap stop EXIT
umask 077
mkdir -p /run /tmp /opt/bin /opt/sbin/.xkeen /opt/etc/xkeen /opt/etc/init.d /opt/etc/ndm/netfilter.d
chmod 700 /opt/etc/xkeen
printf '%s\n' sample-existing-token > /run/fixture-token
printf '%s\n' '{"xkeen":{"rci_token":"sample-existing-token"},"preserve":42}' > /opt/etc/xkeen/xkeen.json
chmod 600 /opt/etc/xkeen/xkeen.json
for path in /opt/sbin/xkeen /opt/etc/init.d/S51dropbear; do
    printf '#!/bin/sh\nprintf started > /run/ssh-started\n' > "$path"
    chmod 700 "$path"
done
cat > /opt/etc/init.d/rc.unslung <<'EOF'
#!/bin/sh
for f in /opt/etc/init.d/S*; do [ ! -x "$f" ] || "$f" start; done
EOF
cat > /opt/etc/init.d/S05xkeen <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >> /run/stock-actions
value=$(jq -r .xkeen.rci_token /opt/etc/xkeen/xkeen.json)
printf "rci_token='%s'\n" "$value" > /opt/etc/ndm/netfilter.d/proxy.sh
chmod 700 /opt/etc/ndm/netfilter.d/proxy.sh
if [ -f /run/skip-stock-once ]; then rm /run/skip-stock-once; exit 0; fi
/opt/bin/xray &
EOF
cat > /opt/bin/xray <<'EOF'
#!/bin/sh
sleep 120
EOF
cat > /opt/bin/iptables <<'EOF'
#!/bin/sh
[ "$#" = 3 ] && [ "$1" = -t ] && [ "$3" = -S ] || exit 2
printf '%s\n' '-A PREROUTING -j xray_rules'
EOF
cat > /opt/bin/stat <<'EOF'
#!/bin/sh
case "$1" in -t|-L|-Lt|-tL) exec /bin/busybox stat "$@" ;; esac
printf 'BusyBox fixture: stat [-lt] FILE...\n' >&2
exit 1
EOF
cat > /opt/bin/jq <<'EOF'
#!/bin/sh
for argument do
    case "$argument" in *'test("'*|*'capture("'*|*'gsub("'*|*'sub("'*|*'match("'*) exit 5 ;; esac
done
exec /usr/bin/jq "$@"
EOF
cat > /bin/ndmc <<'EOF'
#!/bin/sh
[ "$1" = -c ] || exit 2
case "$2" in
    'show version')
        if [ -e /run/late-ndms ]; then
            n=$(cat /run/late-ndms)
            if [ "$n" -lt 3 ]; then printf '%s\n' "$((n + 1))" > /run/late-ndms; exit 1; fi
        fi
        printf 'release: 5.02.C.0.0-2\n' ;;
    'show authentication token')
        if [ -f /run/registry-window ]; then
            read -r until kind </run/registry-window
            read -r now rest </proc/uptime
            if [ "${now%%.*}" -lt "$until" ]; then
                case "$kind" in
                    blank) exit 0 ;;
                    ansi) printf '\033[K\n'; exit 0 ;;
                    broken) printf 'malformed row\n'; exit 0 ;;
                    offline) printf 'fixture offline\n' >&2; exit 42 ;;
                esac
            fi
        fi
        if [ -e /run/no-rmm ] && [ ! -e /run/fixture-token ]; then
            printf '{\n  "token": []\n}\n'
            exit 0
        fi
        if [ ! -e /run/no-rmm ]; then
            printf 'token:\n  id: 1\n  service: rmm.netcraze.ru\n  user: admin\n  local: no\n  expires: never\n  truncated-value: RMM...001\n'
        fi
        if [ -f /run/fixture-token ]; then
            case "$(cat /run/fixture-token)" in *existing*) tail=ken ;; *) tail=NEW ;; esac
            printf 'token:\n  id: 2\n  service: Core::Security::Authenticator\n  user: admin\n  local: yes\n  expires: never\n  user-data: XKeen\n  truncated-value: sam...%s\n  last-access: %s\n' "$tail" "$(if [ -f /run/auth-access ]; then stamp=$(cat /run/auth-access); read -r now rest </proc/uptime; printf '%s' "$((${now%%.*} - stamp))"; else printf 10; fi)"
        fi ;;
    'authentication token generate XKeen')
        [ ! -e /run/fixture-token ] || exit 2
        printf 'sample-generated-NEW\n' > /run/fixture-token
        printf 'generated\n' >> /run/generated
        if [ -f /run/current-proxy-stopped-xray ]; then
            printf "rci_token='%s'\n" sample-generated-NEW > /opt/etc/ndm/netfilter.d/proxy.sh
        fi
        [ ! -f /run/ambiguous-generation ] || exit 1
        printf '\033[K\nid: 2\nvalue:\033[K\n  sample-generated-\n  NEW\n\n\033[K\nCore::Security::Authenticator: generated.\n' ;;
    *) exit 2 ;;
esac
EOF
cat > /opt/bin/curl <<'EOF'
#!/bin/sh
case " $* " in *' --header @- --noproxy '*'/rci/show/version '*) ;; *) exit 2 ;; esac
IFS= read -r header || :
if [ -z "$header" ] && [ -f /run/anon-open ]; then code=200
elif [ -f /run/fixture-token ] && [ "$header" = "X-NDMA-TKN: $(cat /run/fixture-token)" ]; then
    code=200
    read -r now rest </proc/uptime
    printf '%s\n' "${now%%.*}" >/run/auth-access
else code=403
fi
detail=0x2312
[ ! -f /run/foreign-detail ] || detail=0x9919
case " $* " in *" --dump-header "*)
    [ "$code" = 200 ] || printf 'X-Detail: %s\n' "$detail"
    printf 'EXPC_HTTP=%s\n' "$code" ;;
    *) printf '%s' "$code" ;;
esac
EOF
chmod 700 /bin/ndmc /opt/bin/* /opt/etc/init.d/rc.unslung /opt/etc/init.d/S05xkeen
/opt/etc/init.d/S05xkeen start

if [ -f /run/transport-only ]; then
    step=ssh-stdin
    cd /opt/EXPC-RCI-Recovery
    /bin/sh -c 'exec /bin/sh -c "$(cat)" 2>&1' < debug-check.sh > /run/transport-result
    grep -F 'result state=HEALTHY rc=0' /run/transport-result
    grep -F 'EXPC-RCI EXIT rc=0' /run/transport-result
    ! grep -q 'sample-' /run/transport-result
    printf 'VM PASS exact standalone diagnostic via Linux SSH stdin command\n'
    step=complete
    exit 0
fi

step=legacy-reproduction
/bin/busybox | head -n 1
uname -m
if stat -c '%a:%u:%g' /opt/etc/xkeen >/dev/null 2>&1; then exit 1; fi
stat -t /opt/etc/xkeen
[ ! -e /opt/etc/expc-rci-recovery ]
printf 'VM PASS router-compatible stat rejects -c\n'

step=diagnostics-preflight
cd /opt/EXPC-RCI-Recovery
/bin/sh debug-check.sh
/bin/sh package/manager.sh --preflight
ln /opt/etc/xkeen/xkeen.json /opt/etc/xkeen/test-hardlink
if /bin/sh package/manager.sh --preflight >/tmp/hardlink-check.txt 2>&1; then exit 1; else [ "$?" = 23 ]; fi
grep -F 'expected=file:600:0:0:1:* actual=file:600:0:0:2:' /tmp/hardlink-check.txt >/dev/null
rm /opt/etc/xkeen/test-hardlink
chmod 640 /opt/etc/xkeen/xkeen.json
if /bin/sh package/manager.sh --preflight >/tmp/mode-check.txt 2>&1; then exit 1; else [ "$?" = 23 ]; fi
grep -F 'expected=file:600:0:0:1:* actual=file:640:0:0:1:' /tmp/mode-check.txt >/dev/null
chmod 600 /opt/etc/xkeen/xkeen.json
printf 'VM PASS preflight refuses hardlinks and wrong permissions\n'

step=termius-install
/bin/sh /run/termius-command.sh
[ ! -e /opt/etc/expc-rci-recovery/recovery-enabled ]
app=/opt/etc/expc-rci-recovery
cd "$app"
sha256sum -c .manifest.sha256
cd /opt/var/backups/expc-rci-recovery
backup_name=$(cat "$app/backup-file")
sha256sum -c "$backup_name.sha256"
tar -tzf "$backup_name" | grep -Fx 'etc/xkeen/xkeen.json'
"$app/uninstall.sh"
printf 'VM PASS fresh Termius install, manifest, backup\n'

set_window() {
    read -r tick rest </proc/uptime
    printf '%s %s\n' "$((${tick%%.*} + $1))" "$2" > /run/registry-window
}
wait_terminal() {
    for round in $(seq 1 "$1"); do
        status=$("$app/manager.sh" --status)
        case "$status" in
            *POSTCHECK_OK|*HEALTHY|*RECOVERY_FAILED|*POSTCHECK_TIMEOUT) return 0 ;;
        esac
        sleep 1
    done
    return 1
}
reset_boot() {
    for round in $(seq 1 10); do
        [ -e /tmp/expc-rci-recovery/lock ] || break
        sleep 1
    done
    [ ! -e /tmp/expc-rci-recovery/lock ]
    rm -f /tmp/expc-rci-recovery/attempt "$app/last-status" /run/registry-window /run/ssh-started
    if [ -d /tmp/expc-rci-recovery/boot-worker ]; then rmdir /tmp/expc-rci-recovery/boot-worker; fi
}
if [ -f /old/package/install.sh ]; then
    step=upgrade-1.4
    /bin/sh /old/package/install.sh
    "$app/manager.sh" --arm
    reset_boot
    rm /run/fixture-token
    set_window 60 blank
    /opt/etc/init.d/rc.unslung
    if ! wait_terminal 28; then
        "$app/manager.sh" --status
        "$app/manager.sh" --journal
        exit 1
    fi
    "$app/manager.sh" --status
    "$app/manager.sh" --journal
    "$app/manager.sh" --status | grep -F RECOVERY_FAILED
    "$app/manager.sh" --journal | grep -F 'state=row_count rows=0'
    "$app/manager.sh" --journal | grep -F 'reason=REGISTRY_FORMAT_REJECTED'
    [ ! -e /tmp/expc-rci-recovery/attempt ] && [ ! -e /run/generated ]
    cp "$app/last-failure.log" /run/last-failure-1.4
    cp "$app/last-recovery.log" /run/last-recovery-1.4
    printf 'sample-existing-token\n' > /run/fixture-token
    rm /run/registry-window
    printf 'VM PASS exact 1.4 field branch reproduced, nine zero-row samples, no generation\n'
    backup_name=$(cat "$app/backup-file")
    config_before=$(sha256sum /opt/etc/xkeen/xkeen.json)
    (cd /opt/var/backups/expc-rci-recovery && sha256sum -c "$backup_name.sha256")
    /bin/sh /run/termius-command.sh
    [ "$(cat "$app/backup-file")" = "$backup_name" ]
    [ "$(cat "$app/recovery-enabled")" = EXPC-RCI-RECOVERY-1.5 ]
    [ "$(sha256sum /opt/etc/xkeen/xkeen.json)" = "$config_before" ]
    cmp -s /run/last-failure-1.4 "$app/last-failure.log"
    cmp -s /run/last-recovery-1.4 "$app/last-recovery.log"
    [ ! -e /opt/etc/.expc-rci-previous-1.4 ]
    [ ! -e /run/generated ]
    (cd /opt/var/backups/expc-rci-recovery && sha256sum -c "$backup_name.sha256")
    /bin/sh /run/windows-backup.sh
    printf 'VM PASS armed upgrade 1.4 to 1.5, exact backup preserved\n'

    step=upgrade-rollback
    "$app/uninstall.sh"
    /bin/sh /old/package/install.sh
    "$app/manager.sh" --arm
    backup_name=$(cat "$app/backup-file")
    old_hooks=$(sha256sum /opt/etc/init.d/S04expc-rci /opt/etc/init.d/S05zexpc-rci-post)
    cat > /opt/bin/mv <<'EOF'
#!/bin/sh
case "$*" in
    *' /opt/etc/init.d/S05zexpc-rci-post')
        if [ ! -e /run/mv-failed ]; then touch /run/mv-failed; exit 74; fi ;;
esac
exec /bin/busybox mv "$@"
EOF
    chmod 700 /opt/bin/mv
    if /bin/sh /run/termius-command.sh >/run/upgrade-failure.log 2>&1; then exit 1; else [ "$?" = 23 ]; fi
    rm /opt/bin/mv
    grep -F 'step=hook-publish' /run/upgrade-failure.log
    [ -f "$app/.owned-1.4" ]
    [ "$(cat "$app/recovery-enabled")" = EXPC-RCI-RECOVERY-1.4 ]
    [ "$(sha256sum /opt/etc/init.d/S04expc-rci /opt/etc/init.d/S05zexpc-rci-post)" = "$old_hooks" ]
    [ "$(cat "$app/backup-file")" = "$backup_name" ]
    [ ! -e /opt/etc/.expc-rci-previous-1.4 ]
    /bin/sh /run/termius-command.sh
    printf 'VM PASS upgrade write failure restores 1.4 hooks, enabled state and backup\n'
else
    printf 'VM SKIP optional 1.4 upgrade fixtures (no previous ZIP supplied)\n'
    step=arm-fresh
    /bin/sh /run/termius-command.sh
    backup_name=$(cat "$app/backup-file")
    config_before=$(sha256sum /opt/etc/xkeen/xkeen.json)
    "$app/manager.sh" --arm
    /bin/sh /run/windows-backup.sh
fi

step=ambiguous-generation
rm /run/fixture-token
touch /run/ambiguous-generation
if "$app/rci-recovery.sh" --recover >/run/recovery-result; then exit 1; else [ "$?" = 26 ]; fi
"$app/manager.sh" --journal >/run/failed-journal
grep -F 'event=reconcile xkeen=1 confirmed=1 rmm=1' /run/failed-journal
grep -F 'event=end result=RECOVERY_FAILED rc=26 reason=GENERATOR_EXIT_OR_TIMEOUT' /run/failed-journal
[ -f /run/fixture-token ] && [ "$(wc -l < /run/generated)" -eq 1 ]
[ "$(sha256sum /opt/etc/xkeen/xkeen.json)" = "$config_before" ]
[ -f /tmp/expc-rci-recovery/attempt ]
printf 'sample-existing-token\n' > /run/fixture-token
"$app/check.sh" | grep -F HEALTHY
"$app/manager.sh" --status | grep -F RECOVERY_FAILED
"$app/manager.sh" --journal >/run/retained-journal
cmp -s /run/failed-journal /run/retained-journal
! grep -q 'sample-' /run/retained-journal
printf 'VM PASS ambiguous write reconciles registry, preserves one attempt and journal after manual repair\n'
# Recreate volatile files for a separate boot-sequence scenario.
rm -f /run/ambiguous-generation /run/generated /tmp/expc-rci-recovery/attempt "$app/last-status"

step=deferred-boot
reset_boot
interrupted_stage=$(mktemp "$app/.journal.XXXXXX")
"$app/manager.sh" --status | grep -F NOT_RUN
rm -f /run/fixture-token /run/ssh-started
printf '0\n' > /run/late-ndms
/opt/etc/init.d/rc.unslung
[ -f /run/ssh-started ] && [ ! -e /run/generated ]
for attempt in $(seq 1 28); do
    if "$app/manager.sh" --status | grep -q POSTCHECK_OK; then break; fi
    sleep 1
done
"$app/manager.sh" --verify-boot
[ "$(jq -r .xkeen.rci_token /opt/etc/xkeen/xkeen.json)" = sample-generated-NEW ]
[ "$(jq -r .preserve /opt/etc/xkeen/xkeen.json)" = 42 ]
[ "$(wc -l < /run/generated)" -eq 1 ]
[ "$(tail -n 1 /run/stock-actions)" = restart ]
/opt/etc/init.d/S05zexpc-rci-post start
[ ! -e "$interrupted_stage" ]
"$app/manager.sh" --journal >/run/journal-output
grep -F 'event=defer reason=VERSION_NDMC_FAILED' /run/journal-output
grep -F 'event=generate rc=0 value_field=yes parsed=yes' /run/journal-output
grep -F 'event=end result=POSTCHECK_OK' /run/journal-output
grep -F 'event=end result=RECOVERY_FAILED rc=26 reason=GENERATOR_EXIT_OR_TIMEOUT' /run/journal-output
[ "$(stat -t "$app/last-failure.log" | awk '{print $4":"$5":"$6":"$9}')" = 8180:0:0:1 ]
! grep -q 'sample-' /run/journal-output
[ "$(wc -l < /run/generated)" -eq 1 ]
printf 'VM PASS NDMS delayed, SSH starts, generator once, stock restart, postcheck and sanitized journal\n'

step=registry-independent
reset_boot
set_window 20 offline
"$app/check.sh" | grep -F HEALTHY
/opt/etc/init.d/rc.unslung
wait_terminal 8
grep -F 'reason=DIFFERENTIAL_HTTP_CONFIRMED' "$app/last-recovery.log"
grep -F 'rc=42 stdout=0 stderr=16 lines=0 headers=0 rows=0 ansi=no' "$app/last-recovery.log"
[ ! -e /tmp/expc-rci-recovery/attempt ]
printf 'VM PASS authenticated token works independently of unavailable registry\n'

step=malformed-and-explicit-empty
reset_boot
set_window 20 broken
touch /run/anon-open
if "$app/rci-recovery.sh" --debug-check >/run/shapes 2>&1; then exit 1; else [ "$?" = 20 ]; fi
grep -F 'state=REGISTRY_PARSE_ERROR' /run/shapes
[ ! -e /tmp/expc-rci-recovery/attempt ]
rm -f /run/registry-window /run/fixture-token
touch /run/no-rmm /run/foreign-detail
if "$app/rci-recovery.sh" --debug-check >/run/shapes 2>&1; then exit 1; else [ "$?" = 21 ]; fi
grep -F 'state=REGISTRY_EMPTY' /run/shapes
grep -F 'code=403' /run/shapes
[ ! -e /tmp/expc-rci-recovery/attempt ]
rm /run/foreign-detail
before=$(wc -l < /run/generated)
if "$app/rci-recovery.sh" --recover >/run/explicit-empty 2>&1; then :; else exit 1; fi
[ "$(wc -l < /run/generated)" -eq "$((before + 1))" ]
grep -F 'state=TOKEN_SAVED' "$app/last-recovery.log"
rm -f /run/no-rmm /run/anon-open
printf 'VM PASS malformed, explicit empty, foreign X-Detail blocked, confirmed empty without RMM recovered\n'

step=current-proxy-stopped-xray
reset_boot
for process in $(pidof xray); do kill "$process" 2>/dev/null || :; done
rm -f /run/fixture-token
touch /run/skip-stock-once /run/current-proxy-stopped-xray
before=$(wc -l < /run/generated)
/opt/etc/init.d/rc.unslung
wait_terminal 24
"$app/manager.sh" --status | grep -F POSTCHECK_OK
grep -F 'action=start phase=begin' "$app/last-recovery.log"
[ "$(wc -l < /run/generated)" -eq "$((before + 1))" ]
rm /run/current-proxy-stopped-xray
printf 'VM PASS starts stopped XKeen even when its proxy was already refreshed\n'

for delay in 15 30 60 120; do
    step=registry-delay-$delay
    reset_boot
    printf '%s\n' '{"xkeen":{"rci_token":"sample-existing-token"},"preserve":42}' > /opt/etc/xkeen/xkeen.json
    before=$(wc -l < /run/generated)
    case "$delay" in
        15|60) printf 'sample-existing-token\n' >/run/fixture-token; touch /run/anon-open; expected=$before ;;
        30|120) rm -f /run/fixture-token /run/anon-open; expected=$((before + 1)) ;;
    esac
    case "$delay" in 60) kind=ansi ;; *) kind=blank ;; esac
    set_window "$delay" "$kind"
    /opt/etc/init.d/rc.unslung
    [ -f /run/ssh-started ]
    [ ! -e /tmp/expc-rci-recovery/attempt ]
    wait_terminal 170
    "$app/manager.sh" --status | grep -F POSTCHECK_OK
    [ "$(wc -l < /run/generated)" -eq "$expected" ]
    grep -F 'state=REGISTRY_NOT_READY' "$app/last-recovery.log"
    grep -F 'state=REGISTRY_READY' "$app/last-recovery.log"
    if [ "$kind" = ansi ]; then grep -F 'ansi=yes' "$app/last-recovery.log"; fi
    if [ "$expected" -ne "$before" ]; then
        grep -F 'state=TOKEN_SAVED' "$app/last-recovery.log"
        /opt/etc/init.d/S05zexpc-rci-post start
        [ "$(wc -l < /run/generated)" -eq "$expected" ]
    fi
    printf 'VM PASS registry blank %s seconds, expected generation delta=%s\n' "$delay" "$((expected - before))"
done

step=bounded-expiry
reset_boot
touch /run/anon-open
set_window 250 blank
before=$(wc -l < /run/generated)
read -r started rest </proc/uptime
/opt/etc/init.d/rc.unslung
wait_terminal 180
read -r ended rest </proc/uptime
elapsed=$((${ended%%.*} - ${started%%.*}))
[ "$elapsed" -ge 169 ] && [ "$elapsed" -le 180 ]
[ ! -e /tmp/expc-rci-recovery/attempt ] && [ "$(wc -l < /run/generated)" -eq "$before" ]
grep -F 'reason=RECOVERY_WINDOW_EXPIRED' "$app/last-recovery.log"
rm -f /run/anon-open /run/registry-window
"$app/manager.sh" --disarm
[ ! -e "$app/recovery-enabled" ]
printf 'VM PASS global waiting window %s seconds, no generation\n' "$elapsed"

step=uninstall-rollback
printf '%s\n' unrelated > "$app/unknown-fixture"
if "$app/uninstall.sh" >/tmp/remove-check.txt 2>&1; then exit 1; else [ "$?" = 23 ]; fi
grep -F 'step=remove-inventory' /tmp/remove-check.txt >/dev/null
[ -e /opt/etc/init.d/S04expc-rci ] && [ -e /opt/etc/init.d/S05zexpc-rci-post ]
rm "$app/unknown-fixture"
"$app/uninstall.sh"
[ ! -e "$app" ] && [ ! -e /opt/etc/init.d/S04expc-rci ] && [ ! -e /opt/etc/init.d/S05zexpc-rci-post ]
[ -f "/opt/var/backups/expc-rci-recovery/$backup_name" ]
/bin/sh /run/termius-command.sh
"$app/rollback.sh"
[ ! -e "$app" ] && [ ! -e /opt/etc/init.d/S04expc-rci ] && [ ! -e /opt/etc/init.d/S05zexpc-rci-post ]
[ "$(wc -l < /run/generated)" -eq "$before" ]
printf 'VM PASS uninstall, rollback, preservation\n'

if [ -f /old/package/install.sh ]; then
    step=legacy-removal
    mkdir "$app"
    cp /old/package/* "$app/"
    chmod 700 "$app/"*
    cp "$app/S04expc-rci" "$app/S05zexpc-rci-post" /opt/etc/init.d/
    printf 'EXPC-RCI-RECOVERY-1.4\n' > "$app/.owned-1.4"
    printf '%s\n' "$backup_name" > "$app/backup-file"
    (cd "$app" && sha256sum S04expc-rci S05zexpc-rci-post *.sh backup-file > .manifest.sha256)
    "/opt/EXPC-RCI-Recovery/package/manager.sh" --uninstall
    [ ! -e "$app" ] && [ ! -e /opt/etc/init.d/S04expc-rci ] && [ ! -e /opt/etc/init.d/S05zexpc-rci-post ]
    printf 'VM PASS verified legacy 1.4 removal\n'
fi
step=complete
