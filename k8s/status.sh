#!/usr/bin/env bash
# Painel do cluster: nós, onde está cada pod, quem segura o VIP e quem é o primário.
#   bash k8s/status.sh            atualiza a cada 2 s (Ctrl+C pra sair)
#   bash k8s/status.sh --uma-vez  mostra uma vez
# Não precisa de sudo nos nós configurados pelo setup-no.sh (kubeconfig 644).
set -uo pipefail

K="${KUBECTL:-kubectl} --request-timeout=3s"

painel() {
  echo "MontBank  $(date +%T)"
  echo

  local nodes
  if ! nodes=$($K get nodes --no-headers \
      -o 'custom-columns=N:.metadata.name,S:.status.conditions[?(@.type=="Ready")].status,IP:.status.addresses[0].address' 2>/dev/null); then
    echo "API do Kubernetes não responde"
    return
  fi

  local vip holder prim prim_node
  vip=$($K -n kube-system get configmap kube-vip-config -o jsonpath='{.data.address}' 2>/dev/null)
  holder=$($K -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}' 2>/dev/null)
  prim=$($K -n montbank get cluster montbank-db -o jsonpath='{.status.currentPrimary}' 2>/dev/null)
  prim_node=$($K -n montbank get pod "$prim" -o jsonpath='{.spec.nodeName}' 2>/dev/null)
  echo "VIP     ${vip:-?}  ->  ${holder:-sem dono}"
  echo "Banco   primário ${prim:-?} em ${prim_node:-?}"
  echo

  # pods: ns, app, papel no banco, nome, fase, pronto, nó, saindo
  local pods
  pods=$($K get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.labels.app}{.metadata.labels.k8s-app}{"\t"}{.metadata.labels.cnpg\.io/instanceRole}{"\t"}{.metadata.name}{"\t"}{.status.phase}{"\t"}{.status.containerStatuses[0].ready}{"\t"}{.spec.nodeName}{"\t"}{.metadata.deletionTimestamp}{"\n"}{end}' 2>/dev/null)

  NODES=$nodes HOLDER=$holder awk -F'\t' '
    BEGIN {
      holder = ENVIRON["HOLDER"]; n = split(ENVIRON["NODES"], L, "\n")
      for (i = 1; i <= n; i++) {
        split(L[i], f, " "); if (f[1] == "") continue
        nn++; node[nn] = f[1]; ready[f[1]] = (f[2] == "True") ? "Ready" : "FORA"; ip[f[1]] = f[3]
      }
      node[++nn] = "(Pending)"
      split("frontend gateway user transaction cards email rabbitmq mailhog postgres coredns cnpg-operator kube-vip", O, " ")
      for (i in O) order[O[i]] = i + 0
    }
    {
      ns = $1; app = $2; role = $3; name = $4; phase = $5; ok = $6; nd = $7; del = $8
      if (phase == "Succeeded") next
      if (ns == "montbank" && name ~ /^montbank-db-/) app = (name ~ /^montbank-db-[0-9]+$/) ? "postgres" : "postgres-job"
      else if (ns == "cnpg-system") app = "cnpg-operator"
      else if (ns == "kube-system" && app == "kube-dns") app = "coredns"
      else if (ns == "kube-system" && app == "kube-vip") app = "kube-vip"
      else if (ns != "montbank") next
      if (nd == "") nd = "(Pending)"
      # estado do pod, do pior pro melhor: FORA > Saindo > Pendente > Subindo
      # (pod num nó FORA conta como fora do ar: o Kubernetes demora a marcá-lo NotReady)
      isok = 0; rank = 0
      if (ready[nd] == "FORA") { s = "FORA"; rank = 4 }
      else if (del != "") { s = "Saindo"; rank = 3 }
      else if (ok == "true") isok = 1
      else if (phase == "Pending") { s = "Pendente"; rank = 2 }
      else { s = "Subindo"; rank = 1 }
      key = app SUBSEP nd
      tot[key]++
      if (isok) rdy[key]++
      else if (rank > badrank[key]) { badrank[key] = rank; bad[key] = s }
      if (role == "primary") pg[key] = " PRIM"
      else if (role == "replica" && pg[key] == "") pg[key] = " rep"
      apps[app] = 1; used[nd] = 1
    }
    END {
      printf "%-16s", ""
      for (i = 1; i <= nn; i++) if (node[i] != "(Pending)" || used["(Pending)"]) printf "%-18s", node[i]
      printf "\n%-16s", ""
      for (i = 1; i <= nn; i++) if (node[i] != "(Pending)") printf "%-18s", ready[node[i]] (node[i] == holder ? " +VIP" : "")
      printf "\n%-16s", ""
      for (i = 1; i <= nn; i++) if (node[i] != "(Pending)") printf "%-18s", ip[node[i]]
      printf "\n\n"
      m = 0
      for (a in apps) { m++; list[m] = a }
      for (i = 1; i <= m; i++) for (j = i + 1; j <= m; j++) {
        oi = (list[i] in order) ? order[list[i]] : 99; oj = (list[j] in order) ? order[list[j]] : 99
        if (oj < oi || (oj == oi && list[j] < list[i])) { t = list[i]; list[i] = list[j]; list[j] = t }
      }
      for (i = 1; i <= m; i++) {
        if (list[i] == "coredns") printf "\n"
        printf "%-16s", list[i]
        for (k = 1; k <= nn; k++) {
          if (node[k] == "(Pending)" && !used["(Pending)"]) continue
          key = list[i] SUBSEP node[k]
          if (key in tot) {
            txt = ((rdy[key] + 0) == tot[key] ? "Ok" : bad[key]) " " (rdy[key] + 0) "/" tot[key] pg[key]
          } else txt = "-"
          printf "%-18s", txt
        }
        printf "\n"
      }
    }' <<<"$pods"
}

if [[ ${1:-} == --uma-vez ]]; then
  painel
else
  while true; do
    out=$(painel)
    clear
    echo "$out"
    sleep 2
  done
fi
