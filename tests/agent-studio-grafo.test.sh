#!/usr/bin/env bash
# Testes do grafo do Pulso (oute-studio#17): lotes OTLP viram nós e ligações no mesmo canal. Um caso por ligação, subagente de
# subagente, ponta que ainda não chegou, ordem sorteada e repetida, foto + mudanças = foto nova, uma medida por segundo, pedido que
# não some por silêncio (nem depois de reiniciar) e texto que não pode sair.
# Uso: tests/agent-studio-grafo.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
. "$ROOT/tests/lib/check.sh"
. "$ROOT/tests/lib/agent-studio.sh"
trap 'rm -rf "${TMP:?}"' EXIT
studio_init

PYTHONPATH="$ROOT/tests/lib:$ROOT/docker/agent-studio" "$STUDIO_PY" - "$TMP" > "$TMP/py.out" 2>"$TMP/py.err" <<'PY'
import asyncio, json, random, secrets, sys, time

from agent_studio import store as ST, vivo as V
from agent_studio.app import create_app
from otlp_json import kv, rl
from pycheck import check
from studio_asgi import TOKEN, raw_get

tmp = sys.argv[1]
SEC = 10**9
SEGREDO = "sentinela-" + secrets.token_hex(6)
SEMENTE = secrets.randbelow(10**6)
print(f"semente {SEMENTE}", file=sys.stderr)
sorte = random.Random(SEMENTE)
n = [0]
vistas = []

HOST = {"host.name": "maquina-a"}
COORD = {**HOST, "oute.swarm.round": "r1", "oute.task.id": "t-coord", "oute.task.repo": "exemplo"}
AUTORA = {**HOST, "oute.task.repo": "exemplo", "oute.task.id": "t-1", "oute.task.issue": "12", "oute.swarm.session": "12-exemplo", "oute.swarm.round": "r1", "oute.phase": "build"}
AUDITORA = {**HOST, "oute.task.repo": "exemplo", "oute.task.id": "t-2", "oute.task.issue": "12", "oute.task.pr": "34", "oute.phase": "qa"}


class Relogio:
    def __init__(self): self.t = time.time_ns()
    def __call__(self): return self.t
    def anda(self, s): self.t += int(s * SEC)


class Tela:
    """Um cliente do canal que aplica as mudanças como a página vai aplicar."""
    def __init__(self, vivo):
        self.vivo, self.nos, self.ligas, self.ops, self.msgs, self.ordem = vivo, {}, {}, [], [], None
        self.abre()
        vivo.clientes.add(self)

    def abre(self):
        f = json.loads(json.dumps(self.vivo.foto()))
        self.ordem = f["ordem"]
        self.nos, self.ligas = {x["id"]: x for x in f["grafo"]["nodes"]}, {x["id"]: x for x in f["grafo"]["edges"]}

    def poe(self, msg):
        vistas.append(msg.decode())
        d = json.loads(msg.decode().split("data: ", 1)[1])
        if d["ordem"] <= self.ordem:
            return
        assert d["ordem"] == self.ordem + 1, "buraco"
        self.ordem = d["ordem"]
        self.ops.append(d)
        self.msgs.append(msg)
        self.aplica(d)

    def aplica(self, d):
        tipo = d["tipo"]
        if tipo == "node.upsert":
            if self.nos.get(d["node"]["id"], {"rev": 0})["rev"] < d["node"]["rev"]:
                self.nos[d["node"]["id"]] = d["node"]
        elif tipo in ("node.patch", "metric", "node.remove"):
            x = self.nos.get(d["id"])
            if x is None or d["rev"] <= x["rev"]:
                return
            if tipo == "node.remove":
                del self.nos[d["id"]]
                return
            muda = d["set"] if tipo == "node.patch" else {"data": {k: d[k] for k in ("tokens", "cost_usd", "duration_ms")}}
            self.nos[d["id"]] = {**x, **muda, "data": {**x["data"], **muda.get("data", {})}, "rev": d["rev"]}
        elif tipo == "edge.upsert":
            assert d["edge"]["from"] in self.nos and d["edge"]["to"] in self.nos, "ligação antes do nó"
            self.ligas[d["edge"]["id"]] = d["edge"]
        elif tipo == "edge.remove":
            self.ligas.pop(d["id"], None)

    def acorda(self): pass


