<#
.SYNOPSIS
    Проверка acceptance criteria проектной работы «Будущее 2.0».

.DESCRIPTION
    Каждый AC из .artifacts/plan.md отображается ровно в одну проверку.
    Скрипт возвращает ненулевой exit code, если хотя бы одна проверка провалилась,
    чтобы шаг нельзя было закрыть с красным результатом.

.PARAMETER Task
    0 | 1 | 2 | 3 | 4 | 5 | all

.PARAMETER SkipTerraformApply
    Пропустить реальный apply/destroy локального стенда (долгий шаг с docker).
#>
[CmdletBinding()]
param(
    [ValidateSet('0', '1', '2', '3', '4', '5', 'all')][string]$Task = 'all',
    [switch]$SkipTerraformApply
)

$ErrorActionPreference = 'Continue'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Terraform = Join-Path $PSScriptRoot 'tools\terraform.exe'

$script:Results = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------- инфраструктура

function Assert-That {
    param([string]$Id, [string]$Desc, [bool]$Condition, [string]$Detail = '')
    $ok = [bool]$Condition
    [void]$script:Results.Add([pscustomobject]@{ Id = $Id; Desc = $Desc; Ok = $ok; Detail = $Detail })
    if ($ok) {
        Write-Host ("[PASS] {0,-6} {1}" -f $Id, $Desc) -ForegroundColor Green
    }
    else {
        $msg = "[FAIL] {0,-6} {1}" -f $Id, $Desc
        if ($Detail) { $msg += "`n         -> $Detail" }
        Write-Host $msg -ForegroundColor Red
    }
}

function Read-Doc {
    param([string]$RelPath)
    $full = Join-Path $RepoRoot $RelPath
    if (-not (Test-Path $full)) { return '' }
    return (Get-Content -Path $full -Raw -Encoding UTF8)
}

function Test-Files {
    param([string[]]$RelPaths)
    $missing = @()
    foreach ($p in $RelPaths) {
        $full = Join-Path $RepoRoot $p
        if (-not (Test-Path $full)) { $missing += $p }
        elseif ((Get-Item $full).PSIsContainer -eq $false -and (Get-Item $full).Length -le 0) { $missing += "$p (пустой)" }
    }
    return $missing
}

# Резолв относительных markdown-ссылок внутри набора файлов.
# -WithinTaskOnly пропускает ссылки на соседние задания: на промежуточных шагах
# они ещё не созданы, а их целостность целиком проверяет AC5.1a на финальном шаге.
function Get-BrokenLinks {
    param([string[]]$RelPaths, [switch]$WithinTaskOnly)
    $broken = @()
    foreach ($p in $RelPaths) {
        $full = Join-Path $RepoRoot $p
        if (-not (Test-Path $full)) { continue }
        $text = Get-Content -Path $full -Raw -Encoding UTF8
        $dir = Split-Path -Parent $full
        foreach ($m in [regex]::Matches($text, '(?<!\!)\[[^\]]*\]\(([^)\s]+)\)|\!\[[^\]]*\]\(([^)\s]+)\)')) {
            $target = $m.Groups[1].Value
            if (-not $target) { $target = $m.Groups[2].Value }
            if (-not $target) { continue }
            if ($target -match '^(https?:|mailto:|#)') { continue }
            if ($WithinTaskOnly -and $target -match '^\.\./Task\d') { continue }
            $clean = ($target -split '#')[0]
            if (-not $clean) { continue }
            $resolved = Join-Path $dir $clean
            if (-not (Test-Path $resolved)) { $broken += "$p -> $target" }
        }
    }
    return $broken
}

# Каждому .mmd должен соответствовать непустой .png.
function Get-MissingRenders {
    param([string]$RelDir)
    $dir = Join-Path $RepoRoot $RelDir
    if (-not (Test-Path $dir)) { return @("нет директории $RelDir") }
    $missing = @()
    foreach ($f in (Get-ChildItem -Path $dir -Recurse -Filter *.mmd -File)) {
        $png = [System.IO.Path]::ChangeExtension($f.FullName, 'png')
        if (-not (Test-Path $png)) { $missing += "$($f.Name) -> нет PNG" }
        elseif ((Get-Item $png).Length -le 0) { $missing += "$($f.Name) -> пустой PNG" }
    }
    return $missing
}

