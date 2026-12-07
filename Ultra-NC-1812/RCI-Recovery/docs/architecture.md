# Порядок запуска · Startup order

[RU](../README.md) · [EN](../README_EN.md)

```mermaid
flowchart TD
    A[Entware boot] --> B[S04 returns immediately]
    B --> C[Stock S05xkeen]
    C --> D[S05z starts one bounded worker]
    C --> E[Remaining Entware services and SSH]
    D --> F[Observe NDMS registry and RCI]
    F -->|Temporary ambiguity within budget| F
    F -->|Confirmed healthy| G[Verify stock startup or record healthy status]
    F -->|Missing and armed| H[Confirm absence and reserve one attempt]
    F -->|Unarmed or unproven| I[Record status without issuing a token]
    H --> J[Issue through ndmc and verify]
    J -->|Confirmed| K[Atomically update xkeen.json]
    J -->|Unconfirmed| L[Record failure and reconcile registry]
    K --> M[Stock start or restart if needed]
    M --> N[Check proxy.sh, Xray and Hybrid rules]
```

Синхронный старт Entware ждёт только штатный `S05xkeen`. Хук EXPC после него запускает фоновую задачу. Наличие корректной записи RMM усиливает доказательство готовности, при этом поддерживается режим без RMM с усиленными условиями проверки отсутствия.

Entware keeps its normal startup sequence. The EXPC hook after `S05xkeen` runs a one-shot background worker. A consistent RMM entry strengthens registry readiness evidence. Recovery without RMM requires stronger independent evidence of loss.

При неоднозначном выпуске сверяется реестр. Версия ограничивает выпуск одной попыткой за загрузку и ведёт закрытый журнал этапов.

An ambiguous issuance result triggers a registry recheck. The worker reserves at most one issuance per boot and keeps private, sanitized stage logs.
