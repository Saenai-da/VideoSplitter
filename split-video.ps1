[CmdletBinding()]
param (
    [string]$InputPath,

    [string]$OutDir,

    [double]$MaxSizeMB = 1,

    [ValidateSet("mov", "mp4")]
    [string]$OutputExt = "mov",

    [int]$StartSegmentSeconds = 0,

    [int]$VideoBitrateK = 500,

    [int]$AudioBitrateK = 64,

    [switch]$KeepConverted
)

$interactiveMode = -not $InputPath -or -not $OutDir

if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
    throw "ffmpeg не найден. Установите ffmpeg и добавьте его в PATH."
}

if (-not $InputPath) {
    $InputPath = Read-Host "Путь к исходному видео"
}

if (-not $OutDir) {
    $OutDir = Read-Host "Папка для сохранения частей"
}

if ($interactiveMode -and -not $PSBoundParameters.ContainsKey("MaxSizeMB")) {
    $rawMaxSize = Read-Host "Максимальный размер части в МБ [1]"
    if (-not [string]::IsNullOrWhiteSpace($rawMaxSize) -and
        (-not [double]::TryParse($rawMaxSize, [ref]$MaxSizeMB) -or $MaxSizeMB -le 0)) {
        throw "Максимальный размер должен быть числом больше 0."
    }
}

if ($interactiveMode -and -not $PSBoundParameters.ContainsKey("OutputExt")) {
    $rawOutputExt = Read-Host "Формат результата: mov или mp4 [mov]"
    if (-not [string]::IsNullOrWhiteSpace($rawOutputExt)) {
        if ($rawOutputExt -notin @("mov", "mp4")) {
            throw "Формат результата должен быть mov или mp4."
        }

        $OutputExt = $rawOutputExt
    }
}

if ($MaxSizeMB -le 0) {
    throw "Максимальный размер должен быть числом больше 0."
}

if (-not (Test-Path -LiteralPath $InputPath -PathType Leaf)) {
    throw "Исходный файл не найден: $InputPath"
}

if ($PSBoundParameters.ContainsKey("StartSegmentSeconds") -and $StartSegmentSeconds -lt 1) {
    throw "Начальная длительность сегмента должна быть не меньше 1 секунды."
}

if ($VideoBitrateK -lt 1 -or $AudioBitrateK -lt 1) {
    throw "Битрейт видео и аудио должен быть больше 0."
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$targetVideo = Join-Path $OutDir "converted.$OutputExt"
$partPattern = Join-Path $OutDir "part_%03d.$OutputExt"
$maxSizeBytes = $MaxSizeMB * 1MB
$totalBitrateBits = ($VideoBitrateK + $AudioBitrateK) * 1000
$sizeSafetyFactor = 0.92
$estimatedSegmentSeconds = [math]::Max(1, [int][math]::Floor(($maxSizeBytes * 8 * $sizeSafetyFactor) / $totalBitrateBits))
$segmentSeconds = if ($StartSegmentSeconds -gt 0) { $StartSegmentSeconds } else { $estimatedSegmentSeconds }
$tooBig = $null

Write-Host "Подготовка видео: $targetVideo"
Write-Host "Стартовая длительность части: $segmentSeconds сек."

& ffmpeg -y -i $InputPath `
    -c:v libx264 `
    -b:v "$($VideoBitrateK)k" `
    -maxrate "$($VideoBitrateK)k" `
    -bufsize "$($VideoBitrateK * 2)k" `
    -c:a aac `
    -b:a "$($AudioBitrateK)k" `
    $targetVideo

if ($LASTEXITCODE -ne 0) {
    throw "ffmpeg не смог подготовить видео."
}

do {
    Get-ChildItem -Path $OutDir -Filter "part_*.$OutputExt" -File -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue

    Write-Host "Разбивка на части по $segmentSeconds сек."

    & ffmpeg -y -i $targetVideo `
        -f segment `
        -segment_time $segmentSeconds `
        -reset_timestamps 1 `
        -segment_format $OutputExt `
        -c:v libx264 `
        -b:v "$($VideoBitrateK)k" `
        -maxrate "$($VideoBitrateK)k" `
        -bufsize "$($VideoBitrateK * 2)k" `
        -c:a aac `
        -b:a "$($AudioBitrateK)k" `
        $partPattern

    if ($LASTEXITCODE -ne 0) {
        throw "ffmpeg не смог разбить видео на части."
    }

    $tooBig = Get-ChildItem -Path $OutDir -Filter "part_*.$OutputExt" -File |
        Where-Object { $_.Length -ge $maxSizeBytes }

    if ($tooBig) {
        $segmentSeconds--
    }
} while ($tooBig -and $segmentSeconds -gt 0)

if (-not $KeepConverted) {
    Remove-Item -LiteralPath $targetVideo -Force -ErrorAction SilentlyContinue
}

$parts = Get-ChildItem -Path $OutDir -Filter "part_*.$OutputExt" -File |
    Sort-Object Name |
    Select-Object Name, @{Name = "SizeMB"; Expression = { [math]::Round($_.Length / 1MB, 3) } }

if ($tooBig) {
    Write-Warning "Не удалось уложить все части в лимит $MaxSizeMB МБ даже при сегментах по 1 секунде. Попробуйте уменьшить VideoBitrateK и AudioBitrateK."
}

$parts