def novo(nome):
    st = ST.Store(f"{tmp}/{nome}.duckdb")
    app = create_app(st, TOKEN)
    r = app.state.vivo.agora = Relogio()
    return app, st, app.state.vivo, r


def log(t, nome, a=None, conv="c1"):
    n[0] += 1
    a = {"event.name": nome, "event.sequence": n[0], **({"session.id": conv} if conv else {}), **(a or {})}
    return {"timeUnixNano": str(t), "body": {"stringValue": SEGREDO}, "attributes": kv(a)}


def post(app, recs, res=AUTORA):
    corpo, msgs = json.dumps({"resourceLogs": [rl(res, recs)]}).encode(), []
    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "POST", "scheme": "http", "path": "/v1/logs", "raw_path": b"/", "query_string": b"",
             "root_path": "", "server": ("t", 80), "client": ("t", 1), "headers": [(b"authorization", f"Bearer {TOKEN}".encode()), (b"content-type", b"application/json")]}

    async def receive(): return {"type": "http.request", "body": corpo, "more_body": False}
    async def send(m): msgs.append(m)
    asyncio.run(app(scope, receive, send))
    assert msgs[0]["status"] == 200, msgs


prompt = lambda t, conv="c1": log(t, "user_prompt", {"prompt": SEGREDO}, conv)
api = lambda t, conv="c1", **a: log(t, "api_request", {"model": "modelo-x", "input_tokens": 10, "output_tokens": 5, "cost_usd": 0.01, **a}, conv)
usa = lambda t, i, conv="c1", **a: log(t, "tool_decision", {"tool_name": "Bash", "tool_use_id": i, "decision": "accept", "source": "config",
                                                          "tool_parameters": json.dumps({"full_command": SEGREDO}), **a}, conv)
fim = lambda t, i, conv="c1", ok="true", **a: log(t, "tool_result", {"tool_name": "Bash", "tool_use_id": i, "success": ok, "error": SEGREDO, **a}, conv)
canal = lambda t, nome, i, **a: log(t, f"oute.canal.{nome}", {"oute.canal.id": i, "oute.canal.title": SEGREDO, **a}, None)
aberta = lambda t, nome="12-exemplo", issue=12: log(t, "oute.swarm.session.spawned", {"oute.swarm.round": "r1", "oute.swarm.session": nome, "oute.swarm.issue": issue, "oute.swarm.repo": "exemplo"}, None)


def grafo(app):
    status, corpo = raw_get(app, "/v1/pulso")
    assert status == 200, status
    vistas.append(corpo if isinstance(corpo, str) else corpo.decode())
    g = json.loads(corpo)["grafo"]
    return {x["id"]: x for x in g["nodes"]}, {x["id"]: x for x in g["edges"]}


sem_rev = lambda nos: {i: {k: v for k, v in x.items() if k != "rev"} for i, x in nos.items()}

