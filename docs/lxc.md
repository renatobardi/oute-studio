# O studio num LXC próprio

Decisão do Bardi em 29/12/2026: o studio vai direto para o padrão da infra, num LXC só dele, como o Draw e o Backstage. O studio de hoje segue no ar até o novo provar que funciona.

Nada aqui se aplica sozinho. Cada passo é do Bardi.

## Como fica

- **LXC `agent-studio-prd`**: um container só, com a porta 8430 aberta apenas para o nginx do servidor e para o monitor.
- **DuckDB**: num volume do LXD só dele. Sobrevive ao LXC e não entra nos snapshots. A pasta de hoje só é lida, e fica como está.
- **Estado**: no SurrealDB compartilhado (`oute-surreal-db`), namespace `oute_studio`, com um usuário que não vê os outros projetos. Ele se remonta a partir do DuckDB.
- **Deploy**: o merge publica a imagem assinada, e o servidor a puxa em até 5 minutos. Se ela não ficar saudável, ele volta sozinho para a anterior.
- **Cópia diária**: continua no servidor, com a credencial do bucket só lá. O comando é o mesmo.
- **Telemetria do próprio studio**: para de sair, porque não há coletor no LXC. Os logs ficam no container, e o monitor segue testando o endereço.

Os endereços ficam em `ops/local.env`, que o git ignora. Copie de `ops/local.env.example`.

## Preparar

O studio de hoje não para e não muda. Dá para fazer dias antes.

1. **SurrealDB.** Depois do merge do PR no `oute-surreal-db`: acrescente `oute-studio:prd` ao `SURREAL_PROJECTS` do `.env` do LXC de lá, rode `./ops/provision_lxc.sh` nele e guarde no cofre a senha do `app_prd` do `oute_studio`. Ela aparece uma vez só.
2. **LXC.** No MacBook, na raiz deste repositório: `ops/provision_lxc.sh --check` e, se estiver tudo certo, `ops/provision_lxc.sh`. Ele pede a senha do passo 1.
3. **Comando no servidor.** `git clone https://github.com/renatobardi/oute-studio ~/oute-studio` e um `.env` com:

    ```
    OUTE_AGENT_STUDIO=1
    OUTE_HOST=oute-server
    OUTE_STUDIO_LXC=agent-studio-prd
    ```

4. **Banco de prova.** No servidor, em `~/oute-studio`: `scripts/oute-studio carrega latest` põe no LXC a cópia mais nova do bucket. Depois, `scripts/oute-studio rebuild-state` remonta o estado e sobe o studio.
5. **Conferir.** No MacBook, `ops/provision_lxc.sh --up`. Para ver as telas, `ssh -L 8431:<IP do LXC>:8430 oute-server` e abra `http://localhost:8431`. Os números param na hora da cópia: nenhuma máquina manda dados para ele ainda.
6. **Caminho do coletor do servidor.** Hoje ele fala com o studio por dentro do Docker, e vai passar a usar o endereço da rede privada. No servidor:

    ```bash
    docker run --rm --network oute-agent_oute curlimages/curl -s -o /dev/null -w '%{http_code}\n' https://<endereço do studio>/readyz
    ```

    Tem de responder `200`. Se não responder, pare aqui.
7. **Deploy automático.** Aplique `studio-deploy.yml` e `monitoring.yml`, no `oute-infra-ops`.

## O dia da mudança

Num horário sem agente rodando no oute-agent do servidor: o passo 5 recria os containers dele. Enquanto o studio está parado, a telemetria espera na fila em disco de cada máquina e chega depois, com a hora certa.

1. No servidor, na pasta do oute-agent: `oute studio backup` e `oute studio backup --check latest`. Anote as linhas e a hora.
2. Pare o studio de prova: `sudo systemctl stop oute-studio-deploy.timer` e, em `~/oute-studio`, `scripts/oute-studio down`.
3. Pare o antigo, sem remover nada: `docker stop -t 60 oute-agent-studio`. Nunca `oute down`.
4. Leve o banco e suba o novo:

    ```bash
    scripts/oute-studio carrega --da-pasta <pasta do DuckDB de hoje>
    scripts/oute-studio rebuild-state
    ```

    No MacBook, `ops/provision_lxc.sh --up` tem de terminar com "o studio responde".
5. Vire o endereço: aplique `vhosts.yml`, no `oute-infra-ops`, com o endereço novo já no catálogo. Depois tire `OUTE_AGENT_STUDIO=1` do `.env` do oute-agent e rode `oute up`: o coletor passa a usar o endereço da rede privada.
6. `docker stop oute-surrealdb`, `sudo systemctl start oute-studio-deploy.timer` e aplique `studio-backup.yml`. Rode a cópia uma vez: `sudo systemctl start oute-studio-backup.service`.
7. Confira: `scripts/oute-studio backup --check latest` com linhas iguais ou maiores que as do passo 1, uma sessão nova do mini e outra do servidor na tela.

## Como voltar

O studio antigo e a pasta dele continuam no servidor, parados na hora da mudança.

1. `sudo systemctl stop oute-studio-deploy.timer` e `scripts/oute-studio down`.
2. Volte o endereço no catálogo e aplique `vhosts.yml`.
3. Ponha `OUTE_AGENT_STUDIO=1` de volta no `.env` do oute-agent e rode `oute up`. O antigo sobe com o banco dele.
4. Traga do bucket o que chegou enquanto o novo estava no ar: `oute studio replay --from <hora do passo 1> --to <agora>`. O que já existe não se repete.

Apagar o studio antigo e a pasta dele é outra decisão, para semanas depois.

## O que já foi ensaiado

Em 29/12/2026, fora do servidor, com o código que está no ar (0.8.14), Docker dentro de um container no lugar do LXC, SurrealDB 3.3.0 e um banco sintético de 2 GB (923 mil logs, 1,6 milhão de spans e 4,3 milhões de métricas):

- O script preparou o LXC, e nenhuma senha apareceu em argumento.
- `carrega` recusou copiar com o studio antigo de pé. Com ele parado, copiou em 6 segundos, com o mesmo sha256.
- O estado foi remontado em 47 segundos, com o usuário restrito.
- O deploy automático subiu uma versão nova em 12 segundos. Uma versão quebrada foi recusada, e a anterior voltou sozinha.
- O studio antigo voltou a subir com o banco dele.
- As regras do firewall foram testadas em redes separadas, com e sem elas: um vizinho não chega ao studio, e o studio só chega ao SurrealDB e à internet.

No ensaio de `admin/ensaiar-troca`, no servidor, com uma cópia do banco real (4,3 GB), a primeira abertura levou 40 segundos: ela preenche a tabela `oute_events`. As seguintes só conferem a contagem. O deploy espera até 10 minutos.

Falta provar no servidor: a criação do LXC pelo LXD de verdade, a conferência da assinatura e o passo 6 da preparação.
