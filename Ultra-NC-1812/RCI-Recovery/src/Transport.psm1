Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:PackageFiles = @(
    'S04expc-rci', 'S05zexpc-rci-post', 'backup.sh', 'bounded-run.sh', 'check.sh',
    'install.sh', 'manager.sh', 'rci-recovery.sh', 'rollback.sh', 'uninstall.sh'
)
$script:Actions = @{
    '1' = 'diagnose'; '2' = 'install'; '3' = 'arm'; '4' = 'verify'; '5' = 'status'
    '6' = 'backup'; '7' = 'disarm'; '8' = 'uninstall'; '9' = 'rollback'
}
$script:InstallRoot = '/opt/etc/expc-rci-recovery'
$script:Inbox = '\\192.168.1.1\opkg\EXPC-RCI-Recovery'

function Get-ExpcAction {
    param([string]$Choice)
    return $script:Actions[$Choice]
}

function Get-ExpcHash {
    param([byte[]]$Content)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Content)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-ExpcPackage {
    param([Parameter(Mandatory)][string]$Root)
    $pins = [IO.File]::ReadAllLines((Join-Path $Root 'RELEASE-SHA256.txt'))
    if ($pins.Length -ne 3 -or @($pins -cnotmatch '^[0-9a-f]{64}$').Count -ne 0) {
        throw 'Повреждены контрольные суммы релиза.'
    }
    $hashes = Join-Path $Root 'PACKAGE-SHA256SUMS.txt'
    $manifestBytes = [IO.File]::ReadAllBytes($hashes)
    if ((Get-ExpcHash $manifestBytes) -cne $pins[0]) {
        throw 'Контрольная сумма манифеста пакета не совпадает.'
    }
    $seen = @{}
    foreach ($line in [Text.Encoding]::ASCII.GetString($manifestBytes).TrimEnd("`n").Split("`n")) {
        if ($line -cnotmatch '^([0-9a-f]{64})  package/([A-Za-z0-9.-]+)$') { throw 'Повреждён манифест пакета.' }
        $name = $Matches[2]
        $expectedHash = $Matches[1]
        if ($name -cnotin $script:PackageFiles -or $seen.ContainsKey($name)) { throw 'Неожиданный путь в манифесте.' }
        $seen[$name] = $true
        $file = Join-Path (Join-Path $Root 'package') $name
        if ((Get-ExpcHash ([IO.File]::ReadAllBytes($file))) -cne $expectedHash) {
            throw "Контрольная сумма не совпадает для $name."
        }
    }
    if ($seen.Count -ne $script:PackageFiles.Count) { throw 'Неполный манифест пакета.' }
    $diagnostic = [IO.File]::ReadAllBytes((Join-Path $Root 'debug-check.sh'))
    if ((Get-ExpcHash $diagnostic) -cne $pins[1]) {
        throw 'Контрольная сумма диагностики не совпадает.'
    }
    $header = [Text.Encoding]::ASCII.GetBytes("#!/bin/sh`n")
    if ($diagnostic.Length -lt $header.Length -or
        [Text.Encoding]::ASCII.GetString($diagnostic, 0, $header.Length) -cne "#!/bin/sh`n") {
        throw 'Диагностика должна начинаться с корректного shebang без BOM.'
    }
    $installer = [IO.File]::ReadAllBytes((Join-Path $Root 'install-observe.sh'))
    if ((Get-ExpcHash $installer) -cne $pins[2]) { throw 'Контрольная сумма установочного сценария не совпадает.' }
    return @{ ManifestSha256 = $pins[0]; Diagnostic = $diagnostic; Installer = $installer }
}

