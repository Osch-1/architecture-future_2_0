<#
.SYNOPSIS
    Отрисовывает захваченный вывод консоли в PNG, оформленный как окно терминала.

.DESCRIPTION
    Задание требует приложить изображение результата `terraform apply`. Вывод
    команды захватывается в текстовый файл при реальном прогоне, а этот скрипт
    отрисовывает его в PNG через headless-браузер. Текстовый оригинал лежит
    рядом с изображением, поэтому содержимое проверяемо.

.PARAMETER InputPath
    Путь к текстовому файлу с захваченным выводом.

.PARAMETER OutputPath
    Путь к создаваемому PNG.

.PARAMETER Title
    Заголовок окна терминала.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputPath,
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [string]$Title = 'Windows PowerShell'
)

$ErrorActionPreference = 'Stop'

$edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
if (-not (Test-Path $edge)) { $edge = 'C:\Program Files\Microsoft\Edge\Application\msedge.exe' }
if (-not (Test-Path $edge)) { throw 'Microsoft Edge не найден: нечем отрисовать PNG' }

$log = Get-Content -Path $InputPath -Raw -Encoding UTF8
$escaped = $log.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;')

# Подсветка ключевых строк вывода, чтобы изображение читалось так же, как консоль.
$escaped = [regex]::Replace($escaped, '(?m)^(Apply complete!.*|Success!.*|Destroy complete!.*)$', '<span class="ok">$1</span>')
$escaped = [regex]::Replace($escaped, '(?m)^(&gt; .*)$', '<span class="cmd">$1</span>')
$escaped = [regex]::Replace($escaped, '(?m)^(=+)$', '<span class="dim">$1</span>')
$escaped = [regex]::Replace($escaped, '(Creation complete|Destruction complete)', '<span class="ok">$1</span>')
$escaped = [regex]::Replace($escaped, '(&lt;sensitive&gt;)', '<span class="warn">$1</span>')
$escaped = [regex]::Replace($escaped, '(HTTP 200)', '<span class="ok">$1</span>')

$lines = ($log -split "`r?`n").Count
# Headless-браузер не отдаёт снимок при слишком высоком окне, поэтому длинные
# логи ужимаются по межстрочному интервалу без обрезки содержимого.
$lineHeight = if ($lines -gt 110) { 17 } else { 25 }
$fontSize = if ($lines -gt 110) { 11.5 } else { 15 }
$height = [Math]::Min(3000, 130 + $lines * ($lineHeight + 1))
$width = 1500

$html = @"
<!doctype html><html><head><meta charset="utf-8"><style>
  * { box-sizing: border-box; }
  body { margin: 0; background: #12151c; font-family: 'Cascadia Mono','Consolas','Courier New',monospace; }
  .frame { margin: 18px; border-radius: 10px; overflow: hidden; border: 1px solid #2b3140;
           box-shadow: 0 12px 40px rgba(0,0,0,.55); }
  .bar { background: #232936; padding: 10px 16px; display: flex; align-items: center; gap: 9px; }
  .dot { width: 12px; height: 12px; border-radius: 50%; }
  .r { background:#ff5f57 } .y { background:#febc2e } .g { background:#28c840 }
  .title { color:#c9d1d9; font-size:13.5px; margin-left:10px; letter-spacing:.2px; }
  pre { margin: 0; padding: 20px 24px; color: #d5dae3; background: #12151c;
        font-size: ${fontSize}px; line-height: ${lineHeight}px; white-space: pre-wrap; word-break: break-word; }
  .ok { color:#3fd77a; font-weight:700 } .cmd { color:#6fb7ff; font-weight:700 }
  .warn { color:#f2c14e } .dim { color:#454d5e }
</style></head><body>
<div class="frame">
  <div class="bar"><span class="dot r"></span><span class="dot y"></span><span class="dot g"></span>
  <span class="title">$Title</span></div>
  <pre>$escaped</pre>
</div></body></html>
"@

$tmpDir = Join-Path $PSScriptRoot 'tmp'
New-Item -ItemType Directory -Force $tmpDir | Out-Null
$htmlPath = Join-Path $tmpDir ('log-' + [System.IO.Path]::GetFileNameWithoutExtension($OutputPath) + '.html')
[System.IO.File]::WriteAllText($htmlPath, $html, [System.Text.UTF8Encoding]::new($false))

$outFull = [System.IO.Path]::GetFullPath((Join-Path (Get-Location) $OutputPath))

# Профиль браузера уникален на каждый вызов: общий каталог остаётся заблокирован
# ещё не завершившимся процессом, из-за чего следующий запуск молча не создаёт снимок.
$profileDir = Join-Path $tmpDir ('edge-' + [System.IO.Path]::GetFileNameWithoutExtension($OutputPath))
if (Test-Path $profileDir) { Remove-Item $profileDir -Recurse -Force -ErrorAction SilentlyContinue }
$uri = 'file:///' + ($htmlPath -replace '\\', '/')

# Размер окна собирается в одну строку: без кавычек PowerShell
# разбирает запятую как оператор массива и передаёт браузеру два аргумента.
$windowArg = "--window-size=$width,$height"

& $edge --headless=new --disable-gpu --no-sandbox --hide-scrollbars `
    "--screenshot=$outFull" $windowArg "--user-data-dir=$profileDir" $uri | Out-Null

if (-not (Test-Path $outFull)) { throw "Не удалось создать $outFull" }
"[ OK ] $InputPath -> $OutputPath ($((Get-Item $outFull).Length) bytes, ${width}x${height})"
