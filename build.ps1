# Сборка «Системного виджета»: программа → самопроверка → инсталлятор.
# Запуск: двойной щелчок по build.cmd. Журнал пишется в build.log.
param([switch]$NoPause)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Set-Location $PSScriptRoot
$log = Join-Path $PSScriptRoot 'build.log'
"SystemWidget build $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" | Out-File $log -Encoding utf8

function Stop-Build([string]$message) {
    "`nОШИБКА: $message" | Out-File $log -Append -Encoding utf8
    Write-Host "Ошибка: $message. Журнал: $log" -ForegroundColor Red
    if (-not $NoPause) { Read-Host 'Нажмите Enter для выхода' }
    exit 1
}

function Step([string]$name, [scriptblock]$cmd) {
    Write-Host ''
    Write-Host "==> $name" -ForegroundColor Cyan
    "`n==> $name" | Out-File $log -Append -Encoding utf8
    & $cmd 2>&1 | Tee-Object -FilePath $log -Append
    if ($LASTEXITCODE -ne 0) { Stop-Build "шаг «$name» (код $LASTEXITCODE)" }
}

$version = ([xml](Get-Content app\SystemWidget.csproj -Raw)).Project.PropertyGroup.Version | Where-Object { $_ } | Select-Object -First 1
if (-not $version) { Stop-Build 'не найдена версия в app\SystemWidget.csproj' }
Write-Host "Версия $version"

Step 'Сборка (Release)' { dotnet build app\SystemWidget.csproj -c Release -nologo }

# Самопроверка собранного exe: все показатели Windows должны обновиться.
$exe = Join-Path $PSScriptRoot 'app\bin\Release\net48\SystemWidget.exe'
$report = Join-Path $PSScriptRoot 'artifacts\check-report.txt'
[void](New-Item -ItemType Directory -Force -Path (Split-Path $report))
Step 'Самопроверка' {
    $process = Start-Process $exe -ArgumentList "--check --report `"$report`"" -PassThru -Wait
    Get-Content $report -Encoding UTF8
    $global:LASTEXITCODE = $process.ExitCode
}

$iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
          "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
          "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { Stop-Build 'Inno Setup не найден — инсталлятор не собран' }
Step 'Инсталлятор (Inno Setup)' { & $iscc "/DAppVersion=$version" installer\SystemWidget.iss }

$setup = Join-Path $PSScriptRoot "artifacts\installer\SystemWidget-Setup-$version.exe"
"`nГОТОВО: $setup" | Out-File $log -Append -Encoding utf8
Write-Host ''
Write-Host "Готово. Инсталлятор: $setup" -ForegroundColor Green
if (-not $NoPause) { Read-Host 'Нажмите Enter для выхода' }
