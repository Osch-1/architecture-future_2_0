# План реализации проектной работы «Будущее 2.0»

> Источник требований: [.artifacts/task.md](task.md)
> Учебные материалы: `C:\Users\daniil.gerasimov\repositories\enlightenment\study\yandex\arch_v2\cloud`

---

## 0. Зафиксированные решения

| Решение | Выбор | Обоснование |
|---|---|---|
| Целевое облако | **Yandex Cloud** | 152-ФЗ и локализация мед./фин. ПДн, аттестованный сегмент под УЗ, полный каталог managed-сервисов (Object Storage S3, Managed ClickHouse/PostgreSQL/Kafka, DataLens, DataSphere), зрелый Terraform-провайдер `yandex-cloud/yandex` |
| Целевая архитектура данных | **Data Mesh поверх Data Lakehouse** | Data Mesh снимает организационное узкое место (центральная DWH-команда), Lakehouse — техническое (одна копия данных вместо озеро+DWH). См. `bigdata-architectures` §3, §8; `distributed-data-mesh` |
| Табличный формат | **Apache Iceberg** | максимальная поддержка движками, hidden partitioning, partition evolution, вендоронезависимость; выбор формата обратим (XTable) |
| Каталог | **Iceberg REST Catalog** (Nessie/Polaris) | каталог — самая необратимая часть выбора, поэтому берём открытый REST-контракт |
| Стратегия миграции | **7R-микс**, ядро — Strangler Fig | SQL Server 2008 → Replatform+Refactor, PowerBuilder → Retire/Rebuild, ESB Camel → Refactor на Kafka+API GW, Power BI → Retain→Replatform |
| `terraform apply` | **Двойной артефакт**: облачный конфиг (`Task4/`) + локальный apply-совместимый стенд (`Task4/local-stand/`) | Облачного аккаунта нет. Cloud-конфиг проверяем через `init -backend=false` + `validate` + `fmt`; локальный стенд на `kreuzwerker/docker` реально проходит `init/plan/apply` и даёт скриншот работающего IaC-пайплайна |
| Формат диаграмм | **Mermaid** (`.mmd` + встроено в `.md`), рендер в `.png`/`.svg` | GitHub рендерит Mermaid нативно → ревьюер видит диаграмму прямо в PR; PNG кладём рядом для offline-просмотра |
| Язык | Документы — **русский**, технические термины — в оригинале (Data Mesh, lakehouse, cutover, RTO/RPO) | требование пользователя |
| Коммиты | 4 коммита + 1 setup, сообщения — **на английском**, без упоминания AI | требование пользователя |

### Известное ограничение (заявлено явно)

Требование задания «скриншот успешного `terraform apply`» для облачных ресурсов Yandex Cloud **не может быть выполнено без реального billing-аккаунта**. Закрываем это так:

1. `Task4/` — полноценный YC-конфиг, проверенный `terraform validate` (синтаксис, типы, ссылки между ресурсами, схема провайдера).
2. `Task4/local-stand/` — эквивалентный по структуре IaC-проект (`main.tf` / `variables.tf` / `outputs.tf` / `terraform.tfvars`), который реально проходит `init → plan → apply` локально и поднимает MinIO (S3-совместимое хранилище лейкхауса) + сеть + том. Скриншот `apply` снимается с него.
3. `Task4/HOWTO-apply.md` — пошаговая инструкция, как прогнать `apply` на реальном YC-аккаунте.

---

## 1. Целевая картина (общая для всех четырёх заданий)

Чтобы четыре задания не разъехались, домены и технологии фиксируются один раз здесь и переиспользуются.

### 1.1 Домены

