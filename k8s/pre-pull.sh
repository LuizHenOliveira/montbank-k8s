#!/usr/bin/env bash
# Baixa todas as imagens no nó, para nada precisar ser baixado quando um pod for recriado.
# Rodar com sudo em cada nó. Atualizar a TAG quando mudar.
#
#   sudo bash k8s/pre-pull.sh           baixa as que faltam (precisa de internet)
#   sudo bash k8s/pre-pull.sh --check   só confere, sem internet, e lista as que faltam
#
# As duas formas precisam do k3s rodando (o containerd é o dele).
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "rode com sudo" >&2; exit 1; }

MODE=pull
case "${1:-}" in
  "") ;;
  --check) MODE=check ;;
  *) echo "uso: sudo bash $0 [--check]" >&2; exit 1 ;;
esac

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
  "ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie"  # imageName do 00-banco.yaml
  "ghcr.io/kube-vip/kube-vip:v1.3.2"
)

# completa o nome como o containerd guarda: rancher/x -> docker.io/rancher/x, x -> docker.io/library/x
full_name() {
  local img=${1//%\{SYSTEM_DEFAULT_REGISTRY\}%/}
  local first=${img%%/*}
  if [[ $img != */* ]]; then
    img="docker.io/library/$img"
  elif [[ $first != *.* && $first != *:* && $first != localhost ]]; then
    img="docker.io/$img"
  fi
  echo "$img"
}

# imagens do próprio k3s: CoreDNS, local-path (+ helper), metrics-server e o pause.
# Saem dos manifests que o k3s extrai ao subir (Traefik desabilitado não aparece).
K3S_DIR=/var/lib/rancher/k3s
if [[ -d $K3S_DIR/server/manifests ]]; then
  while read -r img; do
    IMAGES+=("$(full_name "$img")")
  done < <(grep -rhoE 'image: *"?[^" ]+' "$K3S_DIR/server/manifests" --include='*.yaml' | sed -E 's/image: *"?//' | sort -u)
else
  echo "aviso: $K3S_DIR/server/manifests não existe; imagens do sistema do k3s não conferidas" >&2
fi
PAUSE=$(grep -hoE 'sandbox(_image)? *= *"[^"]+"' "$K3S_DIR"/agent/etc/containerd/config*.toml 2>/dev/null | head -1 | sed -E 's/.*"(.+)"/\1/' || true)
if [[ -n $PAUSE ]]; then
  IMAGES+=("$(full_name "$PAUSE")")
else
  echo "aviso: imagem pause não encontrada na config do containerd" >&2
fi

if [[ $MODE == check ]]; then
  HAVE=$(k3s ctr -n k8s.io images ls -q 2>/dev/null) || { echo "não consegui falar com o containerd: o k3s está rodando?" >&2; exit 1; }
  MISSING=()
  for img in "${IMAGES[@]}"; do
    if grep -Fxq "$img" <<<"$HAVE"; then echo "ok      $img"; else echo "FALTA   $img"; MISSING+=("$img"); fi
  done
  if (( ${#MISSING[@]} )); then
    echo "faltam ${#MISSING[@]} imagens (rodar 'sudo bash $0' com internet):" >&2
    printf '  %s\n' "${MISSING[@]}" >&2
    exit 1
  fi
  echo "todas as ${#IMAGES[@]} imagens estão no nó"
  exit 0
fi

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
