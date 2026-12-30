#!/usr/bin/env bash
# Testes do estado vivo do Pulso (oute-studio#3): lotes OTLP viram a foto do `GET /v1/pulso` e o canal `GET /pulso/eventos`.
# Um caso por linha da tabela de estados e por estação, reenvio sem contar em dobro, lote atrasado, texto que não pode sair,
# falha do estado vivo sem efeito na ingestão, fila com limite, vagas, login, a volta depois da subida e a parada do serviço com
# uma tela aberta. A maior parte chama o app pelo ASGI, com o relógio do teste; o fim sobe o serviço de verdade.
# Uso: tests/agent-studio-vivo.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
. "$ROOT/tests/lib/check.sh"
. "$ROOT/tests/lib/agent-studio.sh"
trap 'studio_stop; rm -rf "${TMP:?}"' EXIT
studio_init

PYTHONPATH="$ROOT/tests/lib:$ROOT/docker/agent-studio" "$STUDIO_PY" - "$TMP" > "$TMP/py.out" 2>"$TMP/py.err" <<'PY'
import asyncio, json, secrets, sys, time

from agent_studio import estacao as E, store as ST, vivo as V
from agent_studio.app import create_app
from otlp_json import kv, rl, rs
from pycheck import check
from studio_asgi import TOKEN, async_get, raw_get

tmp = sys.argv[1]
SEC = 10**9
SEGREDO = "sentinela-" + secrets.token_hex(6)
RES = {"host.name": "maquina-a", "oute.task.repo": "exemplo", "oute.task.id": "t-1", "oute.task.issue": "12", "oute.swarm.session": "12-exemplo", "oute.swarm.round": "r1"}
MAE, FILHA = {"query_source": "repl_main_thread"}, {"query_source": "agent:custom", "agent_id": "ag-1"}
n = [0]


class Relogio:
    def __init__(self): self.t = time.time_ns()
    def __call__(self): return self.t
    def anda(self, s): self.t += int(s * SEC)


def novo(nome):
    st = ST.Store(f"{tmp}/{nome}.duckdb")
    app = create_app(st, TOKEN)
    r = app.state.vivo.agora = Relogio()
    return app, st, app.state.vivo, r


def log(t, nome, a=None, conv="c1", corpo=""):
    n[0] += 1
    a = {"event.name": nome, "event.sequence": n[0], **({"session.id": conv} if conv else {}), **(a or {})}
    return {"timeUnixNano": str(t), "body": {"stringValue": corpo}, "attributes": kv(a)}


prompt = lambda t, **k: log(t, "user_prompt", {"prompt": SEGREDO, "prompt_text": SEGREDO}, **k)
api = lambda t, ent=10, cache=100, sai=5, extra=MAE, nome="api_request", **k: log(t, nome, {"model": "modelo-x", "input_tokens": ent, "cache_read_tokens": cache, "cache_creation_tokens": 0,
                                                                   "output_tokens": sai, "duration_ms": 2000, **extra}, **k)
usa = lambda t, i, tool="Bash", p=None, dec="accept", extra={}, **k: log(t, "tool_decision", {"tool_name": tool, "tool_use_id": i, "decision": dec, "source": "config",
                                                                                "tool_parameters": json.dumps(p or {"full_command": f"echo {SEGREDO}"}), **extra}, **k)
fim = lambda t, i, ok="true", tool="Bash", extra={}, **k: log(t, "tool_result", {"tool_name": tool, "tool_use_id": i, "success": ok, "error": SEGREDO, "tool_input": SEGREDO, **extra}, **k)


async def aposta(app, recs, res=RES, sinal="logs"):
    corpo = json.dumps({"resourceLogs": [rl(res, recs)]} if sinal == "logs" else recs).encode()
    msgs, lido = [], [0]
    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "POST", "scheme": "http", "path": f"/v1/{sinal}", "raw_path": b"/", "query_string": b"",
             "root_path": "", "server": ("t", 80), "client": ("t", 1), "headers": [(b"authorization", f"Bearer {TOKEN}".encode()), (b"content-type", b"application/json")]}

    async def receive():
        lido[0] += 1
        return {"type": "http.request", "body": corpo, "more_body": False} if lido[0] == 1 else {"type": "http.disconnect"}

    async def send(m): msgs.append(m)
    await app(scope, receive, send)
    return msgs[0]["status"], {k.decode(): v.decode() for k, v in msgs[0]["headers"]}


