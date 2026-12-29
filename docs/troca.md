# Trocar o studio do oute-agent pelo oute-studio

Só com o ok do Bardi no dia. Enquanto o studio está parado, a telemetria espera na fila em disco de cada máquina e chega depois, com a hora certa.

## Ensaio de 29/12/2026

Feito fora do servidor, com o código 0.8.14 (o que está na produção), o SurrealDB 3.3.0, um coletor de verdade com fila e dados de teste:

| Momento | logs | spans | métricas | pedidos |
|---|---|---|---|---|
| Studio antigo | 203 | 200 | 200 | 3 |
| Studio novo, depois da fila | 304 | 300 | 300 | 4 |
| Volta ao antigo, depois da fila | 355 | 350 | 350 | 5 |

Nada se perdeu nem se repetiu, na ida e na volta. A parada foi de 45 segundos. O `rebuild-state` no studio novo deu o mesmo estado.

Falta ensaiar com uma cópia do banco de verdade, que é muito maior: o tempo de abrir pode ser outro.

## Antes

1. A imagem da versão precisa estar no ghcr (o Actions a publica depois do merge).
2. `git clone` do oute-studio no servidor, `.env` a partir do `.env.example`, com as mesmas pastas do `.env` do oute-agent (`OUTE_AGENT_STUDIO_DIR` e `OUTE_SURREALDB_DIR`). Se lá elas não estiverem definidas, os dados estão em volumes do Docker: pare e copie para pastas antes, porque o `up` não aceita volume.
3. `scripts/oute-studio pull`.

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
