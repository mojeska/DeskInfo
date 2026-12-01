# DeskInfo

[![CI](https://github.com/mojeska/DeskInfo/actions/workflows/ci.yml/badge.svg)](https://github.com/mojeska/DeskInfo/actions/workflows/ci.yml)

A BGInfo-style wallpaper. It draws computer name, server role (DC, Veeam, DNS, DHCP, CA, IIS, Hyper-V, SQL), OS and build, install date, last patch, pending reboot, IPs, gateway, DNS, CPU, memory, disks, boot time and uptime in the top-right corner, and it can be deployed to remote servers over WinRM. Plain PowerShell: no install, no compiled binary.

## Disclaimer

> [!WARNING]
> **Use at your own risk.** These scripts are provided as-is, with no warranty or guarantee of any kind. The author accepts no liability for any damage, data loss, downtime or other problems that result from using them.
>
> Read and understand anything before you run it, do your own research, and test in a lab before using it in production. See the [MIT License](LICENSE) for the full terms.

## Deploy

Install on remote servers (local admin on the targets; WinRM is on by default on Windows Server):

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01, SRV02
```

Same, but also refresh hourly while users are signed in:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01, SRV02 -RefreshMinutes 60
```

Also show the panel on the lock and sign-in screen:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01, SRV02 -RefreshMinutes 60 -LockScreen
```

Choose which lines to show, in order. The lock screen can be seen by anyone at the machine, so it shows only **Role, OS and IP** unless you pick others; the wallpaper shows everything:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Fields 'OS', 'IP', 'Last patch' -LockScreen -LockScreenFields 'OS', 'Role', 'IP', 'Uptime'
```

Field names: User, Domain, Role, OS, Build, Installed, Last patch, Reboot, IP, Gateway, DNS, CPU, Memory, Disks, Boot time, Uptime (any case). User isn't offered on the lock screen. A misspelled name stops the deploy before any server is touched. Like `-RefreshMinutes`, the choice is kept by `-Update` and dropped by installing again without it.

Install on this machine (elevated prompt):

```powershell
.\Deploy-DeskInfo.ps1
```

Push a new version of `DeskInfo.ps1` and refresh now, the lock screen too if it's installed. This keeps the existing `-RefreshMinutes` schedule and lock screen; running the install again without them would remove them (and restore the previous lock screen):

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Update
```

Remove it, give signed-in users their old wallpaper back and restore the lock screen:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Uninstall
```

Use different credentials:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Credential (Get-Credential)
```

## Run once by hand (no install)

Apply to your own session:

```powershell
.\DeskInfo.ps1
```

Preview only, without changing the wallpaper:

```powershell
.\DeskInfo.ps1 -NoApply -OutputPath C:\Temp\preview.png
```

Put your own wallpaper back:

```powershell
.\DeskInfo.ps1 -Restore
```

The lock screen, from an elevated prompt (`-NoApply -OutputPath` previews it too):

```powershell
.\DeskInfo.ps1 -LockScreen
.\DeskInfo.ps1 -LockScreen -Restore
```

Show only some lines, in your order: `-Fields 'OS', 'IP', 'Uptime'` (with `-LockScreen` too).

Change the look (all optional): `-FontName`, `-FontSize` (default 11), `-PanelOpacity` (0–255, default 150), `-Margin` (pixels), and `-BackgroundColor` (used when the desktop has no wallpaper).

To change the lock screen's default lines, edit `$lockScreenFields` near the top of `DeskInfo.ps1`. To add new fields or change the default order, edit the `[ordered]@{ ... }` table at the end of `Get-DeskInfoData` in `DeskInfo.ps1`. Start a value with `!` to draw it in the warning color (used for a pending reboot). To detect more roles, add a service name to `$roleMap`.

## How it works

- `Deploy-DeskInfo.ps1` copies `DeskInfo.ps1` to `C:\ProgramData\DeskInfo`. Admins can write there; Users can only read.
- It registers a scheduled task named **DeskInfo**. The task runs as the local **Users** group, so it runs in each user's own session at sign-in. Wallpaper is per user, which is why it can't simply run as SYSTEM.
- `DeskInfo.ps1` copies the user's current wallpaper to `%LOCALAPPDATA%\DeskInfo`, draws the panel on top at the primary screen's real resolution (DPI-aware, below a top taskbar if there is one), saves `wallpaper.png` and sets it.
- If the user later picks a different wallpaper, the next run uses that one as the new background.
- If a run fails, the error is written to `%LOCALAPPDATA%\DeskInfo\last-run.log`, since the task runs hidden.
- With `-LockScreen`, a second task, **DeskInfo Lock Screen**, runs as SYSTEM at startup (and on the refresh interval). It draws the panel on a solid color at the display's resolution, without the User line, saves `C:\ProgramData\DeskInfo\lockscreen-a.png` or `-b.png` (alternating, because Windows caches the image by path) and points the PersonalizationCSP registry values at it. A lock screen image set the same way before (by Intune, say) is remembered and put back on uninstall. Errors go to `C:\ProgramData\DeskInfo\lockscreen.log`.

## Limits

- The panel is placed for the **primary monitor**. Other monitors get the same image.
- A PowerShell window may flash briefly at sign-in.
- After `-Uninstall`, users who weren't signed in keep the last generated wallpaper until they change it.
- Group Policy wallpaper settings override this.
- The lock screen image relies on the PersonalizationCSP settings, which Microsoft documents for the Enterprise and Education editions. Tested on Windows 11 Enterprise 25H2; not yet on Windows Server. It shows from the next time the screen locks, and it refreshes only at startup unless `-RefreshMinutes` is set.

## Tests

Run the Pester tests (Pester 5+ and PSScriptAnalyzer). CI runs them on a Windows runner on every push:

```powershell
Invoke-Pester -Path .\Tests -Output Detailed
```
