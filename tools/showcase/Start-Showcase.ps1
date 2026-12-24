# Copyright (c) 2026 Meherab Hossain. All rights reserved. See LICENSE.
# One double-click: demo server, phone, three apps. Nothing leaves this PC.
#   Start-Showcase.ps1            start, or bring back a running showcase
#   Start-Showcase.ps1 -Reset     put the story back to its first scene
#   Start-Showcase.ps1 -Stop      close the phone and the demo server
param([switch]$Reset, [switch]$Stop)
$ErrorActionPreference = 'Stop'
$home_ = $PSScriptRoot
$sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
$adb = Join-Path $sdk 'platform-tools\adb.exe'
$emu = Join-Path $sdk 'emulator\emulator.exe'
$avd = 'Afya_Showcase'
$url = 'http://127.0.0.1:8787'
$ids = [ordered]@{ PATIENT = 'app.afyamkononi.demo.patient'; DOCTOR = 'app.afyamkononi.demo.doctor'; PEER = 'app.afyamkononi.demo.peer' }

function Say($text) { Write-Host "  $text" }
function Adb { $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; try { & $adb @args 2>$null } finally { $ErrorActionPreference = $old } }
function Test-Server { try { (Invoke-RestMethod "$url/demo/health" -TimeoutSec 2).data.ok -eq $true } catch { $false } }
# The showcase phone only: another emulator may be running too.
function Get-Phone {
    foreach ($line in (Adb devices)) {
        if ($line -match '^(emulator-\d+)\s+device') {
            $serial = $Matches[1]
            if ((Adb -s $serial emu avd name | Select-Object -First 1) -match "^$avd") { return $serial }
        }
    }
}

if ($Stop) {
    $phone = Get-Phone
    if ($phone) { Adb -s $phone emu kill | Out-Null; Say 'Phone closed.' }
    $pidFile = Join-Path $home_ 'server.pid'
    if (Test-Path $pidFile) {
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$([int](Get-Content $pidFile))"
        if ($p -and $p.CommandLine -match 'demo_server\.py') { Stop-Process -Id $p.ProcessId -Force }
        Remove-Item $pidFile
        Say 'Demo server closed.'
    }
    return
}

Write-Host "`n  AfyaMkononi showcase`n"
if (-not (Test-Server)) {
    Say 'Starting the demo server...'
    # The real Python, not the Microsoft Store stand-in; without a window when it can.
    $python = (Get-Command python.exe -All | Where-Object { $_.Source -notmatch 'WindowsApps' } | Select-Object -First 1).Source
    $python = (& $python -c 'import sys; print(sys.executable)').Trim()
    $quiet = Join-Path (Split-Path $python) 'pythonw.exe'
    if (Test-Path $quiet) { $python = $quiet }
    $p = Start-Process $python -ArgumentList "`"$(Join-Path $home_ 'server\demo_server.py')`"" -WindowStyle Hidden -PassThru -WorkingDirectory (Join-Path $home_ 'server')
    Set-Content (Join-Path $home_ 'server.pid') $p.Id
    for ($i = 0; $i -lt 40 -and -not (Test-Server); $i++) { Start-Sleep -Milliseconds 250 }
    if (-not (Test-Server)) { throw 'The demo server did not start.' }
}
# Visits are set around the clock, so a story from this morning is stale by now.
$age = [DateTimeOffset]::UtcNow - [DateTimeOffset]::Parse((Invoke-RestMethod "$url/demo/health").data.since)
if ($age.TotalMinutes -lt 2 -or $age.TotalHours -gt 3) { $Reset = $true }
if ($Reset) { Invoke-RestMethod "$url/demo/reset" -Method Post | Out-Null; Say 'The story is at its first scene.' }

Adb start-server | Out-Null
$phone = Get-Phone
if (-not $phone) {
    Say 'Starting the phone (about half a minute)...'
    Start-Process $emu -ArgumentList '-avd', $avd, '-gpu', 'host', '-no-boot-anim' -WindowStyle Hidden | Out-Null
    for ($i = 0; $i -lt 180; $i++) {
        $phone = Get-Phone
        if ($phone -and "$(Adb -s $phone shell getprop sys.boot_completed)".Trim() -eq '1') { break }
        Start-Sleep -Seconds 1
    }
    if (-not $phone) { throw 'The phone did not start. Close other emulators and try again.' }
}
foreach ($role in $ids.Keys) {
    $id = $ids[$role]
    $apk = Join-Path $home_ "apps\afya-showcase-$role.apk"
    $mark = Join-Path $home_ "apps\$role.installed"
    $stamp = (Get-Item $apk).LastWriteTimeUtc.Ticks
    if (-not (Adb -s $phone shell pm path $id) -or -not (Test-Path $mark) -or (Get-Content $mark) -ne "$stamp") {
        Say "Installing the $($role.ToLower()) app..."
        $done = Adb -s $phone install -r -g $apk
        if ("$done" -notmatch 'Success') { throw "The $role app could not be installed: $done" }
        Set-Content $mark $stamp
    }
    Adb -s $phone shell dumpsys deviceidle whitelist "+$id" | Out-Null
}
if ($Reset) {
    # Each app forgets the last meeting and opens signed in, with nothing left to allow.
    foreach ($id in $ids.Values) {
        Adb -s $phone shell pm clear $id | Out-Null
        foreach ($need in 'POST_NOTIFICATIONS', 'CAMERA', 'RECORD_AUDIO') { Adb -s $phone shell pm grant $id "android.permission.$need" | Out-Null }
    }
}
# Smooth and awake for a meeting, on Kenyan time, with a prescription in the gallery.
Adb -s $phone shell 'settings put system screen_off_timeout 1800000; svc power stayon true; settings put global captive_portal_mode 0; cmd alarm set-timezone Africa/Nairobi' | Out-Null
foreach ($photo in 'prescription.jpg', 'intake.jpg') {
    if (-not (Adb -s $phone shell ls "/sdcard/Pictures/$photo")) {
        Adb -s $phone push (Join-Path $home_ "server\media\$photo") "/sdcard/Pictures/$photo" | Out-Null
        Adb -s $phone shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file:///sdcard/Pictures/$photo" | Out-Null
    }
}
Adb -s $phone shell am start -n "$($ids.PATIENT)/app.afyamkononi.patient.MainActivity" | Out-Null
Say 'Ready. Afya Patient is open; Afya Doctor and Afya Peer are on the home screen.'
