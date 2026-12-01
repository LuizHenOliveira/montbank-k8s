# MontBank

Banco digital fictício construído em microsserviços, usado como base para o trabalho de **Tópicos Especiais em Sistemas Operacionais** 

A ideia do trabalho é pegar uma aplicação distribuída de verdade e colocar ela pra rodar num cluster **Kubernetes (k3s)** com 3 nós, um no PC de cada integrante, todos na mesma rede. Hoje o projeto já roda inteiro via Docker Compose usando imagens publicadas no Docker Hub; a parte de Kubernetes está em andamento.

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
| email         | `ms-email/`      | 8085          | —                   | `luihnoliv/montbank-email`           |
| postgres      | —                | 5432          | —                   | `postgres:15-alpine`                 |
| rabbitmq      | —                | 5672          | `localhost:15672`   | `rabbitmq:3-management`              |
| mailhog       | —                | 1025          | `localhost:8025`    | `mailhog/mailhog`                    |

**Stack:** Java 17 + Spring Boot, Spring Cloud Gateway, React, PostgreSQL, RabbitMQ, Docker.

## Rodando o projeto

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

## Roadmap

- [x] Dockerfiles multi-stage e Docker Compose funcionando
- [x] Imagens publicadas no Docker Hub
- [x] Frontend independente de `localhost` (necessário pro cluster)
- [ ] VM Ubuntu Server com rede em bridge
- [ ] k3s com 1 nó rodando o MontBank (manifests em `k8s/`)
- [ ] Limites de recurso, health checks e réplicas
- [ ] Cluster com 3 nós (1 server + 2 agents), um por integrante
- [ ] Ingress (Traefik) como ponto único de entrada

