<#
.SYNOPSIS
    Installs DeskInfo on local or remote Windows computers, refreshes it, or removes it.

.DESCRIPTION
    Copies DeskInfo.ps1 to C:\ProgramData\DeskInfo and registers a scheduled task named
    "DeskInfo" that runs it in each user's session at sign-in (and optionally every N minutes).
    It then starts the task, so signed-in users get the new wallpaper right away.

    With -LockScreen it also registers "DeskInfo Lock Screen", which runs as SYSTEM at startup
    (and on the same refresh interval) and puts the panel on the lock and sign-in screen.
    Installing again without -LockScreen removes that task and restores the previous image.

    -Fields picks the wallpaper's lines and -LockScreenFields the lock screen's. The lock screen is
    visible to anyone at the machine, so by default it shows only Role, OS and IP.

    -ConfigPath pushes a settings file (see DeskInfo.example.psd1) next to the script on each
    server, so a team can keep fields and look in one shared file. Edit it and run -Update to
    roll a change out. Options given here still win over the file.

    Remote computers are reached over PowerShell remoting (WinRM), which is on by default on
    Windows Server. Run this as an account that is a local admin on the targets.

.EXAMPLE
    .\Deploy-DeskInfo.ps1
    Installs on this computer (run elevated).

.EXAMPLE
    .\Deploy-DeskInfo.ps1 -ComputerName SRV01, SRV02 -RefreshMinutes 60
    Installs on two servers, refreshing every hour as well as at sign-in.

.EXAMPLE
    .\Deploy-DeskInfo.ps1 -ComputerName SRV01, SRV02 -RefreshMinutes 60 -LockScreen
    Same, and also shows the panel on the lock and sign-in screen.

.EXAMPLE
    .\Deploy-DeskInfo.ps1 -ComputerName SRV01 -LockScreen -LockScreenFields 'OS', 'Role', 'IP', 'Uptime'
    Picks the lines shown on the lock screen. The wallpaper still shows all of them.

.EXAMPLE
    .\Deploy-DeskInfo.ps1 -ComputerName (Get-Content .\servers.txt) -LockScreen -ConfigPath \\FS01\IT\DeskInfo.psd1
    Installs on every server in the list with the team's shared settings file.

.EXAMPLE
    .\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Update
    Pushes the current DeskInfo.ps1 and runs it now. Keeps the existing schedule.

.EXAMPLE
    .\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Uninstall
    Restores signed-in users' original wallpaper and the lock screen, and removes DeskInfo.
