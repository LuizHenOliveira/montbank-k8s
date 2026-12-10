#!/usr/bin/env bash
# Configura esta VM (importada do .ova) como um nó do cluster. Funciona offline.
# Ordem: nó 1 até aparecer "esperando os nós 2 e 3"; depois nó 2 até "k8s-2 Ready"; depois nó 3.
# (o etcd não gosta de 2 nós entrando ao mesmo tempo)
# Detalhes no README ("Levando pros notebooks").
set -euo pipefail

TOKEN=montbank-demo   # igual nos 3 nós
TOKEN_FILE=/etc/rancher/k3s/cluster-token
DIR=$(cd "$(dirname "$0")" && pwd)
K3S_DIR=/var/lib/rancher/k3s
KUBECTL="k3s kubectl"

usage() {
  cat >&2 <<EOF
uso:
  nó 1:      sudo bash $0 1 --vip <ip-virtual>
  nós 2 e 3: sudo bash $0 <2|3> --no1 <ip-do-nó-1> --vip <ip-virtual>

exemplo (rede do hotspot 192.168.43.x):
  sudo bash $0 1 --vip 192.168.43.200
  sudo bash $0 2 --no1 192.168.43.57 --vip 192.168.43.200
  sudo bash $0 3 --no1 192.168.43.57 --vip 192.168.43.200

opções:
  --refazer       apaga o cluster que já existe neste nó e refaz do zero
                  (ex.: os IPs mudaram; refazer nos 3 nós, começando pelo 1)
  --iface <nome>  placa de rede (padrão: a da rota padrão)
EOF
  exit 1
}