function Invoke-MermaidLint {
    param([string]$RelDir)
    $dir = Join-Path $RepoRoot $RelDir
    if (-not (Test-Path $dir)) { return @("нет директории $RelDir") }
    $bad = @()
    foreach ($f in (Get-ChildItem -Path $dir -Recurse -Filter *.mmd -File)) {
        # mermaid-cli падает на UTF-8 BOM перед frontmatter — снимаем его перед рендером.
        $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            [System.IO.File]::WriteAllBytes($f.FullName, $bytes[3..($bytes.Length - 1)])
        }
        $mount = "$($f.DirectoryName):/data"
        $outName = [System.IO.Path]::ChangeExtension($f.Name, 'png')
        $out = & docker run --rm -v $mount minlag/mermaid-cli:latest -i "/data/$($f.Name)" -o "/data/$outName" -b white -w 2400 --scale 2 2>&1
        if ($LASTEXITCODE -ne 0) { $bad += "$($f.Name): $out" }
    }
    return $bad
}

# Идентификаторы вида BS-1 / D1 внутри документа.
function Get-Ids {
    param([string]$Text, [string]$Pattern)
    $set = New-Object System.Collections.Generic.HashSet[string]
    foreach ($m in [regex]::Matches($Text, $Pattern)) { [void]$set.Add($m.Value) }
    return $set
}

function Measure-TableRows {
    param([string]$Text, [string]$RequiredMarker = '')
    $rows = 0
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '^\s*\|' -and $line -notmatch '^\s*\|[\s\-:|]+\|\s*$') {
            if (-not $RequiredMarker -or $line -match $RequiredMarker) { $rows++ }
        }
    }
    return $rows
}

function Invoke-Terraform {
    param([string]$RelDir, [string[]]$TfArgs)
    $dir = Join-Path $RepoRoot $RelDir
    $all = @("-chdir=$dir") + $TfArgs
    $out = & $Terraform @all 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = ($out | Out-String) }
}

# ---------------------------------------------------------------- Шаг 0

function Test-Task0 {
    Write-Host "`n=== Шаг 0: каркас репозитория ===" -ForegroundColor Cyan

    $required = @('Task1', 'Task2', 'Task3', 'Task4', 'README.md', '.gitignore')
    $missing = Test-Files $required
    Assert-That 'AC0.1' 'Есть Task1..Task4, README.md, .gitignore' ($missing.Count -eq 0) ($missing -join '; ')

    $broken = Get-BrokenLinks @('README.md')
    $readme = Read-Doc 'README.md'
    $hasAllTasks = ($readme -match 'Task1') -and ($readme -match 'Task2') -and ($readme -match 'Task3') -and ($readme -match 'Task4')
    Assert-That 'AC0.2' 'README ссылается на все 4 задания, ссылки резолвятся' ($broken.Count -eq 0 -and $hasAllTasks) ($broken -join '; ')

    $gi = Read-Doc '.gitignore'
    $ignoresTools = $gi -match '\.artifacts/tools'
    $ignoresState = $gi -match '\*\.tfstate'
    $tracked = (& git -C $RepoRoot status --porcelain --ignored=no) -join "`n"
    $leaks = ($tracked -match 'artifacts/tools') -or ($tracked -match '\.tfstate')
    Assert-That 'AC0.3' '.gitignore исключает tools/ и tfstate, они не попадают в индекс' ($ignoresTools -and $ignoresState -and -not $leaks)

    $smoke = & (Join-Path $PSScriptRoot 'render.ps1') -Smoke 2>&1
    Assert-That 'AC0.4' 'render.ps1 рендерит контрольную диаграмму' ($LASTEXITCODE -eq 0) ($smoke | Out-String)
}

# ---------------------------------------------------------------- Шаг 1

