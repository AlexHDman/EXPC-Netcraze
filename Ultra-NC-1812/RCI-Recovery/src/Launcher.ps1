[CmdletBinding()]
param([switch]$SelfTest, [switch]$Diagnose)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Import-Module (Join-Path $PSScriptRoot 'Transport.psm1') -Force

if ($SelfTest) {
    $null = Get-ExpcPackage -Root $PSScriptRoot
    foreach ($key in 1..9) {
        if (-not (Get-ExpcAction -Choice "$key")) { throw "Unknown action $key" }
    }
    Write-Host 'EXPC LOCAL SELF-TEST PASS' -ForegroundColor Green
    exit 0
}

function Invoke-MenuAction {
    param([string]$Action)
    try {
        Write-Host 'Подключение к root@192.168.1.1. Пароль вводится в OpenSSH.' -ForegroundColor Cyan
        $result = Invoke-ExpcAction -Root $PSScriptRoot -Action $Action
        if ($result -eq 0) { Write-Host 'Операция завершена, код 0' -ForegroundColor Green }
        elseif ($result -eq 10) { Write-Host 'Запись XKeen отсутствует, код 10' -ForegroundColor Yellow }
        elseif ($result -in 245,255) { Write-Host "OpenSSH завершил сеанс с кодом $result. Результат операции не подтверждён." -ForegroundColor Red }
        else { Write-Host "Операция отказала, код $result. Причина указана выше." -ForegroundColor Red }
        return $result
    } catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
        return 23
    }
}

Write-Host 'EXPC RCI Recovery 1.5 RC' -ForegroundColor Cyan
Write-Host 'Design by EXPC' -ForegroundColor DarkCyan
if ($Diagnose) { exit (Invoke-MenuAction -Action diagnose) }
while ($true) {
    Write-Host ''
    Write-Host '1  Диагностика состояния'
    Write-Host '2  Установка или обновление 1.4'
    Write-Host '3  Активация автоматического восстановления'
    Write-Host '4  Проверка после перезагрузки'
    Write-Host '5  Просмотр последнего результата'
    Write-Host '6  Создание резервной копии'
    Write-Host '7  Отключение автоматического восстановления'
    Write-Host '8  Удаление компонентов EXPC'
    Write-Host '9  Аварийный откат'
    Write-Host '0  Выход'
    $choice = Read-Host 'Выберите операцию'
    if ($choice -eq '0' -or $null -eq $choice) { break }
    $action = Get-ExpcAction -Choice $choice
    if (-not $action) { Write-Host 'Выберите число от 0 до 9.' -ForegroundColor Yellow; continue }
    if ($action -in 'install','backup') {
        Write-Host 'Резервная копия включает конфигурацию XKeen. Для непривилегированных SMB-клиентов каталог резервных копий должен быть закрыт.' -ForegroundColor Yellow
        if ((Read-Host 'Введите YES для подтверждения доступа и операции') -cne 'YES') { continue }
    }
    if ($action -eq 'arm') {
        Write-Host 'Следующий штатный запуск сможет выпустить токен при доказанном исчезновении записи XKeen.' -ForegroundColor Yellow
        if ((Read-Host 'Введите ARM для включения') -cne 'ARM') { continue }
    }
    if ($action -in 'uninstall','rollback') {
        Write-Host 'Команда удалит установленные компоненты EXPC и сохранит текущий XKeen и backup.' -ForegroundColor Yellow
        if ((Read-Host 'Введите YES для подтверждения') -cne 'YES') { continue }
    }
    $null = Invoke-MenuAction -Action $action
}
