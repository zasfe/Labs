& {
    $ErrorActionPreference = 'Stop'
    $Path = "$env:ProgramFiles\WindowsAutoUpdate"
    $TaskName = 'WindowsAutoUpdate'

    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        throw 'WindowsAutoUpdate task already exists.'
    }

    New-Item -Path $Path -ItemType Directory -Force | Out-Null

    Set-Content "$Path\Cycle.txt" 0
    Set-Content "$Path\Reboot.txt" 0
    Set-Content "$Path\Fail.txt" 0

    @'
$ErrorActionPreference = 'Stop'
$Path = $PSScriptRoot
$TaskName = 'WindowsAutoUpdate'
$LogFile = "$Path\Update.log"

function Write-Log($Message) {
    $Time = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Add-Content -Path $LogFile -Value "[$Time] $Message" -Encoding UTF8
}

function Stop-Update($Message) {
    Write-Log $Message
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    exit
}

function Invoke-UpdateReboot {
    $Reboot = [int](Get-Content "$Path\Reboot.txt")

    if ($Reboot -ge 10) {
        Stop-Update '[STOP] Maximum reboot count reached.'
    }

    $Reboot++
    Set-Content "$Path\Reboot.txt" $Reboot
    Write-Log "[REBOOT] $Reboot/10"

    Restart-Computer -Force
    exit
}

Write-Log '[START] Windows Auto Update'

if ([int](Get-Content "$Path\Reboot.txt") -gt 0) {
    Write-Log '[WAIT] Waiting 120 seconds after startup.'
    Start-Sleep -Seconds 120
}

while ($true) {
    try {
        $Cycle = [int](Get-Content "$Path\Cycle.txt")

        if ($Cycle -ge 20) {
            Stop-Update '[STOP] Maximum cycle count reached.'
        }

        $Cycle++
        Set-Content "$Path\Cycle.txt" $Cycle
        Write-Log "[CYCLE] $Cycle/20"

        $SystemInfo = New-Object -ComObject Microsoft.Update.SystemInfo

        if ($SystemInfo.RebootRequired) {
            Invoke-UpdateReboot
        }

        $Session = New-Object -ComObject Microsoft.Update.Session
        $Searcher = $Session.CreateUpdateSearcher()
        $Searcher.Online = $true

        Write-Log '[SEARCH] Searching for recommended updates.'

        $Criteria = "IsInstalled=0 and IsHidden=0 and Type='Software' and AutoSelectOnWebSites=1 and BrowseOnly=0"

        $Result = $Searcher.Search($Criteria)

        if ($Result.ResultCode -ne 2) {
            throw 'Update search failed.'
        }

        $Updates = New-Object -ComObject Microsoft.Update.UpdateColl

        foreach ($Update in $Result.Updates) {

            # Exclude feature upgrades
            if ($Update.Categories | Where-Object {
                $_.CategoryID -eq '3689bdc8-b205-4af4-8d4a-a63924c5e9d5'
            }) {
                continue
            }

            if (!$Update.EulaAccepted) {
                $Update.AcceptEula()
            }

            Write-Log "[FOUND] $($Update.Title)"
            [void]$Updates.Add($Update)
        }

        Write-Log "[INFO] Found $($Updates.Count) updates."

        if ($Updates.Count -eq 0) {
            if ((New-Object -ComObject Microsoft.Update.SystemInfo).RebootRequired) {
                Invoke-UpdateReboot
            }

            Stop-Update '[SUCCESS] All recommended updates completed.'
        }

        # Download
        Write-Log '[DOWNLOAD] Starting download.'

        $Downloader = $Session.CreateUpdateDownloader()
        $Downloader.Updates = $Updates
        $DownloadResult = $Downloader.Download()

        if ($DownloadResult.ResultCode -ne 2) {
            throw ('Download failed. HRESULT=0x{0:X8}' -f $DownloadResult.HResult)
        }

        Write-Log '[DOWNLOAD] Completed.'

        # Install
        $Installer = $Session.CreateUpdateInstaller()

        if ($Installer.IsBusy) {
            throw 'Another installation is running.'
        }

        Write-Log '[INSTALL] Starting installation.'

        $Installer.Updates = $Updates
        $InstallResult = $Installer.Install()

        for ($i = 0; $i -lt $Updates.Count; $i++) {

            $Item = $InstallResult.GetUpdateResult($i)

            $Status = @(
                'NotStarted',
                'InProgress',
                'Success',
                'PartialSuccess',
                'Failed',
                'Aborted'
            )[[int]$Item.ResultCode]

            Write-Log ('[INSTALL] {0} | 0x{1:X8} | {2}' -f `
                $Status, $Item.HResult, $Updates.Item($i).Title)
        }

        if ($InstallResult.ResultCode -ne 2) {
            throw 'Installation failed or partially succeeded.'
        }

        Set-Content "$Path\Fail.txt" 0

        Write-Log '[INSTALL] Completed.'

        if ($InstallResult.RebootRequired) {
            Invoke-UpdateReboot
        }

        Write-Log '[WAIT] Next search in 30 seconds.'
        Start-Sleep -Seconds 30
    }
    catch {
        $Fail = [int](Get-Content "$Path\Fail.txt")
        $Fail++

        Set-Content "$Path\Fail.txt" $Fail

        Write-Log "[ERROR] $($_.Exception.Message)"
        Write-Log "[RETRY] Failure count $Fail/3"

        if ($Fail -ge 3) {
            Stop-Update '[STOP] Maximum consecutive failures reached.'
        }

        Start-Sleep -Seconds 300
    }
}
'@ | Set-Content "$Path\AutoUpdate.ps1" -Encoding UTF8

    $Action = New-ScheduledTaskAction `
        -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Path\AutoUpdate.ps1`""

    $Trigger = New-ScheduledTaskTrigger -AtStartup

    $Principal = New-ScheduledTaskPrincipal `
        -UserId 'SYSTEM' `
        -LogonType ServiceAccount `
        -RunLevel Highest

    $Settings = New-ScheduledTaskSettingsSet `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit (New-TimeSpan -Hours 12) `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries

    Register-ScheduledTask `
        -TaskName $TaskName `
        -Action $Action `
        -Trigger $Trigger `
        -Principal $Principal `
        -Settings $Settings | Out-Null

    Start-ScheduledTask -TaskName $TaskName

    Write-Host '[SUCCESS] Windows Auto Update started.' -ForegroundColor Green
    Write-Host "Log: $Path\Update.log"
}
