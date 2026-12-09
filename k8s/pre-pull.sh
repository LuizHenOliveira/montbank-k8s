#!/usr/bin/env bash
# Baixa todas as imagens no nó, pra nada ser baixado na hora da demo.
# Rodar com sudo em cada nó. Atualizar a TAG quando mudar.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "rode com sudo" >&2; exit 1; }

TAG=1.1

# o ctr precisa do nome completo (docker.io/...)
IMAGES=(
  "docker.io/luihnoliv/montbank-user:$TAG"
  "docker.io/luihnoliv/montbank-transaction:$TAG"
  "docker.io/luihnoliv/montbank-cards:$TAG"
  "docker.io/luihnoliv/montbank-email:$TAG"
  "docker.io/luihnoliv/montbank-gateway:$TAG"
  "docker.io/luihnoliv/montbank-frontend:$TAG"
  "docker.io/library/rabbitmq:3-management"
  "docker.io/mailhog/mailhog:v1.0.1"
  "ghcr.io/cloudnative-pg/cloudnative-pg:1.30.2"
  "ghcr.io/kube-vip/kube-vip:v1.3.2"
)

# imagem do postgres quem escolhe é o operator
PG_IMAGE=$(k3s kubectl -n montbank get cluster montbank-db -o jsonpath='{.status.image}' 2>/dev/null || true)
[[ -n "$PG_IMAGE" ]] && IMAGES+=("$PG_IMAGE")

FAILED=()
for img in "${IMAGES[@]}"; do
  echo "==> $img"
  k3s ctr -n k8s.io images pull "$img" || FAILED+=("$img")
done

if (( ${#FAILED[@]} )); then
  echo "falharam:" >&2
  printf '  %s\n' "${FAILED[@]}" >&2
  exit 1
fi