post = lambda *a, **k: asyncio.run(aposta(*a, **k))


def foto(app):
    status, corpo = raw_get(app, "/v1/pulso")
    assert status == 200, status
    vistas.append(corpo)
    return json.loads(corpo)


vistas = []
sessao = lambda app, i="c1": next((s for s in foto(app)["sessoes"] if s["id"] == i), None)

# ---------------------------------------- estados, um por linha da tabela
app, st, vivo, R = novo("estados")
check("sem dado: foto vazia", {k: v for k, v in foto(app).items() if k != "agora"} == {"ordem": 0, "maquinas": [], "sessoes": [], "ultima_sessao": None, "chamadas": [], "acoes": [], "grafo": {"nodes": [], "edges": []}})
t0 = R.t
check("lote aceito", post(app, [prompt(t0)])[0] == 200)
s = sessao(app)
check("prompt sem resposta: pensando, na estação claude", (s["estado"], s["estacao"], s["ferramenta"]) == ("pensando", "claude", None))
check("campos do contrato, e só eles", list(s) == ["id", "maquina", "nome", "papel", "repo", "modelo", "estado", "ferramenta", "estacao", "contexto", "desde", "abriu", "tokens", "custo", "kb"])
check("origem: máquina, repositório, issue e papel", (s["maquina"], s["repo"], s["nome"], s["papel"]) == ("maquina-a", "exemplo", "Issue 12", "autora"))
check("KB e tokens não medidos saem nulos, não zero", s["kb"] is None and s["tokens"] is None)
vivo.reconta(st)
check("contada no banco: tokens com número", sessao(app)["tokens"] == {"entrada": 0, "cache": 0, "saida": 0})
R.anda(5)
post(app, [api(R.t), usa(R.t, "u1")])
s = sessao(app)
check("tool_decision sem tool_result: usando ferramenta", (s["estado"], s["ferramenta"], s["estacao"]) == ("ferramenta", "Bash", "terminal"))
check("tokens da chamada, com o cache dentro da entrada", s["tokens"] == {"entrada": 110, "cache": 100, "saida": 5} and s["contexto"] == 110 and s["modelo"] == "modelo-x")
R.anda(60)
post(app, [fim(R.t, "u1", ok="false")])
s = sessao(app)
check("tool_result com falha: erro, na estação em que estava", (s["estado"], s["estacao"]) == ("erro", "terminal"))
R.anda(9)
check("8 s depois: volta a pensar", sessao(app)["estado"] == "pensando")
post(app, [api(R.t)])
check("resposta sem ferramenta: quieta", sessao(app)["estado"] == "quieta")
post(app, [prompt(R.t + 1)])
R.anda(121)
check("2 min sem fato: quieta", sessao(app)["estado"] == "quieta")
post(app, [prompt(R.t), log(R.t + 1, "api_error", {"error": SEGREDO, **MAE})])
R.anda(1)
check("api_error tira de pensando", sessao(app)["estado"] == "quieta")
post(app, [usa(R.t, "u2", dec="reject")])
check("ferramenta recusada não fica em uso: o modelo pensa de novo", sessao(app)["estado"] == "pensando")
R.anda(901)
check("15 min sem fato: some", sessao(app) is None)

# subagente, ferramentas em paralelo, ordem trocada
post(app, [prompt(R.t), api(R.t + 1, ent=1000), usa(R.t + 2, "a1", "Agent", {"subagent_type": "x"}), api(R.t + 3, ent=7, cache=0, extra=FILHA), usa(R.t + 4, "a2", "Read", extra=FILHA)])
vivo.reconta(st)
R.anda(1)
s = sessao(app)
check("subagente soma na sessão mãe e não muda o contexto dela", s["tokens"]["entrada"] == 1100 + 7 + 110 * 2 and s["contexto"] == 1100)
check("a ferramenta mais nova é a que aparece", (s["ferramenta"], s["estacao"]) == ("Read", "arquivos"))
post(app, [fim(R.t, "a2", tool="Read", extra=FILHA), api(R.t + 1, extra=FILHA)])
check("fim do subagente não encerra a ferramenta da mãe", sessao(app)["ferramenta"] == "Agent")
R.anda(1700)
check("ferramenta longa segura a sessão na tela", sessao(app)["estado"] == "ferramenta")
R.anda(110)
check("30 min sem fim: deixa de contar e a sessão some", sessao(app) is None)
post(app, [fim(R.t, "z1", conv="c2")])
post(app, [usa(R.t - SEC, "z1", conv="c2")])
check("resultado que chega antes da decisão não deixa ferramenta presa", sessao(app, "c2")["estado"] == "pensando")

