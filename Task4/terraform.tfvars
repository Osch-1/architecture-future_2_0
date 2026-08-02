# ============================================================================
#  Значения переменных для среды prod платформы данных «Будущее 2.0»
#
#  Секретов здесь нет и быть не должно. Токен доступа берётся из переменной
#  окружения YC_TOKEN либо из ключа сервисного аккаунта, пароли генерируются
#  провайдером random и отдаются как чувствительные значения outputs.
# ============================================================================

cloud_id     = "b1gplaceholdercloud1"
folder_id    = "b1gplaceholderfolder"
default_zone = "ru-central1-a"

project = "future20"
env     = "prod"

# ---------------------------------------------------------------- сеть
# Три приватные подсети — по одной на зону доступности: кворум управляемых
# кластеров требует трёх зон, иначе отказ одной останавливает кластер.
subnets = {
  "ru-central1-a" = "10.10.1.0/24"
  "ru-central1-b" = "10.10.2.0/24"
  "ru-central1-d" = "10.10.3.0/24"
}

dmz_subnet_cidr = "10.10.0.0/24"

# Доступ по SSH разрешён только с адресов офисной сети администраторов.
# Значение 0.0.0.0/0 здесь запрещено правилом validation в variables.tf.
admin_allowed_cidrs = ["203.0.113.0/24"]

# Адресное пространство собственного ЦОДа, доступное через VPN на время
# переходного периода. Не пересекается с CIDR облачных подсетей.
onprem_cidrs = ["172.16.0.0/16"]

# ------------------------------------------------------------- вычисления
# Bastion сведён к минимуму: он только терминирует SSH, поэтому берём
# машину с долей вычислительного ядра 20 процентов и обычный сетевой диск.
bastion = {
  cores         = 2
  memory_gb     = 2
  core_fraction = 20
  disk_gb       = 20
  disk_type     = "network-hdd"
}

# Координатор Trino планирует запросы и держит метаданные — ему нужна память,
# но не диск. Рабочие узлы наоборот: считают и кешируют, поэтому у них быстрый
# диск и прерываемые машины ради экономии.
query_engine = {
  coordinator_cores     = 4
  coordinator_memory_gb = 16
  worker_count          = 3
  worker_cores          = 8
  worker_memory_gb      = 32
  worker_preemptible    = true
  boot_disk_gb          = 30
  data_disk_gb          = 200
  data_disk_type        = "network-ssd"
}

vm_image_family = "ubuntu-2204-lts"

# Открытый ключ администратора. Перед реальным применением заменяется на ключ
# из корпоративного хранилища секретов.
ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPlaceholderKeyReplaceBeforeApply admin@future20"

# --------------------------------------------------------------- хранилище
# Bronze хранит сырьё: быстро уходит в холодный класс и удаляется через пять
# лет по сроку хранения. Silver и Gold не удаляются, версионирование включено
# только для Gold — для таблиц Iceberg версии ведёт сам табличный формат.
lakehouse_layers = {
  bronze = { days_to_cold = 90, days_to_expire = 1825, versioning = false }
  silver = { days_to_cold = 180, days_to_expire = 0, versioning = false }
  gold   = { days_to_cold = 365, days_to_expire = 0, versioning = true }
}

kms_rotation_days = 90

# ---------------------------------------------------- управляемые сервисы
enable_clickhouse = true

clickhouse = {
  resource_preset_id = "s3-c4-m16"
  disk_size_gb       = 256
  disk_type_id       = "network-ssd"
  version            = "24.8"
}

dns_zone = "data.future20.internal."

# ------------------------------------------------------------ учёт затрат
cost_center = "data-platform"