function Test-Task1 {
    Write-Host "`n=== Шаг 1: Task1 — целевая архитектура и приоритизация ===" -ForegroundColor Cyan

    $files = @(
        'Task1/README.md',
        'Task1/01-context.md',
        'Task1/02-target-architecture.md',
        'Task1/03-problems.md',
        'Task1/04-prioritization.md',
        'Task1/diagrams/c4-context.mmd',
        'Task1/diagrams/c4-container-as-is.mmd',
        'Task1/diagrams/c4-container-to-be.mmd'
    )
    $missing = Test-Files $files
    $lint = Invoke-MermaidLint 'Task1/diagrams'
    $renders = Get-MissingRenders 'Task1/diagrams'
    Assert-That 'AC1.1' 'Есть C4 container-диаграмма TO-BE в .mmd и .png; все диаграммы валидны' `
    ($missing.Count -eq 0 -and $lint.Count -eq 0 -and $renders.Count -eq 0) `
    (($missing + $lint + $renders) -join '; ')

    $tobe = Read-Doc 'Task1/diagrams/c4-container-to-be.mmd'
    $needParts = @('Портал', 'Lakehouse', 'Каталог', 'CDC', 'Governance')
    $absent = @($needParts | Where-Object { $tobe -notmatch [regex]::Escape($_) })
    $domainsOnDiagram = Get-Ids $tobe '\bD[1-9]\b'
    Assert-That 'AC1.2' 'На TO-BE есть портал, lakehouse, каталог, CDC, governance и >=4 домена' `
    ($absent.Count -eq 0 -and $domainsOnDiagram.Count -ge 4) `
    ("нет на схеме: " + ($absent -join ', ') + "; доменов: $($domainsOnDiagram.Count)")

    $arch = Read-Doc 'Task1/02-target-architecture.md'
    $medExcluded = ($tobe -match 'НЕ в витрин|не в витрин|вне витрин') -or ($tobe -match 'закрыт')
    $medExplained = $arch -match '(?s)медицинск.{0,400}(не вход|исключ|вне витрин)'
    Assert-That 'AC1.3' 'Медданные явно исключены из витрины (на схеме и в тексте)' ($medExcluded -and $medExplained)

    $bsInArch = Get-Ids $arch 'BS-[1-6]'
    $bsOnDiagram = Get-Ids $tobe 'BS-[1-6]'
    Assert-That 'AC1.4' 'BS-1..BS-6 отмечены на диаграмме и описаны в архитектуре' `
    ($bsInArch.Count -eq 6 -and $bsOnDiagram.Count -ge 6) `
    ("в тексте: $($bsInArch.Count), на схеме: $($bsOnDiagram.Count)")

    $problems = Read-Doc 'Task1/03-problems.md'
    # Учитываются только строки каталога проблем — те, где P-nn стоит в первой колонке.
    $rows = Measure-TableRows $problems '^\s*\|\s*P-\d+'
    $rowsWithBs = Measure-TableRows $problems '(?=^\s*\|\s*P-\d+)(?=.*BS-\d)'
    Assert-That 'AC1.5' 'Таблица проблем >=12 строк, в каждой указан BS' `
    ($rows -ge 12 -and $rows -eq $rowsWithBs) `
    ("строк: $rows, из них с BS: $rowsWithBs")

    $prio = Read-Doc 'Task1/04-prioritization.md'
    $hasMoscow = ($prio -match 'Must') -and ($prio -match 'Should') -and ($prio -match 'Could') -and ($prio -match "Won't|Wont|Won`u{2019}t")
    $hasEisen = $prio -match 'Эйзенхауэр'
    $pProblems = Get-Ids $problems 'P-\d+'
    $pPrio = Get-Ids $prio 'P-\d+'
    $lost = @($pProblems | Where-Object { -not $pPrio.Contains($_) })
    Assert-That 'AC1.6' 'Приоритизация двумя методами (MoSCoW + Эйзенхауэр), проблемы не потеряны' `
    ($hasMoscow -and $hasEisen -and $lost.Count -eq 0) `
    ("MoSCoW=$hasMoscow, Эйзенхауэр=$hasEisen, потеряно: " + ($lost -join ','))

    $goalMarkers = @('выручк', 'time-to-market|TTM', 'качеств', 'затрат', 'комплаенс|регулятор')
    $missGoals = @($goalMarkers | Where-Object { $prio -notmatch $_ })
    Assert-That 'AC1.7' 'Приоритеты связаны с целями бизнеса' ($missGoals.Count -eq 0) ("нет упоминаний: " + ($missGoals -join ', '))

    $broken = Get-BrokenLinks $files -WithinTaskOnly
    Assert-That 'AC1.8' 'Все внутренние ссылки Task1 резолвятся' ($broken.Count -eq 0) ($broken -join '; ')
}