# ---------------------------------------- esperando você
app, st, vivo, R = novo("gate")
SEM = {"host.name": "maquina-a"}
canal = lambda t, nome, i, **a: log(t, f"oute.canal.{nome}", {"oute.canal.id": i, "oute.canal.title": SEGREDO, **a}, conv=None, corpo=SEGREDO)
post(app, [prompt(R.t), api(R.t + 1)])
post(app, [canal(R.t, "proposed", "20260101-000000-a")], SEM)
f = foto(app)
check("pedido sem sessão conta na máquina, não na sessão", f["maquinas"][0]["esperando"] == 1 and f["sessoes"][0]["estado"] == "quieta")
post(app, [canal(R.t, "proposed", "20260101-000000-b", **{"oute.canal.sessao": "c1"})], SEM)
s = sessao(app)
check("pedido com sessão: esperando você, na estação em que estava", (s["estado"], s["estacao"]) == ("esperando", "claude"))
post(app, [canal(R.t, "decided", "20260101-000000-b"), canal(R.t, "proposed", "20260101-000000-b", **{"oute.canal.sessao": "c1"})], SEM)
f = foto(app)
check("decidido, mesmo com o pedido reenviado depois: não espera mais", f["maquinas"][0]["esperando"] == 1 and f["sessoes"][0]["estado"] == "quieta")
R.anda(120)
post(app, [log(R.t, "oute.canal.snapshot", {"oute.canal.ids": "[]"}, conv=None)], SEM)
check("pedido que saiu da outbox do host deixa de contar", foto(app)["maquinas"][0]["esperando"] == 0)
COORD = {"host.name": "maquina-a", "oute.swarm.round": "r1"}
rodada = lambda t, nome: log(t, f"oute.swarm.round.{nome}", {"oute.swarm.round": "r1"}, conv=None, corpo=SEGREDO)
post(app, [prompt(R.t, conv="coord")], COORD)
post(app, [rodada(R.t, "asked")], SEM)
f = foto(app)
check("pergunta da rodada: quem espera é a coordenadora, não a autora", {s["id"]: s["estado"] for s in f["sessoes"]} == {"c1": "quieta", "coord": "esperando"})
post(app, [rodada(R.t + 1, "answered")], SEM)
R.anda(1)
check("pergunta respondida: não espera mais", sessao(app, "coord")["estado"] == "pensando" and foto(app)["maquinas"][0]["esperando"] == 0)
post(app, [rodada(R.t, "asked")], SEM)
check("a pergunta seguinte da mesma rodada conta", foto(app)["maquinas"][0]["esperando"] == 1)

# ---------------------------------------- estações
for quer, cmds in {
    "testes": ["npm test", "npm run lint", "cd x && pnpm vitest run", "go test ./...", "bash tests/run-all.sh", "uv run pytest -q", "python3 -m pytest", "CI=1 timeout 60 npx playwright test",
               "npm ci && npm test", "make lint", "cargo clippy", "./tests/tudo.sh 2>&1 | tail -5", "sudo -E env A=1 ruff check ."],
    "pacotes": ["cd x && npm ci", "pip install -r r.txt", "go mod download", "uv sync", "cargo fetch", "apt-get update && apt-get install -y jq", "python -m pip install x", "yarn"],
    "github": ["gh pr view 1", "git push -u origin x", "git -C /x fetch", "git add -A && git commit -m 'npm install e npm test' && git push", "gh api x | jq ."],
    "memoria": ["ai-memory search x"],
    "terminal": ["ls -la", "comando-que-ninguem-conhece --x", "git status", "git commit -m 'arruma o npm test'", "echo 'aspas abertas", "", "cat > a.md <<'EOF'\nnpm install\nEOF", "python3 x.py", "grep -rn 'gh pr' ."],
}.items():
    for c in cmds:
        check(f"estação {quer}: {c.splitlines()[0] if c else '(vazio)'}", E.do_comando(c) == quer)
