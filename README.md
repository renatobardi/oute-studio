# oute-studio

O agent-studio: recebe a telemetria dos agentes e das máquinas da Oute, guarda tudo e mostra o que acontece agora e o que já aconteceu. Fica no servidor, em `agent-studio.example`, só na rede privada.

Saiu do [oute-agent](https://github.com/renatobardi/oute-agent) em 29/12/2026, com o histórico. Por isso os números `#123` no código e nos documentos antigos são issues do oute-agent.

## Partes

- `docker/agent-studio`: o código. Python, FastAPI e htmx. O DuckDB guarda os fatos e o SurrealDB, o estado derivado deles.
- `docker/compose.yaml` e `docker/Dockerfile`: os dois serviços e a imagem.
- `config/agent-studio/config.toml`: preços, limites e máquinas 24x7. `config/select/models.toml`: os modelos cujo preço é conferido.
- `scripts/oute-studio`: o comando do servidor.
- `deploy/` e `ops/`: o studio num LXC próprio, o caminho escolhido para a produção. Passo a passo em `docs/lxc.md`.
- `admin/proteger-main`: liga as travas do repositório no GitHub e confere. Roda no MacBook.
- `CONTEXT.md`: o que cada palavra quer dizer aqui.
- `docs/adr/0008-agent-studio.md`: as decisões. `docs/studio-banco.md`: como ler o banco. `docs/troca.md`: como tirar o studio do oute-agent, e como voltar.

## No servidor

Copie `.env.example` para `.env`, ajuste as duas pastas e rode:

```bash
scripts/oute-studio up        # confere segredos, pastas, rede e imagem, e sobe
scripts/oute-studio status
scripts/oute-studio backup    # cópia no bucket; --check latest abre a última e conta as linhas
scripts/oute-studio down      # só os dois containers do studio
```

Mudou só o `config/`: `git pull` e `docker restart oute-agent-studio`. Mudou o código: a versão nova traz outra imagem, então `git pull` e `up`.

Os segredos vêm de `~/.oute/agent.env` e `~/.oute/services.env`. Quem os lê do cofre ainda é o `oute secrets refresh`, do oute-agent.

O DuckDB aceita um programa só gravando. O `up` recusa subir se o studio do oute-agent ainda existir na máquina, se faltar uma das pastas ou se o banco não estiver nela.

## Testes

```bash
bash tests/run-all.sh                        # todos, em paralelo
bash tests/run-all.sh tests/agent-studio.test.sh
bash tests/imagem.sh                         # monta a imagem e confere que ela sobe (Docker)
```

`tests/produtores` tem cópias do `oute-emit` e do `oute-propose` do oute-agent. Os testes usam os dois de verdade para provar que o studio entende o que eles mandam.
