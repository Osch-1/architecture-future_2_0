# Значения переменных локального стенда.
# Секретов здесь нет: пароль объектного хранилища генерируется при развёртывании
# и отдаётся как чувствительное значение output.

project = "future20"
env     = "local"

# На Windows демон Docker доступен через именованный канал.
# На Linux и macOS значение заменяется на "unix:///var/run/docker.sock".
docker_host = "npipe:////./pipe/docker_engine"

network_cidr = "172.28.10.0/24"

minio_image     = "minio/minio:RELEASE.2025-04-22T22-12-26Z"
minio_root_user = "lakehouse-admin"

# Порты смещены от стандартных 9000 и 9001, чтобы стенд не конфликтовал
# с уже запущенными на машине сервисами.
api_port     = 19000
console_port = 19001

lakehouse_layers = ["bronze", "silver", "gold"]