| # | Домен | Владелец | Ключевые данные | Входит в «витрину данных»? |
|---|---|---|---|---|
| D1 | **Clinical / Медицинские записи** | Клиники | медкарты, истории болезни, результаты исследований | **Нет** (прямой запрет в ТЗ). Отдаёт наружу только обезличенные события и агрегаты |
| D2 | **Customer / Клиент (MDM + согласия)** | Головной офис | единый ID клиента, профиль, согласия, каналы | Да |
| D3 | **Fintech / Банк** | Финтех-компания | счета, платежи, кредиты, скоринг, финансовая история | Да |
| D4 | **AI / ML-сервисы** | ИИ-компания | модели, фичи, инференс-логи, метрики качества | Да (метрики), медданные — только внутри D1-контура |
| D5 | **Clinic Operations / Ресурсы клиники** | Клиники | персонал, расписание, инвентаризация, склад | Да |
| D6 | **Corporate Finance / Отчётность** | Головной офис | финотчётность, консолидация, P&L по направлениям | Да |
| D7 | **Data Platform (self-serve)** | Платформенная команда | не бизнес-домен: storage, каталог, движки, CI/CD, governance | — |
| D8 | **Pharma** *(план)* | Партнёр | номенклатура, партии, поставки | Да, plug-in |
| D9 | **MedDevice / Электроника** *(план)* | Партнёр | телеметрия оборудования, серийные номера, сервис | Да, plug-in |

Сквозные (federated computational governance): каталог данных, контракты данных, классификация ПДн, lineage, row/column-level security.

### 1.2 Целевой стек

```
Consumption  │ Портал самообслуживания (semantic layer + конструктор отчётов) · DataLens · Superset · ноутбуки
Governance   │ DataHub/OpenMetadata · data contracts · RLS/CLS · KMS · audit
Compute      │ Trino/Dremio (ad-hoc) · Managed ClickHouse (hot marts) · Spark (batch) · DataSphere (ML)
Table format │ Apache Iceberg (+ Iceberg REST Catalog)
File format  │ Parquet
Storage      │ Yandex Object Storage (S3)
Ingest       │ Kafka + Debezium CDC · Yandex Data Transfer · Airflow/Dagster · dbt
Legacy       │ MS SQL Server 2008 (источник CDC, гасится волнами) · Apache Camel ESB (душится Strangler Fig)
```

---

## 2. Шаги реализации

Каждый шаг = директория + свои acceptance criteria + свои тесты + один коммит.

---

### Шаг 0 — Каркас репозитория и тестовая оснастка

**Что делаем**

- `Task1/`…`Task4/` (пустые директории с `.gitkeep` не нужны — сразу наполняются).
- `README.md` в корне — навигация по работе, краткое резюме решения, ссылки на задания.
- `.gitignore` — `.artifacts/tools/`, `**/.terraform/`, `*.tfstate*`, `*.tfstate.backup`, `crash.log`, `node_modules/`.
- `.artifacts/check.ps1` — скрипт проверок, вызывается как `check.ps1 -Task 1|2|3|4|all`.
- `.artifacts/render.ps1` — рендер `.mmd` → `.png`/`.svg` через `docker run minlag/mermaid-cli`.

**Acceptance criteria**

- AC0.1 В корне репозитория существуют `Task1`, `Task2`, `Task3`, `Task4`, `README.md`, `.gitignore`.
- AC0.2 `README.md` содержит ссылки на все четыре задания, и все ссылки резолвятся в существующие файлы.
- AC0.3 `.gitignore` исключает бинарь Terraform и стейт-файлы; `git status` не показывает `.artifacts/tools`.
- AC0.4 `render.ps1` умеет отрендерить тестовый `.mmd` в `.png` без ошибок.

**Как тестируем**

```powershell
.artifacts\check.ps1 -Task 0     # существование файлов, резолв ссылок README, проверка .gitignore
.artifacts\render.ps1 -Smoke     # рендер контрольного mermaid-файла
git status --porcelain           # tools/ и tfstate не должны попадать в индекс
```

**Коммит:** `chore: bootstrap repository structure, docs index and validation tooling`

---

### Шаг 1 — Task1: целевая архитектура (C4 Container) + проблемы + приоритизация

**Что делаем**

