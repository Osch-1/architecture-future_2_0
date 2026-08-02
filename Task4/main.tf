# ============================================================================
#  Платформа данных «Будущее 2.0» — инфраструктура IaaS в Yandex Cloud
#
#  Всё, что описано в этом файле, управляется Terraform. Компоненты, которые
#  создаются вручную (организация, billing-аккаунт, каталог, аттестация
#  сегмента, федерация SSO, делегирование публичного домена), отмечены на
#  диаграмме diagrams/deployment-automation.mmd и в этот файл не входят.
# ============================================================================

locals {
  prefix = "${var.project}-${var.env}"

  # Метки проставляются на все ресурсы: без них невозможно разнести счёт по
  # доменам и включить практики управления облачными затратами.
  common_labels = {
    project     = var.project
    env         = var.env
    cost_center = var.cost_center
    managed_by  = "terraform"
  }

  zones = keys(var.subnets)
}

data "yandex_compute_image" "base" {
  family = var.vm_image_family
}

# ============================================================================
#  1. Сеть: VPC, подсети по зонам, NAT-шлюз, таблица маршрутизации
# ============================================================================

resource "yandex_vpc_network" "main" {
  name        = "${local.prefix}-net"
  description = "Сеть платформы данных: приватные подсети в трёх зонах доступности"
  labels      = local.common_labels
}

# Шлюз с общим исходящим адресом. Нужен, чтобы приватные узлы могли ходить
# наружу за пакетами и в API облака, не получая при этом публичных адресов.
resource "yandex_vpc_gateway" "nat" {
  name = "${local.prefix}-nat-gw"

  shared_egress_gateway {}
}

resource "yandex_vpc_route_table" "private" {
  name       = "${local.prefix}-rt-private"
  network_id = yandex_vpc_network.main.id
  labels     = local.common_labels

  static_route {
    destination_prefix = "0.0.0.0/0"
    gateway_id         = yandex_vpc_gateway.nat.id
  }
}

# Публичная подсеть: единственное место, где вообще существуют публичные адреса.
resource "yandex_vpc_subnet" "dmz" {
  name           = "${local.prefix}-subnet-dmz"
  description    = "Публичная подсеть: bastion-хост и точки входа"
  zone           = var.default_zone
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = [var.dmz_subnet_cidr]
  labels         = local.common_labels
}

# Приватные подсети — по одной на зону доступности. Кворум управляемых
# кластеров требует трёх зон, иначе отказ одной зоны останавливает кластер.
resource "yandex_vpc_subnet" "private" {
  for_each = var.subnets

  name           = "${local.prefix}-subnet-${each.key}"
  description    = "Приватная подсеть платформы данных в зоне ${each.key}"
  zone           = each.key
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = [each.value]
  route_table_id = yandex_vpc_route_table.private.id
  labels         = local.common_labels
}

# ============================================================================
#  2. Группы безопасности: минимально необходимый доступ
# ============================================================================

