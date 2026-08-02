variable "project" {
  description = "Короткое имя проекта, используется как префикс имён ресурсов"
  type        = string
  default     = "future20"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.project))
    error_message = "Имя проекта: строчные латинские буквы, цифры и дефис, длина от 3 до 21 символа."
  }
}

variable "env" {
  description = "Имя среды стенда"
  type        = string
  default     = "local"
}

variable "docker_host" {
  description = "Адрес демона Docker. На Windows это именованный канал, на Linux и macOS — unix-сокет"
  type        = string
  default     = "npipe:////./pipe/docker_engine"
}

variable "network_cidr" {
  description = "Адресное пространство сети стенда"
  type        = string
  default     = "172.28.10.0/24"

  validation {
    condition     = can(cidrhost(var.network_cidr, 0))
    error_message = "Значение должно быть корректным CIDR, например 172.28.10.0/24."
  }
}

variable "minio_image" {
  description = "Образ S3-совместимого объектного хранилища"
  type        = string
  default     = "minio/minio:RELEASE.2025-04-22T22-12-26Z"
}

variable "minio_root_user" {
  description = "Имя административной учётной записи объектного хранилища"
  type        = string
  default     = "lakehouse-admin"

  validation {
    condition     = length(var.minio_root_user) >= 5
    error_message = "Имя учётной записи должно быть длиной не менее 5 символов."
  }
}

variable "api_port" {
  description = "Порт хоста, на который публикуется S3 API объектного хранилища"
  type        = number
  default     = 19000

  validation {
    condition     = var.api_port > 1024 && var.api_port < 65535
    error_message = "Порт должен быть в диапазоне от 1025 до 65534."
  }
}

variable "console_port" {
  description = "Порт хоста, на который публикуется веб-консоль объектного хранилища"
  type        = number
  default     = 19001
}

variable "lakehouse_layers" {
  description = "Слои Data Lakehouse: под каждый создаётся бакет при старте хранилища"
  type        = list(string)
  default     = ["bronze", "silver", "gold"]

  validation {
    condition     = length(var.lakehouse_layers) >= 3
    error_message = "Медальонная организация требует не менее трёх слоёв: bronze, silver, gold."
  }
}
