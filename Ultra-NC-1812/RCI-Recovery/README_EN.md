# EXPC RCI Recovery 1.5 RC

[Русский](README.md) · **English** · [EXPC-Netcraze](../../README_EN.md)

An XKeen local token may disappear from the NDMS registry after reboot. When armed, Recovery confirms loss, requests one replacement from NDMS, updates `xkeen.json` atomically and verifies stock XKeen. Repairing the firmware defect itself is outside the tool's scope.

[Model and compatibility](../README.md) · [Architecture](docs/architecture.md) · [Report №001](../../Docs/field-report-2026-12-07.md) · [Report №002](../../Docs/field-report-2026-12-13.md) · [Report №003](../../Docs/field-report-2026-12-17.md) · [Tests](docs/verification.md) · [Releases](https://github.com/AlexHDman/EXPC-Netcraze/releases)

## Requirements

- The [tested NC-1812 profile](../README.md), Entware on protected USB ext4, and root SSH on port 22. Other models and versions remain unverified.
- POSIX `/bin/sh`, `/bin/ndmc`, `jq`, `curl`, `stat -t`, `awk`, `sha256sum`, `mktemp`, gzip-capable `tar`, and standard file utilities. Hybrid verification uses `iptables -S`.
- BAT requires Windows PowerShell 5.1, OpenSSH, and SMB access for installation or backup. The 1.5 transport uses the factory address `192.168.1.1` and the `opkg` share. Verify the host key through a trusted channel before use. [Netcraze documentation](https://support.netcraze.ru/ultra/nc-1812/en/14629-primary-segment.html)

## Install with Termius

Verify the ZIP SHA-256. Copy the extracted contents directly to `/opt/EXPC-RCI-Recovery`, with `install-observe.sh` immediately inside it. On SMB with the factory address, use `\\192.168.1.1\opkg\EXPC-RCI-Recovery`. Run this line as root:

```sh
cd /opt/EXPC-RCI-Recovery && ( umask 077; t=$(mktemp -d /tmp/expc-rci-entry.XXXXXX) || exit 23; trap 'rm -f "$t/install-observe.sh"; rmdir "$t"' EXIT; cp -P install-observe.sh "$t/install-observe.sh" && [ -f "$t/install-observe.sh" ] && [ ! -L "$t/install-observe.sh" ] && printf '%s  %s\n' '45f0eefad60b1a6c6e0486ce26989cd69dcd032d883309a8f23c20cab4f821b9' "$t/install-observe.sh" | sha256sum -c - && /bin/sh "$t/install-observe.sh" install "$PWD" )
```

A new installation creates a protected backup and enters observation mode. Upgrading a verified 1.4 installation preserves the backup reference, activation state, and both journals. Installation or upgrade neither issues a token nor reboots the router.

## Install with Windows BAT

Run `EXPC-RCI-Recovery.bat` from the extracted ZIP. Option `1` checks RCI. Option `2` verifies the payload, stages it over SMB and invokes the installer by SSH. Enter the password at the OpenSSH prompt. For a local self-test use `-SelfTest`.

| # | Action |
| --- | --- |
| `1` | Read-only diagnostics |
| `2` | Install in observation mode or upgrade 1.4 |
| `3` | Arm automatic issuance |
| `4` | Verify the current boot |
| `5` | Show current-boot Recovery status |
| `6` | Create a protected backup |
| `7` | Disarm issuance, retain observation mode |
| `8` | Remove the EXPC components |
| `9` | Emergency rollback of the EXPC components |
| `0` | Exit |

## Observe, arm, and verify

Observation mode can report `MISSING_TOKEN`. Issuance requires activation by option `3` or `--arm` and proof of loss. The background worker has an outer budget of 180 seconds and leaves normal SSH startup free to proceed. `POSTCHECK_OK` confirms Xray, `proxy.sh`, RCI and the network rule jump. `HEALTHY` confirms current access. Verify the issuance stages in the journal when testing automatic replacement.


```sh
/opt/etc/expc-rci-recovery/rci-recovery.sh --debug-check
/opt/etc/expc-rci-recovery/rci-recovery.sh --dry-run
/opt/etc/expc-rci-recovery/manager.sh --status
/opt/etc/expc-rci-recovery/manager.sh --journal
/opt/etc/expc-rci-recovery/manager.sh --verify
/opt/etc/expc-rci-recovery/manager.sh --verify-boot
```

## Backup, disarm, remove, and roll back

Each line below is an independent operation. Run the one appropriate to the router state.


```sh
/opt/etc/expc-rci-recovery/manager.sh --arm
/opt/etc/expc-rci-recovery/manager.sh --backup
/opt/etc/expc-rci-recovery/manager.sh --disarm
/opt/etc/expc-rci-recovery/uninstall.sh
/opt/etc/expc-rci-recovery/rollback.sh
```

Disarming retains observation mode. Uninstall and rollback detach the verified EXPC hooks and retain XKeen files, the active NDMS token, and backups under `/opt/var/backups/expc-rci-recovery`. The EXPC rollback does not automatically restore an XKeen backup.

## Security and limitations

- Protect EXPC, XKeen, and backup directories from unprivileged SMB access. Backups may contain a token and configuration. Keep them and raw logs private.
- Anonymous HTTP 200 alone does not prove authorization. Blank CLI output does not prove emptiness. The actual empty-registry CLI format on the tested firmware is still unconfirmed. Ambiguous state blocks issuance or triggers a registry recheck if an issuance result is uncertain.
- RMM remains intact. Stronger loss evidence is required when RMM is absent. If the Hybrid rule jump remains unproven, the tool returns `POSTCHECK_RULES_UNPROVEN`.
- After an NDMS or XKeen update, verify permissions, diagnosis and startup in observation mode before arming again. If an interrupted upgrade leaves `/opt/etc/.expc-rci-previous-1.4`, verify the snapshot manifest before manual emergency maintenance.
