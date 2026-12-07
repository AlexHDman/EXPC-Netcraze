# Field report · 2026-12-07

[Проект](../README.md) · [Product guide](../Ultra-NC-1812/RCI-Recovery/README_EN.md)

**EXPC RCI Recovery 1.5 RC · Netcraze Ultra NC-1812**

Сводка обезличена по результату, предоставленному владельцем. Время отсчитывается от загрузки устройства.

This is a redacted summary of the owner-reported device test. Times are measured from device boot.

| Uptime | Событие | Observation |
| --- | --- | --- |
| 32 с | Запустился Recovery | Recovery started |
| 33 с | Старый токен отклонён с HTTP 403 | Old token rejected with HTTP 403 |
| 48 с | Реестр готов, присутствует только RMM | Registry ready, RMM entry only |
| 50 с | Подтверждено отсутствие XKeen | Missing XKeen entry confirmed |
| 50 с | Автоматически выпущен новый токен | A new token was issued automatically |
| 50 с | Авторизация подтверждена, конфигурация сохранена | Authorization verified, configuration saved |
| 53 с | Штатно запущен XKeen | Stock XKeen startup invoked |
| 60 с | Работает Xray, актуален `proxy.sh`, подтверждены правила Hybrid | Xray running, `proxy.sh` current, Hybrid rules verified |

**Результат / Result** · `POSTCHECK_OK`, `HEALTHY`, exit code `0`. Восстановление заняло 28 секунд. RMM сохранился. Ручное вмешательство не потребовалось.

Recovery took 28 seconds. The RMM entry was preserved. No manual intervention was required.

Recovery заменяет утраченный токен при выполнении условий выпуска. Устранение причины потери в прошивке относится к NDMS.

Recovery replaces a lost token when issuance conditions are met. The underlying firmware defect remains in the scope of NDMS.