# ---------------------------------------- um caso por ligação
app, st, vivo, R = novo("ligacoes")
post(app, [prompt(R.t)])
nos, ligas = grafo(app)
check("nós da sessão: agente, issue e execução", set(nos) == {"agent:maquina-a/autora", "issue:exemplo/12", "run:c1"})
check("campos do nó, e só eles", all(list(x) == ["id", "kind", "status", "label", "group", "origin", "data", "rev"] for x in nos.values()))
e = ligas["EXECUTES|agent:maquina-a/autora|run:c1"]
check("EXECUTES: do papel para a execução, deduzida", (e["kind"], e["from"], e["to"], e["origin"]) == ("EXECUTES", "agent:maquina-a/autora", "run:c1", "inferred") and list(e) == ["id", "kind", "from", "to", "origin", "since"])
check("SPAWNED: da issue para a execução, declarada", ligas["SPAWNED|issue:exemplo/12|run:c1"]["origin"] == "declared")
check("trabalhando: execução, issue e agente em running", {x["status"] for x in nos.values()} == {"running"} and nos["run:c1"]["data"]["type"] == "session")
check("não medido sai nulo", nos["run:c1"]["data"]["tokens"] is None and nos["run:c1"]["data"]["cost_usd"] is None and nos["issue:exemplo/12"]["data"]["title"] is None)
post(app, [aberta(R.t)], HOST)
check("session.spawned sem a coordenadora: a ligação espera, sem erro", not any("run:coord" in i for i in grafo(app)[1]))
post(app, [prompt(R.t, "coord")], COORD)
check("SPAWNED: da coordenadora para a sessão que ela abriu, quando ela chega", grafo(app)[1]["SPAWNED|run:coord|run:c1"]["origin"] == "inferred")
post(app, [prompt(R.t, "coord-2")], COORD)
check("duas coordenadoras na rodada: não adivinha qual abriu", not any(i.startswith("SPAWNED|run:coord") for i in grafo(app)[1]))
post(app, [aberta(R.t, "13-outra", 13)], HOST)
post(app, [prompt(R.t, "c13")], {**HOST, "oute.swarm.round": "r1", "oute.swarm.session": "13-outra"})
check("sessão sem issue no próprio dado: vale a do session.spawned", "SPAWNED|issue:exemplo/13|run:c13" in grafo(app)[1])
post(app, [prompt(R.t, "aud")], AUDITORA)
nos, ligas = grafo(app)
check("CONSUMES: da auditoria para o PR", ligas["CONSUMES|run:aud|pr:exemplo/34"]["origin"] == "declared" and nos["run:aud"]["data"]["type"] == "audit")
check("o PR sem commit medido diz isso", nos["pr:exemplo/34"]["kind"] == "artifact" and nos["pr:exemplo/34"]["data"]["commit"] is None and nos["pr:exemplo/34"]["status"] == "unknown")
post(app, [prompt(R.t, "cor")], {**AUDITORA, "oute.phase": "build"})
check("quem corrige o PR não o consome", "CONSUMES|run:cor|pr:exemplo/34" not in grafo(app)[1] and grafo(app)[0]["run:cor"]["data"]["type"] == "fix")
post(app, [canal(R.t, "proposed", "p-1", **{"oute.canal.sessao": "c1"}), canal(R.t, "proposed", "p-2")], HOST)
nos, ligas = grafo(app)
check("ASKS: da sessão para o pedido", ligas["ASKS|run:c1|gate:p-1"]["origin"] == "declared" and nos["gate:p-1"]["status"] == "waiting" and nos["run:c1"]["status"] == "waiting")
check("quem espera marca também a issue", nos["issue:exemplo/12"]["status"] == "waiting")
check("pedido que não diz a sessão: nó sem ligação", "gate:p-2" in nos and not any("gate:p-2" in i for i in ligas))
post(app, [canal(R.t + 1, "decided", "p-1")], HOST)
R.anda(1)
nos, ligas = grafo(app)
check("decidido: o pedido e a ligação saem", "gate:p-1" not in nos and not any("p-1" in i for i in ligas) and nos["run:c1"]["status"] == "running")
post(app, [prompt(R.t, "solta")], HOST)
check("sessão avulsa sem repositório nem issue: só ela e o agente", [i for i in grafo(app)[1] if "run:solta" in i] == ["EXECUTES|agent:maquina-a/avulsa|run:solta"])
post(app, [usa(R.t, "u1"), fim(R.t + 1, "u1", ok="false")])
R.anda(1)
check("erro vira failed", grafo(app)[0]["run:c1"]["status"] == "failed")
R.anda(200)
check("sessão quieta: unknown, porque nada diz que acabou", grafo(app)[0]["run:c1"]["status"] == "unknown" and grafo(app)[0]["run:c1"]["data"]["state"] == "quieta")
post(app, [log(R.t, "oute.task.removed", {"oute.task.id": "t-1"}, None)], HOST)
nos, _ = grafo(app)
check("tarefa removida: done, com a hora do fim", nos["run:c1"]["status"] == "done" and nos["run:c1"]["data"]["ended_at"] == V.iso(R.t))
R.anda(1)
post(app, [prompt(R.t)])
check("a sessão que volta deixa de estar done", grafo(app)[0]["run:c1"]["status"] == "running")