check("ferramentas de arquivo", all(E.da_ferramenta(x) == "arquivos" for x in ("Read", "Edit", "Write", "NotebookEdit", "Grep", "Glob")))
check("servidores MCP pelo nome", [E.da_ferramenta("mcp_tool", x) for x in ("ai-memory", "github", "figma")] == ["memoria", "github", "outras"])
check("o que não couber: outras", E.da_ferramenta("WebFetch") == "outras")
app, st, vivo, R = novo("mcp")
post(app, [usa(R.t, "m1", "mcp_tool", {"mcp_server_name": "ai-memory", "mcp_tool_name": "busca"})])
check("ferramenta de MCP aparece pelo servidor", (sessao(app)["ferramenta"], sessao(app)["estacao"]) == ("ai-memory", "memoria"))
post(app, [usa(R.t + 1, "m2", SEGREDO + "\n\"x\" " * 40)])
check("nome que não tem cara de nome não sai", sessao(app)["ferramenta"] in ("ai-memory", "ferramenta"))

# ---------------------------------------- tokens: reenvio, atraso, histórico
app, st, vivo, R = novo("tokens")
velho = [api(R.t - 7200 * SEC, ent=1, cache=0, sai=1)]
post(app, velho)
f = foto(app)
check("mas diz quando a última sessão terminou", f["ultima_sessao"] is not None)
check("lote de 2 h atrás não cria sessão viva", f["sessoes"] == [] and f["chamadas"] == [])
check("mas conta como último dado da máquina", len(f["maquinas"]) == 1)
lote = [prompt(R.t), api(R.t + 1)]
post(app, lote)
vivo.reconta(st)
check("a sessão que volta traz o total de antes", sessao(app)["tokens"] == {"entrada": 111, "cache": 100, "saida": 6})
status, h = post(app, lote)
f = foto(app)
check("o mesmo lote de novo não conta em dobro", h["x-agent-studio-duplicate"] == "2" and f["sessoes"][0]["tokens"]["entrada"] == 111 and len(f["chamadas"]) == 1)
for _ in range(2):
    post(app, [api(R.t - 3600 * SEC, ent=1000, cache=0, sai=0)] if _ == 0 else velho)
    vivo.reconta(st)
check("chamada atrasada de sessão viva entra uma vez", sessao(app)["tokens"]["entrada"] == 1111)
R.anda(600)
post(app, [api(R.t)])
R.anda(600)
post(app, [api(R.t), api(R.t - 1000 * SEC, ent=1, cache=0)])
vivo.reconta(st)
check("a recontagem com o corte andando não perde nem repete", sessao(app)["tokens"]["entrada"] == 1111 + 110 + 110 + 1)
post(app, [usa(R.t, "x1"), fim(R.t, "x1", ok="false")])
a = foto(app)["acoes"][-1]
check("ação: ferramenta que terminou, com o resultado", (a["acao"], a["ferramenta"], a["estacao"], a["ok"]) == ("ferramenta", "Bash", "terminal", False))
c = foto(app)["chamadas"][-1]
check("chamada: destino, início e fim", c["destino"] == "claude" and c["sessao"] == "c1" and c["inicio"] < c["fim"] and (c["entrada"], c["saida"]) == (110, 5))
sp = {"traceId": "a" * 32, "spanId": "b" * 16, "name": "ai_memory.llm_request", "startTimeUnixNano": str(R.t - SEC), "endTimeUnixNano": str(R.t),
      "attributes": kv({"gen_ai.usage.input_tokens": 40, "gen_ai.usage.output_tokens": 4})}
