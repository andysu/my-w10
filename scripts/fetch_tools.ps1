param(
    [Parameter(Mandatory = $true)]
    [string]$WorkDir
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$toolsDir = Join-Path $WorkDir "tools"
if (-not (Test-Path $toolsDir)) { New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null }

$requiredTools = @("oscdimg.exe")
$cfgPath = Join-Path $WorkDir "config\build.json"
$cfg = if (Test-Path $cfgPath) { Get-Content -Path $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }

foreach ($tool in $requiredTools) {
    $toolPath = Join-Path $toolsDir $tool
    if (Test-Path $toolPath) {
        Write-Host "    [OK] $tool знайдено у $toolsDir" -ForegroundColor Green
        continue
    }

    if ($cfg -and $cfg.githubUser) {
        $rawUrl = "https://raw.githubusercontent.com/$($cfg.githubUser)/$($cfg.githubRepo)/$($cfg.githubBranch)/tools/$tool"
        Write-Host "    -> Завантаження $tool з GitHub ($rawUrl)..." -ForegroundColor Gray
        Invoke-WebRequest -Uri $rawUrl -OutFile $toolPath -UseBasicParsing
        Write-Host "    [OK] $tool завантажено." -ForegroundColor Green
        continue
    }

    throw "Не знайдено $toolPath і не налаштовано githubUser у config\build.json."
}