resource "yandex_vpc_security_group" "bastion" {
  name        = "${local.prefix}-sg-bastion"
  description = "Bastion: SSH только с адресов администраторов"
  network_id  = yandex_vpc_network.main.id
  labels      = local.common_labels

  ingress {
    protocol       = "TCP"
    description    = "SSH с рабочих мест администраторов"
    v4_cidr_blocks = var.admin_allowed_cidrs
    port           = 22
  }

  egress {
    protocol       = "ANY"
    description    = "Исходящий трафик без ограничений"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "data_plane" {
  name        = "${local.prefix}-sg-data-plane"
  description = "Узлы движка запросов: доступ только изнутри сети и с bastion"
  network_id  = yandex_vpc_network.main.id
  labels      = local.common_labels

  ingress {
    protocol          = "TCP"
    description       = "SSH только с bastion-хоста"
    security_group_id = yandex_vpc_security_group.bastion.id
    port              = 22
  }

  ingress {
    protocol       = "TCP"
    description    = "HTTP-интерфейс координатора Trino изнутри сети"
    v4_cidr_blocks = values(var.subnets)
    port           = 8080
  }

  ingress {
    protocol       = "ANY"
    description    = "Обмен между узлами кластера"
    v4_cidr_blocks = values(var.subnets)
  }

  ingress {
    protocol       = "TCP"
    description    = "Доступ из собственного ЦОДа на время миграции"
    v4_cidr_blocks = var.onprem_cidrs
    port           = 8080
  }

  egress {
    protocol       = "ANY"
    description    = "Исходящий трафик через NAT-шлюз"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "managed_db" {
  name        = "${local.prefix}-sg-managed-db"
  description = "Управляемые кластеры: доступ только от узлов платформы данных"
  network_id  = yandex_vpc_network.main.id
  labels      = local.common_labels

  ingress {
    protocol          = "TCP"
    description       = "Нативный протокол ClickHouse от узлов платформы"
    security_group_id = yandex_vpc_security_group.data_plane.id
    port              = 9440
  }

  ingress {
    protocol          = "TCP"
    description       = "HTTPS-интерфейс ClickHouse от узлов платформы"
    security_group_id = yandex_vpc_security_group.data_plane.id
    port              = 8443
  }

  egress {
    protocol       = "ANY"
    description    = "Исходящий трафик"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

# ============================================================================
#  3. Сервисные аккаунты и права: принцип наименьших привилегий
# ============================================================================

resource "yandex_iam_service_account" "data_plane" {
  name        = "${local.prefix}-sa-data-plane"
  description = "Сервисный аккаунт узлов платформы данных: доступ к бакетам озера и к ключу шифрования"
}

resource "yandex_iam_service_account" "storage_admin" {
  name        = "${local.prefix}-sa-storage-admin"
  description = "Сервисный аккаунт для управления бакетами Object Storage из Terraform"
}

resource "yandex_resourcemanager_folder_iam_member" "data_plane_storage" {
  folder_id = var.folder_id
  role      = "storage.editor"
  member    = "serviceAccount:${yandex_iam_service_account.data_plane.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "data_plane_kms" {
  folder_id = var.folder_id
  role      = "kms.keys.encrypterDecrypter"
  member    = "serviceAccount:${yandex_iam_service_account.data_plane.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "storage_admin" {
  folder_id = var.folder_id
  role      = "storage.admin"
  member    = "serviceAccount:${yandex_iam_service_account.storage_admin.id}"
}

resource "yandex_iam_service_account_static_access_key" "storage_admin" {
  service_account_id = yandex_iam_service_account.storage_admin.id
  description        = "Статический ключ для работы Terraform с Object Storage по протоколу S3"
}

# ============================================================================
#  4. Ключ шифрования данных
# ============================================================================

resource "yandex_kms_symmetric_key" "lakehouse" {
  name              = "${local.prefix}-kms-lakehouse"
  description       = "Ключ шифрования данных Data Lakehouse при хранении"
  default_algorithm = "AES_256"
  rotation_period   = "${var.kms_rotation_days * 24}h"
  labels            = local.common_labels
}

# ============================================================================
#  5. Object Storage: слои Data Lakehouse
# ============================================================================

resource "yandex_storage_bucket" "lakehouse" {
  for_each = var.lakehouse_layers

  bucket     = "${local.prefix}-lakehouse-${each.key}"
  access_key = yandex_iam_service_account_static_access_key.storage_admin.access_key
  secret_key = yandex_iam_service_account_static_access_key.storage_admin.secret_key

  # Публичного доступа нет ни на чтение, ни на листинг: в бакетах лежат
  # персональные и банковские данные.
  anonymous_access_flags {
    read = false
    list = false
  }

  # Версионирование включаем только для gold: для таблиц Iceberg версии уже
  # ведёт сам табличный формат, и версионирование бакета молча удваивает счёт.
  versioning {
    enabled = each.value.versioning
  }

  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        kms_master_key_id = yandex_kms_symmetric_key.lakehouse.id
        sse_algorithm     = "aws:kms"
      }
    }
  }

  # Перевод холодных данных в дешёвый класс хранения — самая быстро окупающаяся
  # оптимизация на сотнях терабайт.
  lifecycle_rule {
    id      = "cold-storage"
    enabled = true

    transition {
      days          = each.value.days_to_cold
      storage_class = "COLD"
    }
  }

  dynamic "lifecycle_rule" {
    for_each = each.value.days_to_expire > 0 ? [1] : []

    content {
      id      = "retention"
      enabled = true

      expiration {
        days = each.value.days_to_expire
      }
    }
  }

  # Незавершённые составные загрузки — типовой источник «данных, за которые
  # платят, но которых никто не видит».
  lifecycle_rule {
    id      = "abort-incomplete-uploads"
    enabled = true

    abort_incomplete_multipart_upload_days = 7
  }

  depends_on = [yandex_resourcemanager_folder_iam_member.storage_admin]
}

# ============================================================================
#  6. Вычислительные узлы
# ============================================================================

# Bastion — единственная машина с публичным адресом. Всё остальное доступно
# только через него, поэтому её ресурсы сведены к минимуму.
resource "yandex_compute_instance" "bastion" {
  name        = "${local.prefix}-bastion"
  description = "Точка входа администраторов в приватный сегмент платформы данных"
  zone        = var.default_zone
  platform_id = "standard-v3"
  labels      = merge(local.common_labels, { role = "bastion" })

  resources {
    cores         = var.bastion.cores
    memory        = var.bastion.memory_gb
    core_fraction = var.bastion.core_fraction
  }

  boot_disk {
    initialize_params {
      image_id = data.yandex_compute_image.base.id
      size     = var.bastion.disk_gb
      type     = var.bastion.disk_type
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.dmz.id
    nat                = true
    security_group_ids = [yandex_vpc_security_group.bastion.id]
  }

  metadata = {
    ssh-keys           = "admin:${var.ssh_public_key}"
    serial-port-enable = "0"
  }
}

# Диски под кеш и промежуточные данные движка запросов. Вынесены отдельно от
# загрузочных, чтобы пересоздание узла не уничтожало прогретый кеш.
resource "yandex_compute_disk" "worker_data" {
  count = var.query_engine.worker_count

  name   = "${local.prefix}-trino-worker-${count.index + 1}-data"
  type   = var.query_engine.data_disk_type
  zone   = local.zones[count.index % length(local.zones)]
  size   = var.query_engine.data_disk_gb
  labels = merge(local.common_labels, { role = "trino-worker-data" })
}

resource "yandex_compute_instance" "trino_coordinator" {
  name        = "${local.prefix}-trino-coordinator"
  description = "Координатор движка запросов: планирование запросов портала самообслуживания"
  zone        = local.zones[0]
  platform_id = "standard-v3"
  labels      = merge(local.common_labels, { role = "trino-coordinator" })

  service_account_id = yandex_iam_service_account.data_plane.id

  resources {
    cores  = var.query_engine.coordinator_cores
    memory = var.query_engine.coordinator_memory_gb
  }

  boot_disk {
    initialize_params {
      image_id = data.yandex_compute_image.base.id
      size     = var.query_engine.boot_disk_gb
      type     = "network-ssd"
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private[local.zones[0]].id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.data_plane.id]
  }

  metadata = {
    ssh-keys = "admin:${var.ssh_public_key}"
  }
}

# Рабочие узлы разнесены по зонам и по умолчанию прерываемые: аналитическая
# нагрузка переживает потерю узла, а экономия на прерываемых машинах кратная.
resource "yandex_compute_instance" "trino_worker" {
  count = var.query_engine.worker_count

  name        = "${local.prefix}-trino-worker-${count.index + 1}"
  description = "Рабочий узел движка запросов, зона ${local.zones[count.index % length(local.zones)]}"
  zone        = local.zones[count.index % length(local.zones)]
  platform_id = "standard-v3"
  labels      = merge(local.common_labels, { role = "trino-worker" })

  service_account_id = yandex_iam_service_account.data_plane.id

  resources {
    cores  = var.query_engine.worker_cores
    memory = var.query_engine.worker_memory_gb
  }

  scheduling_policy {
    preemptible = var.query_engine.worker_preemptible
  }

  boot_disk {
    initialize_params {
      image_id = data.yandex_compute_image.base.id
      size     = var.query_engine.boot_disk_gb
      type     = "network-ssd"
    }
  }

  secondary_disk {
    disk_id     = yandex_compute_disk.worker_data[count.index].id
    auto_delete = false
    device_name = "data"
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private[local.zones[count.index % length(local.zones)]].id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.data_plane.id]
  }

  metadata = {
    ssh-keys = "admin:${var.ssh_public_key}"
  }
}

# ============================================================================
#  7. Управляемый кластер горячих витрин
# ============================================================================

resource "yandex_mdb_clickhouse_cluster_v2" "marts" {
  count = var.enable_clickhouse ? 1 : 0

  name                = "${local.prefix}-ch-marts"
  description         = "Горячие витрины регулярной отчётности под портал самообслуживания"
  environment         = var.env == "prod" ? "PRODUCTION" : "PRESTABLE"
  version             = var.clickhouse.version
  network_id          = yandex_vpc_network.main.id
  security_group_ids  = [yandex_vpc_security_group.managed_db.id]
  deletion_protection = var.env == "prod"
  labels              = local.common_labels

  # Базы и пользователи создаются через SQL, вне Terraform: доступы выдаются
  # доменам по заявке и меняются чаще, чем инфраструктура.
  admin_password          = random_password.clickhouse.result
  sql_database_management = true
  sql_user_management     = true

  clickhouse = {
    resources = {
      resource_preset_id = var.clickhouse.resource_preset_id
      disk_type_id       = var.clickhouse.disk_type_id
      disk_size          = var.clickhouse.disk_size_gb
    }
  }

  # Резервные копии снимаются ночью, когда аналитическая нагрузка минимальна.
  backup_window_start = {
    hours   = 2
    minutes = 0
  }

  # Окно обслуживания задаётся явно, чтобы минорные обновления провайдера
  # не пришлись на закрытие отчётного периода.
  maintenance_window {
    type = "WEEKLY"
    day  = "SUN"
    hour = 3
  }

  # Хосты разнесены по зонам: отказ одной зоны не останавливает витрины.
  hosts = {
    for zone in local.zones : zone => {
      type             = "CLICKHOUSE"
      zone             = zone
      subnet_id        = yandex_vpc_subnet.private[zone].id
      assign_public_ip = false
    }
  }
}

resource "random_password" "clickhouse" {
  length  = 24
  special = true
  # Из набора исключены символы, ломающие строки подключения.
  override_special = "!#%*-_=+"
}

# ============================================================================
#  8. Внутренняя зона DNS
# ============================================================================

resource "yandex_dns_zone" "internal" {
  name        = "${local.prefix}-dns-internal"
  description = "Внутренняя зона имён платформы данных"
  zone        = var.dns_zone
  public      = false
  labels      = local.common_labels

  private_networks = [yandex_vpc_network.main.id]
}

resource "yandex_dns_recordset" "trino" {
  zone_id = yandex_dns_zone.internal.id
  name    = "trino.${var.dns_zone}"
  type    = "A"
  ttl     = 300
  data    = [yandex_compute_instance.trino_coordinator.network_interface.0.ip_address]
}
