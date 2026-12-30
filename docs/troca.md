# Trocar o studio do oute-agent pelo oute-studio

**Este caminho não será usado:** o studio vai direto para um LXC próprio ([lxc.md](lxc.md)). O ensaio com o banco de verdade, abaixo, continua valendo.

Só com o ok do Bardi no dia. Enquanto o studio está parado, a telemetria espera na fila em disco de cada máquina e chega depois, com a hora certa.

## Ensaio de 29/12/2026

Feito fora do servidor, com o código 0.8.14 (o que está na produção), o SurrealDB 3.3.0, um coletor de verdade com fila e dados de teste:

| Momento | logs | spans | métricas | pedidos |
|---|---|---|---|---|
| Studio antigo | 203 | 200 | 200 | 3 |
| Studio novo, depois da fila | 304 | 300 | 300 | 4 |
| Volta ao antigo, depois da fila | 355 | 350 | 350 | 5 |

Nada se perdeu nem se repetiu, na ida e na volta. A parada foi de 45 segundos. O `rebuild-state` no studio novo deu o mesmo estado.

## Ensaio com o banco de verdade

O banco do servidor é muito maior, e o tempo de abrir pode ser outro. Do MacBook, num horário calmo:

```bash
gh api -H 'Accept: application/vnd.github.raw' repos/renatobardi/oute-studio/contents/admin/ensaiar-troca | ssh oute-server bash -s
```

Ele baixa a última cópia do bucket e sobe o studio novo ao lado, numa rede fechada. Mede o tempo de abrir e de cada tela, reprova a que passar de 10 segundos na primeira vez ou de 5 na segunda, confere que nenhuma tabela perdeu linha e abre o mesmo banco com a versão que está no ar, que é a prova da volta. O studio em uso segue funcionando e o bucket só é lido. No fim ele apaga só o que criou. Precisa de 7 GB de memória livre e de disco para duas vezes o banco; sem isso, para antes de começar.

Só troque se a última linha for `Ensaio completo: pode trocar.`

## Antes

1. A imagem da versão precisa estar no ghcr (o Actions a publica depois do merge).
2. `git clone` do oute-studio no servidor, `.env` a partir do `.env.example`, com as mesmas pastas do `.env` do oute-agent (`OUTE_AGENT_STUDIO_DIR` e `OUTE_SURREALDB_DIR`). Se lá elas não estiverem definidas, os dados estão em volumes do Docker: pare e copie para pastas antes, porque o `up` não aceita volume.
3. `scripts/oute-studio pull`.
4. O ensaio com o banco de verdade passou, com esta mesma versão.
5. O PR do oute-infra-ops que muda a cópia diária está pronto. Ela chama `oute studio backup`, do oute-agent, que deixa de funcionar quando o passo 6 tira o `OUTE_AGENT_STUDIO=1`.

## Troca

1. No oute-agent: `oute studio backup` e `oute studio backup --check latest`. Anote as linhas.
2. `docker stop oute-agent-studio oute-surrealdb && docker rm oute-agent-studio oute-surrealdb`. Só esses dois; nunca `oute down`.
3. `scripts/oute-studio up`.
4. `scripts/oute-studio backup` e compare as linhas: iguais ou maiores que as do passo 1.
5. Abra a tela e confira uma sessão nova do mini.
6. No `.env` do oute-agent, tire `OUTE_AGENT_STUDIO=1` e ponha `OUTE_AGENT_STUDIO_URL=http://agent-studio:8430`. Sem isso, o próximo `oute up` tentaria subir o studio antigo. O nome igual do container impede os dois de rodar juntos, mas o `oute up` falharia.
7. Troque o agendamento da cópia diária, no oute-infra-ops, e rode uma vez.

## Como voltar

1. `scripts/oute-studio down`.
2. Desfaça o passo 6 e rode, na pasta do oute-agent, `oute up`.

A volta usa as mesmas pastas. O que chegou ao studio novo continua no banco.