post(app, {"resourceSpans": [rs({"host.name": "maquina-b"}, [sp])]}, sinal="traces")
f = foto(app)
check("chamada do llm-proxy vai ao openrouter, sem sessão", [(c["destino"], c["sessao"], c["entrada"]) for c in f["chamadas"] if c["maquina"] == "maquina-b"] == [("openrouter", None, 40)])
check("bpm: respostas e ferramentas do último minuto", next(m["bpm"] for m in f["maquinas"] if m["id"] == "maquina-a") == 2)
post(app, [prompt(R.t + 3600 * SEC, conv="futuro")])
check("relógio uma hora à frente: ignorado", sessao(app, "futuro") is None)

# ---------------------------------------- subida
quente = V.Vivo(R)
quente.aquece(st)
quente.reconta(st)
a, b = quente.foto(), foto(app)
check("reiniciar devolve as sessões dos últimos 15 minutos, com os mesmos números", a["sessoes"] == b["sessoes"] and len(a["sessoes"]) == 1)
check("e a hora do último dado das máquinas", {m["id"] for m in a["maquinas"]} == {"maquina-a"})
quente.aplica("logs", [])
antes = json.dumps(quente.foto()["sessoes"])
quente.aquece(st)
check("aquecer com o lote já aplicado não conta em dobro", json.dumps(quente.foto()["sessoes"]) == antes)

app, st, vivo, R = novo("gate-subida")
post(app, [canal(R.t - 86400 * SEC, "proposed", "20260101-000000-c", **{"oute.canal.sessao": "c1"}), canal(R.t - 86000 * SEC, "proposed", "20260101-000000-d"), canal(R.t - 80000 * SEC, "decided", "20260101-000000-d")], SEM)
post(app, [prompt(R.t)])
quente = V.Vivo(R)
quente.aquece(st)
f = quente.foto()
check("a subida acha o pedido de ontem que ainda espera", f["maquinas"][0]["esperando"] == 1 and f["sessoes"][0]["estado"] == "esperando")

# ---------------------------------------- falha do estado vivo
app, st, vivo, R = novo("falha")
def explode(*a): raise RuntimeError(SEGREDO)
certo, vivo.aplica = vivo.aplica, explode
status, h = post(app, [prompt(R.t)])
check("erro no estado vivo: 200 e gravado", status == 200 and h["x-agent-studio-written"] == "1" and st.con.execute("SELECT count(*) FROM logs").fetchone()[0] == 1)
vivo.aplica = certo


# ---------------------------------------- canal
class Tela:
    """Um navegador: lê o canal pelo ASGI. `devagar` = nunca lê a resposta (a escrita não termina)."""

    def __init__(self, app, devagar=False, headers=None):
        self.eventos, self.status, self.cab, self.cru = [], None, {}, b""
        self.fecha, self.livre = asyncio.Event(), asyncio.Event()
        if not devagar:
            self.livre.set()
        self.tarefa = asyncio.create_task(self.abre(app, headers if headers is not None else [(b"authorization", f"Bearer {TOKEN}".encode())]))

    async def abre(self, app, headers):
        scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "GET", "scheme": "http", "path": "/pulso/eventos", "raw_path": b"/", "query_string": b"",
                 "root_path": "", "server": ("t", 80), "client": ("t", 1), "headers": headers}

        async def receive():
            await self.fecha.wait()
            return {"type": "http.disconnect"}

        async def send(m):
            if m["type"] == "http.response.start":
                self.status, self.cab = m["status"], {k.decode(): v.decode() for k, v in m["headers"]}
                return
            await self.livre.wait()
            self.cru += m["body"]
            for bloco in m["body"].decode().split("\n\n"):
                if bloco.startswith("event: "):
                    nome, dado = bloco.split("\n", 1)
                    self.eventos.append((nome[7:], json.loads(dado[6:])))
        await app(scope, receive, send)

    async def ate(self, cond, prazo=5):
        fim_ = time.monotonic() + prazo
        while not cond(self) and time.monotonic() < fim_:
            await asyncio.sleep(0.01)
        return cond(self)


