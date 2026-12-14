# MontBank no Kubernetes (k3s)

Projeto da disciplina Tópicos Especiais em Sistemas Operacionais (IFPE Campus Paulista, prof. David Alain do Nascimento).

O MontBank é um banco digital fictício feito em microsserviços: dá pra se cadastrar, fazer login, criar cartões virtuais e transferir dinheiro entre contas. A gente pegou esse sistema e colocou num cluster k3s de 3 máquinas, todas control plane e worker, de forma que ele continue no ar e sem perder dados quando qualquer uma delas cai.

O código da aplicação é do projeto original do Dhiego Monteiro ([DhiegoMonteiro/montbank-project](https://github.com/DhiegoMonteiro/montbank-project)). Aqui entram as imagens Docker, os manifestos do Kubernetes, os scripts que montam o cluster e os ajustes de alta disponibilidade.

Grupo: Luiz Henrique Oliveira Nascimento, Dhiego Monteiro e André Luiz.

## Sumário

1. [Arquitetura](#1-arquitetura)
2. [Como cada requisito foi atendido](#2-como-cada-requisito-foi-atendido)
3. [O que tem no repositório](#3-o-que-tem-no-repositório)
4. [Antes de começar](#4-antes-de-começar)
5. [Montando o cluster](#5-montando-o-cluster)
6. [Teste de falha](#6-teste-de-falha)
7. [Se algo der errado](#7-se-algo-der-errado)
8. [O que aprendemos e limitações](#8-o-que-aprendemos-e-limitações)
9. [Apêndice: instalação sem a VM modelo](#apêndice-instalação-sem-a-vm-modelo)

## 1. Arquitetura

```
                       usuário
                          │
               http://<VIP>:30000
                          │
                          ▼
                ┌──────────────────┐
                │     frontend     │  React
                └────────┬─────────┘
                         │ /api/...
                         ▼
                ┌──────────────────┐
                │     gateway      │  Spring Cloud Gateway
                └────────┬─────────┘
          ┌──────────────┼──────────────┐
          ▼              ▼              ▼
     ┌─────────┐  ┌─────────────┐  ┌─────────┐
     │  user   │  │ transaction │  │  cards  │      Java / Spring Boot
     └────┬────┘  └──────┬──────┘  └────┬────┘
          │              │              │
          ├──► RabbitMQ ──► email ──► MailHog       (e-mail de boas-vindas)
          │              │              │
          ▼              ▼              ▼
     ┌─────────────────────────────────────────┐
     │  PostgreSQL (CloudNativePG)             │
     │  1 primário + 2 réplicas, 1 por nó      │
     └─────────────────────────────────────────┘
```

O usuário só fala com o frontend. As chamadas pra `/api/...` vão pro gateway, que repassa pro microsserviço certo. Quando alguém se cadastra, o serviço de usuário deixa uma mensagem na fila do RabbitMQ, o serviço de e-mail pega essa mensagem e manda o e-mail de boas-vindas, que cai no MailHog.

Tudo roda no namespace `montbank`, com 3 réplicas de cada componente, uma em cada nó:

| Componente | O que faz | Como roda |
|---|---|---|
| frontend | as telas (React) | Deployment, `luihnoliv/montbank-frontend:1.1` |
| gateway | porta de entrada da API | Deployment, `luihnoliv/montbank-gateway:1.1` |
| user | cadastro e login | Deployment, `luihnoliv/montbank-user:1.1` |
| transaction | transferências e saldo | Deployment, `luihnoliv/montbank-transaction:1.1` |
| cards | cartões virtuais | Deployment, `luihnoliv/montbank-cards:1.1` |
| email | lê a fila e envia o e-mail | Deployment, `luihnoliv/montbank-email:1.1` |
| montbank-db | banco (PostgreSQL) | CloudNativePG: 1 primário + 2 réplicas |
| rabbitmq | fila de mensagens | StatefulSet em cluster, filas espelhadas |
| mailhog | e-mail de teste | Deployment |

Além disso, a infraestrutura do próprio cluster também tem cópia em mais de um nó. O kube-vip roda em todos os nós e segura o IP virtual. O CoreDNS, que o k3s cria com uma réplica só, fica com 3. O operator do CloudNativePG, que cuida do banco, fica com 2. Não adiantava a aplicação ter réplicas se o DNS ou o gerente do banco morressem junto com um nó.

O acesso é por `http://<VIP>:30000`. O painel do RabbitMQ fica na porta `30672` (`guest` / `guest`) e o MailHog na `30025`. Essas portas respondem no IP de qualquer nó, porque o kube-proxy de cada nó repassa a requisição pra uma réplica, esteja ela onde estiver. O VIP é o endereço oficial porque ele nunca fica num nó desligado.

## 2. Como cada requisito foi atendido

**3 máquinas, cada uma k3s server (control plane, etcd e worker).** O nó 1 cria o cluster (`cluster-init`) e os nós 2 e 3 entram nele apontando pro nó 1. Os três rodam o etcd embutido e também rodam a aplicação. Depois de montado não existe nó mestre: o nó 1 pode cair como qualquer outro. Cada nó é uma VM num notebook diferente, com a placa de rede em modo bridge. Arquivo: `k8s/setup-no.sh`.

**Um endereço único (vIP) que responde com qualquer máquina desligada.** Usamos o kube-vip em modo ARP. Os três kube-vip disputam uma "posse" (lease) guardada no etcd e renovada a cada 2 s. Quem tem a posse coloca o VIP na placa de rede do seu nó e avisa a rede por ARP. Se esse nó cai, a posse vence e outro kube-vip assume. Nos nossos testes o VIP levou ~16 s pra migrar. Arquivo: `k8s/05-vip.yaml`.

**Frontend, backend e banco.** Frontend em React, gateway e quatro microsserviços em Java, e PostgreSQL. Como opcionais, RabbitMQ (mensageria) e MailHog (e-mail).

**3 réplicas de cada componente, uma em cada nó, garantidas pela configuração.** Os Deployments têm `replicas: 3` e uma regra de espalhamento (`topologySpreadConstraints` com `maxSkew: 1` e `whenUnsatisfiable: DoNotSchedule` por hostname). Com isso o scheduler é proibido de colocar duas réplicas no mesmo nó enquanto existir nó sem nenhuma. O banco e o RabbitMQ usam `podAntiAffinity` obrigatória, que dá no mesmo: uma instância por nó. Arquivos: `03-backend.yaml`, `04-frontend.yaml`, `02-infra.yaml` e `00-banco.yaml`.

**As 3 réplicas do banco com os mesmos dados.** O CloudNativePG mantém um primário e duas réplicas recebendo os dados por replicação em streaming. Uma das réplicas é síncrona (`dataDurability: required`): uma gravação só é confirmada pro usuário depois de estar gravada em dois nós. Arquivo: `00-banco.yaml`.

**Dados gravados antes da falha continuam lá.** Como toda gravação confirmada já está em dois nós, perder qualquer um deles não perde dado. Se o nó que caiu era o do primário, o operator promove a réplica mais atualizada, e o Service `montbank-db-rw`, que os serviços usam pra falar com o banco, passa a apontar pra ela.

**Com uma máquina desligada, o sistema continua aceitando gravações.** A replicação síncrona exige uma réplica, não duas. Com um nó fora sobram o primário e uma réplica, então o banco continua gravando. Também ajustamos o pool de conexões dos serviços Java (`01-config.yaml`) pra descartar conexões mortas e reconectar sozinho no primário novo. Antes desse ajuste, depois de um failover o login só voltava reiniciando os serviços.

**O usuário não perde o acesso.** Cada componente já tem réplica nos outros dois nós, então quem estava no nó que caiu é atendido pelos outros. Depois de ~90 s (60 s até o nó ser marcado `NotReady`, mais 30 s de tolerância), as réplicas do nó caído são recriadas nos nós que sobraram.

**Bônus: o cluster se recompõe ao religar a máquina.** O k3s sobe sozinho no boot e o nó volta pro cluster. A instância do banco dele volta como réplica e se sincroniza, e o RabbitMQ dele volta pro cluster do RabbitMQ.

### Por que 3 nós

O etcd é onde o cluster guarda tudo: quais nós existem, onde cada pod roda, os Deployments, os Services, a posse do VIP. Cada nó tem uma cópia, e pra gravar qualquer coisa o etcd precisa que a maioria concorde, ou seja, 2 de 3. Com um nó fora ainda sobram 2, então o cluster segue normal. Com dois fora sobra 1, que não é maioria, e o cluster para. Isso é de propósito: evita que partes isoladas do cluster tomem decisões diferentes (o chamado split-brain). Pra aguentar duas quedas ao mesmo tempo seriam necessários 5 nós.

## 3. O que tem no repositório

As pastas `api-gateway/`, `ms-user/`, `ms-transaction/`, `ms-cards/`, `ms-email/` e `frontend/` têm o código e o Dockerfile de cada serviço. O `docker-compose.yaml` sobe tudo numa máquina só, que é como a gente desenvolve. O que importa pro cluster está na pasta `k8s/`.

Os manifestos são aplicados em ordem alfabética pelo `kubectl apply -f k8s/`, por isso a numeração:

| Arquivo | O que define |
|---|---|
| `00-banco.yaml` | namespace, senha do banco e o cluster do CloudNativePG (3 instâncias, 1 síncrona, 1 por nó) |
| `01-config.yaml` | variáveis comuns dos serviços (endereço do banco, pool de conexões, JVM) e as senhas do RabbitMQ e do JWT |
| `02-infra.yaml` | RabbitMQ em cluster e MailHog |
| `03-backend.yaml` | user, transaction, cards, email e gateway |
| `04-frontend.yaml` | frontend e a porta 30000 |
| `05-vip.yaml` | kube-vip; o VIP e a placa de rede ficam no topo do arquivo |
| `offline/cnpg-1.30.2.yaml` | instalador do operator do CloudNativePG, uma cópia do oficial que funciona sem internet |

E os scripts:

- `setup-no.sh` transforma uma VM no nó 1, 2 ou 3 com um comando só.
- `ha-cluster.sh` deixa o CoreDNS com 3 réplicas e o operator do banco com 2 (o `setup-no.sh` já chama ele).
- `pre-pull.sh` baixa todas as imagens no nó; com `--check`, só confere se estão todas lá.
- `status.sh` é o painel que a gente usa pra acompanhar: nós, réplicas em cada nó, quem está com o VIP e quem é o primário do banco.
- `limpar-modelo.sh` limpa uma VM pra ela virar a VM modelo (`.ova`).

## 4. Antes de começar

Cada nó é uma VM importada do `montbank-modelo.ova`, um Ubuntu Server que já vem com o k3s, todas as imagens e este repositório. Por isso o cluster sobe sem precisar de internet. Se não tiver o `.ova`, dá pra montar na mão seguindo o [apêndice](#apêndice-instalação-sem-a-vm-modelo).

Vai precisar de 3 computadores diferentes, cada um com VirtualBox e pelo menos 8 GB de RAM (a VM usa 4 GB), todos na mesma rede. Recomendamos um roteador próprio ou o hotspot de um celular em 5 GHz. Rede de instituição costuma isolar os aparelhos entre si, e aí os nós não se enxergam. Prefira uma rede `/24`, porque o VIP precisa de um IP livre (o hotspot de iPhone, por exemplo, só tem 14 endereços).

Uma coisa que nos custou um bom tempo: **configure a energia dos notebooks antes de ligar as VMs.** Um dos nossos nós caía sozinho uns minutos depois da tela apagar, e era o Windows suspendendo o notebook depois de 5 minutos parado. Uma VM congelada por mais de 60 s derruba o nó. Então, em cada notebook:

- deixe na tomada e com a tampa aberta;
- em Configurações → Sistema → Energia, coloque desligar tela e suspender em "Nunca" (na tomada e na bateria) e o modo de energia em "Melhor desempenho";
- no Gerenciador de Dispositivos, nas propriedades da placa Wi-Fi, desmarque "Permitir que o computador desligue este dispositivo para economizar energia";
- deixe a hora automática ligada (Configurações → Hora e idioma). Numa das vezes, a VM de um de nós estava com o relógio 7 horas atrasado e o setup recusou o nó, porque o etcd e os certificados não aceitam relógios muito diferentes.

## 5. Montando o cluster

Nos exemplos abaixo usamos os IPs que pegamos no hotspot no dia da apresentação. Troque pelos da sua rede:

```
nó 1: 10.102.139.213     nó 2: 10.102.139.241     nó 3: 10.102.139.216     VIP: 10.102.139.250
```

### Importar a VM

Em cada computador, no VirtualBox, vá em Arquivo → Importar appliance e escolha o `montbank-modelo.ova`. Na tela de importação, em "Política de endereço MAC", escolha "Gerar novos endereços MAC para todas as placas de rede". Isso é importante: com o MAC repetido, duas VMs brigam pelo mesmo endereço na rede. Coloque 4096 MB de memória e 2 CPUs (ou 1 CPU, se a VM aparecer com uma tartaruga verde no canto, sinal de que o Hyper-V do Windows está ativo).

Depois, em Configurações → Rede, deixe a placa em "Placa em modo Bridge" sobre a placa que está na rede do cluster (normalmente a Wi-Fi) e o Modo Promíscuo em "Recusar".

### Preparar e testar a rede

Ligue as três VMs e, em cada uma, atualize o repositório e confira IP, MAC e hora:

```bash
cd ~/montbank-k8s && git checkout -- . && git fetch && git checkout main && git pull
ip -4 addr show enp0s3      # IP da VM (a máscara deve ser /24)
ip link show enp0s3         # MAC: tem que ser diferente nas 3
date                        # hora em UTC: tem que bater nas 3
```

Teste o ping entre todos os pares, não só a partir do nó 1, porque no etcd todo nó conversa com todo nó. Nenhuma linha pode terminar com `DUP!`:

```bash
ping -c 20 10.102.139.241   # do nó 1 pro nó 2
ping -c 20 10.102.139.216   # do nó 1 pro nó 3
ping -c 20 10.102.139.216   # do nó 2 pro nó 3
```

Pro VIP, escolha um IP da mesma rede, livre e longe dos que o DHCP está entregando. No hotspot os notebooks pegaram IPs perto do 200, então no exemplo usamos o `.250`. O ping nele tem que falhar:

```bash
ping -c 3 10.102.139.250
```

Se responder, alguém já está usando esse IP. Escolha outro.

### Rodar o setup

Um nó por vez, nessa ordem, e sem apertar Ctrl+C no meio. O etcd não aceita bem dois nós entrando ao mesmo tempo, e um setup interrompido deixa um membro "fantasma" no etcd (aprendemos do jeito difícil).

No nó 1, e espere aparecer `esperando os nós 2 e 3`:
```bash
sudo bash k8s/setup-no.sh 1 --vip 10.102.139.250 --refazer
```

No nó 2, e espere aparecer `k8s-2 pronto`:
```bash
sudo bash k8s/setup-no.sh 2 --no1 10.102.139.213 --vip 10.102.139.250 --refazer
```

No nó 3:
```bash
sudo bash k8s/setup-no.sh 3 --no1 10.102.139.213 --vip 10.102.139.250 --refazer
```

O número é o do nó. O `--vip` é o mesmo nos três. O `--no1` só vai nos nós 2 e 3, porque é por ele que eles entram no cluster. O `--refazer` apaga um cluster antigo que exista na VM antes de montar o novo (o banco recomeça vazio).

Por dentro, o `setup-no.sh` define o nome do nó (`k8s-1`, `k8s-2`, `k8s-3`), confere se o relógio bate com o do nó 1 e escreve a configuração do k3s: IP, placa de rede, VIP no certificado e os tempos do etcd ajustados pra Wi-Fi. Depois sobe o k3s com as imagens que já estão na VM e espera o nó ficar `Ready`. O nó 1 ainda espera os três estarem `Ready`, instala o operator do banco, roda o `ha-cluster.sh` e só então aplica a pasta `k8s/`, que é quando o MontBank sobe. Ele espera os três de propósito: com um nó só, todas as réplicas nasceriam nele.

### Conferir

```bash
kubectl get nodes -o wide               # 3 nós Ready, com papéis control-plane,etcd,worker
kubectl get pods -n montbank -o wide    # 3 réplicas de cada componente, uma em cada nó
bash ~/montbank-k8s/k8s/status.sh       # painel
```

Os serviços Java levam alguns minutos pra subir, e alguns reinícios no começo são normais enquanto o banco e o RabbitMQ ainda estão subindo. Depois é só abrir `http://10.102.139.250:30000`.

## 6. Teste de falha

Com o cluster no ar, cadastre um usuário pelo site (CPF só com números; toda conta nova começa com R$ 50) e faça uma transferência. Deixe o painel aberto num nó que não vai ser desligado e, numa máquina fora das VMs, o monitor batendo no VIP uma vez por segundo:

```bash
while true; do printf '%s ' "$(date +%T)"
  curl -s -o /dev/null -m 2 -w '%{http_code}\n' http://10.102.139.250:30000/
  sleep 1; done
```

`200` quer dizer no ar, `000` quer dizer sem resposta.

Agora desligue qualquer uma das máquinas (no VirtualBox, Fechar → Desligar a máquina, ou tirando a rede). O que acontece a partir daí:

- As réplicas dos outros dois nós continuam atendendo desde o primeiro segundo.
- Se a máquina desligada estava com o VIP, outro kube-vip assume o endereço em ~16 s.
- Em ~60 s o nó é marcado `NotReady` (aparece como `FORA` no painel) e as réplicas dele saem do balanceamento.
- Se o primário do banco estava nele, o operator promove uma réplica. Nos nossos testes, login e gravações voltaram sozinhos em 60 a 90 s.
- Em ~90 s as réplicas do nó caído são recriadas nos nós que sobraram.

Passado esse tempo, faça login com o usuário cadastrado antes da queda (ele continua lá) e grave algo novo: um cadastro ou uma transferência.

Quando religar a máquina, o k3s sobe sozinho e o nó volta a `Ready` em 1 ou 2 minutos. As réplicas dos Deployments não voltam sozinhas pra ele, porque o Kubernetes não mexe em pod que está funcionando. Pra redistribuir, sem derrubar nada:

```bash
kubectl -n montbank rollout restart deployment
```

Nos testes que fizemos com 2 réplicas, derrubar um nó sem o primário do banco não gerou nenhum segundo de indisponibilidade no monitor, e derrubar o nó do primário deu ~4 s no site. Pelo VIP, a queda do nó que segurava o endereço deu ~16 s.

## 7. Se algo der errado

Se um nó não volta a ficar `Ready`, vá em ordem, na VM dele: espere 1 ou 2 minutos; teste `ping` nele a partir de outro nó (se não responder, o problema é rede ou o notebook dormindo); rode `sudo systemctl restart k3s`; e, se nada resolver, `sudo reboot`. Pra ver o que o k3s está reclamando: `sudo journalctl -u k3s -n 50 --no-pager`.

Duas coisas pra nunca fazer: desligar ou reiniciar dois nós ao mesmo tempo (o cluster perde a maioria e para), e rodar `--refazer` num nó só (ele entra como membro novo e o antigo fica fantasma no etcd). Se os IPs mudarem ou o cluster quebrar de vez, rode `sudo systemctl stop k3s` nos três e repita o setup na ordem.

Outros problemas que tivemos:

| O que aparece | O que era |
|---|---|
| `relógio ... diferente do nó 1` | hora errada no Windows. Ligar a hora automática; na VM, `sudo date -s "AAAA-MM-DD HH:MM:SS"` (em UTC, 3 h a mais que Brasília) |
| nó cai sozinho minutos depois da tela apagar | o notebook suspendendo ([seção 4](#4-antes-de-começar)) |
| `ping` com `DUP!` ou perda | MAC repetido ou Modo Promíscuo liberado |
| pod em `ImagePullBackOff` | imagem faltando no nó: `sudo bash k8s/pre-pull.sh --check` |

## 8. O que aprendemos e limitações

No desktop, com as três VMs no mesmo PC, tudo funcionou de primeira. Nos notebooks, ligados por Wi-Fi, o cluster caía sozinho. Olhando os logs, vimos que o problema era o etcd: por padrão, se um nó fica 1 segundo sem ouvir o líder, ele acha que o líder morreu e começa uma eleição. No Wi-Fi isso acontecia o tempo todo, a API travava durante as eleições, os nós caíam e os pods migravam em cascata. Ajustamos o etcd pra esperar 5 s (`election-timeout=5000`, `heartbeat-interval=500`) e o problema sumiu. Junto com a suspensão do Windows, ficou claro que alta disponibilidade não depende só do software: depende da rede e do hardware também.

Outras decisões que valem mencionar:

- Tudo funciona offline: as imagens vêm na VM modelo e o operator do banco é instalado de um arquivo local.
- Os Deployments saem de um nó caído em 30 s (o padrão do Kubernetes é 5 minutos).
- Os pedidos de CPU e memória dos pods são baixos, pra que, com um nó fora, os outros dois consigam receber as réplicas dele.
- O RabbitMQ usa filas espelhadas, então não foi preciso mudar nada no código Java.

E as limitações que conhecemos:

- O MailHog guarda os e-mails na memória de cada réplica, então cada e-mail cai numa das três caixas. Ele é só uma ferramenta de teste.
- O RabbitMQ usa um recurso (filas espelhadas) que ainda funciona na versão 3.x, mas foi removido na 4.x.
- Os volumes do banco e do RabbitMQ ficam presos ao nó: a instância de um nó caído não é recriada em outro, ela volta quando o nó volta.
- O VIP tem que ser escolhido de novo em cada rede, e o acesso é pela porta 30000 (não montamos um Ingress).
- O frontend roda o servidor de desenvolvimento do React, que é pesado. Um build com nginx seria bem mais leve.
- As senhas estão em texto nos manifestos. Pro projeto tudo bem, pra produção não.

## Apêndice: instalação sem a VM modelo

Em três VMs Ubuntu Server (uma por máquina, 4 GB de RAM, rede em bridge, hostnames diferentes) com internet.

Em cada nó, um por vez, crie o `/etc/rancher/k3s/config.yaml` e instale o k3s. No nó 1:

```yaml
token: <segredo-igual-nos-3>
node-ip: 10.102.139.213
flannel-iface: enp0s3
tls-san: ["10.102.139.250"]
write-kubeconfig-mode: "0644"
disable: [traefik, servicelb]
etcd-arg: ["heartbeat-interval=500", "election-timeout=5000"]
kube-controller-manager-arg: ["node-monitor-grace-period=60s"]
cluster-init: true
```

Nos nós 2 e 3 é igual, com o `node-ip` de cada um e `server: https://10.102.139.213:6443` no lugar de `cluster-init: true`. A instalação lê esse arquivo sozinha:

```bash
curl -sfL https://get.k3s.io | sh -
```

Com os três `Ready`, em qualquer nó, baixe o repositório:

```bash
git clone https://github.com/LuizHenOliveira/montbank-k8s.git && cd montbank-k8s
```

Ajuste o `address` (VIP) e o `vip_interface` (placa de rede) no topo do `k8s/05-vip.yaml` e aplique:

```bash
sudo kubectl apply --server-side -f k8s/offline/cnpg-1.30.2.yaml
sudo kubectl -n cnpg-system rollout status deployment cnpg-controller-manager
sudo bash k8s/ha-cluster.sh
sudo kubectl apply -f k8s/
```

Por fim, rode `sudo bash k8s/pre-pull.sh` em cada nó, pra nenhum pod precisar baixar imagem durante uma queda.
