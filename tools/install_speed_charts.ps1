# Install a per-user, non-elevated task. Rerun after reviewing any updater changes.
[CmdletBinding()]
param([string] $Dumps)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $Dumps) { $Dumps = Join-Path $repo 'game dumps' }
$Dumps = (Get-Item -LiteralPath $Dumps).FullName
if (-not (Test-Path -LiteralPath $Dumps -PathType Container)) { throw 'Choose a report folder.' }
$python = (Get-Command pythonw.exe -CommandType Application | Select-Object -First 1).Source
$null = Get-Command git.exe, gh.exe -CommandType Application
$console = Join-Path (Split-Path -Parent $python) 'python.exe'
& $console -I -B -c 'import sys; sys.exit(sys.version_info < (3,12))'
if ($LASTEXITCODE -ne 0) { throw 'Python 3.12 or newer is required.' }

$name = 'Game Dumper - Speed Charts'
$state = Join-Path $env:LOCALAPPDATA 'GameDumperCharts'
$scriptPath = Join-Path $state 'speed_charts.py'
$existing = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
if ($existing -and ($existing.Actions.Count -ne 1 -or
        -not $existing.Actions[0].Arguments.Contains('"' + $scriptPath + '"'))) {
    throw 'A different task already uses this name.'
}
$null = New-Item -ItemType Directory -Path $state -Force
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'speed_charts.py') -Destination $scriptPath -Force

$arguments = '-I -B "{0}" --repo "{1}" --dumps "{2}" --publish' -f $scriptPath, $repo, $Dumps
$action = New-ScheduledTaskAction -Execute $python -Argument $arguments -WorkingDirectory $state
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
$who = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$principal = New-ScheduledTaskPrincipal -UserId $who -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
$description = 'Check finished Game Dumper reports. Publish only the README timing section and its graph to the Game Dumper repo.'
Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Description $description -Force | Select-Object TaskName, State
Start-ScheduledTask -TaskName $name
