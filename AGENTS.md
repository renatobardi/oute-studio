# Regras deste repositório

- Toda mudança entra por PR. O merge e tudo o que muda o servidor são do Bardi.
- Mudança que chega ao servidor sobe o `VERSAO` e ganha uma seção no topo do `CHANGELOG.md`, no mesmo PR. Depois do merge, o Actions publica a imagem, a tag e a release.
- Teste antes do PR: `bash tests/run-all.sh`, e `bash tests/imagem.sh` quando a imagem muda.
- O DuckDB nunca perde dado: nada de apagar tabela, linha ou arquivo do banco sem pedido do Bardi. Só um programa grava nele por vez.
- Leitura do banco: `docs/studio-banco.md`.
- O nome do serviço (`agent-studio`), a porta e os caminhos `/data/agent-studio` e `/opt/agent-studio` são usados pelo coletor, pelas cópias e pelo endereço público. Não mude um só.
- Nenhuma porta em `0.0.0.0` na máquina. O SurrealDB fica só na rede `studio`.
- Segredo nunca entra no repositório, em argumento de comando, em log nem em resposta de erro. Credencial de teste é sorteada.
- SQL sempre com parâmetros. Dependência sempre com versão e hash (`requirements.txt` sai do `requirements.in`).
- `scripts/oute-studio` roda também no bash 3.2: sem `mapfile` nem `${var,,}`.
- Nenhum endereço interno, IP ou dado pessoal no repositório: um dia ele pode ser aberto.
