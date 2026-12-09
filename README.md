# MontBank

> O código da aplicação (microsserviços, gateway e frontend) é do projeto original de **Dhiego Monteiro**: [DhiegoMonteiro/montbank-project](https://github.com/DhiegoMonteiro/montbank-project). Este repositório parte dele e acrescenta o Docker, o cluster k3s e os ajustes necessários para isso.

Banco digital fictício construído em microsserviços, usado como base para o trabalho de **Tópicos Especiais em Sistemas Operacionais** 

O objetivo do trabalho é executar uma aplicação distribuída real em um cluster **k3s** com 3 nós, de forma que ela continue disponível quando um nó falha. Na apresentação, um dos nós será desligado.

O projeto roda de dois jeitos:

- **Docker Compose**: tudo em uma única máquina, para desenvolvimento e testes. Ver [Rodando com Docker Compose](#rodando-com-docker-compose).
- **k3s**: cluster com 3 nós, todos server (etcd embutido), com réplicas e banco replicado. Manifests na pasta `k8s/`. Ver [Rodando no cluster k3s](#rodando-no-cluster-k3s).

## Arquitetura

```
                 navegador
                     │
                     ▼
              ┌─────────────┐
              │  frontend   │  React  (:3000)
              └──────┬──────┘
                     │  /api/  (proxy interno)
                     ▼
              ┌─────────────┐
              │ api-gateway │  Spring Cloud Gateway  (:8081)
              └──────┬──────┘
         ┌───────────┼───────────┐
         ▼           ▼           ▼
     ┌───────┐ ┌─────────────┐ ┌───────┐
     │ user  │ │ transaction │ │ cards │
     └───┬───┘ └──────┬──────┘ └───┬───┘
         │            │            │
         ├──── RabbitMQ ───┐       │
         │            │    ▼       │
         │            │ ┌───────┐  │
         │            │ │ email │──┼──► MailHog
         │            │ └───────┘  │
         ▼            ▼            ▼
       ┌──────────────────────────────┐
       │           PostgreSQL         │
       └──────────────────────────────┘
```

O navegador só conversa com o frontend. As chamadas para `/api/...` são repassadas pelo próprio frontend ao gateway, que as encaminha ao microsserviço correspondente. A comunicação entre serviços (validação de usuário/saldo nas transações, e-mail de boas-vindas no cadastro) passa pelo RabbitMQ.

## Serviços

| Serviço       | Pasta            | Porta interna | Exposto em          | Imagem                               |
|---------------|------------------|---------------|---------------------|--------------------------------------|
| frontend      | `frontend/`      | 8080          | `localhost:3000`    | `luihnoliv/montbank-frontend`        |
| api-gateway   | `api-gateway/`   | 8081          | `localhost:8081`    | `luihnoliv/montbank-gateway`         |
| user          | `ms-user/`       | 8082          | —                   | `luihnoliv/montbank-user`            |
| transaction   | `ms-transaction/`| 8083          | —                   | `luihnoliv/montbank-transaction`     |
| cards         | `ms-cards/`      | 8084          | —                   | `luihnoliv/montbank-cards`           |
| email         | `ms-email/`      | —             | —                   | `luihnoliv/montbank-email`           |
| postgres      | —                | 5432          | —                   | `postgres:15-alpine`                 |
| rabbitmq      | —                | 5672          | `localhost:15672`   | `rabbitmq:3-management`              |
| mailhog       | —                | 1025          | `localhost:8025`    | `mailhog/mailhog`                    |

**Stack:** Java 17 + Spring Boot, Spring Cloud Gateway, React, PostgreSQL, RabbitMQ, Docker.

## Rodando com Docker Compose

Pré-requisitos: Git e Docker (Docker Desktop no Windows).

```bash
git clone https://github.com/LuizHenOliveira/montbank-k8s.git
cd montbank-k8s
git checkout dev

docker compose pull
docker compose up -d --no-build
```

O `--no-build` garante que nada é compilado na sua máquina: tudo vem pronto do Docker Hub. Na primeira vez o download leva alguns minutos.

Depois que subir:

| O quê                     | Onde                                              |
|---------------------------|---------------------------------------------------|
| Aplicação                 | http://localhost:3000                             |
| API (gateway)             | http://localhost:8081                             |
| Painel do RabbitMQ        | http://localhost:15672 (`guest` / `guest`)        |
| Caixa de e-mails (MailHog)| http://localhost:8025                             |

Também é possível acessar de outro PC da mesma rede usando o IP da máquina: `http://<ip-do-pc>:3000`.

Comandos do dia a dia:

```bash
docker compose ps                 # status dos containers
docker compose logs -f user       # logs de um serviço
docker compose down               # derruba tudo (mantém o banco)
docker compose down -v            # derruba tudo e apaga o banco
```

### Versões publicadas

| Tag   | O que mudou                                                                  |
|-------|------------------------------------------------------------------------------|
| `1.0` | Primeira versão com build multi-stage.                                       |
| `1.1` | Imagens Java com JRE (~250 MB menores cada); frontend chama a API por caminho relativo (`/api`) via proxy, pronto para o Kubernetes. |

### Publicando uma versão nova

Toda mudança de código gera uma tag nova (`1.1` → `1.2`). Uma tag já publicada nunca é sobrescrita, porque o Kubernetes não baixa de novo uma tag que já está em cache no nó.

1. Trocar a tag no `docker-compose.yaml`.
2. `docker compose build` e testar localmente.
3. `docker compose push`.
4. Trocar a tag nos manifests da `k8s/` e no `TAG=` do `k8s/pre-pull.sh`.
5. Commitar.

O build só é feito no PC de desenvolvimento. Os nós do cluster nunca compilam nada: só baixam as imagens do Docker Hub.

## Rodando no cluster k3s

### O cluster

- 3 nós, **todos server** (control-plane + worker) com **etcd embutido**. O etcd precisa de maioria (2 de 3), então o cluster aguenta perder 1 nó.
- Hoje: 3 VMs Ubuntu Server no VirtualBox (`k8s-1`, `k8s-2`, `k8s-3`), 4 GB de RAM e 1 CPU cada, num PC só.
- Na demo final: um notebook por integrante, VMs com rede em bridge. Os notebooks são mais fracos, então memória é o recurso que mais importa.

### O que roda no cluster

Tudo fica no namespace `montbank`.

| Componente  | Réplicas | Memória (request / limit) | Observação |
|-------------|----------|---------------------------|------------|
| frontend    | 2        | 384Mi / 1Gi               | NodePort `30000` |
| gateway     | 2        | 384Mi / 512Mi             | |
| user        | 2        | 384Mi / 512Mi             | |
| transaction | 2        | 384Mi / 512Mi             | |
| cards       | 2        | 384Mi / 512Mi             | |
| email       | 2        | 384Mi / 512Mi             | sem Service: só consome a fila |
| rabbitmq    | 1        | 256Mi / 512Mi             | painel no NodePort `30672` |
| mailhog     | 1        | 32Mi / 128Mi              | web no NodePort `30025` |
| montbank-db | 3        | 256Mi / 512Mi             | PostgreSQL com CloudNativePG, 1 instância por nó |

Uso real medido com `kubectl top`: cerca de **2,2 GB de 4 GB por nó** (contando k3s e etcd), e **~2,5 GB do MontBank** somando todos os pods.

Acesso pelo **IP virtual** (ver [IP virtual (kube-vip)](#ip-virtual-kube-vip)) ou pelo IP de **qualquer** nó:

| O quê              | Pelo VIP                     | Pelo IP de um nó          |
|--------------------|------------------------------|---------------------------|
| Aplicação          | `http://192.168.1.200:30000` | `http://<ip-do-nó>:30000` |
| Painel do RabbitMQ | `http://192.168.1.200:30672` | `http://<ip-do-nó>:30672` |
| MailHog            | `http://192.168.1.200:30025` | `http://<ip-do-nó>:30025` |

### Pasta `k8s/`

| Arquivo            | O que tem |
|--------------------|-----------|
| `00-banco.yaml`    | namespace, Secret do banco e o `Cluster` do CloudNativePG (3 instâncias, 1 réplica síncrona) |
| `01-config.yaml`   | ConfigMap com as variáveis comuns e Secret com senhas do RabbitMQ e JWT |
| `02-infra.yaml`    | RabbitMQ e MailHog |
| `03-backend.yaml`  | user, transaction, cards, email e gateway |
| `04-frontend.yaml` | frontend |
| `05-vip.yaml`      | kube-vip (IP virtual do cluster), com o VIP num ConfigMap no topo do arquivo |
| `ha-cluster.sh`    | deixa o CoreDNS com 3 réplicas e o operator do CNPG com 2 |
| `pre-pull.sh`      | baixa todas as imagens no nó |

### Preparando os nós

> Isso vai ser simplificado: a ideia é ter uma VM modelo (`.ova`) pronta para importar.

- **3 VMs Ubuntu Server** no VirtualBox, **4 GB de RAM** cada, rede em **bridge** (cada VM ganha um IP da rede local, como se fosse outro PC).
- **Hostname e machine-id diferentes em cada VM.** O k3s usa o hostname como nome do nó, e VMs com o mesmo machine-id podem receber o mesmo IP do DHCP. Se clonar uma VM, trocar os dois no clone e reiniciar:
  ```bash
  sudo hostnamectl set-hostname k8s-2
  sudo rm -f /etc/machine-id /var/lib/dbus/machine-id
  sudo systemd-machine-id-setup
  sudo reboot
  ```
- **Conferir o nome da placa de rede** com `ip a`. Nas nossas VMs é `enp0s3`, e esse nome vai no `--flannel-iface` da instalação do k3s.
- **Windows com Hyper-V ligado** (WSL2, Docker Desktop): o VirtualBox roda por cima do Hyper-V. Nesse caso, a configuração que funcionou foi **1 CPU** por VM e a interface de paravirtualização **Default** (Configurações → Sistema → Aceleração, ou `VBoxManage modifyvm <vm> --cpus 1 --paravirtprovider default`).

### Partindo do cluster do tutorial

O tutorial do professor já cria os 3 nós como server. Nesse caso não precisa reinstalar o k3s: só apagar os apps do tutorial e seguir a partir do **passo 2** de "Subindo do zero".

```bash
kubectl delete deployment,service hello-app contador-app
kubectl delete pvc contador-data
```

### Subindo do zero

1. **k3s.** No primeiro nó:
   ```bash
   curl -sfL https://get.k3s.io | K3S_TOKEN=<segredo> sh -s - server --cluster-init --flannel-iface enp0s3
   ```
   Nos outros dois:
   ```bash
   curl -sfL https://get.k3s.io | K3S_TOKEN=<segredo> sh -s - server --server https://<ip-do-k8s-1>:6443 --flannel-iface enp0s3
   ```
   O `--flannel-iface` diz qual placa de rede liga os nós (`enp0s3` nas nossas VMs; confira com `ip a`).
   Conferir com `sudo kubectl get nodes` (3 nós `Ready`).

2. **Operator do CloudNativePG** (uma vez, em qualquer nó):
   ```bash
   sudo kubectl apply --server-side -f https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-1.30/releases/cnpg-1.30.2.yaml
   ```

3. **MontBank** (o `apply` lê só os `.yaml`, em ordem):
   ```bash
   sudo kubectl apply -f k8s/
   sudo kubectl get pods -n montbank -o wide -w
   ```
   Os serviços Java levam alguns minutos para subir com 1 CPU. Reinícios no começo são normais enquanto o banco e o RabbitMQ ainda não estão prontos.
   Antes de aplicar, conferir o VIP no topo do `k8s/05-vip.yaml` (ver [IP virtual](#ip-virtual-kube-vip)).

4. **Em cada um dos 3 nós:**
   ```bash
   sudo bash k8s/ha-cluster.sh
   sudo bash k8s/pre-pull.sh
   ```

### kubectl sem sudo

O arquivo de acesso do k3s (`/etc/rancher/k3s/k3s.yaml`) só é legível pelo root. Para usar `kubectl` sem `sudo`, executar em cada nó:

```bash
mkdir -p ~/.kube
sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
sudo chown $USER:$USER ~/.kube/config
echo 'export KUBECONFIG=~/.kube/config' >> ~/.bashrc
source ~/.bashrc
```

Os scripts da `k8s/` continuam precisando de `sudo`.

### IP virtual (kube-vip)

Sem um IP virtual, o cliente acessa o IP de um nó específico e perde o acesso se esse nó cair, mesmo com a aplicação disponível nos outros dois. O **kube-vip** (`k8s/05-vip.yaml`) mantém um IP adicional, `192.168.1.200`, que não pertence a um nó fixo: ele é atribuído ao nó líder e migra automaticamente quando esse nó falha.

**Funcionamento**

- Um DaemonSet executa o kube-vip em cada nó control-plane (no nosso cluster, os três).
- As instâncias disputam um *lease* do Kubernetes (`plndr-cp-lock`, em `kube-system`). A vencedora atribui o VIP à interface `enp0s3` do seu nó.
- No modo **ARP**, o líder anuncia à rede (ARP gratuito) que o VIP corresponde ao seu endereço MAC.
- Se o líder deixa de renovar o lease, outra instância assume o VIP e faz um novo anúncio.
- A NodePort responde em qualquer endereço do nó, inclusive no VIP. Assim, `http://192.168.1.200:30000` chega ao nó líder, e o kube-proxy encaminha a requisição para uma réplica do frontend em qualquer nó.
- Cada instância acessa o **apiserver do próprio nó** (`KUBERNETES_SERVICE_HOST=127.0.0.1`, `KUBERNETES_SERVICE_PORT=6443`), e não o Service `kubernetes` (`10.43.0.1`). Isso é possível porque o pod usa `hostNetwork` e porque o certificado do k3s inclui `127.0.0.1`. O motivo está em [Problemas encontrados e correções](#problemas-encontrados-e-correções).

**Parâmetros**

| Parâmetro | Valor | Observação |
|-----------|-------|------------|
| Imagem | `ghcr.io/kube-vip/kube-vip:v1.3.2` | Tag fixa; incluída no `pre-pull.sh` |
| VIP / interface | `192.168.1.200` / `enp0s3` | ConfigMap `kube-vip-config`, no topo do arquivo |
| `vip_leaseduration` | 10 s | Padrão: 15 s |
| `vip_renewdeadline` | 6 s | Padrão: 10 s |
| `vip_retryperiod` | 2 s | Padrão: 2 s |

Os valores são um meio-termo entre os testados:

| Lease (duração/renovação/retry) | Migração na queda do líder | Troca de líder sem falha real |
|---------------------------------|----------------------------|-------------------------------|
| 15/10/2 (padrão) | ~16 s | não observada |
| 5/3/1 | ~9 s | **sim**: ~70 s após a volta de um nó ([problema 6](#6-troca-do-vip-sem-falha-real-com-lease-de-5-s)) |
| 10/6/2 (atual) | **~12 s** | não observada (5 min após a volta do nó) |

Quanto menor o lease, mais rápida a migração, mas maior o risco de o líder perder o VIP sem ter falhado, caso a renovação demore mais que o `vip_renewdeadline` (CPU saturada, etcd ou API lentos). O contador abaixo deve permanecer estável quando nenhum nó é derrubado ou religado:

```bash
sudo kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.leaseTransitions}{"\n"}'
```

#### Trocando o VIP

O VIP é definido em um único lugar: o ConfigMap `kube-vip-config`, no topo de `k8s/05-vip.yaml`.

1. Identificar a rede dos nós com `ip a` (ex.: `inet 192.168.43.57/24` → rede `192.168.43.0/24`).
2. Escolher um endereço **da mesma rede**, **livre** e **fora da faixa do DHCP** (ex.: `.200`). Para confirmar que está livre: `ping -c 2 <ip>`.
3. Alterar `address` e aplicar. O `rollout restart` é necessário porque o ConfigMap só é lido na inicialização do pod.
   ```bash
   sudo kubectl apply -f k8s/05-vip.yaml
   sudo kubectl -n kube-system rollout restart daemonset kube-vip
   ```
4. Se o nome da interface mudar, alterar também `vip_interface` (e o `--flannel-iface` do k3s).

#### Verificação

```bash
sudo kubectl -n kube-system get pods -l app=kube-vip -o wide     # um pod por nó
sudo kubectl -n kube-system get lease plndr-cp-lock \
  -o jsonpath='{.spec.holderIdentity}{"\n"}'                     # nó que detém o VIP
ip a show enp0s3 | grep 192.168.1.200                             # no líder, o VIP aparece na interface
sudo kubectl -n kube-system logs -l app=kube-vip --tail=20        # sem "Error retrieving lease lock"
```

Para medir a indisponibilidade, executar em uma máquina da rede (fora das VMs) e desligar a VM líder (`VBoxManage controlvm <vm> poweroff`):

```bash
while true; do echo "$(date +%T) $(curl -s -o /dev/null -m 2 -w '%{http_code}' http://192.168.1.200:30000)"; sleep 1; done
```

A queda de um nó que não é o líder não afeta o VIP.

#### Cuidados

- O VIP precisa pertencer à mesma rede dos nós; ao mudar de rede, ele deve ser trocado.
- Em hotspot de celular, alguns aparelhos isolam os clientes entre si, e a bridge do VirtualBox sobre Wi-Fi pode interferir no ARP. **O VIP deve ser testado na rede da apresentação com antecedência.**
- O VIP também responde na porta 6443, mas o certificado do k3s não o inclui. Para usar `kubectl` pelo VIP, o k3s precisaria ser instalado com `--tls-san <vip>`. Isso não é necessário para a aplicação.

### Tolerância à queda de um nó

| Mecanismo | O que faz |
|-----------|-----------|
| Réplicas espalhadas | Os serviços com 2 réplicas usam `topologySpreadConstraints` com `DoNotSchedule`, então as réplicas nunca ficam no mesmo nó. `nodeTaintsPolicy: Honor` desconsidera o nó caído, e `matchLabelKeys: [pod-template-hash]` considera apenas os pods da versão atual durante um rollout. |
| Realocação rápida | Por padrão, o Kubernetes aguarda 5 min para remover os pods de um nó indisponível. Todos os Deployments têm `tolerations` de 30 s. |
| Banco replicado | O CloudNativePG mantém 1 primário e 2 réplicas, uma por nó. Na falha do primário, uma réplica é promovida e o Service `montbank-db-rw` passa a apontar para ela. Com 1 réplica síncrona, nenhuma transação confirmada é perdida. |
| Pool de conexões | O pool dos serviços Java descarta conexões mortas e se reconecta ao novo primário sem reinício (ver [Pool de conexões com o banco](#pool-de-conexões-com-o-banco)). |
| CoreDNS e operator do CNPG | O k3s cria o CoreDNS com 1 réplica, e o operator do CNPG também tem 1. Se o nó deles cai, o DNS do cluster e o failover do banco ficam indisponíveis por ~5 min. O `ha-cluster.sh` mantém 3 réplicas do CoreDNS e 2 do operator, com `podAntiAffinity` obrigatória por nó. Durante uma queda, a réplica excedente fica `Pending` até o nó voltar. O arquivo `coredns.yaml.skip` impede o k3s de desfazer a alteração ao reiniciar. |
| IP virtual | O kube-vip migra o VIP para outro nó quando o líder cai (ver [IP virtual](#ip-virtual-kube-vip)). |
| Imagens pré-carregadas | O `pre-pull.sh` evita que um pod recriado em outro nó precise baixar a imagem (o frontend tem ~850 MB) durante a demonstração. |

Para simular uma falha, desligar uma VM e acompanhar a partir de outro nó:

```bash
VBoxManage controlvm k8s-2 poweroff                       # no Windows
sudo kubectl get pods -n montbank -o wide -w              # em outro nó
sudo kubectl get cluster -n montbank                      # instância primária do banco
```

Quando o nó volta, os pods recriados permanecem nos outros nós. Para redistribuí-los:

```bash
sudo kubectl -n montbank rollout restart deployment
```

### Pool de conexões com o banco

Os parâmetros ficam no ConfigMap `montbank-config` (`k8s/01-config.yaml`) e chegam a `user`, `transaction` e `cards` via `envFrom`. O `email` também os recebe, mas não usa banco. O `gateway` recebe apenas `JAVA_TOOL_OPTIONS`. O Spring Boot mapeia as variáveis `SPRING_DATASOURCE_HIKARI_*` para as propriedades do HikariCP, sem alteração de código.

Driver JDBC do PostgreSQL (na URL, em segundos):

| Parâmetro | Valor | Padrão | Justificativa |
|-----------|-------|--------|---------------|
| `connectTimeout` | 5 | 10 | O banco está na rede do cluster e responde em milissegundos; um destino indisponível é detectado mais cedo. |
| `socketTimeout` | 15 | sem limite | Sem limite, uma consulta em conexão morta pode ficar bloqueada por minutos. As consultas da aplicação levam milissegundos. |
| `tcpKeepAlive` | `true` | `false` | Ativa o keepalive TCP do sistema operacional. Tem efeito limitado (o Linux só começa a testar após 2 h de inatividade); a detecção efetiva vem do `keepaliveTime` do Hikari. |

HikariCP (em milissegundos):

| Variável | Valor | Padrão | Justificativa |
|----------|-------|--------|---------------|
| `SPRING_DATASOURCE_HIKARI_KEEPALIVETIME` | 30000 | desativado | Testa conexões ociosas a cada 30 s e descarta as mortas em segundo plano. 30 s é o mínimo aceito. |
| `SPRING_DATASOURCE_HIKARI_CONNECTIONTIMEOUT` | 10000 | 30000 | Tempo máximo de espera por uma conexão do pool. |
| `SPRING_DATASOURCE_HIKARI_VALIDATIONTIMEOUT` | 2000 | 5000 | Tempo máximo de validação de uma conexão. Deve ser menor que o `connectionTimeout`. |
| `SPRING_DATASOURCE_HIKARI_MAXLIFETIME` | 300000 | 1800000 | Renova cada conexão a cada 5 min. Deve ser maior que o `keepaliveTime`. |
| `SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE` | 5 | 10 | Suficiente para a carga da demonstração. Reduz as conexões no Postgres de 60 para 30 (3 serviços × 2 réplicas × 5) e o número de conexões a descartar num failover. |

Resultado: com o nó do primário derrubado, o login voltou a funcionar **sozinho em ~60–90 s**, sem reinício dos serviços. Esse tempo corresponde ao failover do CloudNativePG. Antes do ajuste, o login permanecia indisponível até os pods serem reiniciados.

Para aplicar uma alteração no ConfigMap (não exige imagem nova):

```bash
sudo kubectl apply -f k8s/01-config.yaml
sudo kubectl -n montbank rollout restart deployment user transaction cards
```

No Docker Compose esses parâmetros não são usados, pois há um único banco e não há failover.

### Resultados dos testes

Indisponibilidade medida com requisições a cada 1 s a partir de uma máquina fora do cluster.

| Data | Cenário | Resultado |
|------|---------|-----------|
| 08/12 | Queda do `k8s-2` (sem o primário do banco), acesso pelo IP de outro nó | **0 s** de indisponibilidade; nenhum pod `Pending` |
| 08/12 | Queda do `k8s-1` (com o primário do banco), acesso pelo IP de outro nó | **~4 s** de indisponibilidade do site; primário promovido automaticamente, sem perda de transações |
| 08/12 | `rollout restart` do frontend com probe `tcpSocket` | ~30 s de indisponibilidade ([problema 2](#2-frontend-indisponível-durante-o-rolling-update)) |
| 08/12 | `rollout restart` do frontend com probe `httpGet` | **0 s** de indisponibilidade |
| 09/12 | Queda do nó líder do VIP, lease padrão (15/10/2) | ~16 s de indisponibilidade |
| 09/12 | Queda do nó líder do VIP, lease 5/3/1, kube-vip via `10.43.0.1` | ~52 s de indisponibilidade ([problema 5](#5-vip-demorando-52-s-para-migrar)) |
| 09/12 | Queda do nó líder do VIP (`k8s-2`), lease 5/3/1, kube-vip via apiserver local | **~9 s** de indisponibilidade |
| 09/12 | Retorno do nó derrubado, lease 5/3/1 | VIP trocou de nó sem falha real ~70 s após o retorno ([problema 6](#6-troca-do-vip-sem-falha-real-com-lease-de-5-s)) |
| 09/12 | Queda do nó líder do VIP (`k8s-3`), lease 10/6/2 | **~12 s** de indisponibilidade |
| 09/12 | Retorno do `k8s-3`, lease 10/6/2 | VIP permaneceu no mesmo nó: `leaseTransitions` estável em 11 por 5 min, nenhuma falha no monitor |
| 09/12 | Queda do nó com o primário do banco, pool padrão | Login indisponível até reiniciar os serviços ([problema 3](#3-conexões-mortas-no-pool-após-o-failover-do-banco)) |
| 09/12 | Queda do nó com o primário do banco, pool ajustado | Login restabelecido **sozinho em ~60–90 s**, sem reinício |
| 09/12 | `rollout restart` sem `matchLabelKeys` | As 2 réplicas do `cards` ficaram no mesmo nó ([problema 4](#4-réplicas-no-mesmo-nó-após-o-rollout-restart)) |
| 09/12 | `rollout restart` com `matchLabelKeys` | Todas as réplicas em nós diferentes |

### Problemas encontrados e correções

#### 1. Pods `Pending` por falta de CPU reservável

Na primeira simulação de queda, os pods recriados ficaram `Pending`. Os requests de CPU eram de 100m, e as VMs têm 1 CPU: o `k8s-1` estava com 100% da CPU reservada e o `k8s-3` com 95%. Como o consumo real é de ~2m por pod, os requests foram reduzidos para 25m nos serviços, 10m no MailHog e 50m no Postgres.

#### 2. Frontend indisponível durante o rolling update

O dev server do React abre a porta antes de concluir a compilação, e a probe `tcpSocket` liberava tráfego para o pod novo antes de ele estar pronto (~30 s de indisponibilidade). As probes do frontend passaram a usar `httpGet` em `/`.

#### 3. Conexões mortas no pool após o failover do banco

```
HikariPool-1 - Connection is not available, request timed out after 30049ms (total=9, active=0, idle=9)
PSQLException: This connection has been closed
```

Quando o nó do primário é desligado abruptamente, as conexões TCP abertas não são encerradas: os pacotes são enviados ao endereço de um pod que não existe mais e não recebem resposta. O pool continuava considerando válidas as 9 conexões ociosas. Cada validação aguardava uma resposta que nunca chegava, e o tempo limite padrão de 30 s se esgotava antes de uma nova conexão ser aberta com o novo primário. O Service `montbank-db-rw` já apontava para o primário correto, mas as conexões existentes permaneciam ligadas ao endereço antigo.

Correção: timeouts no driver JDBC e keepalive no Hikari, conforme [Pool de conexões com o banco](#pool-de-conexões-com-o-banco).

#### 4. Réplicas no mesmo nó após o `rollout restart`

Durante um rolling update, os pods novos são criados enquanto os antigos ainda existem. O `topologySpreadConstraints` contabilizava pods antigos e novos juntos. Por isso, o pod novo era alocado no nó que parecia menos ocupado, e, após a remoção dos antigos, as 2 réplicas do `cards` ficaram no mesmo nó.

Correção: `matchLabelKeys: [pod-template-hash]` nos 6 Deployments (`03-backend.yaml` e `04-frontend.yaml`). Como cada versão de um Deployment tem um `pod-template-hash` diferente, o espalhamento passa a considerar apenas os pods da versão nova. Requer Kubernetes 1.27 ou superior.

#### 5. VIP demorando ~52 s para migrar

Com o lease de 5 s, a migração deveria levar poucos segundos. Os logs do kube-vip mostraram que, após a queda do líder (`k8s-2`), as demais instâncias não conseguiam ler o lease:

```
Error retrieving lease lock ... Get https://10.43.0.1:443/... Client.Timeout exceeded   (22:26:28, 22:26:40, 22:26:51)
```

O `k8s-3` só assumiu o VIP às 22:27:08. Dentro de um pod, o acesso padrão à API é feito pelo Service `kubernetes` (`10.43.0.1`), que distribui as chamadas entre os apiservers dos três nós. Após a queda, o endereço do nó caído permaneceu na lista por algum tempo, e parte das chamadas era enviada a ele, falhando apenas no timeout do cliente (~10 s cada). O tempo foi consumido aguardando a API, e não pelo lease.

Correção: `KUBERNETES_SERVICE_HOST=127.0.0.1` e `KUBERNETES_SERVICE_PORT=6443` no DaemonSet. Cada instância passa a usar o apiserver do próprio nó, que está disponível enquanto o nó estiver. Se o apiserver de um nó falhar, apenas a instância desse nó deixa de renovar o lease, e outro nó assume o VIP. Resultado: **~9 s** com o lease de 5 s.

#### 6. Troca do VIP sem falha real com lease de 5 s

Com o lease 5/3/1, quando o nó derrubado voltou, o VIP mudou de nó sozinho cerca de 70 s depois, sem que nenhum nó tivesse falhado. A causa provável é a lentidão do etcd ao sincronizar o membro que retornou: a renovação do lease passou dos 3 s do `vip_renewdeadline`, e o líder abriu mão do VIP.

Correção: lease 10/6/2, como meio-termo entre a migração rápida (5/3/1) e a estabilidade do padrão (15/10/2). O `vip_renewdeadline` de 6 s tolera o dobro da latência de renovação. Resultado: migração em **~12 s** na queda do líder (`k8s-3`) e nenhuma troca de líder no retorno do nó (`leaseTransitions` estável em 11 por 5 min, sem falhas no monitor).

### Decisões e cuidados

- **Os nomes dos Services são os mesmos do compose** (`user`, `transaction`, `cards`, `gateway`, `rabbitmq`, `mailhog`), porque estão fixos no `api-gateway/src/main/resources/application.yml` e no proxy do `frontend/package.json`. Não renomear.
- **O frontend chama a API por caminho relativo (`/api/...`).** O dev server do React as repassa para `http://gateway:8081`, o que permite acessar a aplicação pelo IP de qualquer nó. O `DANGEROUSLY_DISABLE_HOST_CHECK=true` no `frontend/Dockerfile` evita o erro "Invalid Host header" quando se acessa por IP.
- **Os serviços usam `montbank-db-rw`, não `postgres`.** É o Service do CloudNativePG que sempre aponta para o primário.
- **JVM:** `-XX:MaxRAMPercentage=60 -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Xss512k`, para caber nos nós com pouca memória.
- **O `email` não tem probes nem porta.** O ms-email não tem servidor web, só consome a fila, então uma probe na 8085 sempre falharia.
- **O `email` pode ter 2 réplicas** porque consome uma fila com nome fixo (`email.sender.queue`). As duas réplicas dividem as mensagens, e cada e-mail sai uma vez só.
- **Probes dos serviços Java são `tcpSocket`.** Nenhum serviço tem o actuator, então a probe só confere se a porta abriu. O frontend usa `httpGet` em `/`, porque a porta dele abre antes de o site estar pronto.
- **Requests de CPU baixos** (25m nos serviços, 10m no MailHog, 50m no Postgres) e sem limit de CPU. As VMs têm só 1 CPU e os pods usam ~2m. Com requests mais altos, não sobra CPU reservável para recriar os pods quando um nó cai.

### Limitações conhecidas

- **RabbitMQ e MailHog têm 1 réplica.** Se o nó deles cai, ficam ~2–3 min fora, e o RabbitMQ (sem volume) perde as mensagens que estavam na fila.
- **A migração do VIP leva alguns segundos** quando o nó líder cai (~12 s com o lease atual de 10 s). Durante esse intervalo, o acesso pelo VIP fica indisponível.
- **O VIP depende da rede** e precisa ser trocado manualmente quando a rede muda (ver [Trocando o VIP](#trocando-o-vip)). Não há Ingress.
- **O failover do banco leva ~60–90 s** até o login voltar a funcionar, que é o tempo de detecção e promoção do CloudNativePG.
- **O frontend roda o dev server do React,** que é pesado (~350 MB por réplica, medido). Um build estático com nginx usaria bem menos.
- **As senhas estão em texto no YAML.** Aceitável em um trabalho acadêmico, mas inadequado para produção.
- **`POST /api/auth/register` devolve o hash da senha** na resposta (ms-user).
- **`postgres/Dockerfile` e `RabbitMQ/Dockerfile` não são usados** nem pelo compose nem pelo cluster.

## Roadmap

- [x] Dockerfiles multi-stage e Docker Compose funcionando
- [x] Imagens publicadas no Docker Hub
- [x] Frontend independente de `localhost` (necessário para o cluster)
- [x] k3s com 3 servers (etcd embutido) em VMs no VirtualBox
- [x] Banco replicado com CloudNativePG
- [x] Manifests com réplicas, probes, limites de memória e espalhamento por nó
- [x] Aplicar e validar no cluster a versão atual dos manifests e dos scripts `ha-cluster.sh` e `pre-pull.sh`
- [x] Testar a queda de um nó (ver [resultados](#resultados-dos-testes))
- [x] IP virtual com kube-vip: migração em ~12 s, estável no retorno de um nó (lease 10/6/2)
- [x] Pool de conexões resiliente ao failover do banco
- [x] Espalhamento de réplicas preservado após `rollout restart` (`matchLabelKeys`)
- [ ] Levar o cluster para os notebooks (um nó por integrante, rede em bridge) e testar o VIP na rede da apresentação
- [ ] Frontend com build estático (nginx)

