<#
    Guest side of tools\vmtest.ps1. Runs inside the VM under Windows PowerShell 5.1, launched over
    PowerShell Direct (Invoke-Command -VMName), whose token is already High integrity.

    Every mode except Status needs admin. If it is ever started with a medium-integrity (UAC-filtered)
    token instead, it re-launches itself with `Start-Process -Verb RunAs` (silent when
    ConsentPromptBehaviorAdmin=0, i.e. the UAC slider is at "Never notify"; a filtered token has no
    other prompt-free way up) and relays the elevated result. Jobs (the AME apply, the optional revert) run from a scheduled task this script
    registers itself: RunLevel Highest, Interactive logon as the signed-in user, so AME's
    `runas: currentUserElevated` steps and HKCU land in the real desktop session.

    Protocol: results are printed as JSON between VMTEST_JSON_BEGIN/END, then VMTEST_EXIT=<n>.
    The transport's own exit code is not the guest exit code, so the host only trusts these lines.

    Keep this file ASCII-only (PS 5.1 reads BOM-less files as ANSI), avoid aliases, and do not use
    $Matches (use [regex]::Match results instead).
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Prepare', 'Start', 'Status', 'Stop', 'Collect', 'Probe', 'SyncApps', 'EndState', 'Stats', 'Diag')]
    [string]$Mode,
    [ValidateSet('apply', 'revert', 'apps')]
    [string]$Job = 'apply',
    [string]$Root = 'C:\vmtest',
    [switch]$NoDefenderRemediation,
    [switch]$Elevated,
    [string]$ResultFile
)

$ErrorActionPreference = 'Stop'
$inDir = Join-Path $Root 'in'
$stateDir = Join-Path $Root 'state'
$jobsDir = Join-Path $Root 'jobs'
$cliDir = Join-Path $Root 'cli'
$pbDir = Join-Path $Root 'pb'
$appsDir = Join-Path $env:ProgramData 'WinDebloat\Install Apps'

function Write-VmtResult {
    param([hashtable]$Result, [int]$ExitCode)
    $json = ConvertTo-Json -InputObject $Result -Depth 6
    if ($ResultFile) {
        [IO.File]::WriteAllText($ResultFile, $json, [Text.Encoding]::UTF8)
    }
    else {
        [Console]::Out.WriteLine('VMTEST_JSON_BEGIN')
        [Console]::Out.WriteLine($json)
        [Console]::Out.WriteLine('VMTEST_JSON_END')
        [Console]::Out.WriteLine("VMTEST_EXIT=$ExitCode")
    }
    exit $ExitCode
}

