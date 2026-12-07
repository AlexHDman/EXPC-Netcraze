param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path -LiteralPath $Root).Path
$module = Import-Module (Join-Path $Root 'Transport.psm1') -Force -PassThru
$inbox = Join-Path (Split-Path $Root) ('launcher-test-' + [guid]::NewGuid().ToString('N'))
New-Item -Path $inbox -ItemType Directory | Out-Null
try {
    & $module {
        param($root, $testInbox)
        $script:Inbox = $testInbox
        $expected = @('diagnose','install','arm','verify','status','backup','disarm','uninstall','rollback')
        $script:invocations = 0
        $script:returnCode = 73
        function Invoke-ExpcSsh {
            param([string]$Remote, [byte[]]$InputBytes)
            $script:invocations++
            if ($script:action -in 'diagnose','install','backup') {
                if ($Remote -cne '/bin/sh -c ''exec /bin/sh -c "$(cat)" 2>&1''') { throw 'Invalid SSH stdin command' }
                if ($script:action -eq 'diagnose') {
                    if ((Get-ExpcHash $InputBytes) -cne $script:expectedDiagnostic) { throw 'Wrong diagnostic bytes' }
                } else {
                    $program = [Text.Encoding]::UTF8.GetString($InputBytes)
                    $session = @(Get-ChildItem -LiteralPath $script:Inbox -Directory)
                    if ($session.Count -ne 1) { throw 'Wrong staging count' }
                    $name = $session[0].Name
                    $delivered = @(Get-ChildItem -LiteralPath (Join-Path $session[0].FullName 'package') -File)
                    $prefix = "set -- '$script:action' '/opt/EXPC-RCI-Recovery/$name'`n"
                    if ($delivered.Count -ne 10 -or -not $program.StartsWith($prefix, [StringComparison]::Ordinal)) { throw 'Wrong staging payload' }
                    $bodyHash = Get-ExpcHash ([Text.Encoding]::UTF8.GetBytes($program.Substring($prefix.Length)))
                    if ($bodyHash -cne $script:expectedInstaller) { throw 'Installer body changed in transport' }
                    if ($program -cnotmatch [regex]::Escape($script:expectedManifest)) { throw 'Missing trusted manifest checksum' }
                    if ($program -match "`r|\bstat\s+-c\b|@(?:STAT_COMPAT|PACKAGE_FILES|MANIFEST_SHA256)@") { throw 'Unexpected staging bytes' }
                }
            } else {
                $base = '/opt/etc/expc-rci-recovery'
                $wanted = switch ($script:action) {
                    'status' { "$base/rci-recovery.sh --status" }
                    'verify' { "$base/manager.sh --verify-boot" }
                    default { "$base/manager.sh --$script:action" }
                }
                if ($Remote -cne $wanted -or $null -ne $InputBytes) { throw 'Wrong fixed SSH action' }
            }
            return $script:returnCode
        }

        $package = Get-ExpcPackage -Root $root
        $script:expectedDiagnostic = Get-ExpcHash $package.Diagnostic
        $script:expectedManifest = $package.ManifestSha256
        $script:expectedInstaller = Get-ExpcHash $package.Installer
        for ($i = 0; $i -lt $expected.Count; $i++) {
            $script:action = Get-ExpcAction -Choice ($i + 1).ToString()
            if ($script:action -cne $expected[$i]) { throw 'Wrong menu action' }
            if ((Invoke-ExpcAction -Root $root -Action $script:action) -ne $script:returnCode) { throw 'SSH exit code lost' }
            if (@(Get-ChildItem -LiteralPath $script:Inbox -Force).Count) { throw 'Staging residue' }
        }
        if ($script:invocations -ne 9) { throw 'Unexpected SSH call count' }
        if (Get-ExpcAction -Choice '0') { throw 'Exit choice would invoke SSH' }

        $argvSample = @('/bin/sh -c ''exec /bin/sh -c "$(cat)" 2>&1''', 'path with space\', '', 'a\"b')
        $argvFixture = 'import sys; print("\n".join(a.encode().hex() for a in sys.argv[1:]))'
        $start = New-Object System.Diagnostics.ProcessStartInfo
        $start.FileName = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Path
        $start.Arguments = ((@('-c', $argvFixture) + $argvSample | ForEach-Object { ConvertTo-WindowsArgument $_ }) -join ' ')
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $child = [System.Diagnostics.Process]::Start($start)
        try {
            $roundtrip = $child.StandardOutput.ReadToEnd().TrimEnd("`r", "`n") -replace "`r`n", "`n"
            $child.WaitForExit()
            $expectedBytes = ($argvSample | ForEach-Object {
                [BitConverter]::ToString([Text.Encoding]::UTF8.GetBytes($_)).Replace('-','').ToLowerInvariant()
            }) -join "`n"
            if ($child.ExitCode -ne 0 -or $roundtrip -cne $expectedBytes) { throw 'Native argument quoting failed' }
        } finally { $child.Dispose() }

        $start.Arguments = '-c "import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())"'
        $start.RedirectStandardInput = $true
        $originalEncoding = [Console]::InputEncoding
        try {
            # Reproduce chcp 65001 with a BOM-emitting encoding in PowerShell 5.1.
            [Console]::InputEncoding = [Text.Encoding]::GetEncoding(65001)
            $child = Start-ExpcProcess $start
            try {
                $body = $package.Diagnostic
                $child.StandardInput.BaseStream.Write($body, 0, $body.Length)
                $child.StandardInput.Close()
                $digestOnWire = $child.StandardOutput.ReadToEnd().Trim()
                $child.WaitForExit()
                if ($child.ExitCode -ne 0 -or $digestOnWire -cne $script:expectedDiagnostic) { throw 'SSH stdin differs from package bytes' }
            } finally { $child.Dispose() }
        } finally { [Console]::InputEncoding = $originalEncoding }

        $check = Join-Path $root 'package/check.sh'
        $original = [IO.File]::ReadAllBytes($check)
        try {
            [IO.File]::AppendAllText($check, "`n# simulated modification`n")
            $rejected = $false
            try { $null = Invoke-ExpcAction -Root $root -Action install } catch { $rejected = $true }
            if (-not $rejected -or $script:invocations -ne 9) { throw 'Tampered file reached SSH' }
        } finally {
            [IO.File]::WriteAllBytes($check, $original)
        }
        Write-Output 'LAUNCHER PASS nine operations, native quoting, exact stdin bytes, SSH exit propagation, staging cleanup, tamper rejection'
    } $Root $inbox
} finally {
    [IO.Directory]::Delete($inbox, $false)
}
