#!/usr/bin/env bash
# Prepara o CLONE da VM pra virar o modelo (.ova): apaga o estado do cluster
# antigo, mas mantém o binário do k3s e as imagens do containerd.
#
#   sudo bash k8s/limpar-modelo.sh              no clone, uma vez, antes de exportar
#   sudo bash k8s/limpar-modelo.sh --so-cluster só o estado do cluster (usado pelo setup-no.sh --refazer)
#
# NUNCA rodar numa VM de backup (k8s-1/2/3 originais): o cluster dela é apagado.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "rode com sudo" >&2; exit 1; }

FULL=1
case "${1:-}" in
  "") ;;
  --so-cluster) FULL=0 ;;
  *) echo "uso: sudo bash $0 [--so-cluster]" >&2; exit 1 ;;
esac

K3S=/var/lib/rancher/k3s
[[ -x /usr/local/bin/k3s ]] || { echo "k3s não encontrado em /usr/local/bin/k3s" >&2; exit 1; }

if (( FULL )); then
  echo "Isto apaga o cluster desta VM ($(hostname)) e zera machine-id e chaves SSH."
  echo "Só continue se esta VM for o CLONE que vai virar o .ova."
  read -r -p "Digite LIMPAR pra continuar: " ok </dev/tty
  [[ $ok == LIMPAR ]] || { echo "cancelado"; exit 1; }
fi

echo "==> parando o k3s"
systemctl disable --now k3s 2>/dev/null || true
# mata containers e desmonta volumes; não apaga imagens (o k3s-uninstall.sh apagaria)
[[ -x /usr/local/bin/k3s-killall.sh ]] && /usr/local/bin/k3s-killall.sh >/dev/null 2>&1 || true

echo "==> apagando o estado do cluster"
rm -rf "$K3S/server"   # etcd, certificados, token, manifests (inclui o coredns.yaml.skip)
rm -rf "$K3S/storage"  # volumes do local-path (dados do Postgres)
# em agent/ ficam as imagens (containerd/ e images/): apaga todo o resto
for f in "$K3S"/agent/*; do
  case "$(basename "$f")" in containerd|images) ;; *) rm -rf "$f" ;; esac
done
rm -rf /var/lib/kubelet /var/lib/cni /run/flannel
rm -f /etc/rancher/k3s/k3s.yaml /etc/rancher/k3s/config.yaml /etc/rancher/k3s/cluster-token
rm -rf /etc/rancher/node                       # node-password
: > /etc/systemd/system/k3s.service.env 2>/dev/null || true  # K3S_TOKEN/K3S_URL da instalação antiga
rm -rf /etc/systemd/system/k3s.service.d
systemctl daemon-reload

# kubeconfig copiado à mão (README antigo) e o export que apontava pra ele
for home in /root /home/*; do
  rm -f "$home/.kube/config"
  [[ -f $home/.bashrc ]] && sed -i '/^export KUBECONFIG=~\/.kube\/config$/d' "$home/.bashrc"
done

if (( FULL )); then
  echo "==> zerando machine-id (cada VM importada gera o seu no 1º boot)"
  : > /etc/machine-id
  rm -f /var/lib/dbus/machine-id
  ln -s /etc/machine-id /var/lib/dbus/machine-id

  echo "==> apagando as chaves SSH do host (regeradas no 1º boot)"
  rm -f /etc/ssh/ssh_host_*
  cat > /etc/systemd/system/gerar-chaves-ssh.service <<'EOF'
[Unit]
Description=Gera as chaves SSH do host se faltarem
Before=ssh.service
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable gerar-chaves-ssh.service >/dev/null

  hostnamectl set-hostname montbank-modelo
  sed -i 's/^127\.0\.1\.1.*/127.0.1.1 montbank-modelo/' /etc/hosts

  echo
  echo "Pronto. Imagens mantidas:"
  du -sh "$K3S/agent/containerd" 2>/dev/null || true
  echo "Agora: sudo poweroff, e exportar a VM como .ova no VirtualBox."
else
  echo "estado do cluster apagado"
fi
