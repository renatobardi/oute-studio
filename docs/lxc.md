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

O studio fica fora do ar entre os passos 2 e 3, por volta de 10 minutos. Enquanto isso, a telemetria espera na fila em disco de cada máquina e chega depois, com a hora certa. O oute-agent do servidor não reinicia. O monitor do endereço avisa que ele caiu e que voltou: é esperado.

1. **Antes, sem parar nada.** Faça o merge dos dois PRs do dia (o do endereço, no `oute-catalog`, e o da cópia diária, no `oute-infra-ops`) e rode `vhosts.yml` e `studio-backup.yml` com `--check --diff`. No servidor, `git -C ~/oute-studio pull --ff-only`. Depois do merge, não aplique `vhosts.yml` nem `studio-backup.yml` antes da hora: o endereço viraria para o studio de prova.
2. **Leve o banco.** No terminal do servidor: `~/oute-studio/admin/trocar-lxc leva`. Ele guarda uma cópia no bucket e a confere, para o studio de prova e o antigo, leva o banco, remonta o estado e espera o novo responder. Se algo falhar, o antigo volta sozinho. No fim, tem de aparecer `LEVA OK`.
3. **Vire o endereço.** No MacBook, aplique `vhosts.yml`. O studio volta ao ar aqui.
4. **Coletor do servidor.** `~/oute-studio/admin/trocar-lxc coletor`: só o coletor é recriado, com o endereço da rede privada. O SurrealDB antigo para, e o deploy automático volta. No fim, `COLETOR OK`.
5. **Cópia diária.** Aplique `studio-backup.yml` e rode uma vez: `sudo systemctl start oute-studio-backup.service`. Tem de ser no mesmo dia: a cópia antiga não funciona mais.
6. **Confira.** `~/oute-studio/scripts/oute-studio backup --check latest`, com linhas iguais ou maiores que as do passo 2, e na tela uma sessão nova do mini e as máquinas com dado de agora.

## Como voltar

O studio antigo e a pasta dele continuam no servidor, parados na hora da mudança.

1. No servidor, `~/oute-studio/admin/trocar-lxc volta`: para o novo, sobe o antigo com o banco dele e devolve o coletor.
2. Reverta os dois PRs do dia e aplique `vhosts.yml` e `studio-backup.yml`.
3. Rode o `oute studio replay` que o passo 1 mostrou: ele traz do bucket o que chegou enquanto o novo estava no ar. O que já existe não se repete.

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

Em 30/12/2026, no servidor de verdade: o LXC criado, o estado remontado a partir da cópia do bucket, o coletor alcançando o endereço da rede privada, e o primeiro deploy automático, com a assinatura conferida.

No mesmo dia, a troca. Com um banco de 4,8 GB, o novo ficou pronto 353 segundos depois da parada do antigo, e o endereço voltou a responder uns 10 minutos depois dela. Duas coisas falharam e foram corrigidas: o `oute up` procurava uma imagem do oute-agent que já não existia, e o serviço da cópia diária não conseguia chamar o `lxc`. O passo `volta` ainda não rodou no servidor.
