# MontBank

> O código da aplicação (microsserviços, gateway e frontend) é do projeto original de **Dhiego Monteiro**: [DhiegoMonteiro/montbank-project](https://github.com/DhiegoMonteiro/montbank-project). Este repositório parte dele e acrescenta o Docker, o cluster k3s e os ajustes necessários para isso.

Banco digital fictício construído em microsserviços.

O objetivo é executar uma aplicação distribuída real em um cluster **k3s** com 3 nós, de forma que ela continue disponível quando um nó falha.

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
- 3 VMs Ubuntu Server no VirtualBox (`k8s-1`, `k8s-2`, `k8s-3`), 4 GB de RAM e 1 CPU cada.

### O que roda no cluster

Tudo fica no namespace `montbank`.

| Componente  | Réplicas | Memória (request / limit) | Observação |
|-------------|----------|---------------------------|------------|
| frontend    | 3        | 300Mi / 1Gi               | NodePort `30000` |
| gateway     | 3        | 256Mi / 512Mi             | |
| user        | 3        | 256Mi / 512Mi             | |
| transaction | 3        | 256Mi / 512Mi             | |
| cards       | 3        | 256Mi / 512Mi             | |
| email       | 3        | 256Mi / 512Mi             | sem Service: só consome a fila |
| rabbitmq    | 3        | 256Mi / 512Mi             | StatefulSet em cluster, filas espelhadas; painel no NodePort `30672` |
| mailhog     | 3        | 32Mi / 128Mi              | web no NodePort `30025`; cada réplica guarda os próprios e-mails |
| montbank-db | 3        | 256Mi / 512Mi             | PostgreSQL com CloudNativePG, 1 instância por nó |

Os `requests` de memória são baixos para que, com um nó fora, os outros 2 consigam reservar espaço para todos os pods recriados.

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
| `02-infra.yaml`    | RabbitMQ (cluster de 3, StatefulSet) e MailHog (3 réplicas) |
| `03-backend.yaml`  | user, transaction, cards, email e gateway |
| `04-frontend.yaml` | frontend |
| `05-vip.yaml`      | kube-vip (IP virtual do cluster), com o VIP num ConfigMap no topo do arquivo |
| `ha-cluster.sh`    | deixa o CoreDNS com 3 réplicas e o operator do CNPG com 2 |
| `pre-pull.sh`      | baixa todas as imagens no nó; com `--check`, confere sem internet e lista as que faltam |
| `setup-no.sh`      | configura uma VM importada do `.ova` como nó 1, 2 ou 3, sem internet (ver [Cluster a partir da VM modelo](#cluster-a-partir-da-vm-modelo)) |
| `limpar-modelo.sh` | apaga o estado do cluster de um clone, mantendo k3s e imagens, para gerar o `.ova` |
| `status.sh`        | painel do cluster: nós, pods prontos/total por nó (`Ok 1/1`), dono do VIP e primário do banco |
| `offline/cnpg-1.30.2.yaml` | cópia local do manifest do operator CloudNativePG (com `imagePullPolicy: IfNotPresent`) |

O `kubectl apply -f k8s/` lê apenas os `.yaml` da pasta, sem subpastas; o manifest do operator, em `offline/`, é aplicado à parte.

### Preparando os nós

> Esta seção e as duas seguintes descrevem a instalação manual. Com a VM modelo (`.ova`) e o `setup-no.sh`, o processo é automatizado: ver [Cluster a partir da VM modelo](#cluster-a-partir-da-vm-modelo).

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

### Partindo de um cluster k3s existente

Se já existe um cluster k3s com os 3 nós como server, não precisa reinstalar o k3s: só apagar os apps de exemplo e seguir a partir do **passo 2** de "Subindo do zero".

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

    O `--flannel-iface` diz qual placa de rede liga os nós (`enp0s3` nas nossas VMs; confira com `ip a`).
    Conferir com `sudo kubectl get nodes` (3 nós `Ready`).
2. **Operator do CloudNativePG** (uma vez, em qualquer nó):
   ```bash
    sudo kubectl apply --server-side -f k8s/offline/cnpg-1.30.2.yaml
   ```

    É a cópia local do [manifest oficial](https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-1.30/releases/cnpg-1.30.2.yaml), com uma única diferença: `imagePullPolicy: IfNotPresent` no operator. O original usa `Always`, que, sem internet, impede o operator de subir mesmo com a imagem já baixada.
3. **MontBank** (o `apply` lê só os `.yaml`, em ordem):
   ```bash
    sudo kubectl apply -f k8s/
    sudo kubectl get pods -n montbank -o wide -w
   ```

    Os serviços Java levam alguns minutos para subir com 1 CPU. Reinícios no começo são normais enquanto o banco e o RabbitMQ ainda não estão prontos.
    Antes de aplicar, conferir o VIP no topo do `k8s/05-vip.yaml` (ver [IP virtual](#ip-virtual-kube-vip)).

    **Cluster que já estava rodando com o RabbitMQ antigo** (Deployment com 1 réplica): o `apply` não troca um Deployment por um StatefulSet, então apagar o antigo antes:

    As filas antigas (sem volume) são perdidas; os serviços as recriam sozinhos.
4. **Em cada um dos 3 nós:**
   ```bash
    sudo bash k8s/ha-cluster.sh
    sudo bash k8s/pre-pull.sh
   ```

### kubectl sem sudo

Nos nós configurados pelo `setup-no.sh`, isso já é automático: o k3s é configurado com `write-kubeconfig-mode: "0644"`.

Na instalação manual, o arquivo de acesso do k3s (`/etc/rancher/k3s/k3s.yaml`) só é legível pelo root. Para usar `kubectl` sem `sudo`, executar em cada nó:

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
| `vip_leaseduration` | 15 s | Padrão |
| `vip_renewdeadline` | 10 s | Padrão |
| `vip_retryperiod` | 2 s | Padrão: 2 s |

Os valores são os padrões do kube-vip. O meio-termo 10/6/2 foi usado no desktop, mas voltou ao padrão na rede Wi-Fi ([problema 8](#8-nós-lentos-para-entrar-e-caindo-na-rede-wi-fi)):

| Lease (duração/renovação/retry) | Migração na queda do líder | Troca de líder sem falha real |
|---------------------------------|----------------------------|-------------------------------|
| 15/10/2 (padrão, atual) | ~16 s | não observada |
| 5/3/1 | ~9 s | **sim**: ~70 s após a volta de um nó ([problema 6](#6-troca-do-vip-sem-falha-real-com-lease-de-5-s)) |
| 10/6/2 | **~12 s** | não observada no desktop (5 min após a volta do nó) |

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
- Em hotspot de celular, alguns aparelhos isolam os clientes entre si, e a bridge do VirtualBox sobre Wi-Fi pode interferir no ARP. **O VIP deve ser testado na rede em que o cluster vai rodar.**
- O VIP também responde na porta 6443, mas o certificado do k3s não o inclui. Para usar `kubectl` pelo VIP, o k3s precisaria ser instalado com `--tls-san <vip>`. Isso não é necessário para a aplicação.

### Como cada requisito é atendido

| Requisito do projeto | Como é atendido | Onde |
|----------------------|-----------------|------|
| 3 máquinas, cada uma server (control plane, etcd e worker) | k3s com `--cluster-init` no nó 1 e `--server` nos outros dois; etcd embutido | [Subindo do zero](#subindo-do-zero), `setup-no.sh` |
| Um único endereço (vIP) que responde com qualquer máquina desligada | kube-vip em modo ARP: um DaemonSet disputa um *lease* e o líder coloca o VIP na placa; se ele cai, outro nó assume (~16 s). A NodePort responde no VIP | `k8s/05-vip.yaml`, [IP virtual](#ip-virtual-kube-vip) |
| Frontend, backend e banco (mais fila e e-mail) | frontend, gateway + 4 microsserviços, PostgreSQL, RabbitMQ e MailHog | `k8s/` |
| 3 réplicas de cada componente, 1 por nó, garantido pela configuração | Deployments com `replicas: 3` e `topologySpreadConstraints` (`maxSkew: 1`, `DoNotSchedule`, chave `kubernetes.io/hostname`); banco e RabbitMQ com `podAntiAffinity` obrigatória por nó | `03-backend.yaml`, `04-frontend.yaml`, `02-infra.yaml`, `00-banco.yaml` |
| 3 réplicas do banco com os mesmos dados | CloudNativePG: 1 primário e 2 réplicas por replicação em streaming, 1 delas síncrona (`dataDurability: required`), então uma transação confirmada já está em 2 nós | `00-banco.yaml` |
| Dados anteriores à falha continuam lá, e o sistema grava com um nó fora | Cada instância tem seu volume. Se o primário cai, uma réplica é promovida e o Service `montbank-db-rw` passa a apontar para ela (~60–90 s) | `00-banco.yaml`, [Pool de conexões](#pool-de-conexões-com-o-banco) |
| O usuário não perde o acesso quando uma máquina cai | As réplicas dos outros nós continuam atendendo; os pods do nó caído são recriados após ~90 s (60 s de *grace period* + 30 s de *toleration*) | [Tolerância à queda de um nó](#tolerância-à-queda-de-um-nó) |

### Tolerância à queda de um nó

| Mecanismo | O que faz |
|-----------|-----------|
| Réplicas espalhadas | Os serviços têm 3 réplicas e usam `topologySpreadConstraints` com `maxSkew: 1` e `DoNotSchedule`: com os 3 nós de pé, fica exatamente 1 réplica por nó. Com um nó fora, as réplicas dele são recriadas nos outros 2 (ficam 2 + 1), sem `Pending`. `nodeTaintsPolicy: Honor` desconsidera o nó caído, e `matchLabelKeys: [pod-template-hash]` considera apenas os pods da versão atual durante um rollout. |
| RabbitMQ em cluster | StatefulSet com 3 réplicas, `podAntiAffinity` obrigatória por nó e 1 volume `local-path` por réplica. A política `ha-all` espelha as filas nos 3 nós, e `pause_minority` faz o nó isolado pausar. Com um nó fora, os outros 2 mantêm o cluster e o quórum, e o pod do nó caído reentra com seus dados quando o nó volta (não é recriado em outro nó). |
| Realocação rápida | Por padrão, o Kubernetes aguarda 5 min para remover os pods de um nó indisponível. Todos os Deployments têm `tolerations` de 30 s. |
| Banco replicado | O CloudNativePG mantém 1 primário e 2 réplicas, uma por nó. Na falha do primário, uma réplica é promovida e o Service `montbank-db-rw` passa a apontar para ela. Com 1 réplica síncrona, nenhuma transação confirmada é perdida. |
| Pool de conexões | O pool dos serviços Java descarta conexões mortas e se reconecta ao novo primário sem reinício (ver [Pool de conexões com o banco](#pool-de-conexões-com-o-banco)). |
| CoreDNS e operator do CNPG | O k3s cria o CoreDNS com 1 réplica, e o operator do CNPG também tem 1. Se o nó deles cai, o DNS do cluster e o failover do banco ficam indisponíveis por ~5 min. O `ha-cluster.sh` mantém 3 réplicas do CoreDNS e 2 do operator, com `podAntiAffinity` obrigatória por nó. Durante uma queda, a réplica excedente fica `Pending` até o nó voltar. O arquivo `coredns.yaml.skip` impede o k3s de desfazer a alteração ao reiniciar. |
| IP virtual | O kube-vip migra o VIP para outro nó quando o líder cai (ver [IP virtual](#ip-virtual-kube-vip)). |
| Imagens pré-carregadas | O `pre-pull.sh` evita que um pod recriado em outro nó precise baixar a imagem (o frontend tem ~850 MB) durante uma queda de nó. |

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
| `SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE` | 5 | 10 | Suficiente para a carga esperada. Limita as conexões no Postgres a 45 (3 serviços × 3 réplicas × 5; o limite padrão do Postgres é 100) e o número de conexões a descartar num failover. |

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
| 09/12 | VM modelo importada 3 vezes no desktop, MontBank aplicado com só o nó 1 pronto | Aplicação funcionando pelo VIP, mas as 2 réplicas de `user`, `transaction`, `cards` e `email` no nó 1, e o `ha-cluster.sh` parado por tempo limite no rollout do CoreDNS ([problema 7](#7-réplicas-concentradas-no-nó-1-e-tempo-limite-do-coredns-no-setup)) |
| 09/12 | Mesmas VMs refeitas com `--refazer`, MontBank aplicado depois dos 3 nós prontos | Nó 1 concluído sem erro, rollout do CoreDNS dentro do tempo, réplicas em nós diferentes desde a criação, `kubectl` sem aviso de permissão |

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

#### 7. Réplicas concentradas no nó 1 e tempo limite do CoreDNS no setup

No primeiro teste da VM modelo, o `setup-no.sh` aplicava o MontBank no nó 1 logo após o k3s subir, antes da entrada dos nós 2 e 3. Com um único nó, o `topologySpreadConstraints` só enxerga um domínio: as 2 réplicas de `user`, `transaction`, `cards` e `email` foram agendadas no nó 1 e lá permaneceram, sobrecarregando-o no início. Em seguida, com as 3 VMs de 1 CPU iniciando todos os pods ao mesmo tempo, o rollout do CoreDNS excedeu os 180 s do `ha-cluster.sh`, e o setup do nó 1 terminou com erro, embora o rollout tenha concluído sozinho depois.

Correção: o nó 1 passou a esperar os 3 nós `Ready`, executar o `ha-cluster.sh` e só então aplicar a `k8s/`. O `ha-cluster.sh` espera até 600 s pelos rollouts e, se o tempo esgotar, apenas avisa. Resultado: setup concluído sem erro e réplicas em nós diferentes desde a criação, sem necessidade de `rollout restart`.

No mesmo teste, todo comando `kubectl` exibia `WARN open /etc/rancher/k3s/config.yaml: permission denied`: o `kubectl` do k3s é o próprio binário `k3s` e lê o `config.yaml`, que era restrito ao root por conter o token. O token passou para `/etc/rancher/k3s/cluster-token` (restrito ao root, referenciado por `token-file`), e o `config.yaml` passou a ter permissão 644.

#### 8. Nós lentos para entrar e caindo na rede Wi-Fi

Sintoma: com as VMs em bridge sobre o Wi-Fi (hotspot e roteador doméstico), um dos nós demorava a entrar no cluster e, depois que o k3s subia, oscilava ou caía, mesmo trocando a ordem dos nós e a rede. O `ping` entre as VMs mostrava respostas duplicadas (`DUP!`), e o etcd registrava atrasos e trocas de líder durante a subida da aplicação.

Causa: os tempos padrão do etcd (heartbeat de 100 ms e eleição de 1 s) foram pensados para rede cabeada. Em bridge sobre Wi-Fi, picos de latência e perdas de pacote acima de 1 s são comuns; o etcd interpreta o atraso como falha do líder e inicia uma eleição. Durante a eleição, a API do Kubernetes fica lenta, o kubelet atrasa o status do nó e o kube-vip deixa de renovar o lease. Com a carga de subir o banco e os serviços ao mesmo tempo, o efeito se repete em cadeia.

Correção, gravada pelo `setup-no.sh` no `config.yaml`:

| Ajuste | Padrão | Novo | Efeito |
|--------|--------|------|--------|
| `etcd-arg: heartbeat-interval` | 100 ms | 500 ms | Menos mensagens entre os membros |
| `etcd-arg: election-timeout` | 1 s | 5 s | Engasgos de até 5 s na rede não derrubam o líder |
| `kube-controller-manager-arg: node-monitor-grace-period` | 50 s | 60 s | Um nó só é marcado `NotReady` após 60 s sem status |
| Lease do kube-vip (`05-vip.yaml`) | 10/6/2 | 15/10/2 | O líder tolera até 10 s de renovação lenta |

Custo: na queda real de um nó, o etcd leva até ~5 s para eleger outro líder (se o nó caído era o líder), o VIP migra em ~16 s, e os pods do nó caído são recriados após ~90 s (60 s de *grace period* + 30 s de toleration). As réplicas nos outros nós continuam atendendo nesse intervalo.

Os parâmetros do etcd precisam ser iguais nos 3 nós, por isso a mudança só vale com o cluster refeito (`setup-no.sh --refazer` nos 3). A medição da recuperação com esses valores está em [TESTES-A-FAZER.md](TESTES-A-FAZER.md).

Se o `ping` continuar com `DUP!` ou perda alta, o problema é a rede física, que esses ajustes não resolvem. Conferir se as 3 VMs têm MACs diferentes (`ip link show enp0s3`) e se o **Modo Promíscuo** da placa está em **Recusar** (Configurações → Rede → Avançado).

### Decisões e cuidados

- **Os nomes dos Services são os mesmos do compose** (`user`, `transaction`, `cards`, `gateway`, `rabbitmq`, `mailhog`), porque estão fixos no `api-gateway/src/main/resources/application.yml` e no proxy do `frontend/package.json`. Não renomear.
- **O frontend chama a API por caminho relativo (**`/api/...`**).** O dev server do React as repassa para `http://gateway:8081`, o que permite acessar a aplicação pelo IP de qualquer nó. O `DANGEROUSLY_DISABLE_HOST_CHECK=true` no `frontend/Dockerfile` evita o erro "Invalid Host header" quando se acessa por IP.
- **Os serviços usam** `montbank-db-rw`**, não** `postgres`**.** É o Service do CloudNativePG que sempre aponta para o primário.
- **JVM:** `-XX:MaxRAMPercentage=60 -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Xss512k`, para caber nos nós com pouca memória.
- **O** `email` **não tem probes nem porta.** O ms-email não tem servidor web, só consome a fila, então uma probe na 8085 sempre falharia.
- **O** `email` **pode ter 3 réplicas** porque consome uma fila com nome fixo (`email.sender.queue`). As réplicas dividem as mensagens, e cada e-mail sai uma vez só.
- **RabbitMQ sem mudar o código Java.** Os serviços declaram filas clássicas e duráveis; a política `ha-all` (aplicada no `postStart` do pod) espelha todas elas nos 3 nós, em vez de exigir filas do tipo *quorum*.
- **Probes dos serviços Java são** `tcpSocket`**.** Nenhum serviço tem o actuator, então a probe só confere se a porta abriu. O frontend usa `httpGet` em `/`, porque a porta dele abre antes de o site estar pronto.
- **Requests de CPU baixos** (25m nos serviços, 10m no MailHog, 50m no Postgres) e sem limit de CPU. As VMs têm só 1 CPU e os pods usam ~2m. Com requests mais altos, não sobra CPU reservável para recriar os pods quando um nó cai.

### Limitações conhecidas

- **MailHog tem 3 réplicas independentes.** Cada uma guarda os e-mails na própria memória, então os e-mails se dividem entre elas e se perdem quando o pod reinicia. O Service web usa `sessionAffinity: ClientIP` para o navegador ver sempre a mesma caixa; para achar um e-mail que não aparece, abrir `http://<ip-de-outro-nó>:30025`. É uma ferramenta de desenvolvimento, não faz parte do fluxo do sistema.
- **RabbitMQ usa filas espelhadas (**`ha-mode`**)**, recurso que a série 3.x ainda suporta, mas que está obsoleto. A imagem `rabbitmq:3-management` não deve ser trocada por uma 4.x sem migrar para filas *quorum*.
- **O pod do RabbitMQ de um nó caído não é recriado em outro nó** (o volume é preso ao nó). Os outros 2 seguem atendendo.
- **Depois que um nó volta, os pods dos Deployments não voltam sozinhos para ele** (ficam 2 + 1). Para redistribuir: `kubectl rollout restart deployment -n montbank`.
- **A migração do VIP leva alguns segundos** quando o nó líder cai (~16 s com o lease atual de 15 s). Durante esse intervalo, o acesso pelo VIP fica indisponível.
- **O VIP depende da rede** e precisa ser trocado manualmente quando a rede muda (ver [Trocando o VIP](#trocando-o-vip)). Não há Ingress.
- **O failover do banco leva ~60–90 s** até o login voltar a funcionar, que é o tempo de detecção e promoção do CloudNativePG.
- **O frontend roda o dev server do React,** que é pesado (~350 MB por réplica, medido). Um build estático com nginx usaria bem menos.
- **As senhas estão em texto no YAML,** e o token do cluster está fixo no `setup-no.sh`. Inadequado para produção.
- **Um cluster não sobrevive à troca de IPs dos nós,** porque o etcd grava os endereços. Com IPs novos, o cluster é refeito com `setup-no.sh --refazer`, e o banco recomeça vazio.
- `POST /api/auth/register` **devolve o hash da senha** na resposta (ms-user).
- `postgres/Dockerfile` **e** `RabbitMQ/Dockerfile` **não são usados** nem pelo compose nem pelo cluster.

## Cluster a partir da VM modelo

Cada nó é uma VM em uma máquina física diferente, em rede bridge. As três VMs vêm do mesmo arquivo `.ova`, gerado a partir de um clone da `k8s-3`, que já tem Ubuntu, k3s e todas as imagens. **Nada é baixado da internet**: o `setup-no.sh` define se a VM é o nó 1, 2 ou 3 e monta o cluster offline.

| Onde                    | Quando                | O quê                                                                                     |
| ----------------------- | --------------------- | ----------------------------------------------------------------------------------------- |
| Máquina de preparo      | uma vez               | [Gerar o](#1-gerando-o-modelo-no-desktop) `.ova` a partir de um clone da `k8s-3`          |
| Máquina de preparo      | opcional              | [Testar o](#testando-o-modelo-no-desktop) `.ova` importando-o 3 vezes                     |
| Cada máquina do cluster | na instalação         | [Importar](#2-importando-em-cada-máquina) o `.ova` e [rodar o setup](#4-rodando-o-setup) |

### 1. Gerando o modelo no desktop

As VMs atuais (`k8s-1`, `k8s-2`, `k8s-3`) são preservadas como backup. Nenhum passo abaixo apaga ou altera essas VMs: tudo que é destrutivo acontece no clone. **A ordem importa.**

1. **Trazer o repositório para a** `k8s-3` (cluster ligado, com internet). O `.ova` leva o repositório que estiver na VM em `~/montbank-k8s`, então ele precisa estar na versão atual da branch `dev` (com as alterações já enviadas ao GitHub). Na `k8s-3`:
   ```bash
    cd ~
    if [ -d montbank-k8s ]; then
      git -C montbank-k8s pull                 # já clonado: atualiza
    else
      git clone -b dev https://github.com/LuizHenOliveira/montbank-k8s.git   # primeira vez
    fi
    cd ~/montbank-k8s
    sudo bash k8s/pre-pull.sh          # baixa o que faltar
    sudo bash k8s/pre-pull.sh --check  # deve terminar com "todas as N imagens estão no nó"
   ```

    Se o `git` não estiver instalado: `sudo apt install -y git`. O clone via git também garante que os scripts chegam com final de linha LF. Copiados do Windows com `scp`, eles podem vir com CRLF e falhar no bash.
    O `--check` precisa do cluster rodando, porque lê dos manifests do k3s a lista das imagens do sistema (CoreDNS, local-path, metrics-server, pause).
2. **Desligar a** `k8s-3`: `sudo poweroff`. As outras duas podem continuar ligadas.
3. **Clone completo.** No VirtualBox: `k8s-3` → Clonar.
   - Nome: `montbank-modelo`.
   - Política de endereço MAC: **gerar novos endereços MAC para todas as placas de rede**.
   - Tipo: **clone completo**. O clone vinculado cria um snapshot na `k8s-3`, ou seja, altera o backup.
4. **Desconectar o cabo do clone antes de ligá-lo**: Configurações → Rede → Avançado → desmarcar **Cabo conectado**. O clone liga com o k3s e a identidade do etcd da `k8s-3` e, com rede, tentaria entrar no cluster de backup.
5. **Ligar o clone e limpar.** No console da VM:
   ```bash
    rm -rf ~/k8s                       # cópia antiga feita com scp, para não ser usada por engano
    cd ~/montbank-k8s
    sudo bash k8s/limpar-modelo.sh     # pede para digitar LIMPAR
    sudo poweroff
   ```

    O `rm -rf ~/k8s` é feito no clone, não na `k8s-3`, que continua com a cópia antiga como estava.
    O script para o k3s e o desabilita no boot. Ele apaga o estado do cluster (etcd, certificados, token, volumes do local-path, kubeconfig, `config.yaml` e node-password), mas mantém o binário do k3s e as imagens do containerd. Também zera o `machine-id` e apaga as chaves SSH, para que cada VM importada gere as suas no primeiro boot.
6. **Reconectar o cabo** (marcar **Cabo conectado** de novo). Essa configuração vai junto no `.ova`.
7. **Exportar.** Arquivo → Exportar appliance → `montbank-modelo`, com política de MAC **remover todos os endereços MAC**. O resultado é um único `montbank-modelo.ova`, que é copiado para cada máquina do cluster (por exemplo, em um pen drive).

### 2. Importando em cada máquina

Requisitos: VirtualBox instalado, **pelo menos 8 GB de RAM** na máquina (a VM usa 4 GB) e conexão à rede onde o cluster vai rodar.

1. Arquivo → Importar appliance → `montbank-modelo.ova`:
   - política de MAC: **gerar novos endereços MAC para todas as placas de rede**;
   - memória: **4096 MB**;
   - CPUs: ver [Quantas CPUs usar](#quantas-cpus-usar).
2. Configurações → Rede → Placa 1: **Placa em modo Bridge**, sobre a **placa de rede física** da máquina (Wi-Fi ou cabo), com **Cabo conectado** marcado.
3. Ligar a VM e conferir com `ip a` se ela recebeu um IP da rede local.

Como o `machine-id` foi zerado no modelo, cada VM gera um novo no primeiro boot e recebe um IP diferente do DHCP.

#### Quantas CPUs usar

Depende de o Hyper-V do Windows estar ativo. Ele é ativado por WSL2, Docker Desktop, Windows Sandbox ou pela "integridade de memória" do Windows. Com ele ativo, o VirtualBox roda por cima do Hyper-V, mais lento e menos estável com várias CPUs.

| Como verificar | Hyper-V ativo | Hyper-V inativo |
|----------------|---------------|-----------------|
| Ícone na barra de status da VM em execução | tartaruga verde | chip com "V" |
| `systeminfo` no Prompt de Comando, seção "Requisitos do Hyper-V" | "Um hipervisor foi detectado" | lista os requisitos (VT-x etc.) |
| **Usar** | **1 CPU**, paravirtualização **Default** | **2 CPUs** |

Para alterar com a VM desligada: `VBoxManage modifyvm <vm> --cpus 2` (ou 1).

### 3. Escolhendo o VIP

O VIP tem que estar na mesma rede dos nós, livre e fora da faixa do DHCP da rede.

1. Ver o IP do nó 1 com `ip a`, por exemplo `inet 192.168.43.57/24` → rede `192.168.43.0/24`.
2. Escolher um endereço alto dessa rede, por exemplo `192.168.43.200`.
3. Confirmar que ninguém responde nele: `ping -c 2 192.168.43.200`.

O `setup-no.sh` recusa um VIP fora da rede do nó. Redes pequenas, como a do hotspot de iPhone (`172.20.10.0/28`, só 14 endereços, todos sujeitos ao DHCP), não deixam espaço para um VIP fora do DHCP. Prefira uma rede `/24`.

### 4. Rodando o setup

Em cada VM, na pasta do repositório (`cd ~/montbank-k8s`). **Um nó por vez, nesta ordem**, porque o etcd não aceita bem dois nós entrando ao mesmo tempo:

| Ordem | Onde | Comando | Esperar até aparecer |
|-------|------|---------|----------------------|
| 1 | nó 1 | `sudo bash k8s/setup-no.sh 1 --vip 192.168.43.200` | `esperando os nós 2 e 3` |
| 2 | nó 2 | `sudo bash k8s/setup-no.sh 2 --no1 192.168.43.57 --vip 192.168.43.200` | `k8s-2 pronto` |
| 3 | nó 3 | `sudo bash k8s/setup-no.sh 3 --no1 192.168.43.57 --vip 192.168.43.200` | `k8s-3 pronto` |

O nó 1 termina sozinho depois que os outros dois entram: roda o `ha-cluster.sh` e só então aplica o MontBank. Rodar o script sem argumentos mostra o uso.

O que o script faz:

- Define o hostname `k8s-N` e descobre a placa e o IP pela rota padrão.
- Recusa um VIP fora da rede.
- Nos nós 2 e 3: espera o nó 1 responder e compara o relógio com ele. Avisa acima de 30 s e para acima de 5 min, porque um relógio adiantado ou atrasado faz o certificado do k3s ser recusado e gera alertas no etcd.
- Grava o token fixo em `/etc/rancher/k3s/cluster-token` (legível só pelo root) e escreve o `/etc/rancher/k3s/config.yaml` com permissão 644. O `kubectl` do k3s lê o `config.yaml` a cada comando; com o token em arquivo separado, o `config.yaml` não guarda nada sensível e o `kubectl` sem `sudo` não emite aviso de permissão. Conteúdo do `config.yaml`:
  - `token-file`, `node-ip`, `flannel-iface` e `tls-san` com o VIP;
  - `write-kubeconfig-mode: "0644"`, para usar `kubectl` sem `sudo`;
  - Traefik e servicelb desabilitados, porque não são usados e economizam memória;
  - tempos do etcd e do *grace period* dos nós maiores que o padrão, para tolerar a latência do Wi-Fi ([problema 8](#8-nós-lentos-para-entrar-e-caindo-na-rede-wi-fi));
  - `cluster-init` no nó 1, ou `server: https://<nó-1>:6443` nos outros.
- Sobe o k3s offline e espera o nó ficar `Ready`. Em seguida:
  - aplica no próprio nó o label `node-role.kubernetes.io/worker=true`. O efeito é só visual: o `kubectl get nodes` passa a mostrar os papéis `control-plane,etcd,worker`, deixando explícito que os servers também executam a aplicação. O label não altera o agendamento;
  - cria o `coredns.yaml.skip`, que só pode ser criado depois que o CoreDNS existe.
- Só no nó 1: grava o VIP e a placa no `05-vip.yaml` e aplica o operator do CNPG do arquivo local. Depois espera os 3 nós ficarem `Ready`, roda o `ha-cluster.sh` e só então aplica a `k8s/`. A espera evita dois problemas:
  - com um único nó, o `topologySpreadConstraints` só enxerga um domínio, e as réplicas de cada serviço ficariam todas no nó 1 (e lá continuariam depois da entrada dos outros);
  - com tudo subindo ao mesmo tempo em VMs de 1 CPU, o rollout do CoreDNS passava do tempo limite.
- O `ha-cluster.sh` espera até 10 min pelos rollouts. Se estourar, apenas avisa, porque a alteração já foi aplicada e o rollout termina sozinho.
- No fim, confere se todas as imagens estão no nó (`pre-pull.sh --check`).

Depois, acompanhar com `bash k8s/status.sh` e abrir `http://<VIP>:30000`. Os serviços Java levam alguns minutos para subir.

O banco começa vazio. Os usuários são cadastrados pela própria aplicação (ver [Testando a tolerância a falhas](#testando-a-tolerância-a-falhas)).

### 5. Se os IPs mudarem

O etcd grava o IP de cada nó, então um cluster não sobrevive à troca de IPs (por exemplo, se o DHCP distribuir endereços diferentes). Nesse caso, o cluster é refeito do zero nos 3 nós, na mesma ordem, com `--refazer`:

```bash
sudo bash k8s/setup-no.sh 1 --vip <vip> --refazer
sudo bash k8s/setup-no.sh 2 --no1 <ip-do-nó-1> --vip <vip> --refazer
sudo bash k8s/setup-no.sh 3 --no1 <ip-do-nó-1> --vip <vip> --refazer
```

O `--refazer` apaga apenas o estado do cluster (as imagens ficam), e o banco recomeça vazio.

### Problemas comuns

| Sintoma | Causa provável | O que fazer |
|---------|----------------|-------------|
| `sem rota padrão` | VM sem IP | Conferir a bridge na placa de rede e o "Cabo conectado"; `ip a` |
| Duas VMs com o mesmo IP | MAC repetido na importação | Reimportar com "gerar novos endereços MAC" |
| `o nó 1 não respondeu` | Setup do nó 1 não rodou, ou a rede isola os aparelhos | Testar `ping <ip-do-nó-1>` entre as VMs; sem ping, trocar de rede |
| `relógio ... diferente do nó 1` | Hora das máquinas diferente | Ativar o horário automático no Windows, reiniciar a VM e rodar de novo |
| Nó não fica `Ready` | Erro do k3s | `sudo journalctl -u k3s -n 50` |
| Pod em `ErrImagePull` / `ImagePullBackOff` | Imagem faltando no nó | `sudo bash k8s/pre-pull.sh --check`; com internet, `sudo bash k8s/pre-pull.sh` |
| VIP não responde, mas o IP dos nós sim | Rede ou bridge Wi-Fi bloqueando o ARP do VIP | Usar `http://<ip-de-um-nó>:30000` como plano B |
| `status.sh` mostra CoreDNS com 1 réplica | `ha-cluster.sh` não rodou | `sudo bash k8s/ha-cluster.sh` em qualquer nó |
| `ping` entre as VMs com `DUP!`, perda ou tempos altos | MAC repetido, Modo Promíscuo liberado ou Wi-Fi instável | Comparar `ip link show enp0s3` nas 3 VMs; Modo Promíscuo em **Recusar**; testar outra rede ([problema 8](#8-nós-lentos-para-entrar-e-caindo-na-rede-wi-fi)) |
| `já existe um cluster neste nó` | Setup já rodou nesta VM | Rodar de novo com `--refazer` (nos 3 nós, se os IPs mudaram) |

### Testando o modelo no desktop

O `.ova` pode ser validado em uma única máquina, importado 3 vezes.

1. **Desligar as VMs de backup** (`k8s-1`, `k8s-2`, `k8s-3`) e mantê-las desligadas durante o teste, para não haver IP, VIP ou hostname repetido na rede. Nenhum script é executado nelas.
2. **Importar o** `.ova` **3 vezes** com os nomes `teste-1`, `teste-2` e `teste-3` (diferentes dos backups) e **gerar novos endereços MAC** em cada importação.
3. **Rede em bridge** na placa do desktop e **1 CPU** por VM (o desktop usa Hyper-V).
4. **Ligar as 3** e conferir com `ip a` que cada uma recebeu um IP diferente.
5. **Rodar o setup** na ordem da [tabela](#4-rodando-o-setup), com um VIP livre da rede do desktop (por exemplo, `192.168.1.200`, livre com os backups desligados).
6. **Validar:**
   - `bash k8s/status.sh`: 3 nós `Ready`, réplicas em nós diferentes, VIP com dono, um primário;
   - `sudo bash k8s/pre-pull.sh --check` em cada VM: todas as imagens presentes;
   - `http://192.168.1.200:30000` abre, e o cadastro e a transação funcionam;
   - desligar a VM que detém o VIP (`VBoxManage controlvm teste-N poweroff`): ~16 s de indisponibilidade.
7. **Testar sem internet (recomendado):** desconectar o cabo de internet do roteador, mantendo a rede local, e repetir os passos 5 e 6 com `--refazer`.
8. **Ao final:** remover as VMs `teste-N` (Remover → Apagar todos os arquivos), apenas elas. Os backups podem ser religados.

## Testando a tolerância a falhas

### Preparação

- As 3 VMs ligadas e o `status.sh` mostrando `Ok 1/1` em todas as células, uma réplica de cada serviço por nó.
- No navegador: `http://<VIP>:30000` (aplicação) e `http://<VIP>:30025` (MailHog).
- Em um nó, um terminal com `bash k8s/status.sh`.
- Em outra máquina da rede, o monitor de disponibilidade:
  ```bash
  while true; do echo "$(date +%T) $(curl -s -o /dev/null -m 2 -w '%{http_code}' http://<VIP>:30000)"; sleep 1; done
  ```

### Passos

1. **O cluster.** `kubectl get nodes -o wide` e o `status.sh`: 3 nós (todos control-plane com etcd), as 3 réplicas de cada serviço em nós diferentes (`kubectl get pods -n montbank -o wide`), o nó que detém o VIP e o primário do banco. O `status.sh` mostra `Ok 1/1` em cada célula (pods prontos / pods totais daquele serviço no nó).
2. **A aplicação.** O banco começa vazio. Cadastrar 2 usuários, um para enviar e outro para receber. Digitar o CPF só com números. Cada usuário novo começa com R$ 50.
   | Usuário | Nome | CPF | E-mail |
    |---------|------|-----|--------|
    | Remetente | Ana Teste | `12345678909` | `ana@teste.com` |
    | Destinatário | Bruno Teste | `11144477735` | `bruno@teste.com` |
    | Reserva | — | `52998224725` | — |
    | Reserva | — | `98765432100` | — |

    Conferir o e-mail de boas-vindas no MailHog (como cada réplica guarda os próprios e-mails, se ele não aparecer, abrir a porta `30025` no IP de outro nó). Entrar como Ana e transferir R$ 10 para `bruno@teste.com` (a transação identifica o destinatário pelo e-mail). Entrar como Bruno e conferir o saldo de R$ 60.
3. **Queda do nó com o VIP.** Ver no `status.sh` qual nó tem `+VIP` e desligar essa VM (Fechar → Desligar a máquina, ou `VBoxManage controlvm <vm> poweroff`). **Esperado:** ~16 s sem resposta no monitor, depois `200`. O `status.sh` mostra o VIP em outro nó, a coluna do nó caído como `FORA` e, após ~90 s, os pods dele recriados nos outros dois (um nó passa a ter 2 réplicas do mesmo serviço). O RabbitMQ e o banco ficam com 2 de 3, porque seus volumes são presos ao nó.
4. **Religar o nó.** Ligar a VM e aguardar ficar `Ready` (1–2 min). **Esperar o nó voltar antes de derrubar outro**: com dois nós fora, o cluster perde o quórum (ver abaixo).
5. **Queda do nó com o primário do banco.** Ver no `status.sh` onde está o `PRIM` e desligar essa VM. **Esperado:** o site continua no ar; login e transações voltam sozinhos em **~60–90 s**, o tempo do failover do CloudNativePG. O `status.sh` mostra outra instância como `PRIM`. Entrar como Bruno: o saldo continua R$ 60, porque a réplica síncrona garante que nenhuma transação confirmada se perde.
6. **Reequilibrar.** Religar o nó. Os pods não voltam sozinhos para ele. Para redistribuir, sem indisponibilidade:
   ```bash
    kubectl rollout restart deployment -n montbank
   ```

### Queda de um segundo nó

O comportamento esperado de um cluster de 3 nós é tolerar **uma** falha. Com dois nós fora:

- O **etcd perde o quórum** (precisa de 2 dos 3 membros). A API do Kubernetes para de responder: o `kubectl` falha, e o `status.sh` mostra "API do Kubernetes não responde".
- Nada é recriado nem reagendado. Os pods que já rodam no nó restante continuam, então parte da aplicação pode seguir respondendo.
- O **banco não aceita escritas** (cadastro e transação). Com a réplica síncrona obrigatória (`dataDurability: required`), o primário não confirma uma transação sem uma réplica que a receba. Isso evita perda de dados. Se o nó restante tiver só uma réplica, não há promoção, porque o operator depende da API.
- Ao religar um dos nós, o quórum volta e o cluster se recupera sozinho, sem intervenção.
- Para tolerar duas falhas simultâneas, seriam necessários 5 nós (quórum de 3).

## Roadmap

- [x] Dockerfiles multi-stage e Docker Compose funcionando
- [x] Imagens publicadas no Docker Hub
- [x] Frontend independente de `localhost` (necessário para o cluster)
- [x] k3s com 3 servers (etcd embutido) em VMs no VirtualBox
- [x] Banco replicado com CloudNativePG
- [x] Manifests com réplicas, probes, limites de memória e espalhamento por nó
- [x] Aplicar e validar no cluster a versão atual dos manifests e dos scripts `ha-cluster.sh` e `pre-pull.sh`
- [x] Testar a queda de um nó (ver [resultados](#resultados-dos-testes))
- [x] IP virtual com kube-vip: migração em ~12 s com lease 10/6/2 no desktop; de volta ao padrão 15/10/2 (~16 s) para a rede Wi-Fi
- [x] Pool de conexões resiliente ao failover do banco
- [x] Espalhamento de réplicas preservado após `rollout restart` (`matchLabelKeys`)
- [x] VM modelo (`.ova`) com setup offline (`limpar-modelo.sh`, `setup-no.sh`, `status.sh`), testada no desktop com 3 importações
- [ ] Validar o cluster em máquinas físicas separadas, em rede bridge (ver [TESTES-A-FAZER.md](TESTES-A-FAZER.md))
- [ ] Frontend com build estático (nginx)

