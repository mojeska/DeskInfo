<#
.SYNOPSIS
    Draws system information in the top-right corner of the desktop wallpaper and applies it.

.DESCRIPTION
    Runs in the signed-in user's session, like BGInfo. It reads the user's current wallpaper
    (or uses a solid color), draws an info panel on it at the primary screen's resolution,
    saves the result to %LOCALAPPDATA%\DeskInfo\wallpaper.png and sets it as the wallpaper.

    The original wallpaper is copied to %LOCALAPPDATA%\DeskInfo the first time, so repeat runs
    don't stack panels on top of each other. -Restore puts the original back.

    With -LockScreen it draws the same panel for the lock and sign-in screen instead. That mode
    runs as SYSTEM (Deploy-DeskInfo.ps1 -LockScreen sets up the task), draws on a solid color at
    the display's resolution, saves to C:\ProgramData\DeskInfo and sets the image through the
    PersonalizationCSP registry values. Any lock screen image set that way before is remembered,
    and -Restore -LockScreen puts it back. Anyone at the machine can see the lock screen, so it
    shows only Role, OS and IP unless -Fields says otherwise.

    Settings can also come from DeskInfo.psd1 next to the script (Deploy-DeskInfo.ps1 -ConfigPath
    puts one there): Fields, LockScreenFields, FontName, FontSize, BackgroundColor, Margin and
    PanelOpacity. Options given on the command line win over the file.

    Works in Windows PowerShell 5.1 (built into Windows) and PowerShell 7 on Windows.

.EXAMPLE
    .\DeskInfo.ps1
    Builds and applies the wallpaper for the current user.

.EXAMPLE
    .\DeskInfo.ps1 -NoApply -OutputPath C:\Temp\preview.png
    Builds the image only, to preview it.

.EXAMPLE
    .\DeskInfo.ps1 -Restore
    Puts the user's original wallpaper back.

.EXAMPLE
    .\DeskInfo.ps1 -LockScreen
    Builds and applies the lock screen image (run elevated, or as SYSTEM).

.EXAMPLE
    .\DeskInfo.ps1 -Fields 'OS', 'IP', 'Last patch', 'Uptime'
    Shows only those lines, in that order.

.EXAMPLE
    .\DeskInfo.ps1 -LockScreen -Restore
    Puts back the lock screen image that was set before DeskInfo's.
#>
[CmdletBinding(DefaultParameterSetName = 'Build')]
param(
    [Parameter(ParameterSetName = 'Build')]
    [string]$OutputPath,

    [Parameter(ParameterSetName = 'Build')]
    [string]$FontName = 'Segoe UI',

    # Font size in points for the info lines. The computer name is drawn larger.
    [Parameter(ParameterSetName = 'Build')]
    [single]$FontSize = 11,

    # Used when the user has no wallpaper (solid color desktop).
    [Parameter(ParameterSetName = 'Build')]
    [string]$BackgroundColor = '#1F3A5F',

    # Distance in pixels from the top and right edges of the usable desktop area.
    [Parameter(ParameterSetName = 'Build')]
    [int]$Margin = 24,

    # Panel opacity, 0 (invisible) to 255 (solid black).
    [Parameter(ParameterSetName = 'Build')]
    [ValidateRange(0, 255)]
    [int]$PanelOpacity = 150,

    # Which lines to show, in this order (field labels, e.g. 'OS', 'Last patch'). Default: all of
    # them on the wallpaper, $lockScreenFields on the lock screen. "OS,IP" works too, for
    # scheduled tasks, where powershell.exe -File passes a list as one string.
    [Parameter(ParameterSetName = 'Build')]
    [string[]]$Fields,

    # Settings file. Default: DeskInfo.psd1 next to this script, if there is one.
    [Parameter(ParameterSetName = 'Build')]
    [string]$ConfigPath,

    # Build the image but don't set it as the wallpaper.
    [Parameter(ParameterSetName = 'Build')]
    [switch]$NoApply,

    [Parameter(ParameterSetName = 'Restore', Mandatory)]
    [switch]$Restore,

    # Lock and sign-in screen instead of the user's wallpaper. Needs admin rights or SYSTEM.
    [Parameter(ParameterSetName = 'Build')]
    [Parameter(ParameterSetName = 'Restore')]
    [switch]$LockScreen
)

