# Test evidence · Проверка

[RU](../README.md) · [EN](../README_EN.md)

## Device evidence

[Owner-reported field run on NC-1812](../../../Docs/field-report-2026-12-07.md). One automatic replacement after boot, `POSTCHECK_OK` and `HEALTHY`, RMM preserved.

[Field report No. 002](../../../Docs/field-report-2026-12-13.md) · NetcrazeOS 5.2.1 Draft and X-Skin 2.2. One automatic issuance and successful RCI authentication were logged; the owner verified VPN service. The automatic rules check returned `POSTCHECK_RULES_UNPROVEN` (`RC=31`); a later manual check confirmed the rules. This does not establish that the pre-update token value survived.

[Полевой отчёт №002](../../../Docs/field-report-2026-12-13.md) · RCI и VPN работали после обновлений без ручного восстановления токена; наличие правил подтверждено позднее вручную.

[Field report No. 003](../../../Docs/field-report-2026-12-17.md) · USB flash to SATA SSD via WSL 2. The filesystem UUID changed. RCI authentication passed (`HEALTHY`), boot status was `POSTCHECK_OK` and both IPv4 tables had two jumps to `xkeen` each. Token continuity was not measured.

[Полевой отчёт №003](../../../Docs/field-report-2026-12-17.md) · После переноса на SSD проверка подтвердила авторизацию RCI и правила XKeen. Владелец подтвердил работу VPN.

## Offline evidence

The original 1.5 RC ZIP passed an ARM64 Linux guest run with BusyBox and synthetic NDMS, RCI, and XKeen. Checks included delayed registries at 15, 30, 60, and 120 seconds, a 174-second no-issuance expiry, ANSI and malformed responses, one attempt per boot, permissions, backup, upgrade from 1.4, rollback, and stock XKeen startup. The development model also passed 46 cases, including a 100-boot scenario. These counts describe the original offline run. The published test subset is listed below.

| Test | Scope |
| --- | --- |
| [verify-release.py](../tests/verify-release.py) | ZIP integrity, exact runtime sources, manifests, and optional ShellCheck / BusyBox syntax |
| [windows-launcher.ps1](../tests/windows-launcher.ps1) | Nine menu operations, stdin bytes, argument quoting and tamper rejection with a synthetic SSH transport |
| [ARM64 lifecycle](../tests/arm64-lifecycle.py) | Disposable, network-isolated QEMU guest with [synthetic fixtures](../tests/arm64-lifecycle.sh) |

Архив 1.5 RC / 1.5 RC ZIP SHA-256

`069a0e9219b2bbecb237e41dfdf81c4edc0254bf31b0cfb98e587b79161815cf`

### Run the checks

```text
python tests/verify-release.py /path/to/EXPC-RCI-Recovery-1.5-RC.zip --busybox busybox --shellcheck shellcheck
```

On Windows, point the launcher test at a disposable extraction of the ZIP. It deliberately changes a test file and restores it.

```powershell
powershell.exe -NoProfile -File tests/windows-launcher.ps1 -Root 'C:/path/to/extracted-release'
```

The ARM64 runner requires QEMU, an Alpine 3.23.8 aarch64 minirootfs with its SHA-256 sidecar, the matching Alpine virt kernel named `vmlinuz-virt`, and `jq-1.8.2-r0.apk` and `oniguruma-6.9.10-r0.apk` in the Alpine directory. The standard run exercises the current package and its boot recovery. Add `--ssh-stdin` for a short transport test. To include 1.4 upgrade and rollback scenarios, supply a locally retained, verified 1.4 RC archive with `--previous-zip`.

```text
python tests/arm64-lifecycle.py --zip /path/to/EXPC-RCI-Recovery-1.5-RC.zip --alpine /path/to/alpine-files --qemu /path/to/qemu-system-aarch64 --output /path/to/new-test-folder
```

Run the VM checks in an isolated test environment. The synthetic init script exercises Linux system paths inside the guest.
