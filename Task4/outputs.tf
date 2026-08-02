output "network_id" {
  description = "Идентификатор сети платформы данных"
  value       = yandex_vpc_network.main.id
}

output "subnet_ids" {
  description = "Идентификаторы приватных подсетей по зонам доступности"
  value       = { for zone, subnet in yandex_vpc_subnet.private : zone => subnet.id }
}

output "nat_gateway_id" {
  description = "Идентификатор NAT-шлюза, через который приватные узлы выходят наружу"
  value       = yandex_vpc_gateway.nat.id
}

output "bastion_public_ip" {
  description = "Публичный адрес bastion-хоста — единственная точка входа администраторов"
  value       = yandex_compute_instance.bastion.network_interface.0.nat_ip_address
}

output "trino_coordinator_fqdn" {
  description = "Внутреннее имя координатора движка запросов"
  value       = trimsuffix("trino.${var.dns_zone}", ".")
}

output "trino_worker_ips" {
  description = "Внутренние адреса рабочих узлов движка запросов"
  value       = [for vm in yandex_compute_instance.trino_worker : vm.network_interface.0.ip_address]
}

output "lakehouse_buckets" {
  description = "Имена бакетов слоёв Data Lakehouse"
  value       = { for layer, bucket in yandex_storage_bucket.lakehouse : layer => bucket.bucket }
}

output "kms_key_id" {
  description = "Идентификатор ключа шифрования данных при хранении"
  value       = yandex_kms_symmetric_key.lakehouse.id
}

output "data_plane_service_account_id" {
  description = "Сервисный аккаунт узлов платформы данных"
  value       = yandex_iam_service_account.data_plane.id
}

output "clickhouse_hosts" {
  description = "Имена хостов кластера горячих витрин по зонам доступности"
  value = var.enable_clickhouse ? {
    for zone, host in yandex_mdb_clickhouse_cluster_v2.marts[0].hosts : zone => host.fqdn
  } : {}
}

output "clickhouse_admin_password" {
  description = "Пароль администратора кластера витрин, сгенерированный при развёртывании"
  value       = random_password.clickhouse.result
  sensitive   = true
}

output "storage_admin_access_key" {
  description = "Идентификатор статического ключа доступа к Object Storage"
  value       = yandex_iam_service_account_static_access_key.storage_admin.access_key
  sensitive   = true
}

output "storage_admin_secret_key" {
  description = "Секретная часть статического ключа доступа к Object Storage"
  value       = yandex_iam_service_account_static_access_key.storage_admin.secret_key
  sensitive   = true
}
