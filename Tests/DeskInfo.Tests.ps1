# Quality gates plus real runs on a Windows runner: data collection, image rendering
# in Windows PowerShell 5.1 (what the scheduled task uses), and deploy parameter handling.

BeforeAll {
    $root     = Join-Path $PSScriptRoot '..'
    $deskInfo = Join-Path $root 'DeskInfo.ps1'
    $deploy   = Join-Path $root 'Deploy-DeskInfo.ps1'
    $status   = Join-Path $root 'Get-DeskInfoStatus.ps1'
}

Describe 'Script help' -ForEach @(
    @{ Name = 'DeskInfo.ps1' }
    @{ Name = 'Deploy-DeskInfo.ps1' }
    @{ Name = 'Get-DeskInfoStatus.ps1' }
) {
    BeforeAll { $help = Get-Help (Join-Path $PSScriptRoot "..\$Name") -Full }

    It '<Name> has a synopsis' { $help.Synopsis | Should -Not -BeNullOrEmpty }
    It '<Name> has a description' { $help.Description.Text | Should -Not -BeNullOrEmpty }
    It '<Name> has at least one example' { @($help.Examples.Example).Count | Should -BeGreaterThan 0 }
}

Describe 'PSScriptAnalyzer' {
    It 'reports no warnings or errors' {
        $settings = Join-Path $root 'PSScriptAnalyzerSettings.psd1'
        $issues = foreach ($script in $deskInfo, $deploy, $status) {
            Invoke-ScriptAnalyzer -Path $script -Severity Warning, Error -Settings $settings
        }
        $issues | ForEach-Object { Write-Host "$($_.ScriptName):$($_.Line) $($_.RuleName) $($_.Message)" }
        $issues | Should -BeNullOrEmpty
    }
}

Describe 'Get-DeskInfoData' -Skip:(-not $IsWindows) {
    BeforeAll {
        . $deskInfo
        $data = Get-DeskInfoData
    }

    It 'returns the expected fields in order' {
        @($data.Keys) | Should -Be @('User', 'Domain', 'Role', 'OS', 'Build', 'Installed', 'Last patch', 'Reboot',
            'IP', 'Gateway', 'DNS', 'CPU', 'Memory', 'Disks', 'Boot time', 'Uptime')
    }
    It 'reports a Windows OS and a numeric build' {
        $data['OS'] | Should -Match 'Windows'
        $data['Build'] | Should -Match '^\d+\.\d+$'
    }
    It 'always reports at least one role' {
        @($data['Role']).Count | Should -BeGreaterThan 0
    }
    It 'reports dates as yyyy-MM-dd' {
        $data['Installed'] | Should -Match '^\d{4}-\d{2}-\d{2}$'
        $data['Boot time'] | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$'
    }
    It 'reports pending reboot as No or a flagged Yes' {
        $data['Reboot'] | Should -Match '^(No|!Yes \(.+\))$'
    }
    It 'lists only IPv4 addresses, without link-local ones' {
        foreach ($ip in @($data['IP'])) {
            $ip | Should -Match '^\d+\.\d+\.\d+\.\d+$'
            $ip | Should -Not -BeLike '169.254.*'
        }
    }
    It 'lists at least one fixed disk' {
        @($data['Disks'])[0] | Should -Match '^[A-Z]:  [\d,]+ GB free of [\d,]+ GB$'
    }
    It 'leaves out the user for the lock screen' {
        $lock = Get-DeskInfoData -NoUser
        @($lock.Keys) | Should -Not -Contain 'User'
        @($lock.Keys)[0] | Should -Be 'Domain'
    }
    It 'reads a display size for the lock screen' {
        $size = Get-DisplaySize
        $size[0] | Should -BeGreaterThan 0
        $size[1] | Should -BeGreaterThan 0
    }
}

Describe 'Rendering in Windows PowerShell 5.1' -Skip:(-not $IsWindows) {
    It 'writes a PNG without changing the wallpaper' {
        $out = Join-Path $TestDrive 'preview.png'
        $before = (Get-ItemProperty 'HKCU:\Control Panel\Desktop').Wallpaper

        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $deskInfo -NoApply -OutputPath $out
        $LASTEXITCODE | Should -Be 0
        Test-Path $out | Should -BeTrue

        Add-Type -AssemblyName System.Drawing
        $img = [System.Drawing.Image]::FromFile($out)
        try {
            $img.Width | Should -BeGreaterThan 0
            $img.Height | Should -BeGreaterThan 0
        } finally { $img.Dispose() }

        (Get-ItemProperty 'HKCU:\Control Panel\Desktop').Wallpaper | Should -Be $before
    }

    It 'writes a lock screen PNG at the display size without setting it' {
        $out = Join-Path $TestDrive 'lock.png'
        $csp = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
        $before = (Get-ItemProperty $csp -ErrorAction SilentlyContinue).LockScreenImagePath

        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $deskInfo -LockScreen -NoApply -OutputPath $out
        $LASTEXITCODE | Should -Be 0

        . $deskInfo
        $size = Get-DisplaySize
        Add-Type -AssemblyName System.Drawing
        $img = [System.Drawing.Image]::FromFile($out)
        try {
            $img.Width | Should -Be $size[0]
            $img.Height | Should -Be $size[1]
        } finally { $img.Dispose() }

        (Get-ItemProperty $csp -ErrorAction SilentlyContinue).LockScreenImagePath | Should -Be $before
    }
}

