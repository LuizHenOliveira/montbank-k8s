#!/usr/bin/env bash
# CoreDNS com 3 réplicas e operator do CNPG com 2 (+ tolerations de 30 s).
# Rodar com sudo nos 3 servers.
#
# O .skip impede o k3s de reaplicar o coredns.yaml dele ao reiniciar
# (o que voltaria pra 1 réplica). É por nó, por isso roda nos 3.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "rode com sudo" >&2; exit 1; }

KUBECTL="k3s kubectl"
MANIFESTS=/var/lib/rancher/k3s/server/manifests

touch "$MANIFESTS/coredns.yaml.skip"

# 1 réplica por nó, obrigatório. Sem nó livre, a réplica fica Pending.
# maxSurge 0: com todos os nós ocupados, o rollout tira um pod antes de criar outro.
# topologySpreadConstraints null: remove o espalhamento da versão anterior do script.
one_per_node() {
  cat <<EOF
"strategy": {"type": "RollingUpdate", "rollingUpdate": {"maxSurge": 0, "maxUnavailable": 1}},
"template": {"spec": {
  "topologySpreadConstraints": null,
  "affinity": {"podAntiAffinity": {"requiredDuringSchedulingIgnoredDuringExecution": [{
    "topologyKey": "kubernetes.io/hostname",
    "labelSelector": {"matchLabels": $1}
  }]}}
  $2
}}
EOF
}

TOLERATIONS=',"tolerations": [
  {"key": "node.kubernetes.io/unreachable", "operator": "Exists", "effect": "NoExecute", "tolerationSeconds": 30},
  {"key": "node.kubernetes.io/not-ready",   "operator": "Exists", "effect": "NoExecute", "tolerationSeconds": 30}
]'

DNS_LABELS=$($KUBECTL -n kube-system get deployment coredns -o jsonpath='{.spec.selector.matchLabels}')
$KUBECTL -n kube-system patch deployment coredns --type=strategic -p "{\"spec\": {\"replicas\": 3, $(one_per_node "$DNS_LABELS" "")}}"

CNPG_LABELS=$($KUBECTL -n cnpg-system get deployment cnpg-controller-manager -o jsonpath='{.spec.selector.matchLabels}')
$KUBECTL -n cnpg-system patch deployment cnpg-controller-manager --type=strategic -p "{\"spec\": {\"replicas\": 2, $(one_per_node "$CNPG_LABELS" "$TOLERATIONS")}}"

# a mudança já foi aplicada; rollout lento (VMs de 1 CPU) não é erro
for d in kube-system/coredns cnpg-system/cnpg-controller-manager; do
  $KUBECTL -n "${d%/*}" rollout status deployment "${d#*/}" --timeout=600s \
    || echo "AVISO: rollout de ${d#*/} ainda em andamento; conferir depois com status.sh"
done
$KUBECTL -n kube-system get pods -l k8s-app=kube-dns -o wide
$KUBECTL -n cnpg-system get pods -o wide