function Test-VmtElevated {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-VmtRegValue {
    param([string]$Path, [string]$Name)
    $item = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    return $item.$Name
}

# Mirrors TrustedUninstaller.CLI's GetDefenderToggles (trusted-uninstaller-cli,
# TrustedUninstaller.CLI/CLI.cs): any toggle still "on" makes the CLI loop on Console.ReadKey.
function Get-VmtDefenderToggles {
    $def = 'HKLM:\SOFTWARE\Microsoft\Windows Defender'
    $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'

    $rt = Get-VmtRegValue "$pol\Real-Time Protection" 'DisableRealtimeMonitoring'
    if ($null -eq $rt) { $rt = Get-VmtRegValue "$def\Real-Time Protection" 'DisableRealtimeMonitoring' }

    $spynetPath = if (Test-Path -LiteralPath "$pol\SpyNet") { "$pol\SpyNet" } else { "$def\SpyNet" }
    $reporting = Get-VmtRegValue $spynetPath 'SpyNetReporting'
    if ($null -eq $reporting) { $reporting = Get-VmtRegValue "$def\SpyNet" 'SpyNetReporting' }
    $consent = Get-VmtRegValue $spynetPath 'SubmitSamplesConsent'
    if ($null -eq $consent) { $consent = Get-VmtRegValue "$def\SpyNet" 'SubmitSamplesConsent' }
    $tamper = Get-VmtRegValue "$def\Features" 'TamperProtection'

    $state = [ordered]@{
        realtimeOn = ($rt -ne 1)
        cloudOn    = ($null -ne $reporting -and $reporting -ne 0)
        samplesOn  = ($null -ne $consent -and @(0, 2, 4) -notcontains $consent)
        tamperOn   = ($null -ne $tamper -and @(0, 4) -notcontains $tamper)
        msMpEng    = [bool](Get-Process -Name 'MsMpEng' -ErrorAction SilentlyContinue)
    }
    $state.anyOn = ($state.realtimeOn -or $state.cloudOn -or $state.samplesOn -or $state.tamperOn)
    return $state
}

function Get-VmtInteractiveUser {
    $owners = @()
    foreach ($proc in @(Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe'")) {
        $owner = Invoke-CimMethod -InputObject $proc -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $owners += "$($owner.Domain)\$($owner.User)" }
    }
    return @($owners | Select-Object -Unique)
}

function Copy-VmtFileShared {
    # Copy-Item fails on files AME still holds open; read with FileShare.ReadWrite instead.
    param([string]$Source, [string]$Destination)
    $destDir = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
    $in = [IO.File]::Open($Source, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try {
        $out = [IO.File]::Create($Destination)
        try { $in.CopyTo($out) } finally { $out.Dispose() }
    }
    finally { $in.Dispose() }
}

function Copy-VmtTree {
    param([string]$Source, [string]$Destination, [System.Collections.ArrayList]$Errors)
    if (-not (Test-Path -LiteralPath $Source)) { return 0 }
    $count = 0
    $base = (Get-Item -LiteralPath $Source).FullName.TrimEnd('\')
    foreach ($file in @(Get-ChildItem -LiteralPath $Source -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $rel = $file.FullName.Substring($base.Length).TrimStart('\')
        try {
            Copy-VmtFileShared -Source $file.FullName -Destination (Join-Path $Destination $rel)
            $count++
        }
        catch { [void]$Errors.Add("$($file.FullName): $($_.Exception.Message)") }
    }
    return $count
}

function Get-VmtJobPaths {
    param([string]$Name)
    $dir = Join-Path $jobsDir $Name
    return @{
        Dir      = $dir
        Cmd      = Join-Path $dir 'run.cmd'
        Stdout   = Join-Path $dir 'stdout.txt'
        ExitFile = Join-Path $dir 'exit.txt'
        Started  = Join-Path $dir 'started.txt'
        Task     = "vmtest-$Name"
    }
}

function Get-VmtJobStatus {
    param([string]$Name)
    $paths = Get-VmtJobPaths $Name
    $exitCode = $null
    if (Test-Path -LiteralPath $paths.ExitFile) {
        $raw = ([IO.File]::ReadAllText($paths.ExitFile)).Trim()
        $parsed = 0
        if ([int]::TryParse($raw, [ref]$parsed)) { $exitCode = $parsed } else { $exitCode = -999 }
    }
    $tail = @()
    if (Test-Path -LiteralPath $paths.Stdout) {
        $fs = [IO.File]::Open($paths.Stdout, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $reader = New-Object IO.StreamReader($fs)
            $tail = @(($reader.ReadToEnd() -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 3)
        }
        finally { $fs.Dispose() }
    }
    $procNames = if ($Name -eq 'apply') { @('TrustedUninstaller.CLI') } else { @() }
    $alive = @()
    foreach ($procName in $procNames) {
        $alive += @(Get-Process -Name $procName -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
    }
    return [ordered]@{
        job       = $Name
        started   = (Test-Path -LiteralPath $paths.Started)
        finished  = ($null -ne $exitCode)
        exitCode  = $exitCode
        processes = $alive
        tail      = $tail
        guestTime = (Get-Date).ToString('o')
    }
}

# ---------------------------------------------------------------- medium-token entry point
if ($Mode -eq 'Status') {
    Write-VmtResult -Result (Get-VmtJobStatus $Job) -ExitCode 0
}

# Boot identity plus desktop readiness, so the host can tell a finished reboot from a guest that
# has not gone down yet, or one whose execution service is up before the user's desktop is.
if ($Mode -eq 'Probe') {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    Write-VmtResult -ExitCode 0 -Result ([ordered]@{
        bootTime         = $os.LastBootUpTime.ToUniversalTime().ToString('o')
        interactiveUsers = @(Get-VmtInteractiveUser)
    })
}

if (-not $Elevated -and -not (Test-VmtElevated)) {
    $sys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    $lua = Get-VmtRegValue $sys 'EnableLUA'
    $consentAdmin = Get-VmtRegValue $sys 'ConsentPromptBehaviorAdmin'
    if ($lua -ne 0 -and $consentAdmin -ne 0) {
        Write-VmtResult -ExitCode 10 -Result @{
            error = "Cannot elevate without a prompt: EnableLUA=$lua, ConsentPromptBehaviorAdmin=$consentAdmin. " +
                    'Set the guest UAC slider to "Never notify" (ConsentPromptBehaviorAdmin=0) in the snapshot.'
        }
    }
    New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
    $resultPath = Join-Path $stateDir ("{0}-{1}.json" -f $Mode, [Guid]::NewGuid().ToString('N'))
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath,
        '-Mode', $Mode, '-Job', $Job, '-Root', $Root, '-Elevated', '-ResultFile', $resultPath)
    if ($NoDefenderRemediation) { $argList += '-NoDefenderRemediation' }
    $proc = Start-Process -FilePath "$PSHOME\powershell.exe" -ArgumentList $argList -Verb RunAs -WindowStyle Hidden -PassThru
    if (-not $proc.WaitForExit(600000)) {
        Write-VmtResult -ExitCode 11 -Result @{ error = "Elevated $Mode did not finish within 10 minutes" }
    }
    if (-not (Test-Path -LiteralPath $resultPath)) {
        Write-VmtResult -ExitCode 12 -Result @{ error = "Elevated $Mode exited ($($proc.ExitCode)) without writing a result" }
    }
    $relayed = Get-Content -LiteralPath $resultPath -Raw
    [Console]::Out.WriteLine('VMTEST_JSON_BEGIN')
    [Console]::Out.WriteLine($relayed)
    [Console]::Out.WriteLine('VMTEST_JSON_END')
    [Console]::Out.WriteLine("VMTEST_EXIT=$($proc.ExitCode)")
    exit $proc.ExitCode
}

# ---------------------------------------------------------------- elevated modes
try {
    switch ($Mode) {
        'Prepare' {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            foreach ($pair in @(@('cli.zip', $cliDir), @('playbook.zip', $pbDir))) {
                $zipPath = Join-Path $inDir $pair[0]
                if (-not (Test-Path -LiteralPath $zipPath)) { throw "Missing $zipPath" }
                if (Test-Path -LiteralPath $pair[1]) { Remove-Item -LiteralPath $pair[1] -Recurse -Force }
                [IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $pair[1])
            }
            if (-not (Test-Path -LiteralPath (Join-Path $cliDir 'TrustedUninstaller.CLI.exe'))) { throw 'TrustedUninstaller.CLI.exe not found after extracting cli.zip' }
            if (-not (Test-Path -LiteralPath (Join-Path $pbDir 'playbook.conf'))) { throw 'playbook.conf not found after extracting playbook.zip' }

            $users = @(Get-VmtInteractiveUser)
            $before = Get-VmtDefenderToggles
            $remediated = $false
            if ($before.anyOn -and -not $before.tamperOn -and -not $NoDefenderRemediation) {
                # Windows turns real-time protection back on by itself; the snapshot was prepared
                # with these off, and with Tamper Protection off Set-MpPreference may restore that.
                Set-MpPreference -DisableRealtimeMonitoring $true -MAPSReporting Disabled -SubmitSamplesConsent NeverSend
                Start-Sleep -Seconds 3
                $remediated = $true
            }
            $after = Get-VmtDefenderToggles
            $build = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
            # The WinDebloat installer downloads files, and a failed lookup (error 12007) opens a Setup message box that
            # nothing answers, so the apply hangs. The Default Switch's DNS proxy sometimes does not answer: use public
            # resolvers for this run (the checkpoint restores the original settings) and report it; fail if that fails too.
            $dns = 'ok'
            $canResolve = { try { [void][Net.Dns]::GetHostAddresses('github.com'); $true } catch { $false } }
            if (-not (& $canResolve)) {
                $nic = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway } | Select-Object -First 1
                if ($nic) { Set-DnsClientServerAddress -InterfaceIndex $nic.InterfaceIndex -ServerAddresses '1.1.1.1', '8.8.8.8'; Clear-DnsClientCache }
                $dns = if (& $canResolve) { 'public-fallback' } else { 'failed' }
            }
            $result = [ordered]@{
                dns              = $dns
                interactiveUsers = $users
                defenderBefore   = $before
                defenderAfter    = $after
                defenderRemediated = $remediated
                osBuild          = "$($build.CurrentBuild).$($build.UBR)"
                displayVersion   = $build.DisplayVersion
            }
            $code = 0
            if ($users.Count -eq 0) { $result.error = 'No interactive user session (explorer.exe) - the scheduled task needs a logged-on user'; $code = 20 }
            elseif ($dns -eq 'failed') { $result.error = 'The guest cannot resolve names (not even with public DNS); the installer would hang on a download error box'; $code = 22 }
            elseif ($after.anyOn) {
                $result.error = if ($after.tamperOn) { 'Tamper Protection is on; turn it off in Windows Security and re-take the snapshot' }
                                else { 'Defender toggles are still on after remediation; the AME CLI would block on a keypress' }
                $code = 21
            }
            Write-VmtResult -Result $result -ExitCode $code
        }

        'Start' {
            $paths = Get-VmtJobPaths $Job
            if (Test-Path -LiteralPath $paths.Dir) { Remove-Item -LiteralPath $paths.Dir -Recurse -Force }
            New-Item -ItemType Directory -Force -Path $paths.Dir | Out-Null

            if ($Job -eq 'apply') {
                $optFile = Join-Path $inDir 'options.txt'
                $options = @()
                if (Test-Path -LiteralPath $optFile) {
                    $options = @(Get-Content -LiteralPath $optFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9!._-]+$' })
                }
                # The CLI dereferences its option list unconditionally (CLI.cs: options.ToArray()),
                # so it must get at least one. "<nul" turns any Console.ReadKey into an exception
                # instead of an invisible hang.
                $exe = Join-Path $cliDir 'TrustedUninstaller.CLI.exe'
                $line = "`"$exe`" `"$pbDir`" $($options -join ' ') <nul >`"$($paths.Stdout)`" 2>&1"
                # Redirect first: "echo 0>file" would redirect stream 0 instead of writing "0".
                $body = @('@echo off', "cd /d `"$cliDir`"", ">`"$($paths.Started)`" echo %DATE% %TIME%", $line, ">`"$($paths.ExitFile)`" echo %ERRORLEVEL%")
            }
            elseif ($Job -eq 'apps') {
                # The copy start.yml installed, as the user's "Install Apps" desktop shortcut runs it.
                # The task is already elevated, so the script's own RunAs relaunch is skipped. Its closing
                # Read-Host prompt gets blank lines from a file instead of waiting on a console.
                $script = Join-Path $appsDir 'INSTALL-APPS.ps1'
                if (-not (Test-Path -LiteralPath $script)) { throw "The playbook did not install INSTALL-APPS.ps1 to $appsDir" }
                $shortcut = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Install Apps.lnk'
                if (-not (Test-Path -LiteralPath $shortcut)) { throw "The playbook did not create $shortcut" }
                $groupFile = Join-Path $inDir 'apps-groups.txt'
                $groups = @('all')
                if (Test-Path -LiteralPath $groupFile) {
                    $groups = @(Get-Content -LiteralPath $groupFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9_-]+$' })
                }
                if ($groups.Count -eq 0) { throw "No valid group names in $groupFile" }
                $enter = Join-Path $paths.Dir 'enter.txt'
                [IO.File]::WriteAllText($enter, ("`r`n" * 50))
                # The host's download cache (vmtest -CacheDownloads) is copied here when enabled.
                $dlCache = Join-Path $Root 'dl'
                $cacheArg = if (Test-Path -LiteralPath $dlCache) { " -DownloadCache `"$dlCache`"" } else { '' }
                $line = "`"$PSHOME\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -File `"$script`" -Group $($groups -join ',')$cacheArg <`"$enter`" >`"$($paths.Stdout)`" 2>&1"
                $body = @('@echo off', "cd /d `"$(Split-Path -Parent $script)`"", ">`"$($paths.Started)`" echo %DATE% %TIME%", $line, ">`"$($paths.ExitFile)`" echo %ERRORLEVEL%")
            }
            else {
                $script = Join-Path $inDir 'revert.ps1'
                if (-not (Test-Path -LiteralPath $script)) { throw "No revert script at $script" }
                $line = "`"$PSHOME\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -File `"$script`" <nul >`"$($paths.Stdout)`" 2>&1"
                $body = @('@echo off', "cd /d `"$inDir`"", ">`"$($paths.Started)`" echo %DATE% %TIME%", $line, ">`"$($paths.ExitFile)`" echo %ERRORLEVEL%")
            }
            [IO.File]::WriteAllLines($paths.Cmd, [string[]]$body, (New-Object Text.ASCIIEncoding))

            # @() matters: a one-element result unrolls to a string and $users[0] is its first char.
            $users = @(Get-VmtInteractiveUser)
            if ($users.Count -eq 0) { throw 'No interactive user session to run the job in' }
            $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\cmd.exe" -Argument "/c `"$($paths.Cmd)`""
            $principal = New-ScheduledTaskPrincipal -UserId $users[0] -LogonType Interactive -RunLevel Highest
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 6) -MultipleInstances IgnoreNew
            Unregister-ScheduledTask -TaskName $paths.Task -Confirm:$false -ErrorAction SilentlyContinue
            Register-ScheduledTask -TaskName $paths.Task -Action $action -Principal $principal -Settings $settings -Force | Out-Null
            Start-ScheduledTask -TaskName $paths.Task

            $deadline = (Get-Date).AddSeconds(60)
            while (-not (Test-Path -LiteralPath $paths.Started) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
            $info = Get-ScheduledTaskInfo -TaskName $paths.Task
            $result = [ordered]@{ job = $Job; task = $paths.Task; runAs = $users[0]; started = (Test-Path -LiteralPath $paths.Started); lastTaskResult = $info.LastTaskResult; command = $line }
            if (-not $result.started) { $result.error = "Task $($paths.Task) did not start within 60s (LastTaskResult $($info.LastTaskResult))"; Write-VmtResult -Result $result -ExitCode 30 }
            Write-VmtResult -Result $result -ExitCode 0
        }

        'SyncApps' {
            # A restored snapshot layer holds an older installer: copy the current package's
            # INSTALL-APPS files and Apps lists to where start.yml puts them (Apps mirrored, like /PURGE).
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zipPath = Join-Path $inDir 'playbook.zip'
            if (-not (Test-Path -LiteralPath $zipPath)) { throw "Missing $zipPath" }
            if (-not (Test-Path -LiteralPath $appsDir)) { throw "$appsDir does not exist; the layer was not built from an applied playbook" }
            $appsSub = Join-Path $appsDir 'Apps'
            if (Test-Path -LiteralPath $appsSub) { Remove-Item -LiteralPath $appsSub -Recurse -Force }
            New-Item -ItemType Directory -Force -Path $appsSub | Out-Null
            $top = @('Executables\INSTALL-APPS.cmd', 'Executables\INSTALL-APPS.ps1', 'Executables\assoc.ps1')
            $copied = @()
            $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                foreach ($entry in $zip.Entries) {
                    $name = $entry.FullName.Replace('/', '\')
                    $dest = $null
                    if ($top -contains $name) { $dest = Join-Path $appsDir $entry.Name }
                    elseif ($name -like 'Executables\Apps\*' -and $entry.Name) { $dest = Join-Path $appsSub $name.Substring('Executables\Apps\'.Length) }
                    elseif ($name -like 'Executables\SFTA\*' -and $entry.Name) { $dest = Join-Path $appsDir $name.Substring('Executables\'.Length) }
                    if (-not $dest) { continue }
                    $destDir = Split-Path -Parent $dest
                    if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
                    # Write it through to disk now: a guest freeze or reset soon after a sync
                    # otherwise leaves the file at its full size but all zeros.
                    $fs = [IO.File]::Open($dest, 'Open', 'ReadWrite')
                    try { $fs.Flush($true) } finally { $fs.Dispose() }
                    $copied += $name
                }
            }
            finally { $zip.Dispose() }
            $installer = Join-Path $appsDir 'INSTALL-APPS.ps1'
            if (-not (Test-Path -LiteralPath $installer)) { throw "INSTALL-APPS.ps1 not found in $zipPath" }
            Write-VmtResult -ExitCode 0 -Result ([ordered]@{
                copied          = $copied
                installerSha256 = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash
            })
        }

        'EndState' {
            # Did the servicing work queued by the apply (the Revision CBS removal packages, installed with
            # -NoRestart) actually commit at the first boot? The tweak counts cannot tell: a rolled-back
            # commit ("Something didn't go as planned, undoing changes") leaves every tweak looking applied.
            $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
            $packages = @(Get-WindowsPackage -Online | Where-Object { $_.PackageName -like 'Revision-ReviOS-*' } | ForEach-Object {
                [ordered]@{ name = ($_.PackageName -replace '~.*$', ''); state = [string]$_.PackageState }
            })
            # CBS.log lines are local time, like LastBootUpTime. One minute of slack for the clock tick at boot.
            $rollbackLines = @()
            $cbsLog = Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'
            if (Test-Path -LiteralPath $cbsLog) {
                foreach ($hit in @(Select-String -LiteralPath $cbsLog -Pattern 'CBS Startup: Failed to process advanced operation queue|CBS_E_INSTALLERS_FAILED')) {
                    $when = [datetime]::MinValue
                    if ($hit.Line.Length -ge 19 -and [datetime]::TryParseExact($hit.Line.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$when) -and $when -ge $boot.AddMinutes(-1)) {
                        $rollbackLines += (($hit.Line -replace '\s+', ' ').Trim())
                    }
                }
            }
            $pendingKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending'
            $pending = if (Test-Path -LiteralPath $pendingKey) { @(Get-ChildItem -LiteralPath $pendingKey).Count } else { 0 }
            $services = [ordered]@{}
            foreach ($svc in 'WinDefend', 'Sense', 'DiagTrack') {
                $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
                $services[$svc] = if ($s) { "$($s.Status)/$($s.StartType)" } else { 'absent' }
            }
            Write-VmtResult -ExitCode 0 -Result ([ordered]@{
                bootTime       = $boot.ToUniversalTime().ToString('o')
                packages       = $packages
                rolledBack     = ($rollbackLines.Count -gt 0)
                rollbackLines  = @($rollbackLines | Select-Object -First 3)
                pendingPackages = $pending
                services       = $services
                msMpEngPresent = (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Windows Defender\MsMpEng.exe'))
            })
        }

        'Stats' {
            # Resource use right now, kept per run to compare runs (tools\vmtest.ps1, Save-VmtStats).
            # CPU is the mean of five one-second samples, so a boot-time burst shows as a high figure.
            $os = Get-CimInstance -ClassName Win32_OperatingSystem
            $services = @(Get-Service)
            $cpu = (Get-Counter -Counter '\Processor(_Total)\% Processor Time' -SampleInterval 1 -MaxSamples 5).CounterSamples |
                Measure-Object -Property CookedValue -Average
            $drive = Get-PSDrive -Name C
            $totalMb = [int]($os.TotalVisibleMemorySize / 1KB)
            $processes = @(Get-Process)
            # Installed programs (what an L2's apps add): distinct display names under the machine-wide Uninstall keys.
            $programs = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' |
                ForEach-Object { Get-ItemProperty -Path $_ -ErrorAction SilentlyContinue } |
                Where-Object { $_.DisplayName -and -not $_.SystemComponent } | ForEach-Object DisplayName | Sort-Object -Unique).Count
            Write-VmtResult -ExitCode 0 -Result ([ordered]@{
                programsInstalled = $programs
                sinceBootSec    = [int]((Get-Date) - $os.LastBootUpTime).TotalSeconds
                servicesRunning = @($services | Where-Object { $_.Status -eq 'Running' }).Count
                servicesTotal   = $services.Count
                processes       = $processes.Count
                cpuPct          = [math]::Round($cpu.Average, 1)
                ramUsedMb       = $totalMb - [int]($os.FreePhysicalMemory / 1KB)
                ramTotalMb      = $totalMb
                diskUsedGb      = [math]::Round($drive.Used / 1GB, 2)
                diskFreeGb      = [math]::Round($drive.Free / 1GB, 2)
                topMemory       = @($processes | Sort-Object WorkingSet64 -Descending | Select-Object -First 5 |
                    ForEach-Object { '{0} {1} MB' -f $_.ProcessName, [int]($_.WorkingSet64 / 1MB) })
            })
        }

        'Diag' {
            # Why a run failed, in one small zip: what the guest was busy with, recent errors, and the tails of
            # the CLI and DISM logs. Read-only. (The servicing commit has its own, larger bundle: servicing-diag.ps1.)
            $dir = Join-Path $Root 'guest-diag'
            $zip = Join-Path $Root 'guest-diag.zip'
            Remove-Item -LiteralPath $dir, $zip -Recurse -Force -ErrorAction SilentlyContinue
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 25 Name, Id, CPU, @{ n = 'WS_MB'; e = { [int]($_.WorkingSet64 / 1MB) } } |
                Format-Table -AutoSize | Out-String -Width 200 | Set-Content -LiteralPath (Join-Path $dir 'processes.txt')
            Get-Service | Where-Object { $_.StartType -eq 'Automatic' -and $_.Status -ne 'Running' } | Select-Object Name, Status |
                Format-Table -AutoSize | Out-String -Width 200 | Set-Content -LiteralPath (Join-Path $dir 'services-not-running.txt')
            $events = foreach ($log in 'System', 'Application') {
                try {
                    Get-WinEvent -FilterHashtable @{ LogName = $log; Level = 1, 2, 3 } -MaxEvents 100 -ErrorAction Stop |
                        ForEach-Object { '{0:o} {1} [{2}] {3}' -f $_.TimeCreated, $log, $_.Id, (($_.Message -replace '\s+', ' ').Trim()) }
                }
                catch { "$log event log unreadable: $($_.Exception.Message)" }
            }
            @($events) | Set-Content -LiteralPath (Join-Path $dir 'events.txt')
            $tails = @{ 'cli-output-tail.txt' = (Join-Path $cliDir 'Output.txt'); 'dism-tail.txt' = (Join-Path $env:SystemRoot 'Logs\DISM\dism.log') }
            foreach ($name in $tails.Keys) {
                if (Test-Path -LiteralPath $tails[$name]) { Get-Content -LiteralPath $tails[$name] -Tail 200 | Set-Content -LiteralPath (Join-Path $dir $name) }
            }
            Compress-Archive -Path (Join-Path $dir '*') -DestinationPath $zip -Force
            Write-VmtResult -ExitCode 0 -Result ([ordered]@{
                zip = $zip; size = (Get-Item -LiteralPath $zip).Length; sha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
            })
        }

        'Stop' {
            $paths = Get-VmtJobPaths $Job
            Stop-ScheduledTask -TaskName $paths.Task -ErrorAction SilentlyContinue
            $killed = @()
            $names = if ($Job -eq 'apply') { @('TrustedUninstaller.CLI') } else { @() }
            foreach ($procName in $names) {
                foreach ($p in @(Get-Process -Name $procName -ErrorAction SilentlyContinue)) {
                    & "$env:SystemRoot\System32\taskkill.exe" /F /T /PID $p.Id | Out-Null
                    $killed += $p.Id
                }
            }
            Write-VmtResult -Result ([ordered]@{ job = $Job; killed = $killed }) -ExitCode 0
        }

        'Collect' {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $collect = Join-Path $Root 'collect'
            if (Test-Path -LiteralPath $collect) { Remove-Item -LiteralPath $collect -Recurse -Force }
            New-Item -ItemType Directory -Force -Path $collect | Out-Null
            $errors = New-Object System.Collections.ArrayList
            $counts = [ordered]@{}
            # The CLI logs into its own directory (it passes Environment.CurrentDirectory as logFolder).
            foreach ($name in @('Output.txt', 'Log.yml', 'OutputBuffer.txt')) {
                $src = Join-Path $cliDir $name
                if (Test-Path -LiteralPath $src) {
                    try { Copy-VmtFileShared -Source $src -Destination (Join-Path $collect "cli\$name"); $counts["cli\$name"] = 1 }
                    catch { [void]$errors.Add("${src}: $($_.Exception.Message)") }
                }
            }
            $counts['cli\Logs'] = Copy-VmtTree -Source (Join-Path $cliDir 'Logs') -Destination (Join-Path $collect 'cli\Logs') -Errors $errors
            $counts['jobs'] = Copy-VmtTree -Source $jobsDir -Destination (Join-Path $collect 'jobs') -Errors $errors
            $counts['state'] = Copy-VmtTree -Source $stateDir -Destination (Join-Path $collect 'state') -Errors $errors
            $counts['ProgramData-AME-Logs'] = Copy-VmtTree -Source "$env:ProgramData\AME\Logs" -Destination (Join-Path $collect 'ProgramData-AME-Logs') -Errors $errors
            # POSTCLEAN.ps1 (final.yml) logs every pass, including the ones from the scheduled task, to Post-Clean\postclean.log;
            # DEFAULTUSER.ps1 logs the Default-profile copy to default-user.log.
            $counts['Post-Clean'] = Copy-VmtTree -Source "$env:ProgramData\WinDebloat\Post-Clean" -Destination (Join-Path $collect 'WinDebloat\Post-Clean') -Errors $errors
            $dulog = "$env:ProgramData\WinDebloat\default-user.log"
            if (Test-Path -LiteralPath $dulog) {
                try { Copy-VmtFileShared -Source $dulog -Destination (Join-Path $collect 'WinDebloat\default-user.log'); $counts['default-user.log'] = 1 }
                catch { [void]$errors.Add("${dulog}: $($_.Exception.Message)") }
            }
            # INSTALL-APPS.ps1 writes its transcript next to itself.
            $counts['apps-transcripts'] = 0
            foreach ($log in @(Get-ChildItem -LiteralPath $appsDir -Filter 'install-apps-*.log' -File -ErrorAction SilentlyContinue)) {
                try { Copy-VmtFileShared -Source $log.FullName -Destination (Join-Path $collect "apps\$($log.Name)"); $counts['apps-transcripts']++ }
                catch { [void]$errors.Add("$($log.FullName): $($_.Exception.Message)") }
            }
            $manifest = [ordered]@{ counts = $counts; errors = @($errors) }
            [IO.File]::WriteAllText((Join-Path $collect 'collect.json'), (ConvertTo-Json -InputObject $manifest -Depth 4))

            $zip = Join-Path $Root 'logs.zip'
            if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
            [IO.Compression.ZipFile]::CreateFromDirectory($collect, $zip)
            $manifest.zip = $zip
            $manifest.sha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
            Write-VmtResult -Result $manifest -ExitCode 0
        }
    }
}
catch {
    Write-VmtResult -ExitCode 1 -Result @{ error = "$Mode failed: $($_.Exception.Message)"; at = "$($_.InvocationInfo.ScriptLineNumber)" }
}
