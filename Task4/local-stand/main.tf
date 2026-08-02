# ============================================================================
#  Локальный стенд слоя хранения Data Lakehouse
#
#  Зачем он нужен. Основная конфигурация в ../ описывает инфраструктуру
#  Yandex Cloud, и `terraform apply` для неё требует платного облачного
#  аккаунта. Этот стенд повторяет ту же структуру проекта (main / variables /
#  outputs / tfvars) и те же приёмы (переменные с валидацией, метки, локальные
#  значения, зависимости между ресурсами), но разворачивается локально в Docker.
#
#  Что он поднимает: сеть, том и S3-совместимое объектное хранилище MinIO с
#  преднастроенными бакетами слоёв bronze / silver / gold — то есть нижний слой
#  той же архитектуры лейкхауса, что и в облачной конфигурации.
#
#  Благодаря этому цикл init → plan → apply → destroy проходит целиком и
#  проверяется автоматически в .artifacts/check.ps1.
# ============================================================================

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.0"
    }

    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "docker" {
  host = var.docker_host
}

locals {
  prefix = "${var.project}-${var.env}"

  common_labels = {
    project    = var.project
    env        = var.env
    managed_by = "terraform"
    stand      = "local-lakehouse"
  }

  # MinIO создаёт бакеты при старте из переменной окружения, если передать
  # список каталогов внутри тома данных.
  bucket_paths = join(" ", [for layer in var.lakehouse_layers : "/data/${local.prefix}-lakehouse-${layer}"])
}

# ---------------------------------------------------------------------------
#  Сеть стенда — аналог VPC в облачной конфигурации
# ---------------------------------------------------------------------------

resource "docker_network" "lakehouse" {
  name   = "${local.prefix}-lakehouse-net"
  driver = "bridge"

  ipam_config {
    subnet = var.network_cidr
  }

  labels {
    label = "project"
    value = var.project
  }

  labels {
    label = "managed_by"
    value = "terraform"
  }
}

# ---------------------------------------------------------------------------
#  Том данных — аналог отдельного диска под данные в облачной конфигурации
# ---------------------------------------------------------------------------

resource "docker_volume" "lakehouse_data" {
  name = "${local.prefix}-lakehouse-data"

  labels {
    label = "project"
    value = var.project
  }

  labels {
    label = "role"
    value = "lakehouse-storage"
  }
}

# ---------------------------------------------------------------------------
#  Образ и контейнер объектного хранилища
# ---------------------------------------------------------------------------

resource "docker_image" "minio" {
  name         = var.minio_image
  keep_locally = true
}

resource "docker_container" "minio" {
  name     = "${local.prefix}-lakehouse-storage"
  image    = docker_image.minio.image_id
  must_run = true

  # Бакеты слоёв создаются при старте: контейнер поднимается уже с готовой
  # структурой bronze / silver / gold.
  entrypoint = ["/bin/sh", "-c"]
  command    = ["mkdir -p ${local.bucket_paths} && exec minio server /data --console-address ':9001'"]

  env = [
    "MINIO_ROOT_USER=${var.minio_root_user}",
    "MINIO_ROOT_PASSWORD=${random_password.minio.result}",
  ]

  ports {
    internal = 9000
    external = var.api_port
  }

  ports {
    internal = 9001
    external = var.console_port
  }

  volumes {
    volume_name    = docker_volume.lakehouse_data.name
    container_path = "/data"
  }

  networks_advanced {
    name = docker_network.lakehouse.name
  }

  restart = "unless-stopped"

  dynamic "labels" {
    for_each = local.common_labels

    content {
      label = labels.key
      value = labels.value
    }
  }
}

resource "random_password" "minio" {
  length  = 20
  special = false
}