| Файл | Содержание |
|---|---|
| `Task1/README.md` | навигация по заданию + краткое резюме |
| `Task1/01-context.md` | AS-IS: текущий ландшафт (SQL Server 2008, PowerBuilder, Camel ESB, Power BI, Python-ИИ, Go/Java-финтех), потоки данных как есть |
| `Task1/02-target-architecture.md` | TO-BE через год: описание целевой архитектуры + как она закрывает 6 ключевых бизнес-сценариев |
| `Task1/diagrams/c4-context.mmd` + `.png` | C4 L1 — системный контекст (для читаемости, сверх минимума) |
| `Task1/diagrams/c4-container-as-is.mmd` + `.png` | C4 L2 AS-IS — чтобы проблемы были видны на схеме |
| `Task1/diagrams/c4-container-to-be.mmd` + `.png` | **C4 L2 TO-BE — основной артефакт задания** |
| `Task1/03-problems.md` | таблица проблемных мест: проблема → причина → какие бизнес-сценарии страдают → метрика ущерба |
| `Task1/04-prioritization.md` | MoSCoW + матрица Эйзенхауэра + привязка к целям бизнеса (выручка / TTM / качество мед- и финсервисов / затраты) |

**Ключевые бизнес-сценарии (сквозная нумерация BS-1…BS-6, используется во всех четырёх заданиях):**

- BS-1 Быстрая подготовка регулярной и ad-hoc отчётности (сейчас часы → цель минуты)
- BS-2 Самообслуживание: сотрудник строит свой отчёт в пределах своего уровня доступа
- BS-3 Независимое развитие финтех-направления без правок в DWH
- BS-4 Независимое развитие ИИ-направления и работа с медданными в закрытом контуре
- BS-5 Подключение нового бизнес-направления (фарма, электроника) за недели вместо кварталов
- BS-6 Целостное представление по ключевым бизнес-показателям группы (консолидация)

**Проблемные места (не менее 12, каждая — с привязкой к BS):** бизнес-логика внутри DWH; schema-on-write и негибкость модели; SQL Server 2008 вне поддержки (ИБ + комплаенс); монолитный ETL и часы на отчёт; PowerBuilder как единственный операторский UI; кастомизации поверх DWH в Power BI; ESB Camel как единая точка отказа и очередь изменений; отсутствие разделения storage/compute; ПДн и медданные без row/column-level security и классификации; отсутствие каталога и lineage; нет data contracts → schema drift; единая центральная data-команда как bottleneck; нет DR/гео-распределения; CapEx-железо и невозможность эластичного скейла.

