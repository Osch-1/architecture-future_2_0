output "network_name" {
  description = "Имя сети стенда"
  value       = docker_network.lakehouse.name
}

output "network_cidr" {
  description = "Адресное пространство сети стенда"
  value       = var.network_cidr
}

output "volume_name" {
  description = "Имя тома, в котором лежат данные объектного хранилища"
  value       = docker_volume.lakehouse_data.name
}

output "storage_container" {
  description = "Имя контейнера объектного хранилища"
  value       = docker_container.minio.name
}

output "s3_endpoint" {
  description = "Адрес S3 API объектного хранилища"
  value       = "http://localhost:${var.api_port}"
}

output "console_url" {
  description = "Адрес веб-консоли объектного хранилища"
  value       = "http://localhost:${var.console_port}"
}

output "lakehouse_buckets" {
  description = "Бакеты слоёв Data Lakehouse, созданные при старте хранилища"
  value       = [for layer in var.lakehouse_layers : "${var.project}-${var.env}-lakehouse-${layer}"]
}

output "storage_access_key" {
  description = "Имя административной учётной записи объектного хранилища"
  value       = var.minio_root_user
  sensitive   = true
}

output "storage_secret_key" {
  description = "Пароль административной учётной записи, сгенерированный при развёртывании"
  value       = random_password.minio.result
  sensitive   = true
}
