# ============================================================================
#  Идентификация облака
# ============================================================================

variable "cloud_id" {
  description = "Идентификатор облака Yandex Cloud, в котором создаются ресурсы"
  type        = string
}

variable "folder_id" {
  description = "Идентификатор каталога, в котором разворачивается платформа данных"
  type        = string
}

variable "default_zone" {
  description = "Зона доступности по умолчанию для ресурсов без явного указания зоны"
  type        = string
  default     = "ru-central1-a"

  validation {
    condition     = can(regex("^ru-central1-[abd]$", var.default_zone))
    error_message = "Допустимы только зоны ru-central1-a, ru-central1-b и ru-central1-d."
  }
}

variable "env" {
  description = "Имя среды: используется в именах ресурсов и в метках для учёта затрат"
  type        = string
  default     = "prod"

  validation {
    condition     = contains(["dev", "stage", "prod"], var.env)
    error_message = "Среда должна быть одной из: dev, stage, prod."
  }
}

variable "project" {
  description = "Короткое имя проекта, используется как префикс имён ресурсов"
  type        = string
  default     = "future20"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.project))
    error_message = "Имя проекта: строчные латинские буквы, цифры и дефис, длина от 3 до 21 символа."
  }
}

# ============================================================================
#  Сеть
# ============================================================================

variable "subnets" {
  description = <<-EOT
    Приватные подсети платформы данных, по одной на зону доступности.
    Ключ карты — имя зоны, значение — CIDR подсети. Три зоны нужны для кворума
    управляемых кластеров и для отказоустойчивости уровня зоны.
  EOT
  type        = map(string)

  default = {
    "ru-central1-a" = "10.10.1.0/24"
    "ru-central1-b" = "10.10.2.0/24"
    "ru-central1-d" = "10.10.3.0/24"
  }

  validation {
    condition     = length(var.subnets) >= 3
    error_message = "Нужно не менее трёх подсетей: по одной на зону доступности."
  }
}

variable "dmz_subnet_cidr" {
  description = "CIDR публичной подсети для bastion-хоста и исходящего трафика"
  type        = string
  default     = "10.10.0.0/24"
}

variable "admin_allowed_cidrs" {
  description = "Список CIDR, с которых разрешён доступ по SSH к bastion-хосту"
  type        = list(string)
  default     = ["203.0.113.0/24"]

  validation {
    condition     = !contains(var.admin_allowed_cidrs, "0.0.0.0/0")
    error_message = "Открывать SSH на весь интернет запрещено: укажите конкретные подсети администраторов."
  }
}

variable "onprem_cidrs" {
  description = "Адресные пространства собственного ЦОДа, доступные через VPN на время миграции"
  type        = list(string)
  default     = ["172.16.0.0/16"]
}

# ============================================================================
#  Вычислительные ресурсы
# ============================================================================

variable "bastion" {
  description = "Параметры bastion-хоста: единственная точка входа администраторов"
  type = object({
    cores         = number
    memory_gb     = number
    core_fraction = number
    disk_gb       = number
    disk_type     = string
  })

  default = {
    cores         = 2
    memory_gb     = 2
    core_fraction = 20
    disk_gb       = 20
    disk_type     = "network-hdd"
  }
}

variable "query_engine" {
  description = <<-EOT
    Параметры узлов движка запросов Trino: координатор и рабочие узлы.
    Отдельный диск под кеш и промежуточные данные подключается как secondary_disk.
  EOT
  type = object({
    coordinator_cores     = number
    coordinator_memory_gb = number
    worker_count          = number
    worker_cores          = number
    worker_memory_gb      = number
    worker_preemptible    = bool
    boot_disk_gb          = number
    data_disk_gb          = number
    data_disk_type        = string
  })

  default = {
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

  validation {
    condition     = var.query_engine.worker_count >= 2
    error_message = "Рабочих узлов движка запросов должно быть не менее двух."
  }
}

variable "vm_image_family" {
  description = "Семейство образа загрузочного диска виртуальных машин"
  type        = string
  default     = "ubuntu-2204-lts"
}

variable "ssh_public_key" {
  description = "Открытый SSH-ключ администратора, передаётся в metadata виртуальных машин"
  type        = string
  default     = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPlaceholderKeyReplaceBeforeApply admin@future20"

  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa) ", var.ssh_public_key))
    error_message = "Ожидается открытый SSH-ключ в формате ssh-ed25519 или ssh-rsa."
  }
}

# ============================================================================
#  Хранилище данных
# ============================================================================

variable "lakehouse_layers" {
  description = <<-EOT
    Слои Data Lakehouse и правила их жизненного цикла.
    days_to_cold — через сколько дней объекты уходят в холодный класс хранения,
    days_to_expire — через сколько дней удаляются (0 означает «не удалять»).
  EOT
  type = map(object({
    days_to_cold   = number
    days_to_expire = number
    versioning     = bool
  }))

  default = {
    bronze = { days_to_cold = 90, days_to_expire = 1825, versioning = false }
    silver = { days_to_cold = 180, days_to_expire = 0, versioning = false }
    gold   = { days_to_cold = 365, days_to_expire = 0, versioning = true }
  }
}

variable "kms_rotation_days" {
  description = "Период ротации ключа шифрования данных, суток"
  type        = number
  default     = 90

  validation {
    condition     = var.kms_rotation_days >= 30 && var.kms_rotation_days <= 365
    error_message = "Период ротации ключа должен быть в диапазоне от 30 до 365 суток."
  }
}

# ============================================================================
#  Управляемые сервисы
# ============================================================================

variable "enable_clickhouse" {
  description = "Разворачивать ли кластер горячих витрин ClickHouse под портал самообслуживания"
  type        = bool
  default     = true
}

variable "clickhouse" {
  description = "Параметры кластера горячих витрин ClickHouse"
  type = object({
    resource_preset_id = string
    disk_size_gb       = number
    disk_type_id       = string
    version            = string
  })

  default = {
    resource_preset_id = "s3-c4-m16"
    disk_size_gb       = 256
    disk_type_id       = "network-ssd"
    version            = "24.8"
  }
}

variable "dns_zone" {
  description = "Внутренняя DNS-зона платформы данных, обязательно с точкой на конце"
  type        = string
  default     = "data.future20.internal."

  validation {
    condition     = can(regex("\\.$", var.dns_zone))
    error_message = "Имя DNS-зоны должно оканчиваться точкой, например data.future20.internal."
  }
}

# ============================================================================
#  Учёт затрат
# ============================================================================

variable "cost_center" {
  description = "Код центра затрат: проставляется меткой на все ресурсы для разнесения счёта по доменам"
  type        = string
  default     = "data-platform"
}
