![EXPC Netcraze — restoring XKeen access after a reboot](Assets/netcraze.gif)

[Русский](https://github.com/AlexHDman/EXPC-Netcraze#readme) · **English**　 · 　[Report №001](Docs/field-report-2026-12-07.md) · [Report №002](Docs/field-report-2026-12-13.md) · [Report №003](Docs/field-report-2026-12-17.md)　 · 　[GitHub releases](https://github.com/AlexHDman/EXPC-Netcraze/releases)

# EXPC Netcraze

EXPC tools for Netcraze router diagnostics, automation and recovery.

| Model | Tool | Compatibility |
| --- | --- | --- |
| [Ultra NC-1812](Ultra-NC-1812/README.md) | [EXPC RCI Recovery 1.5 RC](Ultra-NC-1812/RCI-Recovery/README_EN.md) | NDMS 5.2.0 and 5.2.1 Draft · three field runs |

## Ultra NC-1812 · RCI Recovery 1.5 RC

When a router loses its local RCI token during a reboot, XKeen may fail to start. **RCI Recovery issues a new token and starts XKeen automatically.** You no longer need to copy the token into the configuration by hand.

[**Installation and rollback · Termius / Windows BAT**](Ultra-NC-1812/RCI-Recovery/README_EN.md)　 · 　[Source code](Ultra-NC-1812/RCI-Recovery/src/)　 · 　[Tests](Ultra-NC-1812/RCI-Recovery/tests/)

> A fresh installation starts in observation mode. Enable automatic recovery separately. The utility runs under Entware and leaves the firmware unchanged.

### How recovery works

The utility runs in the background and waits up to 180 seconds for the NDMS token registry. A blank response during startup alone never triggers token creation.

Once a second check confirms that the token is missing, the utility makes at most one issuance attempt per boot, verifies authorization and updates the XKeen configuration atomically. It then starts XKeen if needed and checks the network hook, the Xray process and traffic interception rules.

### Field test

**December 7, 2026 · Netcraze Ultra NC-1812**

NDMS 5.2.0 (5.02.C.0.0-2) · Entware 2026.11 · ARM64 · XKeen 2.2 Beta · Xray 26.11.9 Hybrid

| Router uptime | Event |
|---|---|
| 32 s | Checks started while the registry was unavailable |
| 48 s | The registry showed RMM only. The XKeen token was missing |
| 50 s | New token issued, verified and saved |
| 53 s | XKeen started |
| 60 s | All local checks passed · `POSTCHECK_OK` |

Recovery took **28 seconds** from the start of the utility. The RMM entry remained intact. These timings reflect one boot.

**December 13, 2026 · NetcrazeOS 5.2.1 Draft and X-Skin 2.2.** The owner confirmed that both updates succeeded: RCI access and VPN service were available after boot, with no manual token recovery. The boot log records automatic issuance of a new token; it does not establish that the previous token value survived unchanged. The automatic rules check returned `RC=31`; a later manual check confirmed the rules were present. [Report No. 002](Docs/field-report-2026-12-13.md)

**December 17, 2026 · XKeen on SATA SSD.** The owner restored a live Entware backup through WSL 2. The router mounted the new filesystem by label despite the UUID change. RCI authentication and VPN worked after boot, and the rules check returned `POSTCHECK_OK`. [Report №003](Docs/field-report-2026-12-17.md)

---

[Project changes](CHANGELOG.md) · [Report a security issue](SECURITY.md)
