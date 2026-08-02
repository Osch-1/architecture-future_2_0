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
