# Field Report №002 · 2026-12-13

[Русский](#результат) · [English](#result) · [Проект / Project](../README.md) · [Руководство / Product guide](../Ultra-NC-1812/RCI-Recovery/README.md) · [Report №001](field-report-2026-12-07.md)

**EXPC RCI Recovery 1.5 RC · Netcraze Ultra NC-1812**

## Результат

Владелец обновил Netcraze Ultra до **NetcrazeOS 5.2.1 Draft**, а X-Skin до **2.2**. По его проверке, оба обновления прошли успешно: после загрузки токен RCI был доступен и VPN работал. Ручного восстановления токена не потребовалось.

Журнал той же загрузки фиксирует, что Recovery сначала не подтвердил авторизацию прежним токеном, затем подтвердил отсутствие записи XKeen, автоматически выпустил один токен, проверил авторизацию и сохранил конфигурацию. Это подтверждает восстановление доступа без участия владельца, но **не доказывает, что сохранилось прежнее значение токена или что прошивка устранила причину его исчезновения**.

## Result

The owner upgraded the Netcraze Ultra to **NetcrazeOS 5.2.1 Draft** and X-Skin to **2.2**. The owner confirmed both updates succeeded: the RCI token was available and the VPN worked after boot. No manual token recovery was required.

The log for that boot records that Recovery could not initially verify the previous token, then confirmed the XKeen entry was missing, issued one token automatically, verified authorization and saved the configuration. This shows unattended restoration of access. It **does not prove the original token value was retained or the firmware fixed the underlying issue**.

## Стенд / Test environment

| Параметр / Parameter | Значение / Value |
| --- | --- |
| Router / architecture | Netcraze Ultra NC-1812 · ARM64 (`aarch64`) |
| NetcrazeOS | 5.2.1 · `5.02.C.1.0-1` · Draft |
| Recovery | EXPC RCI Recovery 1.5 RC |
| X-Skin / proxy service | 2.2 (версия со слов владельца / owner-reported version) · XKeen |
| Xray-core | 26.11.9 · `676eaf6` · Go 1.27.3 · Linux/ARM64 |
| Proxy mode / storage | Hybrid (TPROXY + REDIRECT) · USB Entware (7.1 GB) |
| Geodata | GeoIP v2fly (15.9 MB) · GeoSite v2fly (2.3 MB) · 2026-12-13 |

Владелец сверил идентификатор загрузки в журнале с текущей загрузкой. Два диагностических журнала относятся к одному событию. Идентификаторы и исходные журналы не публикуются.

The owner matched the logged boot identifier to the current boot. The two diagnostic logs describe a single event. Identifiers and raw logs are not published.

## Хронология / Timeline

| После загрузки / Uptime | Наблюдение / Observation |
| --- | --- |
| 32 с / s | Запуск Recovery; NDMS и реестр готовы, запись XKeen не видна. / Recovery started; NDMS and registry were ready, XKeen entry not visible. |
| 33 с / s | Проверка авторизации не успела завершиться; выпуск отложен. / Authorization check timed out; issuance was deferred. |
| 35 с / s | Повторная проверка отклонила прежний токен (HTTP 403); запись XKeen не найдена. / A repeated check rejected the previous token (HTTP 403); XKeen entry not found. |
| 37 с / s | Одна автоматическая генерация; новый токен найден в реестре, получен HTTP 200, конфигурация сохранена. / One automatic issuance; new token found in registry, HTTP 200 returned and configuration saved. |
| 40 с / s | Штатный запуск XKeen. / Stock XKeen startup. |
| 46 с / s | Повторная авторизация прошла; Xray работал, наличие переходов не подтверждено. / Authorization recheck passed; Xray was running, rule jumps not verified. |
| 48 с / s | `POSTCHECK_RULES_UNPROVEN` · `RC=31` · `RULE_JUMP_UNPROVEN`. |

## Проверка после загрузки / Follow-up check

| Проверка / Check | Результат / Result |
| --- | --- |
| Автовосстановление, авторизация, сохранение конфигурации / Automated recovery, authorization, configuration save | PASS |
| Запуск XKeen и работа Xray / XKeen startup and Xray runtime | PASS |
| VPN | PASS (подтверждено владельцем / owner verified) |
| Автоматическая проверка сетевых правил / Automatic network rules check | WARNING · `POSTCHECK_RULES_UNPROVEN` · `RC=31` |
| Последующая ручная проверка сетевых правил / Later manual network rules check | PASS: цепочки XKeen в mangle и nat, по 2 перехода в каждой; 1 TPROXY и 11 REDIRECT / XKeen chains in mangle and nat, 2 jumps in each; 1 TPROXY and 11 REDIRECT targets |

После загрузки владелец видел три записи RCI. Во время восстановления журнал показал `rmm=0`; непрерывное присутствие записи RMM не подтверждено.

The owner saw three RCI entries after boot. Recovery logged `rmm=0` during startup; continuous presence of the RMM entry was not verified.

**Итог испытания / Overall field result: PASS WITH OBSERVATION.** Это оценка полевого испытания, не статус программы. / This is the field-test assessment, not the program status.

## Сравнение / Comparison

| Показатель / Metric | [2026-12-07](field-report-2026-12-07.md) | 2026-12-13 |
| --- | --- | --- |
| Recovery | 1.5 RC | 1.5 RC |
| Выпуск токена, авторизация, запуск XKeen и Xray / Token issuance, authorization, XKeen and Xray startup | PASS | PASS |
| Время от старта Recovery до завершения / Recovery elapsed time | 28 s | 16 s |
| Автопроверка правил / Automatic rules check | `POSTCHECK_OK` · `RC=0` | `POSTCHECK_RULES_UNPROVEN` · `RC=31` |

Разные условия загрузки не позволяют считать разницу во времени ускорением. Причина статуса `RULE_JUMP_UNPROVEN` не установлена. Для следующего испытания стоит отдельно фиксировать время появления правил и момент их наблюдения: это поможет отличить позднюю готовность от сбоя проверки. Неподтверждённые правила сами по себе не повод повторно выпускать токен.

The different boot conditions make the timings unsuitable as a performance comparison. The cause of `RULE_JUMP_UNPROVEN` remains unknown. In a future test, record when the rules become available separately from when the check observes them. This would help distinguish delayed readiness from a check failure. Unverified rules alone do not justify another token issuance.