die() { echo "ERRO: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }
is_ip() { [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }

# espera um comando dar certo: wait_for <segundos> <mensagem> <comando...>
wait_for() {
  local timeout=$1 msg=$2; shift 2
  local start=$SECONDS
  until "$@" >/dev/null 2>&1; do
    (( SECONDS - start >= timeout )) && return 1
    (( (SECONDS - start) % 30 < 5 )) && echo "   $msg ($(( SECONDS - start )) s)"
    sleep 5
  done
}

# ---------- argumentos ----------
[[ $EUID -eq 0 ]] || { echo "rode com sudo" >&2; usage; }
[[ $# -ge 1 && $1 =~ ^[123]$ ]] || usage
N=$1; shift
VIP="" NO1="" IFACE="" REFAZER=0
while (( $# )); do
  case $1 in
    --vip|--no1|--iface)
      (( $# >= 2 )) || { echo "$1 precisa de um valor" >&2; usage; }
      case $1 in --vip) VIP=$2 ;; --no1) NO1=$2 ;; --iface) IFACE=$2 ;; esac
      shift 2 ;;
    --refazer) REFAZER=1; shift ;;
    *) usage ;;
  esac
done
is_ip "$VIP" || { echo "falta --vip <ip> (ou IP inválido)" >&2; usage; }
if (( N == 1 )); then
  [[ -z $NO1 ]] || { echo "o nó 1 não usa --no1" >&2; usage; }
else
  is_ip "$NO1" || { echo "falta --no1 <ip-do-nó-1> (ou IP inválido)" >&2; usage; }
fi
NAME=k8s-$N
[[ -x /usr/local/bin/k3s ]] || die "k3s não encontrado em /usr/local/bin/k3s"

# ---------- rede ----------
step "rede"
if [[ -z $IFACE ]]; then
  IFACE=$(ip -4 route show default | awk '{for (i=1;i<NF;i++) if ($i=="dev") {print $(i+1); exit}}')
  [[ -n $IFACE ]] || die "sem rota padrão: a VM pegou IP? (ip a). Se sim, passe --iface <placa>"
fi
CIDR=$(ip -4 -o addr show dev "$IFACE" scope global | awk '{print $4; exit}')
[[ -n $CIDR ]] || die "a placa $IFACE não tem IPv4"
IP=${CIDR%/*}
echo "   placa $IFACE, IP $IP ($CIDR)"
in_net() { python3 -c 'import ipaddress,sys; sys.exit(ipaddress.ip_address(sys.argv[1]) not in ipaddress.ip_interface(sys.argv[2]).network)' "$1" "$CIDR"; }
in_net "$VIP" || die "o VIP $VIP não está na rede deste nó ($CIDR)"
[[ $VIP != "$IP" ]] || die "o VIP não pode ser o IP deste nó"
if (( N > 1 )); then
  in_net "$NO1" || die "o nó 1 ($NO1) não está na rede deste nó ($CIDR)"
  [[ $NO1 != "$IP" ]] || die "--no1 é o IP deste próprio nó; aqui é o nó $N?"
fi

# ---------- cluster já existe? ----------
if [[ -d $K3S_DIR/server/db || -f /etc/rancher/k3s/config.yaml ]] || systemctl is-active -q k3s; then
  (( REFAZER )) || die "já existe um cluster neste nó. Pra apagar e refazer do zero, rode de novo com --refazer"
  step "apagando o cluster anterior (--refazer)"
  bash "$DIR/limpar-modelo.sh" --so-cluster
fi

# ---------- nó 2/3: nó 1 no ar e relógio ----------
if (( N > 1 )); then
  step "esperando o nó 1 ($NO1) responder"
  ping1() { [[ $(curl -sk -m 3 "https://$NO1:6443/ping") == pong ]]; }
  wait_for 900 "nó 1 ainda não respondeu" ping1 || die "o nó 1 não respondeu em 15 min (ele já rodou o setup? mesma rede?)"

  step "conferindo o relógio com o nó 1"
  HDR=$(curl -sk -m 5 -D - -o /dev/null "https://$NO1:6443/ping" | tr -d '\r' | awk -F': ' 'tolower($1)=="date" {print $2}')
  if [[ -n $HDR ]]; then
    DIFF=$(( $(date +%s) - $(date -d "$HDR" +%s) )); DIFF=${DIFF#-}
    echo "   diferença: ${DIFF} s"
    (( DIFF <= 300 )) || die "relógio ${DIFF} s diferente do nó 1: o certificado pode ser recusado e o etcd reclama. Acerte a hora dos notebooks (a VM herda do host) e rode de novo."
    (( DIFF <= 30 )) || echo "   AVISO: diferença acima de 30 s; melhor acertar a hora dos notebooks"
  else
    echo "   AVISO: não consegui ler a hora do nó 1"
  fi
fi

# ---------- identidade ----------
step "identidade: $NAME"
[[ -s /etc/machine-id ]] || systemd-machine-id-setup
echo "   machine-id $(cat /etc/machine-id)"
hostnamectl set-hostname "$NAME"
if grep -q '^127\.0\.1\.1' /etc/hosts; then
  sed -i "s/^127\.0\.1\.1.*/127.0.1.1 $NAME/" /etc/hosts
else
  echo "127.0.1.1 $NAME" >> /etc/hosts
fi
ssh-keygen -A >/dev/null   # só cria as chaves SSH que faltarem

# ---------- k3s ----------
step "escrevendo /etc/rancher/k3s/config.yaml"
mkdir -p /etc/rancher/k3s
# token fora do config.yaml: o kubectl (= k3s) lê o config.yaml, que então pode ser 644
( umask 077; echo "$TOKEN" > "$TOKEN_FILE" )
{
  echo "token-file: $TOKEN_FILE"
  echo "node-ip: $IP"
  echo "flannel-iface: $IFACE"
  echo 'write-kubeconfig-mode: "0644"'
  echo "tls-san:"
  echo "  - $VIP"
  echo "disable:"
  echo "  - traefik"
  echo "  - servicelb"
  # Wi-Fi: o etcd padrão (100 ms / 1 s) troca de líder a cada engasgo da rede
  echo "etcd-arg:"
  echo '  - "heartbeat-interval=500"'
  echo '  - "election-timeout=5000"'
  echo "kube-controller-manager-arg:"
  echo '  - "node-monitor-grace-period=60s"'
  if (( N == 1 )); then echo "cluster-init: true"; else echo "server: https://$NO1:6443"; fi
} > /etc/rancher/k3s/config.yaml
chmod 600 "$TOKEN_FILE"
chmod 644 /etc/rancher/k3s/config.yaml
sed 's/^/   /' /etc/rancher/k3s/config.yaml

# a unit da instalação original tem flags (--server, --cluster-init...) que venceriam o config.yaml
mkdir -p /etc/systemd/system/k3s.service.d
printf '[Service]\nExecStart=\nExecStart=/usr/local/bin/k3s server\n' > /etc/systemd/system/k3s.service.d/override.conf
: > /etc/systemd/system/k3s.service.env 2>/dev/null || true
systemctl daemon-reload

step "subindo o k3s (offline, nada é baixado)"
systemctl enable k3s >/dev/null 2>&1
systemctl start k3s
node_ready() { $KUBECTL get node "$NAME" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' | grep -qx True; }
wait_for 900 "esperando $NAME ficar Ready" node_ready || die "$NAME não ficou Ready em 15 min. Ver: sudo journalctl -u k3s -n 50"
echo "   $NAME Ready"
# só visual: ROLES "control-plane,etcd,worker" no kubectl get nodes (o kubelet não pode se dar esse label)
$KUBECTL label node "$NAME" node-role.kubernetes.io/worker=true --overwrite >/dev/null

# só depois que o CoreDNS existe: com o .skip antes, o k3s nunca criaria o CoreDNS
coredns_exists() { $KUBECTL -n kube-system get deployment coredns; }
wait_for 300 "esperando o CoreDNS ser criado" coredns_exists || die "o Deployment coredns não apareceu"
touch "$K3S_DIR/server/manifests/coredns.yaml.skip"

# ---------- só no nó 1: aplicação ----------
if (( N == 1 )); then
  step "VIP $VIP (placa $IFACE) no 05-vip.yaml"
  sed -i -E "s/^(  address: \")[^\"]*(\")/\1$VIP\2/; s/^(  vip_interface: \")[^\"]*(\")/\1$IFACE\2/" "$DIR/05-vip.yaml"
  grep -q "^  address: \"$VIP\"" "$DIR/05-vip.yaml" || die "não consegui trocar o VIP no 05-vip.yaml"
  if ping -c 2 -W 1 "$VIP" >/dev/null 2>&1; then
    echo "   AVISO: alguém já responde no $VIP. Se não for um kube-vip antigo deste cluster, escolha outro VIP."
  fi

  step "operator do CloudNativePG (arquivo local)"
  $KUBECTL apply --server-side -f "$DIR/offline/cnpg-1.30.2.yaml" >/dev/null
  $KUBECTL -n cnpg-system rollout status deployment cnpg-controller-manager --timeout=600s

  # a aplicação só entra com os 3 nós: com 1 nó só, as 2 réplicas ficariam juntas nele
  step "esperando os nós 2 e 3 (rodar o setup neles agora)"
  three_ready() { [[ $($KUBECTL get nodes --no-headers | awk '$2=="Ready"' | wc -l) -ge 3 ]]; }
  wait_for 1800 "ainda não estão os 3 Ready (um por vez: nó 2, depois nó 3)" three_ready \
    || die "os 3 nós não ficaram Ready em 30 min. Quando ficarem: sudo bash $DIR/ha-cluster.sh && sudo k3s kubectl apply -f $DIR/"
  sleep 20

  step "ha-cluster.sh (CoreDNS com 3 réplicas, operator do CNPG com 2)"
  bash "$DIR/ha-cluster.sh"

  step "aplicando a k8s/"
  # o webhook do CNPG pode levar alguns segundos depois do rollout
  apply_app() { $KUBECTL apply -f "$DIR/"; }
  wait_for 180 "webhook do CNPG ainda não respondeu, tentando de novo" apply_app || die "falhou: sudo k3s kubectl apply -f $DIR/"
  echo "   aplicado (os pods levam alguns minutos pra subir)"
fi

step "conferindo as imagens (offline)"
bash "$DIR/pre-pull.sh" --check | grep -v '^ok' || echo "   AVISO: faltam imagens neste nó (ver acima)"

echo
echo "=============================================="
echo " $NAME pronto  |  IP $IP  |  placa $IFACE"
echo " VIP: $VIP  ->  http://$VIP:30000"
echo " acompanhar: bash $DIR/status.sh   (kubectl sem sudo)"
echo "=============================================="
