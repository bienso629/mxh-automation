# Script biên dịch file cài đặt Inno Setup và tự động sinh dist-flutter\version.json bằng PowerShell
param(
    [string]$AppVersion = "",
    [int]$BuildNumber = 0
)

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$appDir = Resolve-Path (Join-Path $scriptDir "..")
$pubspecPath = Join-Path $appDir "pubspec.yaml"
$issFile = Join-Path $scriptDir "installer_windows.iss"
$distDir = Join-Path $appDir "dist-flutter"

if (-not $AppVersion -or $BuildNumber -le 0) {
    $match = Select-String -Path $pubspecPath -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?' | Select-Object -First 1
    if ($match) {
        if (-not $AppVersion) { $AppVersion = $match.Matches[0].Groups[1].Value }
        if ($BuildNumber -le 0) {
            $rawB = $match.Matches[0].Groups[2].Value
            $BuildNumber = if ($rawB) { [int]$rawB } else { 1 }
        }
    } else {
        if (-not $AppVersion) { $AppVersion = "1.3.0" }
        if ($BuildNumber -le 0) { $BuildNumber = 3 }
    }
}

# Tìm kiếm ISCC.exe
$isccCandidates = @(
    (Get-Command iscc.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source),
    "$env:ProgramFiles(x86)\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
    "C:\Program Files\Inno Setup 6\ISCC.exe"
)

$isccPath = $null
foreach ($candidate in $isccCandidates) {
    if ($candidate -and (Test-Path $candidate)) {
        $isccPath = $candidate
        break
    }
}

if ($isccPath) {
    Write-Host "Đang biên dịch Setup Installer v$AppVersion bằng: $isccPath"
    & "$isccPath" "/DMyAppVersion=$AppVersion" "$issFile"
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[THÀNH CÔNG] Đã tạo file cài đặt: $distDir\MXH-Tu-Dong-Setup-x64-$AppVersion.exe"
    } else {
        Write-Host "[CẢNH BÁO] Inno Setup kết thúc với mã lỗi: $LASTEXITCODE"
    }
} else {
    Write-Host "[CHÚ Ý] Không tìm thấy Inno Setup 6 (ISCC.exe). Bỏ qua bước tạo Setup .exe."
}

# [4/4] Tự động sinh/cập nhật dist-flutter\version.json (ưu tiên PowerShell thuần, không cần Python)
Write-Host ""
Write-Host "[4/4] Đang cập nhật manifest phát hành dist-flutter\version.json..."
if (-not (Test-Path $distDir)) { New-Item -ItemType Directory -Path $distDir | Out-Null }
$manifestPath = Join-Path $distDir "version.json"
$driveUrl = "https://drive.google.com/drive/folders/1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng?usp=sharing"

$assets = [ordered]@{}
$existingNotes = $null
$existingMandatory = $false
if (Test-Path $manifestPath) {
    try {
        $existing = Get-Content -Path $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($existing.version -eq $AppVersion) {
            if ($existing.assets) {
                $existing.assets.PSObject.Properties | ForEach-Object {
                    $assets[$_.Name] = $_.Value
                }
            }
            $existingNotes = $existing.notes
            if ($existing.mandatory -eq $true) { $existingMandatory = $true }
        }
    } catch { }
}

Get-ChildItem -Path $distDir -File | Sort-Object Name | ForEach-Object {
    $low = $_.Name.ToLower()
    if (-not $low.Contains($AppVersion.ToLower())) { return }
    $key = $null
    if ($low.EndsWith(".exe")) { $key = "windows_setup" }
    elseif ($low.EndsWith(".zip") -and ($low.Contains("win") -or $low.Contains("portable"))) { $key = "windows_portable" }
    elseif ($low.EndsWith(".deb")) { $key = "linux_deb" }
    elseif ($low.EndsWith(".tar.gz") -or $low.EndsWith(".tgz")) { $key = "linux_tar" }
    elseif ($low.EndsWith(".dmg")) { $key = "macos_dmg" }
    elseif ($low.EndsWith(".zip") -and ($low.Contains("mac") -or $low.Contains("darwin"))) { $key = "macos_zip" }
    if ($key) {
        $hash = (Get-FileHash -Path $_.FullName -Algorithm SHA256).Hash.ToLower()
        $assets[$key] = [ordered]@{
            fileName  = $_.Name
            sha256    = $hash
            sizeBytes = $_.Length
        }
    }
}

$apkDir = Join-Path $appDir "assets\apk"
if (-not $assets.Contains("android_clicker_apk") -and (Test-Path $apkDir)) {
    $apkFile = Get-ChildItem -Path $apkDir -File -Filter "*.apk" | Sort-Object Name | Select-Object -First 1
    if ($apkFile) {
        $apkHash = (Get-FileHash -Path $apkFile.FullName -Algorithm SHA256).Hash.ToLower()
        $assets["android_clicker_apk"] = [ordered]@{
            fileName  = $apkFile.Name
            sha256    = $apkHash
            sizeBytes = $apkFile.Length
        }
    }
}

$manifest = [ordered]@{
    version        = $AppVersion
    buildNumber    = $BuildNumber
    releaseDate    = (Get-Date -Format "yyyy-MM-dd")
    mandatory      = $existingMandatory
    notes          = if ($existingNotes) { $existingNotes } else { "Phiên bản v$AppVersion (build $BuildNumber) cho Diễn viên MXH." }
    driveFolderUrl = $driveUrl
    assets         = $assets
}

$json = $manifest | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($manifestPath, $json + "`n", (New-Object System.Text.UTF8Encoding($false)))
Write-Host "[THÀNH CÔNG] Đã tạo manifest: $manifestPath (v$AppVersion+$BuildNumber, $($assets.Count) gói cài đặt)"
