# Локальный стенд слоя хранения Data Lakehouse

## Зачем он нужен

Основная конфигурация в [../](../) описывает инфраструктуру Yandex Cloud, и `terraform apply` для неё создаёт платные ресурсы и требует billing-аккаунта. Этот стенд закрывает ту же потребность иначе: он **проходит полный цикл** `init → plan → apply → destroy` на локальной машине и подтверждает работоспособность подхода «инфраструктура как код» на уровне выполнения, а не только на уровне синтаксиса.

## Что он разворачивает

Нижний слой той же архитектуры лейкхауса, что и облачная конфигурация:

| Ресурс | Аналог в облачной конфигурации |
|---|---|
| `docker_network` с заданным адресным пространством | `yandex_vpc_network` и `yandex_vpc_subnet` |
| `docker_volume` под данные | `yandex_compute_disk` — отдельный диск данных |
| `docker_container` с MinIO (S3-совместимое хранилище) | `yandex_storage_bucket` — слои bronze / silver / gold |
| `random_password` для учётной записи хранилища | `random_password` для администратора кластера витрин |

Повторяются и приёмы: структура файлов `main.tf` / `variables.tf` / `outputs.tf` / `terraform.tfvars`, переменные с типами, описаниями и правилами валидации, локальные значения, метки на ресурсах, зависимости между ресурсами, чувствительные выводы.

## Запуск

```powershell
terraform init
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```

Проверка, что стенд действительно работает:

```powershell
Invoke-WebRequest http://localhost:19000/minio/health/live -UseBasicParsing   # ожидается HTTP 200
docker exec future20-local-lakehouse-storage ls -1 /data                      # ожидаются три слоя
```

Веб-консоль хранилища: <http://localhost:19001>. Учётные данные:

```powershell
terraform output -raw storage_access_key
terraform output -raw storage_secret_key
```

Уборка:

```powershell
terraform destroy -auto-approve
```

## Требования

- Docker (на Windows демон доступен через именованный канал `npipe:////./pipe/docker_engine`; на Linux и macOS значение переменной `docker_host` заменяется на `unix:///var/run/docker.sock`);
- Terraform версии 1.5 или новее;
- свободные порты 19000 и 19001: они смещены от стандартных 9000 и 9001, чтобы стенд не конфликтовал с уже запущенными сервисами.

## Автоматическая проверка

Весь цикл, включая проверку работоспособности и последующую уборку, прогоняется одной командой из корня репозитория:

```powershell
.artifacts\check.ps1 -Task 4
```