# ---------------------------------------- issue, PR e o retrato do GitHub
retrato = lambda t, tipo, num, **k: log(t, f"oute.{tipo}.snapshot", {"oute.github.repo": "dona/exemplo", f"oute.{tipo}.number": num, **{f"oute.{tipo}.{c}": v for c, v in k.items()}}, None)
app, st, vivo, R = novo("retrato")
post(app, [prompt(R.t, "aud")], AUDITORA)
nos, ligas = grafo(app)
check("só a auditoria na tela: a issue se liga ao PR, deduzida", ligas["PRODUCES|issue:exemplo/12|pr:exemplo/34"]["origin"] == "inferred")
check("sem retrato: título e estado não medidos", all(nos[i]["data"]["title"] is None and nos[i]["data"]["state"] is None for i in ("issue:exemplo/12", "pr:exemplo/34")))
post(app, [retrato(R.t, "pr", 34, title="Um\n título", state="open", closes="[12, 99]"), retrato(R.t, "issue", 12, title="x" * 300, state="open"), retrato(R.t, "pr", 77, title="fora", state="open")], HOST)
nos, ligas = grafo(app)
check("com o retrato que diz que fecha: declarada", ligas["PRODUCES|issue:exemplo/12|pr:exemplo/34"]["origin"] == "declared" and not any("/99" in i for i in {**nos, **ligas}))
check("título numa linha só e com teto; estado do GitHub", nos["pr:exemplo/34"]["data"]["title"] == "Um título" and nos["pr:exemplo/34"]["data"]["state"] == "open" and len(nos["issue:exemplo/12"]["data"]["title"]) == 160)
check("retrato de quem não está na tela não vira nó", "pr:exemplo/77" not in nos)
post(app, [prompt(R.t)], {**AUTORA, "oute.task.pr": "34"})
nos, ligas = grafo(app)
check("PRODUCES: de quem escreve para o PR, no lugar da issue", "PRODUCES|run:c1|pr:exemplo/34" in ligas and "PRODUCES|issue:exemplo/12|pr:exemplo/34" not in ligas and "PRODUCES|run:aud|pr:exemplo/34" not in ligas)
R.anda(3)
post(app, [retrato(R.t - 1, "pr", 34, title="Um título", state="merged")], HOST)
post(app, [retrato(R.t - 2, "pr", 34, title="velho", state="open")], HOST)
x = grafo(app)[0]["pr:exemplo/34"]
check("PR que entrou: done; o retrato mais velho que chega depois não vale", (x["status"], x["data"]["state"], x["data"]["title"]) == ("done", "merged", "Um título"))
quente = V.Vivo(R)
quente.aquece(st)
check("e continua depois de reiniciar", {x["id"]: x for x in quente.foto()["grafo"]["nodes"]}["pr:exemplo/34"]["data"]["title"] == "Um título")
post(app, [retrato(R.t, "issue", 12, title="t", state="closed")], HOST)
check("issue fechada com trabalho vivo segue rodando", grafo(app)[0]["issue:exemplo/12"]["status"] == "running")
R.anda(200)
check("e, com todos quietos, está concluída", grafo(app)[0]["issue:exemplo/12"]["status"] == "done")

# ---------------------------------------- subagentes
app, st, vivo, R = novo("subagentes")
A1, A2 = {"agent_id": "a1", "agent.name": "Explore", "query_source": "agent:builtin"}, {"agent_id": "a2", "parent_agent_id": "a1", "query_source": "agent:custom"}
post(app, [prompt(R.t), usa(R.t + 1, "m1"), api(R.t + 3, **A2), usa(R.t + 4, "s2", **A2)])
nos, ligas = grafo(app)
check("subagente que chega antes de quem o abriu: nó sem ligação, sem erro", "run:c1/a2" in nos and not any(i.endswith("|run:c1/a2") for i in ligas))
post(app, [api(R.t + 2, **A1), usa(R.t + 3, "s1", **A1)])
R.anda(1)
nos, ligas = grafo(app)
check("subagente ligado à sessão", "SPAWNED|run:c1|run:c1/a1" in ligas and nos["run:c1/a1"]["label"] == "Explore" and nos["run:c1/a1"]["data"]["type"] == "subagent")
check("subagente de subagente ligado a quem o abriu, e só a ele", [i for i in ligas if i.endswith("|run:c1/a2")] == ["SPAWNED|run:c1/a1|run:c1/a2"])
check("os números do subagente somam na sessão: nele, não medido", nos["run:c1/a1"]["data"]["tokens"] is None)
vivo.reconta(st)
R.anda(2)
check("e a sessão traz tokens e custo com eles", (lambda d: (d["tokens"], round(d["cost_usd"], 4)))(grafo(app)[0]["run:c1"]["data"]) == (30, 0.02))
post(app, [fim(R.t, "s2", **A2), log(R.t + 1, "subagent_completed", {"agent_type": "custom", "duration_ms": 2000, **A2})])
R.anda(1)
nos, _ = grafo(app)
check("subagente que terminou: done; quem o abriu segue", nos["run:c1/a2"]["status"] == "done" and nos["run:c1/a1"]["status"] == "running" and nos["run:c1"]["status"] == "running")