**Приоритизация:** MoSCoW (Must/Should/Could/Won't для горизонта год) + матрица Эйзенхауэра (срочно/важно) + явная связка «проблема → бизнес-цель → эффект».

**Acceptance criteria**

- AC1.1 Есть диаграмма контейнеров C4 уровня 2 для целевого состояния (TO-BE), в `.mmd` и `.png`.
- AC1.2 На TO-BE диаграмме присутствуют: портал самообслуживания, lakehouse-хранилище, каталог, доменные data-продукты (≥4 домена), CDC-ingest из легаси, закрытый медконтур, governance-слой.
- AC1.3 Медицинские карты/истории болезни/результаты исследований на схеме явно **не входят** в контур витрины данных.
- AC1.4 Каждый из BS-1…BS-6 явно отмечен на диаграмме или в легенде к ней.
- AC1.5 Таблица проблем содержит ≥12 строк; в каждой строке заполнены колонки «проблема», «последствие», «страдающие бизнес-сценарии (BS-x)».
- AC1.6 Приоритизация выполнена **двумя** изученными методами (MoSCoW + Эйзенхауэр), каждая проблема из `03-problems.md` встречается в приоритизации (нет потерянных).
- AC1.7 Каждый приоритет связан с целью бизнеса (выручка / TTM / качество сервиса / затраты / комплаенс).
- AC1.8 Все внутренние ссылки и пути к изображениям резолвятся.

**Как тестируем**

```powershell
.artifacts\check.ps1 -Task 1
```

Скрипт проверяет:
1. наличие всех файлов из таблицы выше;
2. `docker run minlag/mermaid-cli` успешно парсит и рендерит каждый `.mmd` (синтаксическая валидность диаграмм);
3. для каждого `.mmd` существует одноимённый `.png`, размер > 0;
4. regex-проверка: в `03-problems.md` ≥ 12 строк таблицы, в каждой есть маркер `BS-`;
5. все идентификаторы `BS-1`…`BS-6` встречаются и в `02-target-architecture.md`, и в `03-problems.md`;
6. в `04-prioritization.md` присутствуют секции MoSCoW (`Must`, `Should`, `Could`, `Won't`) и Эйзенхауэра;
7. множество ID проблем в `04-prioritization.md` ⊇ множество ID из `03-problems.md`;
8. все markdown-ссылки на локальные файлы резолвятся.

**Коммит:** `feat(task1): target C4 container architecture, problem analysis and MoSCoW/Eisenhower prioritization`

---

### Шаг 2 — Task2: разделение на домены + DFD

**Что делаем**

| Файл | Содержание |
|---|---|
| `Task2/README.md` | навигация |
| `Task2/01-domains.md` | карта доменов D1–D9: границы, владелец, data-продукты, что публикует, что потребляет, SLA |
| `Task2/02-dfd.md` | описание потоков + встроенные диаграммы |
| `Task2/diagrams/dfd-level0.mmd` + `.png` | DFD уровень 0 (контекстная): внешние сущности ↔ система |
| `Task2/diagrams/dfd-level1.mmd` + `.png` | **DFD уровень 1 — основной артефакт**: домены, хранилища данных, процессы, потоки |
| `Task2/diagrams/dfd-scenarios.mmd` + `.png` | потоки под конкретные бизнес-сценарии (интеграция нового финтех-сервиса; ИИ-анализ медданных; подключение фармы) |
| `Task2/03-data-products.md` | реестр data-продуктов и **контрактов данных** (схема, владелец, SLA свежести, PII-класс, порт доступа) |
| `Task2/04-rationale.md` | аргументация разделения: DDD/bounded context, закон Конвея, снижение зависимости от DWH, TTM, независимое развитие |

**Acceptance criteria**

- AC2.1 Домены выделены и обоснованы; для каждого домена указаны владелец, data-продукты и границы ответственности.
- AC2.2 Обоснование явно опирается на бизнес-сценарии BS-1…BS-6 и на будущих партнёров (фарма, электроника).
- AC2.3 Есть DFD (уровень 0 и уровень 1) в нотации DFD: процессы, хранилища данных, внешние сущности, потоки — все подписаны.
- AC2.4 На DFD показано, что медданные (D1) не утекают в витрину: наружу идут только обезличенные/агрегированные потоки, что явно помечено на схеме.
- AC2.5 Показаны ≥3 сценарных потока (новый финтех-сервис, ИИ над медданными, подключение нового домена-партнёра).
- AC2.6 Реестр data-продуктов содержит ≥8 продуктов, у каждого — владелец, схема/порт, SLA, PII-класс.
- AC2.7 Аргументация содержит раздел «преимущества для бизнеса» с ускорением TTM, снижением зависимости от DWH и независимым развитием направлений.
- AC2.8 Домены из Task2 совпадают с доменами на C4-диаграмме Task1 (нет расхождений в именах D1–D9).

**Как тестируем**

```powershell
.artifacts\check.ps1 -Task 2
```

Скрипт проверяет:
1. наличие файлов и рендер всех `.mmd` → `.png`;
2. в `01-domains.md` присутствуют все ID `D1`…`D9`;
3. **кросс-консистентность с Task1**: множество ID доменов в `Task2/01-domains.md` == множество ID в `Task1/02-target-architecture.md`;
4. в `02-dfd.md`/диаграммах присутствуют все четыре элемента нотации DFD (внешняя сущность, процесс, хранилище, поток) — по маркерам в легенде;
5. в `03-data-products.md` ≥ 8 строк таблицы, в каждой заполнены владелец / SLA / PII;
6. в `04-rationale.md` встречаются `BS-1`…`BS-6`;
7. резолв всех локальных ссылок.

**Коммит:** `feat(task2): domain decomposition, data flow diagrams and data product contracts`

---

### Шаг 3 — Task3: техрадар + роадмап + обоснование

**Что делаем**

| Файл | Содержание |
|---|---|
| `Task3/README.md` | навигация |
| `Task3/01-tech-radar.md` | таблица радара: квадрант × кольцо × технология × поддерживаемые BS × решение и обоснование |
| `Task3/radar/radar.json` | машиночитаемые данные радара (источник правды) |
| `Task3/radar/build_radar.py` | генератор SVG-радара из `radar.json` (чистый Python, без зависимостей) |
| `Task3/radar/tech-radar.svg` + `.png` | визуализация радара |
| `Task3/02-roadmap.md` | роадмап: горизонты H1 (0–3 мес), H2 (3–6), H3 (6–9), H4 (9–12) |
| `Task3/diagrams/roadmap-gantt.mmd` + `.png` | Gantt-диаграмма роадмапа |
| `Task3/diagrams/roadmap-swimlanes.mmd` + `.png` | дорожки по командам (по образцу операционного роадмапа из урока) |
| `Task3/03-justification.md` | обоснование каждого этапа: зачем бизнесу, влияние на скорость решений / качество / затраты / масштабируемость |

**Структура радара** (квадранты по образцу Zalando/Thoughtworks, кольца Adopt / Trial / Assess / Hold):

- Квадрант **Storage & Table Formats**: Object Storage (Adopt), Iceberg (Adopt), Parquet (Adopt), Delta Lake (Assess), Hudi (Assess), HDFS (Hold), MS SQL Server 2008 как хранилище (Hold)
- Квадрант **Data Management & Processing**: Kafka + Debezium CDC (Adopt), Airflow (Adopt), dbt (Adopt), Trino/Dremio (Trial), Spark (Adopt), Flink (Assess), Nessie/Polaris REST Catalog (Trial), Apache Camel ESB (Hold), монолитные ETL-процедуры в DWH (Hold)
- Квадрант **Platform & Infrastructure**: Terraform/IaC (Adopt), Managed Kubernetes (Trial), Yandex Object Storage (Adopt), Managed ClickHouse (Adopt), DataSphere (Trial), Serverless/FaaS (Assess), ручное администрирование VM (Hold)
- Квадрант **Governance, BI & Methods**: Data Mesh (Trial), Data Contracts (Trial), DataHub/OpenMetadata (Trial), RLS/CLS + маскирование (Adopt), DataLens (Adopt), Great Expectations/dbt tests (Adopt), Power BI-кастомизации поверх DWH (Hold), PowerBuilder (Hold), Data Vault (Assess)

**Роадмап — 4 этапа с привязкой к целям из ТЗ:**

- **H1 (0–3 мес) — «Архитектура согласована, границы определены»** *(промежуточное состояние из ТЗ)*: landing zone в YC, discovery и карта зависимостей, инвентаризация портфеля по 7R, определение доменов и контрактов, PoC lakehouse, CDC из SQL Server 2008
- **H2 (3–6 мес) — «Первые data-продукты и MVP витрины»**: bronze/silver для D2/D3, semantic layer, MVP портала для 2 доменов, каталог данных, RLS/CLS, вывод медконтура в отдельный аттестованный сегмент
- **H3 (6–9 мес) — «Разгрузка DWH и независимость доменов»**: перевод отчётности с DWH на lakehouse, удушение ESB Camel, замена PowerBuilder-UI, DR/гео-репликация, FinOps
- **H4 (9–12 мес) — «Портал самообслуживания в проде + plug-in партнёров»** *(финальное состояние из ТЗ)*: полный портал, self-serve onboarding нового домена, пилот подключения фарма-домена, вывод SQL Server 2008 из критического пути

Для каждого этапа: ожидаемые результаты (измеримые), ответственные команды, необходимые ресурсы (FTE + инфраструктура), риски.

**Acceptance criteria**

- AC3.1 Радар содержит 4 квадранта и 4 кольца (Adopt/Trial/Assess/Hold), ≥ 30 элементов, включая **и текущие технологии, и предлагаемые**.
- AC3.2 Для каждого элемента радара указаны поддерживаемые бизнес-сценарии (BS-x) и обоснование кольца.
- AC3.3 Все текущие технологии компании из ТЗ (SQL Server 2008, Power BI, PowerBuilder, Apache Camel, Python-ИИ, Go/Java-финтех) присутствуют на радаре с явным решением.
- AC3.4 SVG/PNG радара генерируется из `radar.json` скриптом и визуально корректен (все точки внутри своих колец и квадрантов).
- AC3.5 Роадмап содержит 4 этапа, покрывающих горизонт год, с явной привязкой к промежуточному (2 мес) и финальному (год) состоянию из ТЗ.
- AC3.6 Для каждого этапа указаны: ожидаемые результаты, ответственные команды, необходимые ресурсы.
- AC3.7 Обоснование для каждого этапа отвечает на 4 вопроса: скорость принятия решений / качество сервиса / снижение затрат / масштабируемость.
- AC3.8 Технологии из радара и этапы роадмапа согласованы (нет технологии в Adopt, которую роадмап не внедряет).

**Как тестируем**

```powershell
.artifacts\check.ps1 -Task 3
```

Скрипт проверяет:
1. `python Task3/radar/build_radar.py --check` — валидирует `radar.json` (схема, допустимые кольца/квадранты, уникальность имён) и пересобирает SVG; сборка идемпотентна (повторный запуск не меняет файл);
2. `radar.json` содержит ≥30 записей, все 4 кольца и все 4 квадранта непусты;
3. каждая запись имеет непустые `ring`, `quadrant`, `scenarios` (≥1 BS), `rationale`;
4. все legacy-технологии из ТЗ присутствуют в `radar.json` (проверка по списку);
5. `01-tech-radar.md` синхронизирован с `radar.json` (одинаковый набор имён);
6. рендер всех `.mmd` → `.png`;
7. в `02-roadmap.md` есть 4 этапа, и в каждом — блоки «Результаты», «Команды», «Ресурсы»;
8. каждый элемент кольца Adopt/Trial встречается в `02-roadmap.md`.

**Коммит:** `feat(task3): technology radar, transformation roadmap and stage-by-stage business justification`

---

### Шаг 4 — Task4: облачная инфраструктура, IaC и Terraform

**Что делаем**

```
Task4/
├── README.md                  навигация + что чем проверено
├── main.tf                    инфраструктура Yandex Cloud
├── variables.tf               переменные с типами, описаниями и валидацией
├── outputs.tf                 ключевые параметры на выходе
├── terraform.tfvars           значения переменных
├── versions.tf                required_version + required_providers
├── justification.md           обоснование конфигурации (обязательный файл по ТЗ)
├── HOWTO-apply.md             как прогнать apply на реальном YC-аккаунте
├── diagram.png                диаграмма автоматизации развёртывания (обязательный файл по ТЗ)
├── diagrams/
│   ├── deployment-automation.mmd   исходник diagram.png: что Terraform / что вручную
│   └── network-topology.mmd + .png сетевая топология (VPC, подсети по AZ, NAT, SG)
├── screenshots/
│   ├── terraform-validate.txt / .png
│   ├── terraform-plan.txt / .png
│   └── terraform-apply.png         скриншот apply с локального стенда
└── local-stand/               apply-совместимый локальный стенд
    ├── main.tf  variables.tf  outputs.tf  terraform.tfvars
    └── README.md
```

**Состав облачной инфраструктуры (`Task4/main.tf`)** — управляется Terraform:

- `yandex_vpc_network` + `yandex_vpc_subnet` × 3 (зоны `ru-central1-a/b/d`) — multi-AZ
- `yandex_vpc_gateway` (NAT) + `yandex_vpc_route_table` — выход в интернет из приватных подсетей
- `yandex_vpc_security_group` — bastion, data-plane, БД (least privilege)
- `yandex_compute_instance` — bastion (публичный IP) + ноды платформы данных (Trino coordinator/worker, Airflow) в приватных подсетях
- `yandex_compute_disk` — отдельные data-диски с явным типом/размером
- `yandex_storage_bucket` — бакеты lakehouse (bronze/silver/gold) с версионированием, lifecycle-правилами и SSE
- `yandex_kms_symmetric_key` — ключ шифрования данных
- `yandex_iam_service_account` + `yandex_resourcemanager_folder_iam_member` — сервисные аккаунты least privilege
- `yandex_mdb_clickhouse_cluster` — hot marts под витрину (опционально флагом `enable_clickhouse`)
- `yandex_dns_zone` — внутренняя DNS-зона

**Разворачивается вручную (отмечено на диаграмме):** организация и billing-аккаунт, облако и первичный folder, аттестация сегмента под УЗ, федерация SSO/IdP, делегирование публичного DNS-домена, секреты/ключи в Lockbox (первичная загрузка), VPN/Interconnect до on-prem, приёмка ИБ.

**Локальный стенд (`Task4/local-stand/`)** — тот же скелет файлов, провайдер `kreuzwerker/docker`: docker-сеть, том, контейнер MinIO (S3-совместимое хранилище — слой Storage лейкхауса), проверка health. Это делает `terraform apply` реально исполнимым и даёт скриншот.

**`justification.md`** покрывает по ТЗ: выбор размеров ВМ и дисков (с расчётом от нагрузки), настройки NAT и почему приватные подсети, декларативный подход vs императивный, IaC → воспроизводимость и масштабируемость, а также multi-AZ/бэкапы/шифрование/least privilege и FinOps (теги, spot, reserved).

**Acceptance criteria**

- AC4.1 Существуют все четыре обязательных по ТЗ файла: `main.tf`, `variables.tf`, `outputs.tf`, `terraform.tfvars` — плюс `diagram.png` и `justification.md`.
- AC4.2 `terraform fmt -check -recursive` проходит без изменений.
- AC4.3 `terraform init -backend=false` и `terraform validate` проходят успешно для `Task4/` (YC-конфиг).
- AC4.4 `terraform init` + `terraform validate` + `terraform plan` + `terraform apply -auto-approve` проходят успешно для `Task4/local-stand/`; `terraform destroy` тоже проходит (стенд не оставляет мусора).
- AC4.5 Есть диаграмма автоматизации развёртывания, на которой **визуально разделено**, что управляется Terraform, а что разворачивается вручную; она сохранена как `Task4/diagram.png`.
- AC4.6 Каждый компонент с диаграммы присутствует в `main.tf` (или явно помечен как ручной) — проверяется скриптом по списку ресурсов.
- AC4.7 Все переменные в `variables.tf` имеют `type` и `description`; ключевые — `validation`. В `terraform.tfvars` нет секретов (проверка на паттерны токенов/ключей).
- AC4.8 `outputs.tf` отдаёт ≥6 значимых параметров; чувствительные помечены `sensitive = true`.
- AC4.9 `justification.md` содержит разделы: размеры ВМ, диски, NAT, декларативный подход, воспроизводимость, масштабируемость.
- AC4.10 Есть скриншот успешного `apply` и текстовые логи `validate`/`plan`.

**Как тестируем**

```powershell
.artifacts\check.ps1 -Task 4
```

Скрипт выполняет:
1. `terraform fmt -check -recursive Task4`
2. `terraform -chdir=Task4 init -backend=false -input=false` → `terraform -chdir=Task4 validate`
3. `terraform -chdir=Task4/local-stand init -input=false` → `validate` → `plan -out=tfplan` → `apply tfplan` → проверка, что контейнер MinIO отвечает → `destroy -auto-approve`
4. проверка наличия `diagram.png` и что он непустой; рендер `.mmd` → `.png`
5. grep-проверки: все `variable` имеют `description`; в `terraform.tfvars` нет секретов; `outputs.tf` содержит ≥6 `output`
6. сверка списка ресурсов из диаграммы со списком `resource` в `main.tf`
7. проверка секций в `justification.md`

**Коммит:** `feat(task4): Yandex Cloud IaaS Terraform configuration, deployment automation diagram and justification`

---

### Шаг 5 — Финальная сборка

**Что делаем**

- Обновляем корневой `README.md`: сводная таблица «задание → артефакты → как проверить».
- Прогон `.artifacts\check.ps1 -Task all`.
- Сверка со всеми требованиями из `task.md` (чек-лист «На что будет смотреть ревьюер»).

**Acceptance criteria**

- AC5.1 `check.ps1 -Task all` проходит зелёным.
- AC5.2 Каждое требование из раздела «Как сдать работу» в `task.md` закрыто конкретным файлом (таблица трассируемости в README).
- AC5.3 В работе нет вопросов к ревьюеру (требование ТЗ) — все допущения оформлены в разделе «Допущения».
- AC5.4 История git: 5 коммитов, сообщения на английском, без упоминания инструментов генерации.

**Коммит:** `docs: add traceability matrix and final review checklist`

---

## 3. Тестовая оснастка

`.artifacts/check.ps1` — единая точка проверки. Ключевые принципы:

- **Каждый AC отображается ровно в одну проверку** и печатается как `[PASS]/[FAIL] AC1.5 — описание`.
- Скрипт возвращает ненулевой exit code при любом `FAIL` — чтобы шаг нельзя было «сдать» с красным.
- Проверки не требуют интернета после первого прогона (образ mermaid-cli и провайдеры Terraform кешируются).

Категории проверок:

| Категория | Механизм |
|---|---|
| Существование артефактов | `Test-Path` по списку из плана |
| Валидность диаграмм | рендер через `docker run minlag/mermaid-cli` — падает на синтаксической ошибке |
| Резолв ссылок | парсинг `[..](..)` в markdown + `Test-Path` |
| Кросс-консистентность заданий | сравнение множеств ID (`BS-*`, `D*`) между файлами разных Task |
| Полнота таблиц | подсчёт строк и обязательных колонок регулярками |
| Радар | `build_radar.py --check` (валидация JSON + идемпотентная пересборка SVG) |
| Terraform | `fmt -check`, `init`, `validate`, `plan`, `apply`, `destroy` |
| Гигиена | отсутствие секретов в `.tfvars`, отсутствие `tfstate` в индексе git |

---

## 4. Порядок работ

```
Шаг 0 → тест → коммит
Шаг 1 → тест → коммит
Шаг 2 → тест → коммит   (тест Шага 2 включает кросс-проверку с Шагом 1)
Шаг 3 → тест → коммит   (кросс-проверка с Шагами 1–2)
Шаг 4 → тест → коммит
Шаг 5 → полный прогон → коммит
```

Правило: **не переходим к следующему шагу, пока `check.ps1` по текущему не зелёный.**

---

## 5. Что остаётся на пользователе

1. Создать публичный репозиторий `architecture-future_2_0` на GitHub и добавить remote.
2. Запушить ветку и открыть pull request в собственный репозиторий.
3. При наличии YC-аккаунта — прогнать `Task4/HOWTO-apply.md` и заменить скриншот `apply` на облачный (не обязательно: локальный стенд уже демонстрирует работающий IaC-цикл).