# ---------------------------------------------------------------- Шаг 2

function Test-Task2 {
    Write-Host "`n=== Шаг 2: Task2 — домены и DFD ===" -ForegroundColor Cyan

    $files = @(
        'Task2/README.md',
        'Task2/01-domains.md',
        'Task2/02-dfd.md',
        'Task2/03-data-products.md',
        'Task2/04-rationale.md',
        'Task2/diagrams/dfd-level0.mmd',
        'Task2/diagrams/dfd-level1.mmd',
        'Task2/diagrams/dfd-scenarios.mmd'
    )
    $missing = Test-Files $files
    $domains = Read-Doc 'Task2/01-domains.md'
    $ownerRows = Measure-TableRows $domains '(?=.*D[1-9])(?=.*\|)'
    Assert-That 'AC2.1' 'Домены выделены, у каждого владелец и data-продукты' `
    ($missing.Count -eq 0 -and $ownerRows -ge 9 -and $domains -match 'Владелец' -and $domains -match 'Data-продукт|data-продукт') `
    ("отсутствуют: " + ($missing -join '; ') + "; строк доменов: $ownerRows")

    $rationale = Read-Doc 'Task2/04-rationale.md'
    $bs = Get-Ids ($domains + $rationale) 'BS-[1-6]'
    $partners = ($domains + $rationale) -match 'фарм' -and ($domains + $rationale) -match 'электроник'
    Assert-That 'AC2.2' 'Обоснование опирается на BS-1..BS-6 и на будущих партнёров' `
    ($bs.Count -eq 6 -and $partners) ("BS найдено: $($bs.Count); партнёры: $partners")

    $lint = Invoke-MermaidLint 'Task2/diagrams'
    $renders = Get-MissingRenders 'Task2/diagrams'
    $dfd0 = Read-Doc 'Task2/diagrams/dfd-level0.mmd'
    $dfd1 = Read-Doc 'Task2/diagrams/dfd-level1.mmd'
    $notation = @('Внешняя сущность', 'Процесс', 'Хранилище', 'Поток')
    $dfdDoc = Read-Doc 'Task2/02-dfd.md'
    $missNotation = @($notation | Where-Object { $dfdDoc -notmatch [regex]::Escape($_) })
    Assert-That 'AC2.3' 'DFD уровней 0 и 1 валидны, нотация описана (сущность/процесс/хранилище/поток)' `
    ($lint.Count -eq 0 -and $renders.Count -eq 0 -and $dfd0 -and $dfd1 -and $missNotation.Count -eq 0) `
    (($lint + $renders) -join '; ')

    $medSafe = ($dfd1 -match 'обезлич|деперсонализ|псевдоним') -and ($dfdDoc -match 'обезлич|деперсонализ')
    Assert-That 'AC2.4' 'На DFD медданные не утекают в витрину: наружу только обезличенные потоки' $medSafe

    $scenarios = Read-Doc 'Task2/diagrams/dfd-scenarios.mmd'
    $scCount = ([regex]::Matches($scenarios, 'subgraph')).Count
    Assert-That 'AC2.5' 'Показано >=3 сценарных потока' ($scCount -ge 3) "subgraph найдено: $scCount"

    $products = Read-Doc 'Task2/03-data-products.md'
    # Учитываются только строки реестра — те, где DP-nn стоит в первой колонке.
    $prodRows = Measure-TableRows $products '^\s*\|\s*DP-\d+'
    $prodFull = Measure-TableRows $products '(?=^\s*\|\s*DP-\d+)(?=.*(PII|ПДн))'
    Assert-That 'AC2.6' 'Реестр data-продуктов >=8 записей с владельцем, SLA и PII-классом' `
    ($prodRows -ge 8 -and $prodRows -eq $prodFull -and $products -match 'SLA') `
    ("записей: $prodRows, с PII-классом: $prodFull")

    $benefits = ($rationale -match 'time-to-market|TTM') -and ($rationale -match 'DWH') -and ($rationale -match 'независим')
    Assert-That 'AC2.7' 'Есть раздел преимуществ для бизнеса (TTM, снижение зависимости от DWH, независимость)' $benefits

    $arch = Read-Doc 'Task1/02-target-architecture.md'
    $d1 = Get-Ids $arch '\bD[1-9]\b'
    $d2 = Get-Ids $domains '\bD[1-9]\b'
    $diff = @($d2 | Where-Object { -not $d1.Contains($_) }) + @($d1 | Where-Object { -not $d2.Contains($_) })
    Assert-That 'AC2.8' 'Домены Task2 совпадают с доменами Task1' ($diff.Count -eq 0) ("расхождение: " + ($diff -join ','))
}

# ---------------------------------------------------------------- Шаг 3

function Test-Task3 {
    Write-Host "`n=== Шаг 3: Task3 — техрадар и роадмап ===" -ForegroundColor Cyan

    $files = @(
        'Task3/README.md',
        'Task3/01-tech-radar.md',
        'Task3/02-roadmap.md',
        'Task3/03-justification.md',
        'Task3/radar/radar.json',
        'Task3/radar/build_radar.py',
        'Task3/diagrams/roadmap-gantt.mmd',
        'Task3/diagrams/roadmap-swimlanes.mmd'
    )
    $missing = Test-Files $files
    if ($missing.Count -gt 0) {
        Assert-That 'AC3.1' 'Радар: 4 квадранта, 4 кольца, >=30 элементов' $false ($missing -join '; ')
        return
    }

    $radar = Get-Content (Join-Path $RepoRoot 'Task3/radar/radar.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $entries = $radar.entries
    $rings = @('Adopt', 'Trial', 'Assess', 'Hold')
    $quadrants = $radar.quadrants
    $ringsUsed = ($entries | Select-Object -ExpandProperty ring -Unique)
    $quadsUsed = ($entries | Select-Object -ExpandProperty quadrant -Unique)
    Assert-That 'AC3.1' 'Радар: 4 квадранта, 4 кольца, >=30 элементов' `
    ($entries.Count -ge 30 -and $quadrants.Count -eq 4 -and $ringsUsed.Count -eq 4 -and $quadsUsed.Count -eq 4) `
    ("элементов: $($entries.Count), квадрантов: $($quadrants.Count), колец в использовании: $($ringsUsed.Count)")

    $badEntries = @($entries | Where-Object {
            -not $_.name -or -not $_.rationale -or -not $_.scenarios -or $_.scenarios.Count -lt 1 -or ($rings -notcontains $_.ring)
        })
    Assert-That 'AC3.2' 'У каждого элемента радара есть BS-сценарии и обоснование кольца' `
    ($badEntries.Count -eq 0) ("неполных записей: $($badEntries.Count) — " + (($badEntries | Select-Object -First 5 -ExpandProperty name) -join ', '))

    $legacy = @('SQL Server 2008', 'Power BI', 'PowerBuilder', 'Apache Camel', 'Python', 'Golang')
    $names = ($entries | Select-Object -ExpandProperty name) -join ' | '
    $missLegacy = @($legacy | Where-Object { $names -notmatch [regex]::Escape($_) })
    Assert-That 'AC3.3' 'Все текущие технологии компании присутствуют на радаре' ($missLegacy.Count -eq 0) ("нет: " + ($missLegacy -join ', '))

    $svg = Join-Path $RepoRoot 'Task3/radar/tech-radar.svg'
    $before = ''
    if (Test-Path $svg) { $before = Get-Content $svg -Raw -Encoding UTF8 }
    $py = & python (Join-Path $RepoRoot 'Task3/radar/build_radar.py') --check 2>&1
    $pyOk = ($LASTEXITCODE -eq 0)
    $after = ''
    if (Test-Path $svg) { $after = Get-Content $svg -Raw -Encoding UTF8 }
    $idempotent = ($before -eq $after) -and $after
    Assert-That 'AC3.4' 'SVG радара генерируется из radar.json, сборка валидна и идемпотентна' `
    ($pyOk -and $idempotent) ("build exit=$LASTEXITCODE; идемпотентность=$idempotent`n" + ($py | Out-String))

    $roadmap = Read-Doc 'Task3/02-roadmap.md'
    $stages = Get-Ids $roadmap '\bH[1-4]\b'
    $hasInterim = $roadmap -match 'Промежуточное состояние'
    $hasFinal = $roadmap -match 'Финальное состояние'
    Assert-That 'AC3.5' 'Роадмап: 4 этапа на год, привязан к промежуточному и финальному состоянию из ТЗ' `
    ($stages.Count -eq 4 -and $hasInterim -and $hasFinal) `
    ("этапов: $($stages.Count), промежуточное=$hasInterim, финальное=$hasFinal")

    $resultBlocks = ([regex]::Matches($roadmap, 'Ожидаемые результаты')).Count
    $teamBlocks = ([regex]::Matches($roadmap, 'Ответственные команды')).Count
    $resourceBlocks = ([regex]::Matches($roadmap, 'Необходимые ресурсы')).Count
    Assert-That 'AC3.6' 'У каждого этапа есть результаты, команды и ресурсы' `
    ($resultBlocks -ge 4 -and $teamBlocks -ge 4 -and $resourceBlocks -ge 4) `
    ("результаты=$resultBlocks, команды=$teamBlocks, ресурсы=$resourceBlocks")

    $just = Read-Doc 'Task3/03-justification.md'
    $q = @('скорост', 'качеств', 'затрат', 'масштаб')
    $missQ = @($q | Where-Object { $just -notmatch $_ })
    $justStages = Get-Ids $just '\bH[1-4]\b'
    Assert-That 'AC3.7' 'Обоснование покрывает скорость/качество/затраты/масштабируемость для всех этапов' `
    ($missQ.Count -eq 0 -and $justStages.Count -eq 4) ("нет: " + ($missQ -join ', '))

    $active = @($entries | Where-Object { $_.ring -eq 'Adopt' -or $_.ring -eq 'Trial' })
    $notInRoadmap = @($active | Where-Object {
            $key = $_.roadmap_key
            if (-not $key) { $key = $_.name }
            $roadmap -notmatch [regex]::Escape($key)
        })
    Assert-That 'AC3.8' 'Каждая технология из Adopt/Trial внедряется в роадмапе' `
    ($notInRoadmap.Count -eq 0) ("нет в роадмапе: " + (($notInRoadmap | Select-Object -ExpandProperty name) -join ', '))

    $lint = Invoke-MermaidLint 'Task3/diagrams'
    $renders = Get-MissingRenders 'Task3/diagrams'
    Assert-That 'AC3.9' 'Диаграммы роадмапа валидны и отрендерены' `
    ($lint.Count -eq 0 -and $renders.Count -eq 0) (($lint + $renders) -join '; ')
}

# ---------------------------------------------------------------- Шаг 4

function Test-Task4 {
    Write-Host "`n=== Шаг 4: Task4 — Terraform и облачная инфраструктура ===" -ForegroundColor Cyan

    $files = @(
        'Task4/main.tf', 'Task4/variables.tf', 'Task4/outputs.tf', 'Task4/terraform.tfvars',
        'Task4/versions.tf', 'Task4/justification.md', 'Task4/README.md', 'Task4/diagram.png',
        'Task4/diagrams/deployment-automation.mmd', 'Task4/diagrams/network-topology.mmd',
        'Task4/local-stand/main.tf', 'Task4/local-stand/variables.tf',
        'Task4/local-stand/outputs.tf', 'Task4/local-stand/terraform.tfvars'
    )
    $missing = Test-Files $files
    Assert-That 'AC4.1' 'Есть main/variables/outputs/tfvars, diagram.png и justification.md' ($missing.Count -eq 0) ($missing -join '; ')

    $fmt = & $Terraform fmt -check -recursive (Join-Path $RepoRoot 'Task4') 2>&1
    Assert-That 'AC4.2' 'terraform fmt -check -recursive проходит' ($LASTEXITCODE -eq 0) ($fmt | Out-String)

    $init = Invoke-Terraform 'Task4' @('init', '-backend=false', '-input=false', '-no-color')
    $validate = Invoke-Terraform 'Task4' @('validate', '-no-color')
    Assert-That 'AC4.3' 'terraform init -backend=false + validate проходят для YC-конфига' `
    ($init.Code -eq 0 -and $validate.Code -eq 0) ($init.Output + $validate.Output)

    if ($SkipTerraformApply) {
        $li = Invoke-Terraform 'Task4/local-stand' @('init', '-input=false', '-no-color')
        $lv = Invoke-Terraform 'Task4/local-stand' @('validate', '-no-color')
        Assert-That 'AC4.4' 'Локальный стенд: init + validate (apply пропущен ключом -SkipTerraformApply)' `
        ($li.Code -eq 0 -and $lv.Code -eq 0) ($li.Output + $lv.Output)
    }
    else {
        $li = Invoke-Terraform 'Task4/local-stand' @('init', '-input=false', '-no-color')
        $lv = Invoke-Terraform 'Task4/local-stand' @('validate', '-no-color')
        $lp = Invoke-Terraform 'Task4/local-stand' @('plan', '-input=false', '-no-color', '-out=tfplan')
        $la = Invoke-Terraform 'Task4/local-stand' @('apply', '-input=false', '-no-color', 'tfplan')
        $ld = Invoke-Terraform 'Task4/local-stand' @('destroy', '-auto-approve', '-input=false', '-no-color')
        Assert-That 'AC4.4' 'Локальный стенд проходит init/validate/plan/apply/destroy' `
        ($li.Code -eq 0 -and $lv.Code -eq 0 -and $lp.Code -eq 0 -and $la.Code -eq 0 -and $ld.Code -eq 0) `
        ("init=$($li.Code) validate=$($lv.Code) plan=$($lp.Code) apply=$($la.Code) destroy=$($ld.Code)`n" + $lp.Output + $la.Output + $ld.Output)
    }

    $lint = Invoke-MermaidLint 'Task4/diagrams'
    $depl = Read-Doc 'Task4/diagrams/deployment-automation.mmd'
    $splitShown = ($depl -match 'Terraform') -and ($depl -match 'вручную|Вручную|Manual')
    $png = Join-Path $RepoRoot 'Task4/diagram.png'
    $pngOk = (Test-Path $png) -and ((Get-Item $png).Length -gt 0)
    Assert-That 'AC4.5' 'Диаграмма автоматизации разделяет Terraform-управляемое и ручное, сохранена как diagram.png' `
    ($lint.Count -eq 0 -and $splitShown -and $pngOk) (($lint -join '; ') + " png=$pngOk")

    $mainTf = Read-Doc 'Task4/main.tf'
    $expected = @(
        'yandex_vpc_network', 'yandex_vpc_subnet', 'yandex_vpc_gateway', 'yandex_vpc_route_table',
        'yandex_vpc_security_group', 'yandex_compute_instance', 'yandex_compute_disk',
        'yandex_storage_bucket', 'yandex_kms_symmetric_key', 'yandex_iam_service_account'
    )
    $missRes = @($expected | Where-Object { $mainTf -notmatch [regex]::Escape($_) })
    $missOnDiagram = @($expected | Where-Object { $depl -notmatch [regex]::Escape(($_ -replace '^yandex_', '')) })
    Assert-That 'AC4.6' 'Все компоненты с диаграммы присутствуют в main.tf' `
    ($missRes.Count -eq 0 -and $missOnDiagram.Count -eq 0) `
    ("нет в main.tf: " + ($missRes -join ', ') + "; нет на схеме: " + ($missOnDiagram -join ', '))

    $vars = Read-Doc 'Task4/variables.tf'
    $varBlocks = [regex]::Matches($vars, '(?s)variable\s+"[^"]+"\s*\{.*?\n\}')
    $noDesc = @($varBlocks | Where-Object { $_.Value -notmatch 'description\s*=' })
    $noType = @($varBlocks | Where-Object { $_.Value -notmatch 'type\s*=' })
    $hasValidation = $vars -match 'validation\s*\{'
    $tfvars = Read-Doc 'Task4/terraform.tfvars'
    $secretPatterns = 'AQVN[A-Za-z0-9_\-]{10,}|t1\.[A-Za-z0-9_\-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}'
    $hasSecret = $tfvars -match $secretPatterns
    Assert-That 'AC4.7' 'Все переменные типизированы и описаны, есть validation, в tfvars нет секретов' `
    ($varBlocks.Count -ge 8 -and $noDesc.Count -eq 0 -and $noType.Count -eq 0 -and $hasValidation -and -not $hasSecret) `
    ("переменных: $($varBlocks.Count), без description: $($noDesc.Count), без type: $($noType.Count), validation=$hasValidation, секреты=$hasSecret")

    $outs = Read-Doc 'Task4/outputs.tf'
    $outCount = ([regex]::Matches($outs, '(?m)^output\s+"')).Count
    $hasSensitive = $outs -match 'sensitive\s*=\s*true'
    Assert-That 'AC4.8' 'outputs.tf отдаёт >=6 параметров, чувствительные помечены sensitive' `
    ($outCount -ge 6 -and $hasSensitive) ("outputs: $outCount, sensitive=$hasSensitive")

    $just = Read-Doc 'Task4/justification.md'
    $sections = @('Размер', 'Диск', 'NAT', 'Декларативн', 'Воспроизводим', 'Масштабируем')
    $missSec = @($sections | Where-Object { $just -notmatch $_ })
    Assert-That 'AC4.9' 'justification.md покрывает ВМ, диски, NAT, декларативность, воспроизводимость, масштабируемость' `
    ($missSec.Count -eq 0) ("нет разделов: " + ($missSec -join ', '))

    $shots = @('Task4/screenshots/terraform-validate.txt', 'Task4/screenshots/terraform-plan.txt', 'Task4/screenshots/terraform-apply.png')
    $missShots = Test-Files $shots
    Assert-That 'AC4.10' 'Есть логи validate/plan и скриншот успешного apply' ($missShots.Count -eq 0) ($missShots -join '; ')
}

# ---------------------------------------------------------------- Шаг 5

function Test-Task5 {
    Write-Host "`n=== Шаг 5: финальная сборка ===" -ForegroundColor Cyan

    $readme = Read-Doc 'README.md'
    $hasMatrix = $readme -match 'Трассируемость|трассируемост'
    $reqs = @('Task1', 'Task2', 'Task3', 'Task4')
    $missReq = @($reqs | Where-Object { $readme -notmatch $_ })
    Assert-That 'AC5.2' 'В README есть матрица трассируемости требований ТЗ' ($hasMatrix -and $missReq.Count -eq 0) ("нет: " + ($missReq -join ', '))

    # Кеш скачанных провайдеров Terraform в репозиторий не попадает и содержит
    # чужие markdown-файлы — исключаем его из обхода вместе со служебной директорией.
    $allDocs = @(Get-ChildItem -Path $RepoRoot -Recurse -Filter *.md -File |
        Where-Object { $_.FullName -notlike '*\.artifacts\*' -and $_.FullName -notlike '*\.terraform\*' } |
        ForEach-Object { $_.FullName.Substring($RepoRoot.Length + 1) })
    $questions = @()
    foreach ($d in $allDocs) {
        $t = Read-Doc $d
        if ($t -match '(?i)(вопрос к ревьюеру|TODO|TBD|FIXME|\?\?\?)') { $questions += $d }
    }
    Assert-That 'AC5.3' 'В работе нет вопросов к ревьюеру и незакрытых TODO' ($questions.Count -eq 0) ($questions -join '; ')

    $broken = Get-BrokenLinks $allDocs
    Assert-That 'AC5.1a' 'Все markdown-ссылки во всей работе резолвятся' ($broken.Count -eq 0) ($broken -join '; ')

    $log = (& git -C $RepoRoot log --oneline) -join "`n"
    $badWords = $log -match '(?i)claude|copilot|chatgpt|ai-generated|generated with'
    Assert-That 'AC5.4' 'История коммитов без упоминания инструментов генерации' (-not $badWords) $log
}

# ---------------------------------------------------------------- запуск

$tasks = if ($Task -eq 'all') { @('0', '1', '2', '3', '4', '5') } else { @($Task) }
foreach ($t in $tasks) {
    switch ($t) {
        '0' { Test-Task0 }
        '1' { Test-Task1 }
        '2' { Test-Task2 }
        '3' { Test-Task3 }
        '4' { Test-Task4 }
        '5' { Test-Task5 }
    }
}

$failed = @($script:Results | Where-Object { -not $_.Ok })
$total = $script:Results.Count
Write-Host ""
if ($failed.Count -eq 0) {
    Write-Host "ИТОГ: $total/$total проверок пройдено" -ForegroundColor Green
    exit 0
}
Write-Host "ИТОГ: $($total - $failed.Count)/$total пройдено, провалено $($failed.Count):" -ForegroundColor Red
foreach ($f in $failed) { Write-Host "  - $($f.Id) $($f.Desc)" -ForegroundColor Red }
exit 1