$ErrorActionPreference = 'Stop'

# The lock screen is visible to anyone at the machine, so it shows less by default.
$lockScreenFields = @('Role', 'OS', 'IP')

$desktopKey = 'HKCU:\Control Panel\Desktop'
$cspKey     = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
if ($LockScreen) {
    # Machine-wide, next to the deployed script. SYSTEM writes here; Users can read.
    $stateDir = Join-Path $env:ProgramData 'DeskInfo'
    $stateKey = 'HKLM:\SOFTWARE\DeskInfo\LockScreen'
    $logPath  = Join-Path $stateDir 'lockscreen.log'
} else {
    $stateDir = Join-Path $env:LOCALAPPDATA 'DeskInfo'
    $stateKey = 'HKCU:\Software\DeskInfo'
    $logPath  = Join-Path $stateDir 'last-run.log'
    if (-not $OutputPath) { $OutputPath = Join-Path $stateDir 'wallpaper.png' }
}

New-Item -ItemType Directory -Path $stateDir -Force | Out-Null

Add-Type -AssemblyName System.Drawing, System.Windows.Forms
if (-not ('DeskInfoNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DeskInfoNative {
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SystemParametersInfo(int uiAction, int uiParam, string pvParam, int fWinIni);
}
'@
}

function Set-Wallpaper {
    param([string]$Path, [string]$Style = '10', [string]$Tile = '0')
    # WallpaperStyle 10 = Fill. Our image is already screen-sized, so Fill doesn't change it.
    Set-ItemProperty -Path $desktopKey -Name WallpaperStyle -Value $Style
    Set-ItemProperty -Path $desktopKey -Name TileWallpaper -Value $Tile
    # SPI_SETDESKWALLPAPER = 0x14; SPIF_UPDATEINIFILE | SPIF_SENDCHANGE = 3
    if (-not [DeskInfoNative]::SystemParametersInfo(0x14, 0, $Path, 3)) {
        throw "SystemParametersInfo failed (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))."
    }
}

function Get-OriginalWallpaper {
    # Returns the path of our saved copy of the user's own wallpaper, or $null for a solid color.
    # If the current wallpaper isn't ours, the user changed it, so take a fresh copy.
    $desktop = Get-ItemProperty -Path $desktopKey
    $current = $desktop.Wallpaper
    if (-not (Test-Path $stateKey)) { New-Item -Path $stateKey -Force | Out-Null }

    if ($current -ne $OutputPath) {
        Get-ChildItem -Path $stateDir -Filter 'original.*' -ErrorAction SilentlyContinue | Remove-Item -Force
        $copy = ''
        if ($current -and (Test-Path -LiteralPath $current)) {
            # Copy it: Windows overwrites TranscodedWallpaper when we set ours.
            $ext = [IO.Path]::GetExtension($current)
            if (-not $ext) { $ext = '.img' }
            $copy = Join-Path $stateDir "original$ext"
            Copy-Item -LiteralPath $current -Destination $copy -Force
        }
        Set-ItemProperty -Path $stateKey -Name OriginalCopy -Value $copy
        Set-ItemProperty -Path $stateKey -Name OriginalPath -Value ([string]$current)
        Set-ItemProperty -Path $stateKey -Name OriginalStyle -Value ([string]$desktop.WallpaperStyle)
        Set-ItemProperty -Path $stateKey -Name OriginalTile -Value ([string]$desktop.TileWallpaper)
    }

    $saved = (Get-ItemProperty -Path $stateKey -Name OriginalCopy -ErrorAction SilentlyContinue).OriginalCopy
    if ($saved -and (Test-Path -LiteralPath $saved)) { return $saved }
    return $null
}

