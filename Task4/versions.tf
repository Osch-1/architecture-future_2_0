terraform {
  required_version = ">= 1.5.0"

  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "~> 0.129"
    }

    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Состояние в учебном проекте хранится локально. В продуктиве бэкенд выносится
  # в Object Storage с блокировкой в YDB, чтобы состояние было общим для команды
  # и защищённым от одновременного применения:
  #
  # backend "s3" {
  #   endpoints = { s3 = "https://storage.yandexcloud.net" }
  #   bucket    = "future20-tfstate"
  #   region    = "ru-central1"
  #   key       = "data-platform/terraform.tfstate"
  #   dynamodb_endpoint = "https://docapi.serverless.yandexcloud.net/ru-central1/..."
  #   dynamodb_table    = "terraform-locks"
  # }
}

provider "yandex" {
  cloud_id  = var.cloud_id
  folder_id = var.folder_id
  zone      = var.default_zone

  # Токен не хранится в коде и не попадает в tfvars: берётся из переменной
  # окружения YC_TOKEN либо из ключа сервисного аккаунта YC_SERVICE_ACCOUNT_KEY_FILE.
}
