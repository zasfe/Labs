<#
관리자 권한으로 Windows PowerShell 5.1을 열고 스크립트가 있는 폴더로 이동하세요.

1단계에서 권장 업데이트를 검색하고 다운로드합니다. 설치하거나 재부팅하지 않습니다.
    .\WindowsUpdate.ps1 -Step 1

다운로드가 완료되면 같은 컴퓨터에서 점검 시간에 2단계를 실행하세요.
설치가 모두 성공하고 재부팅이 필요하면 별도 확인 없이 즉시 재부팅합니다.
    .\WindowsUpdate.ps1 -Step 2
#>
#Requires -Version 5.1
#Requires -RunAsAdministrator
param([Parameter(Mandatory)][ValidateSet('1','2')][string]$Step)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:ProgramFiles 'WU-TwoStep'
[void][IO.Directory]::CreateDirectory($dir)
$plan = Join-Path $dir 'updates.txt'
$lock = [IO.File]::Open("$dir\run.lock",'OpenOrCreate','ReadWrite','None')
try {
    $session = New-Object -ComObject Microsoft.Update.Session
    $installer = $session.CreateUpdateInstaller()
    if ($installer.IsBusy) { throw '다른 업데이트 작업이 진행 중입니다.' }
    if ($Step -eq '1') {
        [IO.File]::Delete($plan)
    } else {
        if (!(Test-Path $plan)) { throw '먼저 1단계를 실행하세요.' }
        $ids = @(Get-Content -LiteralPath $plan)
        if (!$ids.Count) { throw '저장된 목록이 비어 있습니다.' }
        if ((New-Object -ComObject Microsoft.Update.SystemInfo).RebootRequired) {
            throw '기존 업데이트의 재부팅이 필요합니다. 재부팅 후 다시 시도하세요.'
        }
    }
    $search = $session.CreateUpdateSearcher()
    $search.Online = ($Step -eq '1')
    Write-Host "[$Step] 업데이트 목록을 확인합니다."
    $result = $search.Search("IsInstalled=0 and IsHidden=0 and Type='Software' and AutoSelectOnWebSites=1 and BrowseOnly=0")
    if ($result.ResultCode -ne 2) { throw '업데이트 검색이 완전히 성공하지 않았습니다.' }
    $batch = New-Object -ComObject Microsoft.Update.UpdateColl
    $keys = @()
    foreach ($u in $result.Updates) {
        if ($u.Categories | Where-Object { $_.CategoryID -eq '3689bdc8-b205-4af4-8d4a-a63924c5e9d5' }) { continue }
        $key = '{0}:{1}' -f $u.Identity.UpdateID,$u.Identity.RevisionNumber
        if ($Step -eq '2' -and $key -notin $ids) { continue }
        Write-Host $u.Title
        if ($Step -eq '1') {
            if (!$u.EulaAccepted) { $u.AcceptEula() }
            if (!$u.IsDownloaded) { [void]$batch.Add($u) }
        } else {
            if (!$u.IsDownloaded) { throw '다운로드 파일이 없습니다. 1단계를 다시 실행하세요.' }
            [void]$batch.Add($u)
        }
        $keys += $key
    }
    if ($Step -eq '1') {
        if (!$keys.Count) { Write-Host '대상 업데이트가 없습니다.'; return }
        if ($batch.Count) {
            Write-Host "$($batch.Count)건을 다운로드합니다."
            $dl = $session.CreateUpdateDownloader()
            $dl.Updates = $batch
            $r = $dl.Download()
            if ($r.ResultCode -ne 2) { throw ('다운로드 실패 또는 부분 성공. 0x{0:X8}' -f $r.HResult) }
        }
        [IO.File]::WriteAllLines($plan,[string[]]$keys)
        Write-Host "$($keys.Count)건의 다운로드를 확인했습니다. 설치하지 않고 종료합니다."
        return
    }
    if ($batch.Count -ne $ids.Count) { throw '대상이 변경되었습니다. 1단계를 다시 실행하세요.' }
    Write-Host "$($batch.Count)건을 설치합니다."
    $installer.Updates = $batch
    $r = $installer.Install()
    for ($i=0; $i -lt $batch.Count; $i++) {
        $item = $r.GetUpdateResult($i)
        $status = @('미시작','진행 중','성공','부분 성공','실패','취소')[[int]$item.ResultCode]
        Write-Host ('[{0}] 0x{1:X8} {2}' -f $status,$item.HResult,$batch.Item($i).Title)
    }
    if ($r.ResultCode -ne 2) { throw "설치가 일부 또는 전부 실패했습니다. 재부팅 필요 여부는 $($r.RebootRequired)입니다. 자동 재부팅을 생략합니다." }
    [IO.File]::Delete($plan)
    if ($r.RebootRequired) {
        Write-Host '설치를 완료했습니다. 지금 재부팅합니다.'
        Restart-Computer
    } else { Write-Host '설치를 완료했습니다. 재부팅이 필요하지 않습니다.' }
} finally { $lock.Dispose() }