# ---------------------------------------- foto + mudanças = foto nova, em qualquer ordem e com repetição
def historia(t):
    """(recurso, registro) de uma rodada inteira; cada um vira um lote."""
    return ([(HOST, aberta(t - 100 * SEC)), (COORD, prompt(t - 110 * SEC, "coord")), (AUTORA, prompt(t - 90 * SEC)), (AUTORA, api(t - 80 * SEC)),
             (AUTORA, usa(t - 70 * SEC, "u1")), (AUTORA, api(t - 65 * SEC, **A1)), (AUTORA, usa(t - 60 * SEC, "s1", **A1)), (AUTORA, api(t - 55 * SEC, **A2)),
             (AUTORA, fim(t - 50 * SEC, "s1", **A1)), (AUTORA, log(t - 45 * SEC, "subagent_completed", {"agent_type": "custom", **A2})),
             (AUTORA, fim(t - 40 * SEC, "u1")), (AUDITORA, prompt(t - 30 * SEC, "aud")), (AUDITORA, api(t - 25 * SEC, "aud")), (AUDITORA, usa(t - 20 * SEC, "u2", "aud")),
             (HOST, canal(t - 15 * SEC, "proposed", "p-1", **{"oute.canal.sessao": "aud"})), (HOST, canal(t - 14 * SEC, "proposed", "p-2", **{"oute.canal.sessao": "c1"})),
             (HOST, canal(t - 10 * SEC, "decided", "p-2"))])


base, ruins = None, {"foto + mudanças = foto nova": [], "a ordem dos lotes não muda o grafo": [], "reiniciar dá o mesmo grafo": [], "mudança repetida é ignorada": []}
dif = lambda a, b: [(k, a.get(k), b.get(k)) for k in {**a, **b} if a.get(k) != b.get(k)]
T = Relogio()
lotes = historia(T.t)
for vez in range(12):
    app, st, vivo, R = novo(f"sorte-{vez}")
    R.t = T.t
    tela = Tela(vivo)
    ordem = list(lotes) if vez == 0 else sorte.sample(lotes, len(lotes)) + sorte.sample(lotes, 5)
    for res, rec in ordem:
        post(app, [rec], res)
    vivo.reconta(st)
    R.t = T.t + 2 * SEC
    vivo.tique()
    nova = V.Vivo(R)
    nova.aquece(st); nova.reconta(st)
    R.anda(1)
    vivo.tique(); nova.tique()
    f = nova.foto()["grafo"]
    quente = ({x["id"]: x for x in f["nodes"]}, {x["id"]: x for x in f["edges"]})
    nos, ligas = grafo(app)
    if base is None:
        base = (sem_rev(nos), ligas)
        check("a rodada inteira dá os nós e as ligações esperados", set(nos) == {"agent:maquina-a/coordenadora", "agent:maquina-a/autora", "agent:maquina-a/auditora", "issue:exemplo/12", "run:coord", "run:c1",
              "run:c1/a1", "run:c1/a2", "run:aud", "pr:exemplo/34", "gate:p-1"} and len(ligas) == 11)
    antes = json.dumps([tela.nos, tela.ligas])
    ruins["foto + mudanças = foto nova"] += dif(tela.nos, nos) + dif(tela.ligas, ligas)
    ruins["a ordem dos lotes não muda o grafo"] += dif(sem_rev(nos), base[0]) + dif(ligas, base[1])
    ruins["reiniciar dá o mesmo grafo"] += dif(sem_rev(quente[0]), base[0]) + dif(quente[1], base[1])
    for m in tela.msgs:
        tela.poe(m)
    ruins["mudança repetida é ignorada"] += [] if json.dumps([tela.nos, tela.ligas]) == antes else [vez]