Describe 'Lock screen settings' -Skip:(-not $IsWindows) {
    BeforeAll {
        . $deskInfo
        # Stand-ins for the real keys and folder, so the tests never touch the lock screen.
        $cspKey   = 'HKCU:\Software\DeskInfoTest\PersonalizationCSP'
        $stateKey = 'HKCU:\Software\DeskInfoTest\State\LockScreen'
        $stateDir = $TestDrive
        function Get-Csp { Get-ItemProperty -Path $cspKey -ErrorAction SilentlyContinue }
    }
    AfterEach { Remove-Item -Path 'HKCU:\Software\DeskInfoTest' -Recurse -Force -ErrorAction SilentlyContinue }

    It 'alternates image files and removes the old one' {
        $first = Get-LockScreenPath
        New-Item -Path $first -ItemType File | Out-Null
        Set-LockScreenImage -Path $first
        $second = Get-LockScreenPath
        $second | Should -Not -Be $first
        New-Item -Path $second -ItemType File | Out-Null
        Set-LockScreenImage -Path $second
        (Get-Csp).LockScreenImagePath | Should -Be $second
        (Get-Csp).LockScreenImageStatus | Should -Be 1
        Test-Path $first | Should -BeFalse
    }
    It 'restores to nothing when nothing was set before' {
        Set-LockScreenImage -Path (Get-LockScreenPath)
        Restore-LockScreen
        (Get-Csp).LockScreenImagePath | Should -BeNullOrEmpty
        Test-Path $stateKey | Should -BeFalse
    }
    It 'restores the image set before, including one set while DeskInfo was active' {
        New-Item -Path $cspKey -Force | Out-Null
        Set-ItemProperty -Path $cspKey -Name LockScreenImagePath -Value 'C:\first.jpg'
        Set-LockScreenImage -Path (Get-LockScreenPath)
        Set-ItemProperty -Path $cspKey -Name LockScreenImagePath -Value 'C:\second.jpg'
        Set-ItemProperty -Path $cspKey -Name LockScreenImageStatus -Value 1 -Type DWord
        Set-LockScreenImage -Path (Get-LockScreenPath)
        Restore-LockScreen
        (Get-Csp).LockScreenImagePath | Should -Be 'C:\second.jpg'
        (Get-Csp).LockScreenImageStatus | Should -BeOfType [int]
    }
}

