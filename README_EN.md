# EXPC-Netcraze

[Русский](README.md) · **English**

![1.5 RC](https://img.shields.io/badge/RCI%20Recovery-1.5%20RC-32363C) ![NC-1812 field tested](https://img.shields.io/badge/NC--1812-field%20tested-C3A46D)

Diagnostics, automation, and recovery tools for Netcraze routers. Each tool documents the router model and firmware it has been tested with.

| Model | Tool | Compatibility |
| --- | --- | --- |
| [Ultra NC-1812](Ultra-NC-1812/README.md) | [EXPC RCI Recovery 1.5 RC](Ultra-NC-1812/RCI-Recovery/README_EN.md) | NDMS 5.2.0 · field tested |

Other router models remain unverified.

### EXPC RCI Recovery

When loss of the local XKeen token is confirmed, Recovery requests a new token from NDMS and verifies the stock XKeen startup. The Entware package includes Termius and Windows BAT installers, observation mode, backup, and rollback.

[Guide](Ultra-NC-1812/RCI-Recovery/README_EN.md) · [Field report](Docs/field-report-2026-12-07.md) · [GitHub releases](https://github.com/AlexHDman/EXPC-Netcraze/releases)

[Project changes](CHANGELOG.md) · [Report a security issue](SECURITY.md)