function Read-DeskInfoConfig {
    # A PowerShell data file: data only, never run as code. Unknown names are refused, so a
    # misspelled setting can't be silently ignored.
    param([string]$Path)
    $config = Import-PowerShellDataFile -Path $Path
    $allowed = 'Fields', 'LockScreenFields', 'FontName', 'FontSize', 'BackgroundColor', 'Margin', 'PanelOpacity'
    foreach ($key in $config.Keys) {
        if ($key -notin $allowed) { throw "$Path`: unknown setting '$key'. Settings: $($allowed -join ', ')" }
    }
    # Same limits as the parameters, checked here so Deploy-DeskInfo.ps1 catches them up front.
    $limits = @{ FontSize = 1, 200; Margin = 0, 2000; PanelOpacity = 0, 255 }
    foreach ($key in $limits.Keys) {
        if (-not $config.Contains($key)) { continue }
        $n = $config[$key] -as [double]
        if ($null -eq $n -or $n -lt $limits[$key][0] -or $n -gt $limits[$key][1]) {
            throw "$Path`: $key must be a number from $($limits[$key][0]) to $($limits[$key][1])."
        }
    }
    $config
}

function Select-DeskInfoField {
    # The fields named in $Fields, in that order. Names ignore case; "a,b" counts as two.
    param([System.Collections.Specialized.OrderedDictionary]$Data, [string[]]$Fields)
    $names = @($Fields | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if (-not $names) { throw 'No fields given. Fields: ' + (@($Data.Keys) -join ', ') }
    $picked = [ordered]@{}
    foreach ($name in $names) {
        $key = @($Data.Keys) | Where-Object { $_ -eq $name } | Select-Object -First 1
        if (-not $key) { throw "Unknown field '$name'. Fields: " + (@($Data.Keys) -join ', ') }
        $picked[$key] = $Data[$key]
    }
    $picked
}

function Get-LockScreenPath {
    # Windows caches the lock screen image by path, so alternate between two file names.
    $current = (Get-ItemProperty -Path $cspKey -Name LockScreenImagePath -ErrorAction SilentlyContinue).LockScreenImagePath
    $name = if ($current -like '*lockscreen-a.png') { 'lockscreen-b.png' } else { 'lockscreen-a.png' }
    Join-Path $stateDir $name
}

function Get-DisplaySize {
    # SYSTEM has no desktop to measure, so ask the video driver. Falls back to 1080p.
    $video = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
        Where-Object { $_.CurrentHorizontalResolution -gt 0 } | Select-Object -First 1
    if ($video) { return @([int]$video.CurrentHorizontalResolution, [int]$video.CurrentVerticalResolution) }
    @(1920, 1080)
}

function Set-LockScreenImage {
    param([string]$Path)
    if (-not (Test-Path $cspKey)) { New-Item -Path $cspKey -Force | Out-Null }
    $before = Get-ItemProperty -Path $cspKey -ErrorAction SilentlyContinue
    $ours = Join-Path $stateDir 'lockscreen-?.png'
    if (-not (Test-Path $stateKey) -or $before.LockScreenImagePath -notlike $ours) {
        # Remember the image set this way before us (by Intune, say) for -Restore. If the current
        # one isn't ours, someone set a new one since, so that becomes the one to restore.
        if (Test-Path $stateKey) { Remove-Item -Path $stateKey -Recurse -Force }
        New-Item -Path $stateKey -Force | Out-Null
        foreach ($name in 'LockScreenImagePath', 'LockScreenImageUrl', 'LockScreenImageStatus') {
            if ($null -ne $before.$name) { Set-ItemProperty -Path $stateKey -Name "Original$name" -Value ([string]$before.$name) }
        }
    }
    Set-ItemProperty -Path $cspKey -Name LockScreenImagePath -Value $Path
    Set-ItemProperty -Path $cspKey -Name LockScreenImageUrl -Value $Path
    Set-ItemProperty -Path $cspKey -Name LockScreenImageStatus -Value 1 -Type DWord
    # The other file is the previous image; Windows has let go of it by now.
    Get-ChildItem -Path $stateDir -Filter 'lockscreen-?.png' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -ne $Path } | Remove-Item -Force -ErrorAction SilentlyContinue
}

