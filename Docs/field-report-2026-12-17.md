# Field Report №003 · 2026-12-17

[Русский](#результат) · [English](#result) · [Проект / Project](../README.md) · [RCI Recovery](../Ultra-NC-1812/RCI-Recovery/README.md) · [№002](field-report-2026-12-13.md)

**Netcraze Ultra NC-1812 · EXPC RCI Recovery 1.5 RC · XKeen · Xray 26.11.9 (ARM64)**

## Результат

**PASS.** 17 декабря перенесли рабочую среду XKeen с флешки на SATA SSD через резервную копию Entware. После холодного старта роутер подключил новый раздел как `/opt`, Xray запустился, проверка RCI вернула `HEALTHY`, а итог загрузки — `POSTCHECK_OK`. Владелец подтвердил работу VPN. Вручную вводить токен или переустанавливать XKeen не пришлось.

Задача была практической — подготовить замену на случай отказа флешки и сохранить исходный накопитель для быстрого возврата. Весь этап копирования прошёл при работающем роутере. Остановку XKeen отложили до физической замены.

| Параметр | До | После |
|---|---|---|
| Носитель | Silicon Power USB 2.0, 8 ГБ | Kingston SSDNow V300, 60 ГБ через USB–SATA RTL9201R |
| Раздел Entware | ext4, метка `OPKG`, 7,1 ГиБ по `df` | ext4, метка `OPKG`, 9,8 ГиБ по `df` |
| UUID файловой системы | Исходный | Новый |
| Занято в `/opt` | 111,3 МиБ | 111,3 МиБ |
| Второй раздел | — | `DATA`, ext4, 45,9 ГиБ |

### Почему сработала замена

До переноса проверили настройку роутера через SSH в Entware. Команда `ndmc -c 'show running-config' | grep 'opkg disk'` вернула `opkg disk OPKG:/`. Роутер выбирал файловую систему [по метке тома](https://support.netcraze.ru/ultra/nc-1812/ru/42407-opkg-component-description.html). Поэтому сохранили метку и содержимое раздела, а UUID оставили новым. При привязке к UUID сначала проверьте выбор накопителя в OPKG. Два тома с меткой `OPKG` к роутеру одновременно не подключали.

### Ход испытания

1. **Подготовили SSD на ПК.** В Windows создали GPT и два основных раздела ext4 — `OPKG` (10 ГиБ) и `DATA` (оставшееся место). В WSL 2 с Ubuntu 24.04 проверили разметку и восстановили файлы. Исходная флешка оставалась в роутере.
2. **Сняли файловую копию всего `/opt`.** Через PowerShell и SSH записали архив во временную память роутера. В этой сборке BusyBox 1.38.0 команда `tar` поддерживала только чтение и распаковку. Для создания архива явно вызвали `/opt/bin/tar` (GNU tar 1.35). PID Xray до и после архивации совпал. Файлы могли меняться во время чтения.
3. **Скачали архив и SHA-256 по SCP.** Размер архива — 59 149 979 байт. Контрольная сумма совпала на роутере, в PowerShell и в Ubuntu. Архив содержит секреты доступа и хранится у владельца.
4. **Подключили SSD к WSL 2 через usbipd-win.** Сверили модель, размер, метки и разделы через `lsblk`. Сначала открыли `OPKG` только для чтения с `ro,noload`. В корне был только `lost+found`. После повторного монтирования на запись распаковали архив от root с сохранением числовых UID/GID, прав и ссылок. GNU tar сравнил результат с архивом без расхождений. Раздел `DATA` остался свободным.
5. **Заменили носитель.** После синхронизации и размонтирования раздела в Ubuntu отключили SSD от WSL. На роутере остановили XKeen, безопасно извлекли флешку, выключили питание и подключили SSD. После включения проверили загрузку. Исходную флешку сохранили для отката.

### Команды из испытания

Сокращённые фрагменты для повторения на том же профиле. В примерах имена архива и каталога упрощены. Перед запуском проверьте свободное место в `/tmp`, текущий BUSID и назначение разделов. Имена устройств меняются при переподключении.

**Entware · SSH** — создать архив в отдельном закрытом каталоге и проверить чтение.

```sh
(
  set -e
  umask 077
  mkdir /tmp/expc-backup
  cd /opt
  /opt/bin/tar --numeric-owner -czf /tmp/expc-backup/entware.tar.gz .
  cd /tmp/expc-backup
  /opt/bin/tar -tzf entware.tar.gz >/dev/null
  sha256sum entware.tar.gz > entware.tar.gz.sha256
  sha256sum -c entware.tar.gz.sha256
)
```

**PowerShell** — в пустой папке резервной копии, с адресом и портом SSH Entware в переменных `$RouterIP` и `$RouterPort`.

```powershell
scp -O -P $RouterPort "root@${RouterIP}:/tmp/expc-backup/entware.tar.gz*" .
if ($LASTEXITCODE -ne 0) { throw "SCP failed" }
$expected = ((Get-Content entware.tar.gz.sha256 -Raw) -split '\s+')[0]
if ((Get-FileHash entware.tar.gz -Algorithm SHA256).Hash -ne $expected) {
    throw "SHA-256 mismatch"
}
```

**Ubuntu 24.04 · WSL 2** — из каталога с архивом после [подключения USB к WSL](https://learn.microsoft.com/windows/wsl/connect-usb). Сначала сверить SSD и раздел по выводу первой команды. Ниже показан этап записи в уже проверенный пустой раздел после размонтирования в режиме чтения.

```bash
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINT
```

```bash
(
  set -eu
  sha256sum -c entware.tar.gz.sha256
  read -r -p 'Target OPKG partition (/dev/...): ' device
  target=/mnt/kingston-opkg
  test "$(lsblk -dnro TYPE "$device")" = part
  test "$(lsblk -dno MODEL "/dev/$(lsblk -dnro PKNAME "$device")" | xargs)" = 'KINGSTON SV300S37A60G'
  test "$(sudo blkid -s LABEL -o value "$device")" = OPKG
  test "$(sudo blkid -s TYPE -o value "$device")" = ext4
  sudo mkdir -p "$target"
  if mountpoint -q "$target"; then exit 1; fi
  sudo mount -t ext4 -o rw "$device" "$target"
  trap 'sudo umount "$target"' EXIT
  entries=$(sudo find "$target" -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)
  test -z "$entries"
  sudo tar --numeric-owner --same-owner --same-permissions -xzf entware.tar.gz -C "$target"
  sync
  sudo tar --numeric-owner -dzf entware.tar.gz -C "$target"
)
```

**Entware · после загрузки с SSD**

```sh
df -h /opt
pidof xray
xray version | head -2
/opt/etc/expc-rci-recovery/manager.sh --verify-boot
cut -d: -f2 /opt/etc/expc-rci-recovery/last-status
for table in mangle nat; do
  echo "$table"
  iptables -t "$table" -S | grep -c '[-]j xkeen'
done
dmesg | grep -iE 'usb disconnect|reset .*USB|I/O error|EXT4-fs error|over-current|uas_eh' | tail -20
```

### Что подтвердили после перезапуска

| Проверка | Наблюдение примерно через минуту после загрузки |
|---|---|
| Хранилище | Новый UUID раздела `OPKG` совпал с точкой монтирования `/opt`. Роутер увидел оба раздела |
| Xray | 26.11.9, процесс запущен |
| RCI | `--verify-boot` вернул `HEALTHY`. Проверка подтвердила авторизацию без изменений конфигурации, служб и реестра |
| Статус загрузки | `POSTCHECK_OK` |
| Правила IPv4 | По два перехода в `xkeen` в таблицах `mangle` и `nat` |
| Панель токенов | Видны XKeen, тестовая запись и RMM. Панель показала недавнее использование XKeen |
| Журнал ядра | В момент проверки фильтр ошибок USB, ввода-вывода и ext4 совпадений не нашёл |

В [испытании №002](field-report-2026-12-13.md) правила удалось подтвердить вручную после `RC=31`. В этой загрузке автоматическая проверка прошла. Время появления правил на двух носителях не измеряли, поэтому причину различия установить нельзя.

**Границы проверки.** Подтверждена рабочая авторизация на том же роутере после одной замены диска. Значения токена до и после переноса не сравнивали. По одному результату `HEALTHY` нельзя установить, выпускался ли токен при старте. Потерю токена специально не вызывали. Обратную замену на флешку и длительную работу SSD под нагрузкой в этот прогон не включали.

## Result

**PASS · 17 December 2026.** The owner moved the working XKeen installation on a Netcraze Ultra NC-1812 from an 8 GB Silicon Power flash drive to a 60 GB Kingston SSDNow V300 using an RTL9201R USB–SATA adapter. After a cold boot, Xray 26.11.9 was running, RCI authentication worked and the owner confirmed VPN access. No manual token entry or XKeen reinstall was needed.

### Migration

- The router used `opkg disk OPKG:/`. The new ext4 filesystem retained the volume label and had a different UUID. Only one drive carrying that label was connected to the router at a time.
- The owner prepared GPT and two ext4 partitions in Windows, allocating 10 GiB to `OPKG` and the remaining 45.9 GiB to `DATA`. The original drive stayed online during backup.
- Over SSH, GNU tar 1.35 archived the contents of `/opt` to the router's RAM. The BusyBox tar build lacked archive creation support. The archive was a live file copy, so files could change during capture. SHA-256 matched on the router, in Windows after SCP transfer and in Ubuntu.
- Ubuntu 24.04 on WSL 2 accessed the SSD via usbipd-win. After a read-only inspection, the owner restored the archive to the root of the empty `OPKG` filesystem, preserving numeric ownership, permissions and links. GNU tar reported no differences. See the [terminal excerpts](#команды-из-испытания) above. Keep the archive private because it contains credentials.
- After unmounting the SSD, the owner stopped XKeen, safely ejected the flash drive, powered down the router and switched drives. The original flash drive was kept for rollback.

### Boot evidence and limits

The new `/opt` filesystem showed 111.3 MiB in use. EXPC RCI Recovery returned `HEALTHY` on read-only verification and recorded `POSTCHECK_OK`. Both IPv4 tables, `mangle` and `nat`, had two jumps to `xkeen` each. The router UI showed recent XKeen token use. The kernel log filter found no matching USB, I/O or ext4 errors at inspection time.

The automatic check passed on this boot after the `RC=31` observation in [report №002](field-report-2026-12-13.md). Rule timing was not measured. This run establishes working authorization on the same router. Token values were not compared, and the check alone cannot establish whether a token was issued during startup. Forced token loss, rollback and sustained load were outside this run.