async def canal_vivo():
    app, st, vivo, R = novo("canal")
    await aposta(app, [prompt(R.t)])
    t = Tela(app)
    check("canal: começa pela foto", await t.ate(lambda t: t.eventos) and t.eventos[0][0] == "foto" and t.eventos[0][1]["sessoes"][0]["id"] == "c1")
    check("cabeçalhos: sem buffer no proxy, sem cache", (t.cab["content-type"].split(";")[0], t.cab["x-accel-buffering"], t.cab["cache-control"]) == ("text/event-stream", "no", "no-store")
          and "content-length" not in t.cab)
    await aposta(app, [api(R.t + 1), usa(R.t + 2, "u1")])
    ok = await t.ate(lambda t: any(e == "fato" and d.get("tipo") == "sessao" and d["sessao"]["estado"] == "ferramenta" for e, d in t.eventos))
    ordens = [d["ordem"] for e, d in t.eventos]
    check("fato: a mudança chega, com a ordem em sequência a partir da foto", ok and ordens == list(range(ordens[0], ordens[0] + len(ordens))) and len(ordens) > 1)
    check("fato: a chamada também", any(d.get("tipo") == "chamada" for _, d in t.eventos))
    k = len(t.eventos)
    vivo.tique()
    await asyncio.sleep(0.05)
    check("sem mudança, nada é mandado", len(t.eventos) == k)
    R.anda(2000)
    vivo.tique()
    check("a sessão que some avisa", await t.ate(lambda t: any(d.get("tipo") == "saiu" and d["id"] == "c1" for _, d in t.eventos)))
    vistas.append(t.cru.decode())

    lenta = Tela(app, devagar=True)
    await asyncio.sleep(0.05)
    maior = 0
    for i in range(900):
        vivo.aplica("logs", [{"dedupe_key": f"k{i}", "time_unix_nano": R.t, "host_name": "maquina-a", "session_id": "lento", "event_name": "api_request",
                              "_attrs": {"input_tokens": 1}, "_res": {}}])
        maior = max(maior, *(len(c.fila) for c in vivo.clientes))
        if i % 50 == 0:
            await asyncio.sleep(0.005)
    check("cliente que não lê: a fila tem teto", maior <= V.FILA)
    lenta.livre.set()
    ok = await lenta.ate(lambda t: any(e == "foto" for e, _ in t.eventos))
    fotos = [d for e, d in lenta.eventos if e == "foto"]
    check("e recebe uma foto com o estado de agora", ok and fotos[-1]["sessoes"][0]["contexto"] == 1 and fotos[-1]["ordem"] >= 900)

    mais = [Tela(app) for _ in range(V.CLIENTES - 2)]
    await asyncio.sleep(0.1)
    nona = Tela(app)
    await asyncio.wait_for(nona.tarefa, 5)
    check("8 telas; a nona recebe 503", nona.status == 503 and all(x.status == 200 for x in mais))
    for x in [lenta, *mais]:
        x.fecha.set()
    await asyncio.wait_for(asyncio.gather(lenta.tarefa, *(x.tarefa for x in mais)), 5)
    check("tela fechada devolve a vaga", len(vivo.clientes) == 1)

    V.BATIDA_S, V.ENVIO_S = 0.1, 0.3
    b = Tela(app)
    check("batida: a hora do último dado de cada máquina", await b.ate(lambda t: any(e == "batida" and d["maquinas"][0]["id"] == "maquina-a" for e, d in t.eventos)))
    presa = Tela(app, devagar=True)
    await asyncio.wait_for(presa.tarefa, 5)
    check("cliente preso é desligado e devolve a vaga", len(vivo.clientes) == 2)
    b.fecha.set(); t.fecha.set()
    await asyncio.wait_for(asyncio.gather(b.tarefa, t.tarefa), 5)

    app2 = create_app(st, "ingestao-" + TOKEN, read_token=TOKEN)
    com = lambda x: [(b"authorization", f"Bearer {x}".encode())]
    fora, ing = Tela(app2, headers=[]), Tela(app2, headers=com("ingestao-" + TOKEN))
    await asyncio.gather(fora.tarefa, ing.tarefa)
    check("sem login: vai para o login, como as páginas", fora.status == 303 and fora.cab["location"].startswith("/login"))
    check("credencial de ingestão não lê o canal", ing.status == 303)
    check("nem a foto", (await async_get(app, "/v1/pulso", headers=()))[0] == 200 and (await sem(app2, None)) == 401 and (await sem(app2, "ingestao-" + TOKEN)) == 401)
    p = Tela(app2)
    await p.ate(lambda t: t.eventos)
    app2.state.parando = lambda: True
    await asyncio.wait_for(p.tarefa, 5)
    check("serviço parando: o canal se fecha", not app2.state.vivo.clientes)

    from agent_studio import auth as A
    app3 = create_app(st, TOKEN)
    p = Tela(app3)
    await p.ate(lambda t: t.eventos)
    velho_, A.Auth.reader = A.Auth.reader, lambda self, r: False
    try:
        await asyncio.wait_for(p.tarefa, 5)
        check("perdeu o login: a batida encerra", not app3.state.vivo.clientes)
    finally:
        A.Auth.reader = velho_