function Restore-LockScreen {
    # The key has no values when nothing was set before us, so test the key itself.
    if (-not (Test-Path $stateKey)) { Write-Verbose 'Nothing to restore.'; return }
    $state = Get-ItemProperty -Path $stateKey
    foreach ($name in 'LockScreenImagePath', 'LockScreenImageUrl', 'LockScreenImageStatus') {
        $old = $state."Original$name"
        if ($null -eq $old) {
            Remove-ItemProperty -Path $cspKey -Name $name -ErrorAction SilentlyContinue
        } elseif ($name -eq 'LockScreenImageStatus') {
            Set-ItemProperty -Path $cspKey -Name $name -Value ([int]$old) -Type DWord
        } else {
            Set-ItemProperty -Path $cspKey -Name $name -Value $old
        }
    }
    Remove-Item -Path $stateKey -Recurse -Force
    $parent = Split-Path -Parent $stateKey
    if (-not (Get-ChildItem -Path $parent -ErrorAction SilentlyContinue) -and
        -not (Get-Item -Path $parent -ErrorAction SilentlyContinue).Property) {
        Remove-Item -Path $parent -Force -ErrorAction SilentlyContinue
    }
    # Only our files: the folder also holds the deployed DeskInfo.ps1.
    Get-ChildItem -Path $stateDir -Filter 'lockscreen*' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
}

function Get-DeskInfoData {
    # -NoUser: for the lock screen, which runs as SYSTEM and isn't anyone's session.
    param([switch]$NoUser)

    $os  = Get-CimInstance Win32_OperatingSystem
    $cs  = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $cv  = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

    $release = $cv.DisplayVersion
    if (-not $release) { $release = $cv.ReleaseId }
    $osName = $os.Caption -replace '^Microsoft\s+', ''
    # Windows 11 still reports "Windows 10" in some registry values; WMI's Caption is reliable.
    $version = "$osName $release".Trim()
    $build = "$($cv.CurrentBuildNumber).$($cv.UBR)"

    $nics = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = TRUE')
    $ipLines = foreach ($nic in $nics) {
        foreach ($ip in $nic.IPAddress) {
            if ($ip -match '^\d+\.\d+\.\d+\.\d+$' -and $ip -notlike '169.254.*') { $ip }
        }
    }
    $gateways = $nics | ForEach-Object { $_.DefaultIPGateway } | Where-Object { $_ -match '^\d+\.' } | Select-Object -Unique
    $dns      = $nics | ForEach-Object { $_.DNSServerSearchOrder } | Where-Object { $_ } | Select-Object -Unique

    $domain = if ($cs.PartOfDomain) { $cs.Domain } else { "Workgroup: $($cs.Workgroup)" }

    $disks = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType = 3' | ForEach-Object {
        if ($_.Size) {
            '{0}  {1:N0} GB free of {2:N0} GB' -f $_.DeviceID, ($_.FreeSpace / 1GB), ($_.Size / 1GB)
        }
    }

    # Server roles, from DomainRole and installed services (readable without admin rights).
    $roles = @()
    if ($cs.DomainRole -ge 4) { $roles += 'Domain controller' }
    $services = @(Get-Service -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
    $roleMap = [ordered]@{
        'VeeamBackupSvc' = 'Veeam B&R server'
        'DNS'            = 'DNS'
        'DHCPServer'     = 'DHCP'
        'CertSvc'        = 'Certificate authority'
        'W3SVC'          = 'IIS'
        'vmms'           = 'Hyper-V'
        'MSSQLSERVER'    = 'SQL Server'
    }
    foreach ($svc in $roleMap.Keys) { if ($services -contains $svc) { $roles += $roleMap[$svc] } }
    if ($services -like 'MSSQL$*' -and $roles -notcontains 'SQL Server') { $roles += 'SQL Server' }
    if ($services -contains 'VeeamTransportSvc' -and $roles -notcontains 'Veeam B&R server') { $roles += 'Veeam proxy/repository' }
    if (-not $roles) { $roles = @(if ($os.ProductType -eq 1) { 'Workstation' } else { 'Member server' }) }

    # Newest installed update. Get-HotFix lists cumulative updates; InstalledOn can be blank.
    $lastPatch = Get-HotFix -ErrorAction SilentlyContinue |
        Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
    $patch = if ($lastPatch) { '{0} ({1})' -f $lastPatch.InstalledOn.ToString('yyyy-MM-dd'), $lastPatch.HotFixID } else { 'Unknown' }

    # Pending reboot. A leading "!" draws the value in the warning color.
    $reasons = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons += 'servicing' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons += 'Windows Update' }
    $active  = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ActiveComputerName' -ErrorAction SilentlyContinue).ComputerName
    $pending = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -ErrorAction SilentlyContinue).ComputerName
    if ($active -and $pending -and $active -ne $pending) { $reasons += 'rename' }
    $reboot = if ($reasons) { '!Yes (' + ($reasons -join ', ') + ')' } else { 'No' }

    $up = (Get-Date) - $os.LastBootUpTime
    $uptime = '{0}d {1}h {2}m' -f $up.Days, $up.Hours, $up.Minutes

    $cpuName = ($cpu.Name -replace '\(R\)|\(TM\)|CPU\s+', '' -replace '\s+', ' ').Trim()
    $cores = ($cs.NumberOfLogicalProcessors)

    # Label = value (string or array of strings). Edit or reorder freely.
    $data = [ordered]@{
        'User'      = "$env:USERDOMAIN\$env:USERNAME"
        'Domain'    = $domain
        'Role'      = @($roles)
        'OS'        = $version
        'Build'     = $build
        'Installed' = $os.InstallDate.ToString('yyyy-MM-dd')
        'Last patch' = $patch
        'Reboot'    = $reboot
        'IP'        = @($ipLines)
        'Gateway'   = @($gateways)
        'DNS'       = @($dns)
        'CPU'       = "$cpuName ($cores logical)"
        'Memory'    = '{0:N1} GB' -f ($cs.TotalPhysicalMemory / 1GB)
        'Disks'     = @($disks)
        'Boot time' = $os.LastBootUpTime.ToString('yyyy-MM-dd HH:mm')
        'Uptime'    = $uptime
    }
    if ($NoUser) { $data.Remove('User') }
    $data
}