#>
[CmdletBinding(DefaultParameterSetName = 'Install')]
param(
    [string[]]$ComputerName = @($env:COMPUTERNAME),

    [pscredential]$Credential,

    # Also refresh every N minutes while users are signed in. 0 = only at sign-in.
    [Parameter(ParameterSetName = 'Install')]
    [ValidateRange(0, 1440)]
    [int]$RefreshMinutes = 0,

    # Also draw the panel on the lock and sign-in screen (a second task, run as SYSTEM).
    [Parameter(ParameterSetName = 'Install')]
    [switch]$LockScreen,

    # Lines to show on the wallpaper, in order (field labels from DeskInfo.ps1). Default: all.
    [Parameter(ParameterSetName = 'Install')]
    [string[]]$Fields,

    # Lines to show on the lock screen, in order. Default: Role, OS and IP. Needs -LockScreen.
    [Parameter(ParameterSetName = 'Install')]
    [string[]]$LockScreenFields,

    # Settings file (fields and look) to put next to the script on each server. With -Update it
    # replaces the one there; installing again without it removes it.
    [Parameter(ParameterSetName = 'Install')]
    [Parameter(ParameterSetName = 'Update')]
    [string]$ConfigPath,

    [Parameter(ParameterSetName = 'Update', Mandatory)]
    [switch]$Update,

    [Parameter(ParameterSetName = 'Uninstall', Mandatory)]
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot 'DeskInfo.ps1'
$scriptText = if ($PSCmdlet.ParameterSetName -ne 'Uninstall') { Get-Content -Path $scriptPath -Raw } else { '' }

function ConvertTo-FieldList {
    # Checks names against the field table in DeskInfo.ps1 before any server is touched, and
    # returns them as one "a,b" string: the form a scheduled task can pass to powershell.exe -File.
    param([string[]]$Names, [string]$Option, [string[]]$Exclude)
    $table = [regex]::Match($scriptText, '(?s)\$data = \[ordered\]@\{(.*?)\n\s*\}').Groups[1].Value
    $known = @([regex]::Matches($table, "(?m)^\s*'([^']+)'\s*=") | ForEach-Object { $_.Groups[1].Value } |
        Where-Object { $_ -notin $Exclude })
    $list = @($Names | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    foreach ($name in $list) {
        if ($known -and $name -notin $known) { throw "$Option`: unknown field '$name'. Fields: $($known -join ', ')" }
        if ($name -match '"') { throw "$Option`: field names can't contain quotes." }
    }
    $list -join ','
}

if ($LockScreenFields -and -not $LockScreen) { throw '-LockScreenFields needs -LockScreen.' }

$configText = ''
if ($ConfigPath) {
    # Check it here with DeskInfo.ps1's own reader, so a bad file never reaches a server.
    $ast = [Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$null, [ref]$null)
    $reader = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Read-DeskInfoConfig' }, $true)
    . ([scriptblock]::Create($reader.Extent.Text))
    $config = Read-DeskInfoConfig -Path $ConfigPath
    if ($config.Fields) { $null = ConvertTo-FieldList -Names $config.Fields -Option "$ConfigPath Fields" }
    if ($config.LockScreenFields) { $null = ConvertTo-FieldList -Names $config.LockScreenFields -Option "$ConfigPath LockScreenFields" -Exclude 'User' }
    $configText = Get-Content -Path $ConfigPath -Raw
}
$fieldList = if ($Fields) { ConvertTo-FieldList -Names $Fields -Option '-Fields' } else { '' }
# As SYSTEM the User line would show the computer account, so it isn't offered there.
$lockFieldList = if ($LockScreenFields) { ConvertTo-FieldList -Names $LockScreenFields -Option '-LockScreenFields' -Exclude 'User' } else { '' }

$remoteBlock = {
    param([string]$Action, [string]$ScriptText, [int]$RefreshMinutes, [bool]$LockScreen,
        [string]$FieldList, [string]$LockFieldList, [string]$ConfigText)
    $ErrorActionPreference = 'Stop'
    $taskName = 'DeskInfo'
    $lockTask = 'DeskInfo Lock Screen'
    $dir      = Join-Path $env:ProgramData 'DeskInfo'
    $target   = Join-Path $dir 'DeskInfo.ps1'
    $config   = Join-Path $dir 'DeskInfo.psd1'
    $ps       = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $baseArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$target`""

    function Remove-DeskInfoTask {
        # Run the task once more with -Restore (and its own switches) so it can undo its changes.
        param([string]$Name, [string]$RestoreArgs, [switch]$InUserSessions)
        if (-not (Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue)) { return }
        if ($InUserSessions -and -not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
            # Nobody is signed in, so there's no wallpaper to put back and the run would never start.
            Unregister-ScheduledTask -TaskName $Name -Confirm:$false
            return
        }
        # Swap the action first, so a trigger firing from here on restores too. Then stop any run in
        # progress: with MultipleInstances IgnoreNew, starting while it runs would be silently dropped.
        Set-ScheduledTask -TaskName $Name -Action (New-ScheduledTaskAction -Execute $ps -Argument "$baseArgs $RestoreArgs") | Out-Null
        Stop-ScheduledTask -TaskName $Name
        $lastRun = (Get-ScheduledTaskInfo -TaskName $Name).LastRunTime
        Start-ScheduledTask -TaskName $Name
        # Wait until the restore has started (a new LastRunTime) and finished.
        $deadline = (Get-Date).AddSeconds(60)
        do {
            Start-Sleep -Seconds 1
            $ran  = (Get-ScheduledTaskInfo -TaskName $Name).LastRunTime -ne $lastRun
            $busy = (Get-ScheduledTask -TaskName $Name).State -eq 'Running'
        } while ((-not $ran -or $busy) -and (Get-Date) -lt $deadline)
        if (-not $ran -or $busy) { Write-Warning "'$Name' didn't finish restoring within a minute." }
        Unregister-ScheduledTask -TaskName $Name -Confirm:$false
    }

    switch ($Action) {
        'Install' {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            # Admins and SYSTEM can change the folder; Users can only read and run it.
            & icacls.exe $dir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
            Set-Content -Path $target -Value $ScriptText -Encoding UTF8
            if ($ConfigText) {
                Set-Content -Path $config -Value $ConfigText -Encoding UTF8
            } else {
                Remove-Item -Path $config -Force -ErrorAction SilentlyContinue
            }

            # Runs as whoever is signed in (members of local Users), in their own session.
            $users = ([Security.Principal.SecurityIdentifier]'S-1-5-32-545').Translate([Security.Principal.NTAccount]).Value
            $principal = New-ScheduledTaskPrincipal -GroupId $users -RunLevel Limited
            $userArgs = if ($FieldList) { "$baseArgs -Fields `"$FieldList`"" } else { $baseArgs }
            $actionObj = New-ScheduledTaskAction -Execute $ps -Argument $userArgs
            $triggers  = @(New-ScheduledTaskTrigger -AtLogOn)
            if ($RefreshMinutes -gt 0) {
                $repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $RefreshMinutes)
                $triggers += $repeat
            }
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew
            Register-ScheduledTask -TaskName $taskName -Action $actionObj -Trigger $triggers -Principal $principal `
                -Settings $settings -Description 'Draws system info on the desktop wallpaper.' -Force | Out-Null
            Start-ScheduledTask -TaskName $taskName

            if ($LockScreen) {
                # The lock screen is machine-wide, so this one runs as SYSTEM, at startup rather than sign-in.
                $system = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
                $lockArgs = "$baseArgs -LockScreen"
                if ($LockFieldList) { $lockArgs += " -Fields `"$LockFieldList`"" }
                $lockAction = New-ScheduledTaskAction -Execute $ps -Argument $lockArgs
                $lockTriggers = @(New-ScheduledTaskTrigger -AtStartup)
                if ($RefreshMinutes -gt 0) { $lockTriggers += $repeat }
                Register-ScheduledTask -TaskName $lockTask -Action $lockAction -Trigger $lockTriggers -Principal $system `
                    -Settings $settings -Description 'Draws system info on the lock and sign-in screen.' -Force | Out-Null
                Start-ScheduledTask -TaskName $lockTask
                'Installed (with lock screen)'
            } else {
                Remove-DeskInfoTask -Name $lockTask -RestoreArgs '-LockScreen -Restore'
                'Installed'
            }
        }
        'Update' {
            # Push the current DeskInfo.ps1 and run it. Triggers (and -RefreshMinutes) are left alone.
            if (-not (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)) {
                throw 'DeskInfo is not installed here. Run Deploy-DeskInfo.ps1 without -Update first.'
            }
            Set-Content -Path $target -Value $ScriptText -Encoding UTF8
            if ($ConfigText) { Set-Content -Path $config -Value $ConfigText -Encoding UTF8 }
            Start-ScheduledTask -TaskName $taskName
            if (Get-ScheduledTask -TaskName $lockTask -ErrorAction SilentlyContinue) {
                Start-ScheduledTask -TaskName $lockTask
                'Updated (with lock screen)'
            } else {
                'Updated'
            }
        }
        'Uninstall' {
            # Signed-in users get their old wallpaper back, and the lock screen its old image.
            Remove-DeskInfoTask -Name $lockTask -RestoreArgs '-LockScreen -Restore'
            Remove-DeskInfoTask -Name $taskName -RestoreArgs '-Restore' -InUserSessions
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
            'Removed'
        }
    }
}

$localNames = @('.', 'localhost', $env:COMPUTERNAME, "$env:COMPUTERNAME.$env:USERDNSDOMAIN")
$local  = @($ComputerName | Where-Object { $_ -in $localNames })
$remote = @($ComputerName | Where-Object { $_ -notin $localNames })
$argList = @($PSCmdlet.ParameterSetName, $scriptText, $RefreshMinutes, [bool]$LockScreen, $fieldList, $lockFieldList, $configText)

if ($local) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { throw 'Run PowerShell as administrator to deploy on this computer.' }
    $result = & $remoteBlock @argList
    [pscustomobject]@{ ComputerName = $env:COMPUTERNAME; Result = $result }
}

if ($remote) {
    # One call fans out to all servers in parallel.
    $params = @{ ComputerName = $remote; ScriptBlock = $remoteBlock; ArgumentList = $argList; ErrorAction = 'Continue'; ErrorVariable = 'failed' }
    if ($Credential) { $params.Credential = $Credential }
    Invoke-Command @params | ForEach-Object {
        [pscustomobject]@{ ComputerName = $_.PSComputerName; Result = [string]$_ }
    }
    foreach ($err in $failed) {
        $name = if ($err.OriginInfo) { $err.OriginInfo.PSComputerName } else { $err.TargetObject }
        [pscustomobject]@{ ComputerName = $name; Result = "Failed: $($err.Exception.Message)" }
    }
}
