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

### Como ele aguenta a queda de um nó

- **Réplicas espalhadas.** Os serviços com 2 réplicas usam `topologySpreadConstraints` com `DoNotSchedule`, então nunca ficam as duas no mesmo nó. `nodeTaintsPolicy: Honor` faz o nó caído não contar nessa conta.
- **Realocação rápida.** Por padrão, o Kubernetes espera 5 min pra tirar os pods de um nó que sumiu. Todos os nossos Deployments têm `tolerations` de 30 s.
- **Banco.** O CloudNativePG mantém 1 primário e 2 réplicas, uma por nó. Se o primário cai, uma réplica é promovida, e o Service `montbank-db-rw` (que os serviços usam) passa a apontar pra ela. Com 1 réplica síncrona, nenhuma transação confirmada se perde no failover.
- **CoreDNS e operator do CNPG.** O k3s sobe o CoreDNS com 1 réplica, e o operator do CNPG também vem com 1. Se o nó deles cai, o DNS do cluster para e o failover do banco não acontece, até eles voltarem (~5 min). O `ha-cluster.sh` resolve isso. O arquivo `coredns.yaml.skip` que ele cria impede o k3s de desfazer a mudança ao reiniciar.
- **Imagens já baixadas.** O `pre-pull.sh` evita que um pod recriado em outro nó tenha que baixar a imagem (o frontend tem ~850 MB) no meio da demo.

Pra testar, desligar uma VM e acompanhar:

```bash
VBoxManage controlvm k8s-2 poweroff                       # no Windows
sudo kubectl get pods -n montbank -o wide -w              # em outro nó
sudo kubectl get cluster -n montbank                      # quem é o primário
```

O nó leva ~40–50 s pra ser marcado `NotReady`, e então os pods saem dele em 30 s. Nesse intervalo, parte das requisições pode falhar. Esses tempos são estimativa, ainda não cronometramos.

### Decisões e cuidados

- **Os nomes dos Services são os mesmos do compose** (`user`, `transaction`, `cards`, `gateway`, `rabbitmq`, `mailhog`), porque estão fixos no `api-gateway/src/main/resources/application.yml` e no proxy do `frontend/package.json`. Não renomear.
- **O frontend chama a API por caminho relativo (`/api/...`).** O dev server do React repassa pro `http://gateway:8081`. É por isso que dá pra acessar pelo IP de qualquer nó. O `DANGEROUSLY_DISABLE_HOST_CHECK=true` no `frontend/Dockerfile` evita o erro "Invalid Host header" quando se acessa por IP.
- **Os serviços usam `montbank-db-rw`, não `postgres`.** É o Service do CloudNativePG que sempre aponta pro primário.
- **JVM:** `-XX:MaxRAMPercentage=60 -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Xss512k`, pra caber nos nós com pouca memória.
- **O `email` não tem probes nem porta.** O ms-email não tem servidor web, só consome a fila, então uma probe na 8085 sempre falharia.
- **O `email` pode ter 2 réplicas** porque consome uma fila com nome fixo (`email.sender.queue`). As duas réplicas dividem as mensagens, e cada e-mail sai uma vez só.
- **Probes são `tcpSocket`.** Nenhum serviço tem o actuator, então a probe só confere se a porta abriu.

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
- [ ] Testar a queda de um nó: cronometrar e medir a memória com `kubectl top nodes`
- [ ] Levar o cluster pros notebooks (um nó por integrante, rede em bridge)
- [ ] IP virtual (kube-vip)
- [ ] Frontend com build estático (nginx)

