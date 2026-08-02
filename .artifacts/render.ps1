<#
.SYNOPSIS
    Рендер Mermaid-диаграмм (.mmd) в PNG/SVG через docker-образ minlag/mermaid-cli.

.DESCRIPTION
    Java/graphviz/mermaid-cli локально не установлены, поэтому рендер идёт в контейнере.
    Побочный эффект, ради которого это и используется в check.ps1: mermaid-cli падает
    с ненулевым кодом на синтаксически некорректной диаграмме — то есть рендер
    одновременно является тестом валидности .mmd.

.PARAMETER Path
    Файл .mmd или директория для рекурсивного обхода. По умолчанию — корень репозитория.

.PARAMETER Format
    png (по умолчанию) или svg.

.PARAMETER Smoke
    Прогнать контрольный рендер во временной директории и выйти.
#>
[CmdletBinding()]
param(
    [string]$Path,
    [ValidateSet('png', 'svg')][string]$Format = 'png',
    [switch]$Smoke
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Image = 'minlag/mermaid-cli:latest'

# mermaid-cli не переваривает UTF-8 BOM перед frontmatter «---» и падает с пустым
# сообщением об ошибке. PowerShell Set-Content -Encoding utf8 добавляет BOM по умолчанию,
# поэтому убираем его на месте — операция идемпотентная.
function Remove-Bom {
    param([string]$FilePath)
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        [System.IO.File]::WriteAllBytes($FilePath, $bytes[3..($bytes.Length - 1)])
    }
}

function Invoke-Mermaid {
    param([string]$WorkDir, [string]$InFile, [string]$OutFile)

    Remove-Bom (Join-Path $WorkDir $InFile)

    # Контейнер запускается под uid 1000; монтируем рабочую директорию как /data.
    $mount = "$($WorkDir):/data"
    $stderr = & docker run --rm -v $mount $Image `
        -i "/data/$InFile" -o "/data/$OutFile" `
        -b white -w 2400 --scale 2 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "mermaid-cli failed for '$InFile':`n$stderr"
    }
}

if ($Smoke) {
    $tmp = Join-Path $RepoRoot '.artifacts\tmp\smoke'
    New-Item -ItemType Directory -Force $tmp | Out-Null
    Set-Content -Path (Join-Path $tmp 'smoke.mmd') -Encoding utf8 -Value @'
flowchart LR
    A[Источник] --> B[Обработка]
    B --> C[(Хранилище)]
'@
    Invoke-Mermaid -WorkDir $tmp -InFile 'smoke.mmd' -OutFile 'smoke.png'
    $out = Join-Path $tmp 'smoke.png'
    if (-not (Test-Path $out) -or (Get-Item $out).Length -le 0) {
        throw 'Smoke render produced no output'
    }
    "[PASS] mermaid render smoke test ($((Get-Item $out).Length) bytes)"
    Remove-Item $tmp -Recurse -Force
    exit 0
}

if (-not $Path) { $Path = $RepoRoot }
$Path = (Resolve-Path $Path).Path

$files = if (Test-Path $Path -PathType Leaf) {
    @(Get-Item $Path)
}
else {
    @(Get-ChildItem -Path $Path -Recurse -Filter *.mmd -File |
        Where-Object { $_.FullName -notlike '*\.artifacts\tmp\*' })
}

if ($files.Count -eq 0) {
    Write-Warning "No .mmd files found under $Path"
    exit 0
}

$failed = 0
foreach ($f in $files) {
    $dir = $f.DirectoryName
    $out = [System.IO.Path]::ChangeExtension($f.Name, $Format)
    try {
        Invoke-Mermaid -WorkDir $dir -InFile $f.Name -OutFile $out
        $size = (Get-Item (Join-Path $dir $out)).Length
        "[ OK ] $($f.FullName.Substring($RepoRoot.Length + 1)) -> $out ($size bytes)"
    }
    catch {
        $failed++
        Write-Host "[FAIL] $($f.FullName.Substring($RepoRoot.Length + 1)): $($_.Exception.Message)" -ForegroundColor Red
    }
}

if ($failed -gt 0) { exit 1 }
exit 0
