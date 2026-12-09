# MontBank

> O código da aplicação (microsserviços, gateway e frontend) é do projeto original de **Dhiego Monteiro**: [DhiegoMonteiro/montbank-project](https://github.com/DhiegoMonteiro/montbank-project). Este repositório parte dele e acrescenta o Docker, o cluster k3s e os ajustes necessários pra isso.

Banco digital fictício construído em microsserviços, usado como base para o trabalho de **Tópicos Especiais em Sistemas Operacionais** 

A ideia do trabalho é pegar uma aplicação distribuída de verdade e colocar ela pra rodar num cluster **k3s** com 3 nós, de forma que a aplicação continue de pé quando um nó cai. Na apresentação, o professor vai derrubar um nó.

O projeto roda de dois jeitos:

- **Docker Compose**: tudo numa máquina só, pra desenvolver e testar. Ver [Rodando com Docker Compose](#rodando-com-docker-compose).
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

O navegador só conversa com o frontend. As chamadas pra `/api/...` são repassadas pelo próprio frontend pro gateway, que encaminha pro microsserviço certo. A comunicação entre serviços (validação de usuário/saldo nas transações, e-mail de boas-vindas no cadastro) passa pelo RabbitMQ.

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

Também dá pra acessar de outro PC da mesma rede usando o IP da máquina: `http://<ip-do-pc>:3000`.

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
| `1.1` | Imagens Java com JRE (~250 MB menores cada); frontend chama a API por caminho relativo (`/api`) via proxy, pronto pro Kubernetes. |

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

Acesso, pelo IP de **qualquer** nó:

| O quê              | Onde                      |
|--------------------|---------------------------|
| Aplicação          | `http://<ip-do-nó>:30000` |
| Painel do RabbitMQ | `http://<ip-do-nó>:30672` |
| MailHog            | `http://<ip-do-nó>:30025` |

### Pasta `k8s/`

| Arquivo            | O que tem |
|--------------------|-----------|
| `00-banco.yaml`    | namespace, Secret do banco e o `Cluster` do CloudNativePG (3 instâncias, 1 réplica síncrona) |
| `01-config.yaml`   | ConfigMap com as variáveis comuns e Secret com senhas do RabbitMQ e JWT |
| `02-infra.yaml`    | RabbitMQ e MailHog |
| `03-backend.yaml`  | user, transaction, cards, email e gateway |
| `04-frontend.yaml` | frontend |
| `ha-cluster.sh`    | deixa o CoreDNS com 3 réplicas e o operator do CNPG com 2 |
| `pre-pull.sh`      | baixa todas as imagens no nó |

### Preparando os nós

> Isso vai ser simplificado: a ideia é ter uma VM modelo (`.ova`) pronta pra importar.

- **3 VMs Ubuntu Server** no VirtualBox, **4 GB de RAM** cada, rede em **bridge** (cada VM ganha um IP da rede local, como se fosse outro PC).
- **Hostname e machine-id diferentes em cada VM.** O k3s usa o hostname como nome do nó, e VMs com o mesmo machine-id podem receber o mesmo IP do DHCP. Se clonar uma VM, trocar os dois no clone e reiniciar:
  ```bash
  sudo hostnamectl set-hostname k8s-2
  sudo rm -f /etc/machine-id /var/lib/dbus/machine-id
  sudo systemd-machine-id-setup
  sudo reboot
  ```
- **Conferir o nome da placa de rede** com `ip a`. Nas nossas VMs é `enp0s3`, e esse nome vai no `--flannel-iface` da instalação do k3s.
- **Windows com Hyper-V ligado** (WSL2, Docker Desktop): o VirtualBox roda por cima do Hyper-V. Nesse caso, o que funcionou pra gente foi **1 CPU** por VM e a interface de paravirtualização **Default** (Configurações → Sistema → Aceleração, ou `VBoxManage modifyvm <vm> --cpus 1 --paravirtprovider default`).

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
   Os serviços Java levam alguns minutos pra subir com 1 CPU. Reinícios no começo são normais enquanto o banco e o RabbitMQ ainda não estão prontos.

4. **Em cada um dos 3 nós:**
   ```bash
   sudo bash k8s/ha-cluster.sh
   sudo bash k8s/pre-pull.sh
   ```

### kubectl sem sudo

O arquivo de acesso do k3s (`/etc/rancher/k3s/k3s.yaml`) só é legível pelo root. Pra usar `kubectl` sem `sudo`, rodar em cada nó:

```bash
mkdir -p ~/.kube
sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
sudo chown $USER:$USER ~/.kube/config
echo 'export KUBECONFIG=~/.kube/config' >> ~/.bashrc
source ~/.bashrc
```

Os scripts da `k8s/` continuam precisando de `sudo`.

### Como ele aguenta a queda de um nó

- **Réplicas espalhadas.** Os serviços com 2 réplicas usam `topologySpreadConstraints` com `DoNotSchedule`, então nunca ficam as duas no mesmo nó. `nodeTaintsPolicy: Honor` faz o nó caído não contar nessa conta.
- **Realocação rápida.** Por padrão, o Kubernetes espera 5 min pra tirar os pods de um nó que sumiu. Todos os nossos Deployments têm `tolerations` de 30 s.
- **Banco.** O CloudNativePG mantém 1 primário e 2 réplicas, uma por nó. Se o primário cai, uma réplica é promovida, e o Service `montbank-db-rw` (que os serviços usam) passa a apontar pra ela. Com 1 réplica síncrona, nenhuma transação confirmada se perde no failover.
- **CoreDNS e operator do CNPG.** O k3s sobe o CoreDNS com 1 réplica, e o operator do CNPG também vem com 1. Se o nó deles cai, o DNS do cluster para e o failover do banco não acontece, até eles voltarem (~5 min). O `ha-cluster.sh` resolve isso. Ele deixa 3 réplicas do CoreDNS e 2 do operator, com `podAntiAffinity` obrigatória por nó: nunca ficam 2 no mesmo nó, e durante uma queda a réplica que sobra fica `Pending` até o nó voltar. O arquivo `coredns.yaml.skip` que ele cria impede o k3s de desfazer a mudança ao reiniciar.
- **Imagens já baixadas.** O `pre-pull.sh` evita que um pod recriado em outro nó tenha que baixar a imagem (o frontend tem ~850 MB) no meio da demo.

Pra testar, desligar uma VM e acompanhar:

```bash
VBoxManage controlvm k8s-2 poweroff                       # no Windows
sudo kubectl get pods -n montbank -o wide -w              # em outro nó
sudo kubectl get cluster -n montbank                      # quem é o primário
```

**Depois que o nó volta, os pods do app não voltam sozinhos pra ele.** Os que foram recriados continuam nos outros nós. Pra reequilibrar:

```bash
kubectl rollout restart deployment -n montbank
```

### Resultados do teste de queda (08/12/2026)

| Teste | Resultado |
|-------|-----------|
| Derrubar o `k8s-2` (sem o primário do banco) | **0 s** fora do ar, nenhum pod `Pending` |
| Derrubar o `k8s-1` (com o primário do banco) | **~4 s** fora do ar. O CNPG promoveu outra instância sozinho, e nenhuma transação foi perdida |
| `kubectl rollout restart` com as probes antigas do frontend (`tcpSocket`) | **~30 s** fora do ar |
| Rolling update do frontend com as probes novas (`httpGet`) | **0 s** fora do ar |

O que deu errado no caminho:

- **A primeira tentativa de derrubar um nó falhou.** Os pods ficaram `Pending` por falta de CPU reservável: os requests eram de 100m, e as VMs têm 1 CPU (o `k8s-1` estava com 100% da CPU reservada e o `k8s-3` com 95%). Os pods usam ~2m de verdade, então baixamos os requests (25m nos serviços, 10m no MailHog, 50m no Postgres).
- **O frontend ficou ~30 s fora no `rollout restart`.** O dev server do React abre a porta antes de terminar de compilar, e a probe `tcpSocket` liberava tráfego pro pod novo cedo demais. Trocamos as probes do frontend por `httpGet` em `/`. Depois disso, o rolling update dos 2 pods do frontend deu **0 s** fora do ar.

### Decisões e cuidados

- **Os nomes dos Services são os mesmos do compose** (`user`, `transaction`, `cards`, `gateway`, `rabbitmq`, `mailhog`), porque estão fixos no `api-gateway/src/main/resources/application.yml` e no proxy do `frontend/package.json`. Não renomear.
- **O frontend chama a API por caminho relativo (`/api/...`).** O dev server do React repassa pro `http://gateway:8081`. É por isso que dá pra acessar pelo IP de qualquer nó. O `DANGEROUSLY_DISABLE_HOST_CHECK=true` no `frontend/Dockerfile` evita o erro "Invalid Host header" quando se acessa por IP.
- **Os serviços usam `montbank-db-rw`, não `postgres`.** É o Service do CloudNativePG que sempre aponta pro primário.
- **JVM:** `-XX:MaxRAMPercentage=60 -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Xss512k`, pra caber nos nós com pouca memória.
- **O `email` não tem probes nem porta.** O ms-email não tem servidor web, só consome a fila, então uma probe na 8085 sempre falharia.
- **O `email` pode ter 2 réplicas** porque consome uma fila com nome fixo (`email.sender.queue`). As duas réplicas dividem as mensagens, e cada e-mail sai uma vez só.
- **Probes dos serviços Java são `tcpSocket`.** Nenhum serviço tem o actuator, então a probe só confere se a porta abriu. O frontend usa `httpGet` em `/`, porque a porta dele abre antes de o site estar pronto.
- **Requests de CPU baixos** (25m nos serviços, 10m no MailHog, 50m no Postgres) e sem limit de CPU. As VMs têm só 1 CPU e os pods usam ~2m. Com requests mais altos, não sobra CPU reservável pra recriar os pods quando um nó cai.

### Limitações conhecidas

- **RabbitMQ e MailHog têm 1 réplica.** Se o nó deles cai, ficam ~2–3 min fora, e o RabbitMQ (sem volume) perde as mensagens que estavam na fila.
- **O acesso é pelo IP de um nó.** Se o nó que o navegador usa cai, é preciso trocar de IP. Ainda não temos IP virtual nem Ingress.
- **O frontend roda o dev server do React,** que é pesado (~350 MB por réplica, medido). Um build estático com nginx usaria bem menos.
- **As senhas estão em texto no YAML.** Ok pra trabalho acadêmico, mas não é o que se faz em produção.
- **`POST /api/auth/register` devolve o hash da senha** na resposta (ms-user).
- **`postgres/Dockerfile` e `RabbitMQ/Dockerfile` não são usados** nem pelo compose nem pelo cluster.

## Roadmap

- [x] Dockerfiles multi-stage e Docker Compose funcionando
- [x] Imagens publicadas no Docker Hub
- [x] Frontend independente de `localhost` (necessário pro cluster)
- [x] k3s com 3 servers (etcd embutido) em VMs no VirtualBox
- [x] Banco replicado com CloudNativePG
- [x] Manifests com réplicas, probes, limites de memória e espalhamento por nó
- [x] Aplicar e validar no cluster a versão atual dos manifests e dos scripts `ha-cluster.sh` e `pre-pull.sh`
- [x] Testar a queda de um nó (ver [resultados](#resultados-do-teste-de-queda-08122026))
- [ ] Levar o cluster pros notebooks (um nó por integrante, rede em bridge)
- [ ] IP virtual (kube-vip)
- [ ] Frontend com build estático (nginx)

