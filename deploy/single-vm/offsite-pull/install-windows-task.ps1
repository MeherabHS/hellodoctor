# Registers the Windows scheduled task that pulls the encrypted backups
# (deploy/single-vm/offsite-pull/README.md). Run once in PowerShell, as the
# Windows user who holds the keys:
#
#   powershell -ExecutionPolicy Bypass -File install-windows-task.ps1
#
# The task runs daily at 12:00 and at every logon, catches up when the PC was
# off (StartWhenAvailable), needs a network, and runs Git Bash hidden through
# a small VBScript launched by Windows' own wscript.exe (no window, waits for
# the result, no administrator rights needed). Not used: conhost --headless
# exits without running the command yet reports success; an S4U task needs
# administrator rights. It copies pull-backups.sh to
# %USERPROFILE%\.afyamkononi so the task does not depend on this checkout.
param(
    [string]$Dest = 'E:\AfyaMkononi-Backups',
    [int]$KeepDays = 30,
    [string]$Time = '12:00'
)
$ErrorActionPreference = 'Stop'

$bash = 'C:\Program Files\Git\bin\bash.exe'
if (-not (Test-Path $bash)) { throw "Git Bash not found at $bash" }

$home_ = Join-Path $env:USERPROFILE '.afyamkononi'
New-Item -ItemType Directory -Force -Path $home_ | Out-Null
$script = Join-Path $home_ 'pull-backups.sh'
# LF line endings: bash must not see \r.
$text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'pull-backups.sh')) -replace "`r`n", "`n"
[IO.File]::WriteAllText($script, $text, (New-Object Text.UTF8Encoding $false))

foreach ($f in @("$env:USERPROFILE\.ssh\afyamkononi_backup_pull", "$home_\backup-key.pem", "$home_\backup-cert.pem")) {
    if (-not (Test-Path $f)) { Write-Warning "missing: $f" }
}

$destPosix = '/' + $Dest.Substring(0, 1).ToLower() + ($Dest.Substring(2) -replace '\\', '/')
$scriptPosix = '/' + $script.Substring(0, 1).ToLower() + ($script.Substring(2) -replace '\\', '/')
$inner = "AFYA_BACKUP_DEST='$destPosix' AFYA_BACKUP_KEEP_DAYS=$KeepDays bash '$scriptPosix'"

# Hidden launcher: wscript runs bash with window style 0 and returns its exit code.
$vbs = Join-Path $home_ 'run-hidden.vbs'
$cmd = '"' + $bash + '" -lc "' + $inner + '"'
$vbsText = "Set sh = CreateObject(""WScript.Shell"")`r`n" +
           "WScript.Quit sh.Run(""" + ($cmd -replace '"', '""') + """, 0, True)`r`n"
[IO.File]::WriteAllText($vbs, $vbsText, (New-Object Text.ASCIIEncoding))
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wscript.exe" -Argument "//B //Nologo `"$vbs`""
$triggers = @(
    (New-ScheduledTaskTrigger -Daily -At $Time),
    (New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME")
)
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName 'AfyaMkononi backup pull' -Action $action -Trigger $triggers `
    -Settings $settings -Principal $principal -Force -ErrorAction Stop `
    -Description "Downloads the encrypted AfyaMkononi nightly backups to $Dest (keeps $KeepDays days)." | Out-Null

Write-Output "Registered 'AfyaMkononi backup pull': daily at $Time and at logon -> $Dest ($KeepDays days)."
Write-Output "Run it now with: Start-ScheduledTask -TaskName 'AfyaMkononi backup pull'"