function New-RoundedRectPath {
    param([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R)
    $d = $R * 2
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc($X, $Y, $d, $d, 180, 90)
    $path.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $path.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90)
    $path.AddArc($X, $Y + $H - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $path
}

function New-DeskInfoImage {
    # -LockScreen: no user desktop to measure; size from the video driver, no taskbar.
    param([string]$Source, [switch]$LockScreen, [string[]]$Fields)

    [void][DeskInfoNative]::SetProcessDPIAware()   # real pixels, not DPI-scaled ones
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen
    if ($LockScreen) {
        $display = Get-DisplaySize
        $bounds = New-Object System.Drawing.Rectangle 0, 0, $display[0], $display[1]
        $work   = $bounds
    } elseif ($screen) {
        $bounds = $screen.Bounds
        $work   = $screen.WorkingArea              # excludes the taskbar, wherever it is
    } else {
        # No display (service session, CI runner): draw at 1080p so -NoApply still works.
        $bounds = New-Object System.Drawing.Rectangle 0, 0, 1920, 1080
        $work   = $bounds
    }
    $W = $bounds.Width
    $H = $bounds.Height

    # Scale text and spacing with the display's DPI (e.g. 150% scaling = 144 DPI). The lock
    # screen has no user DPI setting, so scale with the height instead (1080p = 1, 4K = 2).
    if ($LockScreen) {
        $dpiScale = [Math]::Max(1, $H / 1080)
    } else {
        $screenG = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
        try { $dpiScale = $screenG.DpiX / 96 } finally { $screenG.Dispose() }
    }
    $size   = [single]($FontSize * $dpiScale)
    $margin = [int]($Margin * $dpiScale)

    $bmp = New-Object System.Drawing.Bitmap $W, $H
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $fonts = @()
    try {
        $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit

        # Background: the user's wallpaper scaled to fill the screen, or a solid color.
        $g.Clear([System.Drawing.ColorTranslator]::FromHtml($BackgroundColor))
        if ($Source) {
            try {
                $img = [System.Drawing.Image]::FromFile($Source)
                try {
                    $scale = [Math]::Max($W / $img.Width, $H / $img.Height)
                    $dw = [single]($img.Width * $scale)
                    $dh = [single]($img.Height * $scale)
                    $g.DrawImage($img, [single](($W - $dw) / 2), [single](($H - $dh) / 2), $dw, $dh)
                } finally { $img.Dispose() }
            } catch {
                Write-Warning "Couldn't read wallpaper '$Source': $($_.Exception.Message). Using a solid color."
            }
        }

        # Text
        $data = Get-DeskInfoData -NoUser:$LockScreen
        if ($Fields) { $data = Select-DeskInfoField -Data $data -Fields $Fields }
        $titleFont = New-Object System.Drawing.Font($FontName, [single]($size * 1.9), [System.Drawing.FontStyle]::Bold)
        $labelFont = New-Object System.Drawing.Font($FontName, $size, [System.Drawing.FontStyle]::Bold)
        $valueFont = New-Object System.Drawing.Font($FontName, $size, [System.Drawing.FontStyle]::Regular)
        $stampFont = New-Object System.Drawing.Font($FontName, [single]($size * 0.8), [System.Drawing.FontStyle]::Regular)
        $fonts = @($titleFont, $labelFont, $valueFont, $stampFont)
        $fmt = [System.Drawing.StringFormat]::GenericTypographic
        $fmt.FormatFlags = $fmt.FormatFlags -bor [System.Drawing.StringFormatFlags]::MeasureTrailingSpaces

        $title = $env:COMPUTERNAME
        $rows = foreach ($key in $data.Keys) {
            $values = @($data[$key]) | Where-Object { $_ }
            if (-not $values) { $values = @('-') }
            $first = $true
            foreach ($v in $values) {
                $text = [string]$v
                $warn = $text.StartsWith('!')
                if ($warn) { $text = $text.Substring(1) }
                [pscustomobject]@{ Label = $(if ($first) { $key } else { '' }); Value = $text; Warn = $warn }
                $first = $false
            }
        }

        $lineH  = [Math]::Ceiling($valueFont.GetHeight($g) * 1.25)
        $titleH = [Math]::Ceiling($titleFont.GetHeight($g) * 1.15)
        $labelW = ($rows | ForEach-Object { $g.MeasureString($_.Label, $labelFont, 2000, $fmt).Width } | Measure-Object -Maximum).Maximum
        $valueW = ($rows | ForEach-Object { $g.MeasureString($_.Value, $valueFont, 2000, $fmt).Width } | Measure-Object -Maximum).Maximum
        $titleW = $g.MeasureString($title, $titleFont, 4000, $fmt).Width

        $stamp  = 'Updated ' + (Get-Date).ToString('yyyy-MM-dd HH:mm')
        $stampW = $g.MeasureString($stamp, $stampFont, 2000, $fmt).Width
        $stampH = [Math]::Ceiling($stampFont.GetHeight($g) * 1.4)

        $pad = [Math]::Ceiling($size * 1.6)
        $gap = [Math]::Ceiling($size * 1.4)
        $panelW = [Math]::Ceiling([Math]::Max($labelW + $gap + $valueW, $titleW)) + $pad * 2
        $panelH = $titleH + [Math]::Ceiling($lineH * 0.4) + $lineH * @($rows).Count + $stampH + $pad * 2

        # Top-right of the usable area (taskbar excluded), in image coordinates.
        $x = ($work.Right - $bounds.Left) - $margin - $panelW
        $y = ($work.Top - $bounds.Top) + $margin

        $panelBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb($PanelOpacity, 0, 0, 0))
        $titleBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
        $labelBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 150, 200, 255))
        $valueBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 235, 235, 235))
        $warnBrush  = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 255, 190, 80))
        $rect = New-RoundedRectPath -X $x -Y $y -W $panelW -H $panelH -R ([Math]::Ceiling($size))
        try {
            $g.FillPath($panelBrush, $rect)
            $cy = [single]($y + $pad)
            $g.DrawString($title, $titleFont, $titleBrush, [single]($x + $pad), $cy, $fmt)
            $cy += $titleH + [Math]::Ceiling($lineH * 0.4)
            foreach ($row in $rows) {
                $g.DrawString($row.Label, $labelFont, $labelBrush, [single]($x + $pad), [single]$cy, $fmt)
                $brush = if ($row.Warn) { $warnBrush } else { $valueBrush }
                $g.DrawString($row.Value, $valueFont, $brush, [single]($x + $pad + $labelW + $gap), [single]$cy, $fmt)
                $cy += $lineH
            }
            $g.DrawString($stamp, $stampFont, $labelBrush, [single]($x + $panelW - $pad - $stampW), [single]($cy + $stampH * 0.3), $fmt)
        } finally {
            $rect.Dispose(); $panelBrush.Dispose(); $titleBrush.Dispose(); $labelBrush.Dispose(); $valueBrush.Dispose(); $warnBrush.Dispose()
        }

        $outDir = Split-Path -Parent $OutputPath
        if ($outDir) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
        $bmp.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $fonts | ForEach-Object { $_.Dispose() }
        $g.Dispose()
        $bmp.Dispose()
    }
}