function ConvertTo-WindowsArgument {
    param([AllowEmptyString()][string]$Value)
    return '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

function Start-ExpcProcess {
    param([System.Diagnostics.ProcessStartInfo]$Info)
    if (-not $Info.RedirectStandardInput) { return [System.Diagnostics.Process]::Start($Info) }
    # Windows PowerShell 5.1 wraps the redirected pipe in a StreamWriter.
    # Its constructor may write the console encoding preamble before a raw write.
    $previousEncoding = [Console]::InputEncoding
    try {
        [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
        return [System.Diagnostics.Process]::Start($Info)
    } finally { [Console]::InputEncoding = $previousEncoding }
}

function Invoke-ExpcSsh {
    param([Parameter(Mandatory)][string]$Remote, [byte[]]$InputBytes)
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    if (-not (Test-Path -LiteralPath $ssh -PathType Leaf)) { throw 'Встроенный Windows OpenSSH не найден.' }
    $argv = @('-F','NUL','-T','-p','22','-o','ConnectTimeout=8','-o','ServerAliveInterval=5',
        '-o','ServerAliveCountMax=2','-o','StrictHostKeyChecking=yes','-o','UpdateHostKeys=no',
        '-o','IdentityAgent=none','-o','IdentitiesOnly=yes','-o','IdentityFile=none',
        '-o','ClearAllForwardings=yes','-o','NumberOfPasswordPrompts=1','root@192.168.1.1',$Remote)
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $ssh
    $info.Arguments = (($argv | ForEach-Object { ConvertTo-WindowsArgument $_ }) -join ' ')
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = ($null -ne $InputBytes)
    $process = Start-ExpcProcess $info
    try {
        if ($info.RedirectStandardInput) {
            try { $process.StandardInput.BaseStream.Write($InputBytes, 0, $InputBytes.Length) }
            catch [System.IO.IOException] { Write-Host 'Поток SSH закрылся до передачи файла.' -ForegroundColor Yellow }
            finally { $process.StandardInput.Close() }
        }
        $process.WaitForExit()
        return $process.ExitCode
    } finally {
        $process.Dispose()
    }
}

function New-ExpcStageProgram {
    param([string]$StageName,[ValidateSet('install','backup')][string]$Action,[byte[]]$Installer)
    if ($StageName -cnotmatch '^expc-1-[a-f0-9]{32}$') {
        throw 'Неверный идентификатор доставки.'
    }
    $arguments = "set -- '$Action' '/opt/EXPC-RCI-Recovery/$StageName'`n"
    return $arguments + [Text.Encoding]::UTF8.GetString($Installer)
}

function Invoke-ExpcAction {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][ValidateSet('diagnose','install','arm','verify','status','backup','disarm','uninstall','rollback')][string]$Action
    )
    $release = Get-ExpcPackage -Root $Root
    # The NC-1812 shell supports -c but rejects -s. The payload is public,
    # hash-checked shell code. Keep it out of the Windows command line.
    $stdinCommand = '/bin/sh -c ''exec /bin/sh -c "$(cat)" 2>&1'''
    if ($Action -eq 'diagnose') {
        return Invoke-ExpcSsh -Remote $stdinCommand -InputBytes $release.Diagnostic
    }
    if ($Action -in 'install','backup') {
        if (-not (Test-Path -LiteralPath $script:Inbox -PathType Container)) {
            throw 'Недоступен существующий SMB-каталог opkg\EXPC-RCI-Recovery.'
        }
        $name = 'expc-1-' + [guid]::NewGuid().ToString('N')
        $drop = Join-Path $script:Inbox $name
        New-Item -ItemType Directory -Path $drop | Out-Null
        try {
            $dest = Join-Path $drop 'package'
            New-Item -ItemType Directory -Path $dest | Out-Null
            $packageSource = Join-Path $Root 'package'
            foreach ($file in $script:PackageFiles) {
                Copy-Item -LiteralPath (Join-Path $packageSource $file) -Destination $dest
            }
            Copy-Item -LiteralPath (Join-Path $Root 'PACKAGE-SHA256SUMS.txt') -Destination $drop
            Write-Host 'Комплект доставлен. На роутере проверяется закрытая копия.' -ForegroundColor Cyan
            $program = New-ExpcStageProgram -StageName $name -Action $Action -Installer $release.Installer
            return Invoke-ExpcSsh -Remote $stdinCommand -InputBytes ([Text.Encoding]::UTF8.GetBytes($program))
        } finally {
            try {
                foreach ($file in $script:PackageFiles) {
                    $path = Join-Path (Join-Path $drop 'package') $file
                    if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
                }
                [IO.File]::Delete((Join-Path $drop 'PACKAGE-SHA256SUMS.txt'))
                $sub = Join-Path $drop 'package'
                if ([IO.Directory]::Exists($sub)) { [IO.Directory]::Delete($sub, $false) }
                [IO.Directory]::Delete($drop, $false)
            } catch {
                Write-Warning "Не удалось удалить каталог доставки $name."
            }
        }
    }
    switch ($Action) {
        'status' { $remote = "$script:InstallRoot/rci-recovery.sh --status" }
        'verify' { $remote = "$script:InstallRoot/manager.sh --verify-boot" }
        default { $remote = "$script:InstallRoot/manager.sh --$Action" }
    }
    return Invoke-ExpcSsh -Remote $remote
}

Export-ModuleMember -Function Get-ExpcAction, Get-ExpcPackage, Invoke-ExpcAction
