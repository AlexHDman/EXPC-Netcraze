# Netcraze Ultra NC-1812

[EXPC-Netcraze](../README.md) · [English tool guide](RCI-Recovery/README_EN.md)

[EXPC RCI Recovery 1.5 RC](RCI-Recovery/README.md) восстанавливает локальную авторизацию XKeen после подтверждённой потери токена NDMS.

| Компонент | Проверенный профиль |
| --- | --- |
| NDMS · испытание №001 | 5.2.0 · `5.02.C.0.0-2` |
| Архитектура | ARM64 / `aarch64` |
| Entware / BusyBox | 2026.11 / 1.38.0 |
| XKeen / Xray-core | 2.2 Beta / 26.11.9 |
| Режим / носитель | Hybrid / USB ext4 |

[Отчёт №001](../Docs/field-report-2026-12-07.md) · [Отчёт №002](../Docs/field-report-2026-12-13.md) · [Отчёт №003](../Docs/field-report-2026-12-17.md) · [Раздельные результаты испытаний](RCI-Recovery/docs/verification.md)

**Испытание №002:** NetcrazeOS 5.2.1 (`5.02.C.1.0-1`, Draft), X-Skin 2.2 по данным владельца, Xray 26.11.9 Hybrid, USB Entware. RCI и VPN работали после загрузки без ручного восстановления токена; автоматическая проверка правил не прошла, ручная подтвердила правила позднее.


**Испытание №003 · 17 декабря 2026.** Перенесли Entware с флешки на Kingston V300 через WSL 2. После смены UUID раздел подключился по метке `OPKG`. XKeen запустился, проверка RCI вернула `HEALTHY`, итог загрузки — `POSTCHECK_OK`.
