# DeskInfo settings. Copy to DeskInfo.psd1 and pass it to Deploy-DeskInfo.ps1 -ConfigPath, which
# puts it next to DeskInfo.ps1 on each server (-Update pushes a changed copy). Every setting is
# optional; anything left out uses the default, and command-line options win over this file.
# This is a PowerShell data file: plain values only, no commands.
@{
    # Lines on the wallpaper, in this order. Default: all of them.
    # User, Domain, Role, OS, Build, Installed, Last patch, Reboot, IP, Gateway, DNS, CPU,
    # Memory, Disks, Boot time, Uptime
    Fields           = 'Domain', 'Role', 'OS', 'Build', 'Last patch', 'Reboot', 'IP', 'Uptime'

    # Lines on the lock screen (with -LockScreen), which anyone at the machine can see.
    # Default: Role, OS, IP. User isn't available there.
    LockScreenFields = 'Role', 'OS', 'IP'

    # Look
    FontName         = 'Segoe UI'
    FontSize         = 11         # points; the computer name is drawn larger
    BackgroundColor  = '#1F3A5F'  # when there's no wallpaper, and on the lock screen
    Margin           = 24         # pixels from the top and right edges
    PanelOpacity     = 150        # 0 (invisible) to 255 (solid black)
}
