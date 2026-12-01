<#
.SYNOPSIS
    Reports how DeskInfo is doing on local or remote Windows computers.

.DESCRIPTION
    Read-only. For each computer it reports, as one object per computer:

    - Whether DeskInfo is installed, and whether its DeskInfo.ps1 matches the copy next to this
      script (ScriptCurrent), so servers still on an older version stand out.
    - Whether a shared settings file (DeskInfo.psd1) was pushed with it.
    - The DeskInfo task: state, last run, result, refresh interval, and fields.
    - Each user's last run, from %LOCALAPPDATA%\DeskInfo\last-run.log in every profile. UsersOK
      counts the good ones; UserErrors lists the rest as "user: message".
    - The lock screen task the same way, plus the image Windows is pointed at and the last line
      of lockscreen.log.

    Pipe it to Format-Table or Export-Csv for a quick look across many servers. Remote computers
    are reached over PowerShell remoting (WinRM), the same way Deploy-DeskInfo.ps1 does. Reading
    other users' logs needs local admin; without it UsersOK only covers what can be read.

.EXAMPLE
    .\Get-DeskInfoStatus.ps1
    Reports on this computer.

.EXAMPLE
    .\Get-DeskInfoStatus.ps1 -ComputerName (Get-Content .\servers.txt) | Format-Table ComputerName, ScriptCurrent, LastResult, UsersOK, UserErrors, LockResult, LockLog
    One line per server, with the columns that show a problem.

.EXAMPLE
    .\Get-DeskInfoStatus.ps1 -ComputerName (Get-Content .\servers.txt) | Export-Csv .\deskinfo-status.csv -NoTypeInformation
    Everything, in a spreadsheet.

.EXAMPLE
    .\Get-DeskInfoStatus.ps1 -ComputerName (Get-Content .\servers.txt) | Where-Object { -not $_.ScriptCurrent }
    Servers that still need .\Deploy-DeskInfo.ps1 -Update (or never got DeskInfo at all).
#>
[CmdletBinding()]
param(
    [string[]]$ComputerName = @($env:COMPUTERNAME),

    [pscredential]$Credential
)

$ErrorActionPreference = 'Stop'