# Dot-sourcing (". .\DeskInfo.ps1") loads the functions without running anything. The tests use this.
if ($MyInvocation.InvocationName -eq '.') { return }

try {
    # Settings file, for whatever the command line didn't set.
    $configFile = if ($ConfigPath) { $ConfigPath } else { Join-Path $PSScriptRoot 'DeskInfo.psd1' }
    if (-not $Restore -and ($ConfigPath -or (Test-Path -LiteralPath $configFile))) {
        $config = Read-DeskInfoConfig -Path $configFile
        $fieldsKey = if ($LockScreen) { 'LockScreenFields' } else { 'Fields' }
        if (-not $PSBoundParameters.ContainsKey('Fields') -and $config[$fieldsKey]) { $Fields = $config[$fieldsKey] }
        # Assigning to the parameters keeps their checks (PanelOpacity 0-255).
        if (-not $PSBoundParameters.ContainsKey('FontName') -and $config.FontName) { $FontName = $config.FontName }
        if (-not $PSBoundParameters.ContainsKey('FontSize') -and $config.FontSize) { $FontSize = $config.FontSize }
        if (-not $PSBoundParameters.ContainsKey('BackgroundColor') -and $config.BackgroundColor) { $BackgroundColor = $config.BackgroundColor }
        if (-not $PSBoundParameters.ContainsKey('Margin') -and $null -ne $config.Margin) { $Margin = $config.Margin }
        if (-not $PSBoundParameters.ContainsKey('PanelOpacity') -and $null -ne $config.PanelOpacity) { $PanelOpacity = $config.PanelOpacity }
    }

    if ($LockScreen) {
        if ($Restore) { Restore-LockScreen; return }
        if (-not $OutputPath) { $OutputPath = Get-LockScreenPath }
        $show = if ($Fields) { $Fields } else { $lockScreenFields }
        New-DeskInfoImage -LockScreen -Fields $show
        if (-not $NoApply) { Set-LockScreenImage -Path $OutputPath }
        "$(Get-Date -Format s) OK $OutputPath" | Set-Content -Path $logPath
        return
    }

    if ($Restore) {
        $state = Get-ItemProperty -Path $stateKey -ErrorAction SilentlyContinue
        if (-not $state) { Write-Verbose 'Nothing to restore.'; return }
        $path = if ($state.OriginalCopy -and (Test-Path -LiteralPath $state.OriginalCopy)) {
            # Put the copy somewhere stable, since uninstall may clear our folder later.
            $keep = Join-Path $env:APPDATA ('DeskInfo-original' + [IO.Path]::GetExtension($state.OriginalCopy))
            Copy-Item -LiteralPath $state.OriginalCopy -Destination $keep -Force
            $keep
        } else { '' }
        $style = if ($state.OriginalStyle) { $state.OriginalStyle } else { '10' }
        $tile  = if ($state.OriginalTile)  { $state.OriginalTile }  else { '0' }
        Set-Wallpaper -Path $path -Style $style -Tile $tile
        Remove-Item -Path $stateKey -Recurse -Force
        Remove-Item -Path $stateDir -Recurse -Force -ErrorAction SilentlyContinue
        return
    }

    $source = Get-OriginalWallpaper
    New-DeskInfoImage -Source $source -Fields $Fields
    if (-not $NoApply) { Set-Wallpaper -Path $OutputPath }
    "$(Get-Date -Format s) OK $OutputPath" | Set-Content -Path $logPath
} catch {
    # Usually runs hidden from a scheduled task, so leave a trail.
    "$(Get-Date -Format s) ERROR $($_.Exception.Message)`r`n$($_.ScriptStackTrace)" | Set-Content -Path $logPath -ErrorAction SilentlyContinue
    throw
}
