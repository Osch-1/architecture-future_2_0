# Задание 4. Облачная инфраструктура, IaaS и Terraform

## Структура

```
Task4/
├── main.tf                  описание инфраструктуры Yandex Cloud
├── variables.tf             переменные с типами, описаниями и валидацией
├── outputs.tf               вывод ключевых параметров
├── terraform.tfvars         значения переменных
├── versions.tf              версии Terraform и провайдеров, заготовка удалённого бэкенда
├── justification.md         обоснование конфигурации
├── HOWTO-apply.md           порядок запуска локально и на реальном аккаунте
├── diagram.png              диаграмма автоматизации развёртывания
├── diagrams/                исходники диаграмм
├── screenshots/             захваченный вывод validate, plan и apply
└── local-stand/             стенд, на котором проходит полный цикл с apply
```

| Артефакт | Файл |
|---|---|
| **Диаграмма автоматизации развёртывания** | [diagram.png](diagram.png) · исходник [deployment-automation.mmd](diagrams/deployment-automation.mmd) |
| Сетевая топология | [network-topology.png](diagrams/network-topology.png) · исходник [network-topology.mmd](diagrams/network-topology.mmd) |
| **Обоснование конфигурации** | [justification.md](justification.md) |
| Инструкция по применению | [HOWTO-apply.md](HOWTO-apply.md) |
| Локальный стенд | [local-stand/](local-stand/) |

## Разворачиваемые ресурсы

| Слой | Ресурсы |
|---|---|
| Сеть | `yandex_vpc_network`, четыре `yandex_vpc_subnet` (DMZ + три приватные по зонам), `yandex_vpc_gateway` (NAT), `yandex_vpc_route_table`, три `yandex_vpc_security_group` |
| Доступы | два `yandex_iam_service_account`, три роли через `yandex_resourcemanager_folder_iam_member`, `yandex_iam_service_account_static_access_key` |
| Шифрование | `yandex_kms_symmetric_key` с ротацией раз в 90 суток |
| Хранилище | три `yandex_storage_bucket` (bronze / silver / gold) с политиками жизненного цикла и шифрованием |
| Вычисления | `yandex_compute_instance` bastion, координатор Trino, три рабочих узла, три `yandex_compute_disk` под кеш |
| Управляемые сервисы | `yandex_mdb_clickhouse_cluster_v2` с тремя хостами по зонам доступности |
| Имена | `yandex_dns_zone` и `yandex_dns_recordset` |

Что остаётся вручную и почему — в [justification.md](justification.md) и на [диаграмме](diagram.png).

## Результаты проверок

| Проверка | Область | Результат |
|---|---|---|
| `terraform fmt -check -recursive` | Task4 целиком | пройдено |
| `terraform init -backend=false` + `validate` | конфигурация Yandex Cloud | пройдено, [лог](screenshots/terraform-validate.txt) · [изображение](screenshots/terraform-validate.png) |
| `terraform plan` | локальный стенд | пройдено, [лог](screenshots/terraform-plan.txt) · [изображение](screenshots/terraform-plan.png) |
| **`terraform apply`** | локальный стенд | **пройдено, 5 ресурсов создано**, [лог](screenshots/terraform-apply.txt) · [изображение](screenshots/terraform-apply.png) |
| Проверка работоспособности | локальный стенд | объектное хранилище отвечает `HTTP 200`, слои bronze / silver / gold созданы |
| `terraform destroy` | локальный стенд | пройдено, 5 ресурсов удалено, мусора не осталось |

Все проверки воспроизводятся одной командой:

```powershell
.artifacts\check.ps1 -Task 4
```

## Ограничение: apply в облаке

Задание требует скриншот успешного `terraform apply`. Для конфигурации Yandex Cloud эта команда создаёт **платные ресурсы и требует billing-аккаунта**, которого в рамках учебной работы нет. Поэтому:

1. Для облачной конфигурации подтверждены форматирование, инициализация и **валидация по схеме провайдера**: проверены синтаксис, типы, обязательные аргументы и ссылки между ресурсами. Валидация проходит без предупреждений.
2. Полный цикл `init → plan → apply → destroy` **выполнен** на [локальном стенде](local-stand/). Он повторяет структуру проекта (`main.tf` / `variables.tf` / `outputs.tf` / `terraform.tfvars`), те же приёмы (переменные с валидацией, локальные значения, метки, зависимости между ресурсами, чувствительные выводы) и разворачивает нижний слой той же архитектуры лейкхауса: сеть, том и S3-совместимое объектное хранилище с бакетами bronze / silver / gold.
3. Порядок запуска на реальном облачном аккаунте пошагово описан в [HOWTO-apply.md](HOWTO-apply.md).

Изображения в `screenshots/` — отрисовка **захваченного вывода консоли**; исходные текстовые логи лежат рядом, поэтому содержимое проверяемо. Отрисовка выполняется скриптом `.artifacts/log2png.ps1`.