# Hashes the text rather than the file: Deploy-DeskInfo.ps1 rewrites it as UTF-8 with a BOM and
# a trailing line break, so the bytes on the server never match the copy here.
$hashText = {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $text  = ([IO.File]::ReadAllText($Path) -replace "`r`n", "`n").TrimEnd()
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    $sha   = [Security.Cryptography.SHA256]::Create()
    try { -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
}

$remoteBlock = {
    param([string]$HashText)
    $ErrorActionPreference = 'Stop'
    $hash   = [scriptblock]::Create($HashText)
    $dir    = Join-Path $env:ProgramData 'DeskInfo'
    $cspKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'

    function Get-TaskStatus {
        param([string]$Name)
        $task = Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
        if (-not $task) { return $null }
        $info = Get-ScheduledTaskInfo -TaskName $Name
        # Task Scheduler's own codes for the two cases that aren't failures.
        $result = switch ($info.LastTaskResult) {
            0          { 'OK' }
            0x41301    { 'Running' }
            0x41303    { 'Not run yet' }
            default    { '0x{0:X}' -f $info.LastTaskResult }
        }
        $repeat = $task.Triggers | Where-Object { $_.Repetition.Interval } | Select-Object -First 1
        [pscustomobject]@{
            State      = [string]$task.State
            # A task that never ran reports 1999-11-30.
            LastRun    = if ($info.LastRunTime.Year -ge 2000) { $info.LastRunTime } else { $null }
            LastResult = $result
            Refresh    = if ($repeat) { [int][Xml.XmlConvert]::ToTimeSpan($repeat.Repetition.Interval).TotalMinutes } else { 0 }
            Fields     = if ($task.Actions[0].Arguments -match '-Fields\s+"([^"]*)"') { $Matches[1] } else { 'default' }
        }
    }

    function Get-FirstLine {
        param([string]$Path)
        if (Test-Path -LiteralPath $Path) { Get-Content -LiteralPath $Path -TotalCount 1 -ErrorAction SilentlyContinue }
    }

    $wall = Get-TaskStatus -Name 'DeskInfo'
    $lock = Get-TaskStatus -Name 'DeskInfo Lock Screen'

    # Each signed-in user writes "<time> OK <path>" or "<time> ERROR <message>" to their own log.
    $usersOK = 0
    $userErrors = @()
    $profiles = Get-CimInstance -ClassName Win32_UserProfile -Filter 'Special = False' -ErrorAction SilentlyContinue
    foreach ($userProfile in $profiles) {
        $line = Get-FirstLine -Path (Join-Path $userProfile.LocalPath 'AppData\Local\DeskInfo\last-run.log')
        if (-not $line) { continue }
        if ($line -match '^\S+ OK ') {
            $usersOK++
        } else {
            $userErrors += '{0}: {1}' -f (Split-Path -Leaf $userProfile.LocalPath), ($line -replace '^\S+ ERROR ', '')
        }
    }

    $csp = Get-ItemProperty -Path $cspKey -ErrorAction SilentlyContinue

    [pscustomobject]@{
        Installed   = [bool]$wall
        ScriptHash  = & $hash (Join-Path $dir 'DeskInfo.ps1')
        ConfigFile  = Test-Path (Join-Path $dir 'DeskInfo.psd1')
        TaskState   = if ($wall) { $wall.State } else { $null }
        LastRun     = if ($wall) { $wall.LastRun } else { $null }
        LastResult  = if ($wall) { $wall.LastResult } else { $null }
        Refresh     = if ($wall) { $wall.Refresh } else { $null }
        Fields      = if ($wall) { $wall.Fields } else { $null }
        UsersOK     = $usersOK
        UserErrors  = $userErrors -join '; '
        LockScreen  = [bool]$lock
        LockState   = if ($lock) { $lock.State } else { $null }
        LockLastRun = if ($lock) { $lock.LastRun } else { $null }
        LockResult  = if ($lock) { $lock.LastResult } else { $null }
        LockFields  = if ($lock) { $lock.Fields } else { $null }
        LockImage   = if ($csp) { $csp.LockScreenImagePath } else { $null }
        LockLog     = Get-FirstLine -Path (Join-Path $dir 'lockscreen.log')
    }
}

$expected = & $hashText (Join-Path $PSScriptRoot 'DeskInfo.ps1')
if (-not $expected) { Write-Warning 'DeskInfo.ps1 is not next to this script, so ScriptCurrent is left empty.' }

function ConvertTo-StatusRow {
    param([string]$Name, $Status, [string]$ErrorMessage)
    $row = [ordered]@{ ComputerName = $Name; Installed = $null; ScriptCurrent = $null }
    if ($Status) {
        $row.Installed = $Status.Installed
        if ($expected -and $Status.Installed) { $row.ScriptCurrent = $Status.ScriptHash -eq $expected }
        foreach ($p in 'ConfigFile', 'TaskState', 'LastRun', 'LastResult', 'Refresh', 'Fields', 'UsersOK', 'UserErrors',
            'LockScreen', 'LockState', 'LockLastRun', 'LockResult', 'LockFields', 'LockImage', 'LockLog') {
            $row[$p] = $Status.$p
        }
    }
    $row.Error = $ErrorMessage
    [pscustomobject]$row
}

$localNames = @('.', 'localhost', $env:COMPUTERNAME, "$env:COMPUTERNAME.$env:USERDNSDOMAIN")
$local  = @($ComputerName | Where-Object { $_ -in $localNames })
$remote = @($ComputerName | Where-Object { $_ -notin $localNames })
$argList = @($hashText.ToString())

if ($local) {
    ConvertTo-StatusRow -Name $env:COMPUTERNAME -Status (& $remoteBlock @argList)
}

if ($remote) {
    # One call fans out to all servers in parallel.
    $params = @{ ComputerName = $remote; ScriptBlock = $remoteBlock; ArgumentList = $argList; ErrorAction = 'Continue'; ErrorVariable = 'failed' }
    if ($Credential) { $params.Credential = $Credential }
    Invoke-Command @params | ForEach-Object { ConvertTo-StatusRow -Name $_.PSComputerName -Status $_ }
    foreach ($err in $failed) {
        $name = if ($err.OriginInfo) { $err.OriginInfo.PSComputerName } else { $err.TargetObject }
        ConvertTo-StatusRow -Name $name -ErrorMessage $err.Exception.Message
    }
}