for nome, achado in ruins.items():
    check(f"{nome}, em 12 ordens com repetição (semente {SEMENTE})", achado == [])
    if achado:
        print(nome, len(achado), achado[:3], file=sys.stderr)

# ---------------------------------------- medidas e revisões
app, st, vivo, R = novo("medidas")
post(app, [prompt(R.t)])
vivo.reconta(st)
R.anda(2)
tela = Tela(vivo)
for _ in range(20):
    R.anda(0.1)
    post(app, [api(R.t)])
medidas = [d for d in tela.ops if d["tipo"] == "metric"]
check("20 chamadas em 2 s: no máximo uma medida por segundo", 1 <= len(medidas) <= 3 and all(d["id"] == "run:c1" for d in medidas))
R.anda(1)
vivo.tique()
check("a última medida chega", tela.nos["run:c1"]["data"]["tokens"] == 300 and tela.nos == grafo(app)[0])
check("medida não vem dentro do patch", not any(set(d["set"].get("data", {})) & {"tokens", "cost_usd", "duration_ms"} for d in tela.ops if d["tipo"] == "node.patch"))
rev = tela.nos["run:c1"]["rev"]
R.anda(1000)
vivo.tique()
check("a sessão que some leva o nó e as ligações", tela.nos == {} and tela.ligas == {})
post(app, [prompt(R.t)])
check("e volta com um rev maior", tela.nos["run:c1"]["rev"] > rev)

# ---------------------------------------- quem espera não some
app, st, vivo, R = novo("espera")
post(app, [prompt(R.t), prompt(R.t, "outra")])
post(app, [canal(R.t, "proposed", "p-1", **{"oute.canal.sessao": "c1"})], HOST)
R.anda(3 * 3600)
nos, ligas = grafo(app)
check("3 h em silêncio: o pedido e a sessão presa nele ficam", "ASKS|run:c1|gate:p-1" in ligas and nos["run:c1"]["status"] == "waiting" and "run:outra" not in nos)
check("a lista mostra a mesma sessão", [s["id"] for s in vivo.foto()["sessoes"]] == ["c1"])
quente = V.Vivo(R)
quente.aquece(st)
f = quente.foto()
check("e continuam depois de reiniciar", [e["id"] for e in f["grafo"]["edges"] if e["kind"] == "ASKS"] == ["ASKS|run:c1|gate:p-1"] and [s["id"] for s in f["sessoes"]] == ["c1"])
check("sem repetir fatos antigos como novidade", f["acoes"] == [] and f["chamadas"] == [])
post(app, [canal(R.t, "decided", "p-1")], HOST)
nos, _ = grafo(app)
check("decidido: a sessão calada há 3 h sai", "run:c1" not in nos and "gate:p-1" not in nos)
post(app, [prompt(R.t, "coord")], COORD)
post(app, [log(R.t, "oute.swarm.round.asked", {"oute.swarm.round": "r1"}, None)], HOST)
nos, ligas = grafo(app)
check("pergunta da rodada: da coordenadora, deduzida", ligas["ASKS|run:coord|gate:rodada:r1"]["origin"] == "inferred" and nos["gate:rodada:r1"]["data"]["type"] == "question")
post(app, [canal(R.t, "proposed", "p-2", **{"oute.canal.sessao": "c1"}), prompt(R.t, "c1")], HOST)
R.anda(25 * 3600)
post(app, [prompt(R.t, "coord")], COORD)
nos, ligas = grafo(app)
check("pergunta de mais de um dia: segue à vista, sem prender a coordenadora que já voltou a trabalhar",
      nos["gate:rodada:r1"]["status"] == "waiting" and nos["run:coord"]["status"] == "running" and not any(i.startswith("ASKS|run:coord") for i in ligas))
check("o pedido de mais de um dia continua prendendo a sessão dele", "ASKS|run:c1|gate:p-2" in ligas and nos["run:c1"]["status"] == "waiting")

check("o texto-sentinela não aparece em nada que saiu", len(vistas) > 50 and not any(SEGREDO in v for v in vistas))
PY
rc=$?
check "os casos em Python foram até o fim" test "$rc" = 0
[[ "$rc" == 0 ]] && ! grep -q '^FAIL' "$TMP/py.out" || tail -5 "$TMP/py.err"
check_py_lines "$TMP/py.out"
check_end