async def sem(app, token):
    msgs = []
    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "GET", "scheme": "http", "path": "/v1/pulso", "raw_path": b"/", "query_string": b"", "root_path": "",
             "server": ("t", 80), "client": ("t", 1), "headers": [(b"authorization", f"Bearer {token}".encode())] if token else []}

    async def receive(): return {"type": "http.request", "body": b"", "more_body": False}
    async def send(m): msgs.append(m)
    await app(scope, receive, send)
    return msgs[0]["status"]


asyncio.run(canal_vivo())
check(f"prompt, comando, resultado, erro e título nunca saem ({len(vistas)} respostas)", len(vistas) > 30 and not any(SEGREDO in v for v in vistas))
PY
rc=$?; check "o roteiro em Python terminou" test "$rc" = 0
[[ "$rc" == 0 ]] || tail -5 "$TMP/py.err"
check_py_lines "$TMP/py.out"

# ---------------------------------------- o serviço de verdade: subida, canal pela rede e parada com a tela aberta
lote() {
  STUDIO_LIB="$STUDIO_LIB" python3 - "$1" <<'PY'
import json, os, sys, time
sys.path.insert(0, os.environ["STUDIO_LIB"])
from otlp_json import kv, rl
t = time.time_ns()
rec = lambda i, nome, **a: {"timeUnixNano": str(t + i), "body": {"stringValue": ""}, "attributes": kv({"event.name": nome, "session.id": sys.argv[1], **a})}
print(json.dumps({"resourceLogs": [rl({"host.name": "maquina-a"}, [rec(0, "user_prompt"), rec(1, "api_request", input_tokens=7), rec(2, "tool_decision", tool_name="Read", tool_use_id="u", decision="accept")])]}))
PY
}
vivo() { curl -fsS -H "Authorization: Bearer $STUDIO_TOKEN" "$STUDIO_URL/v1/pulso"; }
espera() { local _; for _ in $(seq 100); do vivo | jq -e "$1" >/dev/null 2>&1 && return 0; sleep 0.1; done; return 1; }
studio_start "$TMP/srv" || die "o serviço não subiu"
lote c-rede > "$TMP/lote.json"
check "lote aceito pela rede" test "$(post logs "$TMP/lote.json")" = 200
check "o total de tokens chega sozinho" espera '.sessoes[0].tokens.entrada == 7'
curl -sN -H "Authorization: Bearer $STUDIO_TOKEN" "$STUDIO_URL/pulso/eventos" > "$TMP/canal.txt" & tela=$!
for _ in $(seq 50); do grep -q '^event: foto' "$TMP/canal.txt" && break; sleep 0.1; done
check "canal pela rede: a foto chega" grep -q '^event: foto' "$TMP/canal.txt"
t0=$SECONDS; studio_stop
check "a parada não espera a tela aberta" test $((SECONDS - t0)) -le 6
wait "$tela" 2>/dev/null
check "o banco ficou fechado e inteiro" test "$(studio_sql "$TMP/srv/db.duckdb" "SELECT count(*) AS n FROM logs" | jq -r .n)" = 3
check "sem arquivo de escrita pendente" test ! -e "$TMP/srv/db.duckdb.wal"
studio_start "$TMP/srv" || die "o serviço não voltou"
check "depois da volta, a sessão e o total estão lá" espera '.sessoes[0] | .id == "c-rede" and .estado == "ferramenta" and .tokens.entrada == 7'
check_end
