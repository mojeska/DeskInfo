# DeskInfo

[![CI](https://github.com/mojeska/DeskInfo/actions/workflows/ci.yml/badge.svg)](https://github.com/mojeska/DeskInfo/actions/workflows/ci.yml)

A BGInfo-style wallpaper. It draws computer name, server role (DC, Veeam, DNS, DHCP, CA, IIS, Hyper-V, SQL), OS and build, install date, last patch, pending reboot, IPs, gateway, DNS, CPU, memory, disks, boot time, and uptime in the top-right corner. It can put the same panel on the lock screen, and it deploys to remote servers over WinRM. Plain PowerShell: no install, no compiled binary.

For a gentler, step-by-step introduction, see [DeskInfo: Put Your Server's Vital Signs Right on the Wallpaper](https://ms-bob.com/2026/12/deskinfo-put-your-servers-vital-signs-right-on-the-wallpaper) on ms-bob.com.

On the desktop (top-right corner, over the existing wallpaper):

![DeskInfo panel on the desktop wallpaper](docs/desktop.png)

On the lock screen (the default short list, since anyone walking past can read it):

![DeskInfo panel on the Windows lock screen](docs/lockscreen.png)

Both taken on a Windows 11 VM in Parallels, which explains the "Apple Silicon" CPU.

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

A list of servers from a file works the same way:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName (Get-Content .\servers.txt)
```

Install on this machine (elevated prompt):

```powershell
.\Deploy-DeskInfo.ps1
```

Also refresh hourly while users are signed in, not just at sign-in:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01, SRV02 -RefreshMinutes 60
```

Also put the panel on the lock and sign-in screen:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01, SRV02 -RefreshMinutes 60 -LockScreen
```

Pick the lines and their order. Anyone walking past can read the lock screen, so it shows only **Role, OS, and IP** by default (no point advertising the patch level); the wallpaper shows everything:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Fields 'OS', 'IP', 'Last patch' -LockScreen -LockScreenFields 'OS', 'Role', 'IP', 'Uptime'
```

Field names (any case): User, Domain, Role, OS, Build, Installed, Last patch, Reboot, IP, Gateway, DNS, CPU, Memory, Disks, Boot time, and Uptime. User isn't offered on the lock screen, since it runs as SYSTEM and would just show the computer account. A misspelled name stops the deploy before any server is touched.

Push a new version of `DeskInfo.ps1` and refresh now (the lock screen too, if it's installed). This keeps the schedule, the lock screen, and the fields from the install; installing again without them drops them, and restores the previous lock screen:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Update
```

Remove it, give signed-in users their old wallpaper back, and restore the lock screen:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Uninstall
```

Use different credentials:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName SRV01 -Credential (Get-Credential)
```

## Shared settings file

One file for the whole team, so 100 servers don't end up with 100 slightly different panels. [`DeskInfo.example.psd1`](DeskInfo.example.psd1) has every setting with comments; copy it to a share as `DeskInfo.psd1`, edit, and deploy with it:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName (Get-Content .\servers.txt) -LockScreen -ConfigPath \\FS01\IT\DeskInfo.psd1
```

It holds `Fields`, `LockScreenFields`, `FontName`, `FontSize`, `BackgroundColor`, `Margin`, and `PanelOpacity`. Anything left out keeps its default, and options on the command line win over the file. It's a PowerShell data file, so comments are fine but commands aren't (PowerShell refuses to load it). The file is checked before any server is touched; a misspelled setting, an unknown field, or a number out of range stops the deploy.

Each server keeps its own copy next to `DeskInfo.ps1`, so the share only has to be reachable at deploy time. To roll out a change, edit the file and push it:

```powershell
.\Deploy-DeskInfo.ps1 -ComputerName (Get-Content .\servers.txt) -Update -ConfigPath \\FS01\IT\DeskInfo.psd1
```

`-Update` without `-ConfigPath` keeps the copy on the server. Installing again without it removes the copy.

## Check on it

The tasks run hidden, so a failure doesn't announce itself. `Get-DeskInfoStatus.ps1` asks each server how things are going, without changing anything:

```powershell
.\Get-DeskInfoStatus.ps1 -ComputerName (Get-Content .\servers.txt) |
    Format-Table ComputerName, ScriptCurrent, LastResult, UsersOK, UserErrors, LockResult, LockLog
```

You get one line per server. **ScriptCurrent** compares the server's `DeskInfo.ps1` with the copy next to this script, so anything still on an older version shows False (empty means DeskInfo isn't there at all). It also shows both tasks' last run and result, the fields and refresh interval they were installed with, how many users' last run went fine (UsersOK), any user errors, and the lock screen image Windows is pointed at. A server WinRM can't reach gets an **Error** instead.

For the whole picture, `Export-Csv .\deskinfo-status.csv -NoTypeInformation` works too. The user counts come from each profile's `last-run.log`, so someone who hasn't signed in since an update still counts with their last result (and reading other users' logs needs local admin on the server).

## Run once by hand (no install)

Apply to the current session:

```powershell
.\DeskInfo.ps1
```

Preview only, without changing the wallpaper:

```powershell
.\DeskInfo.ps1 -NoApply -OutputPath C:\Temp\preview.png
```

Put the original wallpaper back:

```powershell
.\DeskInfo.ps1 -Restore
```

The lock screen, from an elevated prompt (`-NoApply -OutputPath` previews it too):

```powershell
.\DeskInfo.ps1 -LockScreen
.\DeskInfo.ps1 -LockScreen -Restore
```

Only some lines, in this order:

```powershell
.\DeskInfo.ps1 -Fields 'OS', 'IP', 'Uptime'
```

A `DeskInfo.psd1` next to the script is read too, or one named with `-ConfigPath`.

Look (all optional): `-FontName`, `-FontSize` (default 11), `-PanelOpacity` (0-255, default 150), `-Margin` (pixels), and `-BackgroundColor` (used when the desktop has no wallpaper, and on the lock screen).

The lock screen's default lines are in `$lockScreenFields` near the top of `DeskInfo.ps1`. New fields and the default order are in the `[ordered]@{ ... }` table at the end of `Get-DeskInfoData`. A value starting with `!` is drawn in the warning color (used for a pending reboot). More roles can be detected by adding a service name to `$roleMap`.

## How it works

- `Deploy-DeskInfo.ps1` copies `DeskInfo.ps1` (and `DeskInfo.psd1`, if given) to `C:\ProgramData\DeskInfo`. Admins can write there; Users can only read.
- It registers a scheduled task named **DeskInfo**. The task runs as the local **Users** group, so it runs in each user's own session at sign-in. Wallpaper is per user, which is why it can't simply run as SYSTEM.
- `DeskInfo.ps1` copies the user's current wallpaper to `%LOCALAPPDATA%\DeskInfo`, draws the panel on top at the primary screen's real resolution (DPI-aware, below a top taskbar if there is one), saves `wallpaper.png`, and sets it.
- If the user later picks a different wallpaper, the next run uses that one as the new background.
- If a run fails, the error is written to `%LOCALAPPDATA%\DeskInfo\last-run.log`, since the task runs hidden.
- With `-LockScreen`, a second task, **DeskInfo Lock Screen**, runs as SYSTEM at startup (and on the refresh interval). It draws the panel on a solid color at the display's resolution, saves `C:\ProgramData\DeskInfo\lockscreen-a.png` or `-b.png`, and points the PersonalizationCSP registry values at it. It alternates between the two names because Windows caches the image by path (reusing one name means the old image hangs around). A lock screen image set the same way before (by Intune, say) is remembered and put back on uninstall. Errors go to `C:\ProgramData\DeskInfo\lockscreen.log`.

## Limits

- The panel is placed for the **primary monitor**. Other monitors get the same image.
- A PowerShell window may flash briefly at sign-in.
- After `-Uninstall`, users who weren't signed in keep the last generated wallpaper until they change it.
- Group Policy wallpaper settings override this.
- The lock screen relies on the PersonalizationCSP settings, which Microsoft documents for the Enterprise and Education editions. I've tested it on Windows 11 Enterprise 25H2 and on the Windows Servers in my lab, and it works on both.
- Windows picks up a new lock screen image the next time the screen locks. A server that's already sitting at the sign-in screen when DeskInfo is installed keeps showing the old image until someone signs in and back out (a restart should do it too). I believe that's Windows holding on to the image it already loaded, not something DeskInfo can nudge.
- The lock screen only refreshes at startup unless `-RefreshMinutes` is set (so uptime on it goes stale).

## Tests

Run the Pester tests (Pester 5+ and PSScriptAnalyzer). CI runs them on a Windows runner on every push:

```powershell
Invoke-Pester -Path .\Tests -Output Detailed
```