Describe 'Select-DeskInfoField' {
    BeforeAll {
        # Just this function: dot-sourcing the whole script needs Windows.
        $ast = [Management.Automation.Language.Parser]::ParseFile($deskInfo, [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Select-DeskInfoField' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        $data = [ordered]@{ User = 'u'; Role = 'r'; OS = 'o'; 'Last patch' = 'p'; IP = 'i' }
    }

    It 'keeps the order given, whatever the case' {
        @((Select-DeskInfoField -Data $data -Fields 'ip', 'last PATCH').Keys) | Should -Be @('IP', 'Last patch')
    }
    It 'takes one comma-separated string, as a scheduled task passes it' {
        @((Select-DeskInfoField -Data $data -Fields 'OS, Role').Keys) | Should -Be @('OS', 'Role')
    }
    It 'names the valid fields when one is unknown' {
        { Select-DeskInfoField -Data $data -Fields 'OS', 'Nope' } | Should -Throw "*'Nope'*User, Role, OS, Last patch, IP*"
    }
}

Describe 'Read-DeskInfoConfig' {
    BeforeAll {
        $ast = [Management.Automation.Language.Parser]::ParseFile($deskInfo, [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Read-DeskInfoConfig' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        function New-Config([string]$Text) {
            $path = Join-Path $TestDrive "$([guid]::NewGuid()).psd1"
            Set-Content -Path $path -Value $Text
            $path
        }
    }

    It 'reads the example file' {
        $config = Read-DeskInfoConfig -Path (Join-Path $root 'DeskInfo.example.psd1')
        @($config.LockScreenFields) | Should -Be @('Role', 'OS', 'IP')
        $config.PanelOpacity | Should -Be 150
    }
    It 'refuses a misspelled setting' {
        { Read-DeskInfoConfig -Path (New-Config "@{ Feilds = 'OS' }") } | Should -Throw "*unknown setting 'Feilds'*"
    }
    It 'refuses a number out of range' {
        { Read-DeskInfoConfig -Path (New-Config '@{ PanelOpacity = 300 }') } | Should -Throw '*PanelOpacity must be a number from 0 to 255*'
    }
    It 'refuses commands in the file' {
        { Read-DeskInfoConfig -Path (New-Config '@{ Fields = (Get-Date) }') } | Should -Throw
    }
}

Describe 'DeskInfo.ps1 parameters' {
    BeforeAll { $sets = (Get-Command $deskInfo).ParameterSets }

    It 'takes -LockScreen when building and when restoring' {
        foreach ($name in 'Build', 'Restore') {
            ($sets | Where-Object Name -eq $name).Parameters.Name | Should -Contain 'LockScreen'
        }
    }
    It 'keeps -NoApply out of -Restore' {
        ($sets | Where-Object Name -eq 'Restore').Parameters.Name | Should -Not -Contain 'NoApply'
    }
}

Describe 'Deploy-DeskInfo.ps1 parameters' {
    It 'rejects -Update and -Uninstall together' {
        { & $deploy -Update -Uninstall } | Should -Throw '*Parameter set cannot be resolved*'
    }
    It 'rejects -RefreshMinutes with -Update' {
        { & $deploy -RefreshMinutes 60 -Update } | Should -Throw '*Parameter set cannot be resolved*'
    }
    It 'rejects -LockScreen with -Update' {
        { & $deploy -LockScreen -Update } | Should -Throw '*Parameter set cannot be resolved*'
    }
    It 'rejects -LockScreen with -Uninstall' {
        { & $deploy -LockScreen -Uninstall } | Should -Throw '*Parameter set cannot be resolved*'
    }
    It 'rejects -LockScreenFields without -LockScreen' {
        { & $deploy -LockScreenFields OS } | Should -Throw '*needs -LockScreen*'
    }
    It 'rejects an unknown field before contacting any server' {
        { & $deploy -Fields 'OS', 'Nope' -ComputerName nohost.invalid } | Should -Throw "*unknown field 'Nope'*"
    }
    It 'keeps the User line off the lock screen' {
        { & $deploy -LockScreen -LockScreenFields User -ComputerName nohost.invalid } | Should -Throw "*unknown field 'User'*"
    }
    It 'rejects -ConfigPath with -Uninstall' {
        { & $deploy -ConfigPath x.psd1 -Uninstall } | Should -Throw '*Parameter set cannot be resolved*'
    }
    It 'checks the fields in a settings file before contacting any server' {
        $path = Join-Path $TestDrive 'bad-fields.psd1'
        Set-Content -Path $path -Value "@{ LockScreenFields = 'OS', 'User' }"
        { & $deploy -LockScreen -ConfigPath $path -ComputerName nohost.invalid } | Should -Throw "*LockScreenFields: unknown field 'User'*"
    }
    It 'rejects a refresh interval over a day' {
        { & $deploy -RefreshMinutes 2000 } | Should -Throw '*2000*'
    }
}

BeforeDiscovery {
    # -Skip is decided at discovery, before any BeforeAll runs.
    $isAdmin = $IsWindows -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

Describe 'Get-DeskInfoStatus.ps1' -Skip:(-not $IsWindows) {

    It 'reports a computer without DeskInfo' {
        $row = & $status
        $row.ComputerName | Should -Be $env:COMPUTERNAME
        $row.Installed | Should -BeFalse
        $row.ScriptCurrent | Should -BeNullOrEmpty
        $row.Error | Should -BeNullOrEmpty
    }

    It 'sees a deployed copy as current, with its fields and refresh' -Skip:(-not $isAdmin) {
        try {
            & $deploy -RefreshMinutes 30 -Fields 'OS', 'IP' -LockScreen | Out-Null
            $row = & $status
            $row.Installed | Should -BeTrue
            $row.ScriptCurrent | Should -BeTrue
            $row.Refresh | Should -Be 30
            $row.Fields | Should -Be 'OS,IP'
            $row.LockScreen | Should -BeTrue
            $row.LockFields | Should -Be 'default'
        } finally {
            & $deploy -Uninstall | Out-Null
        }
    }

    It 'sees an edited copy as out of date' -Skip:(-not $isAdmin) {
        try {
            & $deploy | Out-Null
            Add-Content -Path (Join-Path $env:ProgramData 'DeskInfo\DeskInfo.ps1') -Value '# older'
            (& $status).ScriptCurrent | Should -BeFalse
        } finally {
            & $deploy -Uninstall | Out-Null
        }
    }
}
