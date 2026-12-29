#!/usr/bin/env bash
# Testes das máquinas: a leitura do coletor vira uma linha da `machine_samples` (com um lote real do 0.167.0), o reenvio não
# repete, o que não é medida segue para a `metrics`, e as telas /maquinas e /maquina (estado, atenção, gráficos com cortes,
# linha do tempo, o que roda agora, atualização sozinha, menu e nome da config). Chama o app pelo ASGI; sem rede e sem Docker.
# Uso: tests/agent-studio-maquinas.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
. "$ROOT/tests/lib/check.sh"
. "$ROOT/tests/lib/agent-studio.sh"
studio_init

cat > "$TMP/config.toml" <<'TOML'
timezone = "America/Sao_Paulo"
[machine_names]
vm = "VM de teste"
ruim = 3
[alerts]
always_on_hosts = ["vm", "calada"]
TOML

PYTHONPATH="$ROOT/tests/lib:$ROOT/docker/agent-studio" "$STUDIO_PY" - "$TMP" "$ROOT" > "$TMP/py.out" 2>"$TMP/py.err" <<'PY'
import asyncio, copy, json, re, sys, time

from agent_studio import alerts as AL, config as CF, maquinas as M, tz as TZ
from agent_studio.app import create_app
from pycheck import check
from studio_asgi import TOKEN, Broken, get, raw_get
from studio_db import StudioDB

tmp, root = sys.argv[1:]
cfg = CF.load(f"{tmp}/config.toml")
SEC, G = 10**9, 2**30
near = lambda a, b: a is not None and abs(a - b) < 1e-9 * max(1, abs(b))

# ---------------------------------------- gravação
real = json.load(open(f"{root}/tests/fixtures/maquinas/coletor-0.167.0.json"))
rows, rest = M.take(copy.deepcopy(real), 1)
check("lote real: uma linha por leitura, nada sobra para a metrics", len(rows) == 3 and rest["resourceMetrics"] == [])
r = rows[0]
check("lote real: todas as medidas, menos o swap (a máquina não tem)", all(r[k] is not None for k in M.MEASURES if not k.startswith("swap"))
      and r["swap_used"] is None and r["swap_total"] is None)
check("processador = 1 menos a parte parada", near(r["cpu"], 1 - 0.9980019960080085))
check("memória em uso = total menos a disponível", near(r["mem_used"], 16868564992 - 16297742336) and r["mem_total"] == 16868564992)
check("disco: a conta do df, sem a reserva do root", near(r["disk_used"] / r["disk_total"], 13874552832 / (13874552832 + 60263239680)))


def points(*pts, at=1000 * SEC, host="vm", service="oute-maquina", instance="i"):
    """`pts` = (métrica, valor, atributos): cada uma no seu `resourceMetrics`, como o coletor manda."""
    res = {"attributes": [{"key": k, "value": {"stringValue": v}} for k, v in (("service.name", service), ("host.name", host), ("oute.instance", instance)) if v]}
    return {"resourceMetrics": [{"resource": res, "scopeMetrics": [{"scope": {}, "metrics": [{"name": n, "gauge": {"dataPoints": [
        {"timeUnixNano": str(at + i * 10**6), "asDouble": v, "attributes": [{"key": k, "value": {"stringValue": x}} for k, x in a.items()]}]}}]}]}
        for i, (n, v, a) in enumerate(pts)]}


mac = M.take(points(("system.memory.limit", 16.0, {}), ("system.memory.usage", 10.0, {"state": "used"}), ("system.memory.usage", 6.0, {"state": "free"}),
                    ("system.paging.usage", 1.0, {"state": "used"}), ("system.paging.usage", 3.0, {"state": "free"})), 1)[0]
check("sem `available` (macOS): memória em uso pela medida `used`; swap com total", len(mac) == 1 and mac[0]["mem_used"] == 10 and mac[0]["swap_total"] == 4)
new = points(("system.uptime", 5.0, {}), ("system.nova", 7.0, {}), ("system.filesystem.usage", 9.0, {"state": "used", "mountpoint": "/outro"}))
got, rest = M.take(new, 1)
check("medida sem coluna segue para a metrics", len(got) == 1 and [m["name"] for rm in rest["resourceMetrics"] for sm in rm["scopeMetrics"] for m in sm["metrics"]]
      == ["system.nova", "system.filesystem.usage"])
other = points(("system.uptime", 5.0, {}), service="claude-code")
check("métrica de outro serviço não é tocada", M.take(copy.deepcopy(other), 1) == ([], other))
check("sem host: não vira linha", M.take(points(("system.uptime", 5.0, {}), host=""), 1)[0] == [])

# ---------------------------------------- ingestão
db = StudioDB(tmp, "t")
app = create_app(db.st, TOKEN, config=cfg)


def post(payload):
    msgs, body = [], json.dumps(payload).encode()
    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "POST", "scheme": "http", "path": "/v1/metrics",
             "raw_path": b"/v1/metrics", "query_string": b"", "root_path": "", "server": ("t", 80), "client": ("t", 1),
             "headers": [(b"authorization", f"Bearer {TOKEN}".encode()), (b"content-type", b"application/json")]}

    async def receive():
        return {"type": "http.request", "body": body, "more_body": False}

    async def send(m):
        msgs.append(m)
    asyncio.run(app(scope, receive, send))
    h = {k.decode().lower(): v.decode() for k, v in msgs[0]["headers"]}
    return msgs[0]["status"], h.get("x-agent-studio-written"), h.get("x-agent-studio-duplicate")


count = lambda t: db.st.con.execute(f"SELECT count(*) FROM {t}").fetchone()[0]
check("ingestão: grava as leituras", post(real) == (200, "3", "0") and count(M.TABLE) == 3 and count("metrics") == 0)
check("reenvio do mesmo lote não repete", post(real) == (200, "0", "3") and count(M.TABLE) == 3)
mixed = {"resourceMetrics": [*points(("system.uptime", 5.0, {}))["resourceMetrics"], *other["resourceMetrics"]]}
check("lote misto: cada parte na sua tabela", post(mixed) == (200, "2", "0") and count(M.TABLE) == 4 and count("metrics") == 1)
check("dataPoint fora do formato = 400", post({"resourceMetrics": [{**points(("system.uptime", 1.0, {}))["resourceMetrics"][0],
      "scopeMetrics": [{"metrics": [{"name": "x", "gauge": {"dataPoints": [3]}}]}]}]})[0] == 400)
db.st.con.execute(f"DELETE FROM {M.TABLE}")
db.st.con.execute("DELETE FROM metrics")

# ---------------------------------------- telas
now = time.time_ns()


def sample(host, ago_s, cpu=0.2, mem=0.5, swap=0.0, disk=0.4):
    at = now - int(ago_s * SEC)
    return {"dedupe_key": f"m:{host}::{at}", "time_unix_nano": at, "host_name": host, "cpu": cpu, "cores": 4, "load1": 1.5, "mem_used": None if mem is None else mem * 8 * G,
            "mem_total": 8 * G, "swap_used": swap * 4 * G, "swap_total": 4 * G, "disk_used": disk * 100 * G, "disk_total": 100 * G, "uptime_s": 90000.0, "received_unix_nano": at}


EVIL = '<img src=x onerror=1>&"'
rows = [sample("vm", 10 + 30 * i, mem=0.99 if i == 100 else 0.5) for i in range(240)]   # 2 h, com um pico de uma leitura só
rows += [sample("vm", 5, cpu=None, mem=0.5)]                                              # a última veio sem o processador
rows += [sample("cheia", 20, mem=0.95, disk=0.9), sample("parada", 4 * 3600), sample(EVIL, 15)]
rows += [sample("buraco", 60 * i) for i in (*range(5, 20), *range(60, 80))]
db.st.write({M.TABLE: rows})
db.log(now - 60 * SEC, "claude_code.tool_result", {"x": "SEGREDO"}, body="SEGREDO", conv="c-1", host="vm", agent="claude", repo="dono/repo", rnd="swarm-1")
db.log(now - 20 * SEC, "claude_code.tool_result", {}, conv="c-2", host="vm", agent="claude")
db.log(now - 3600 * SEC, "claude_code.tool_result", {}, conv="c-velha", host="vm", agent="claude")
db.log(now - 30 * SEC, "claude_code.tool_result", {}, conv="c-3", host="so-agente", agent="codex")
db.flush()

st, html = get(app, "/maquinas")
card = {re.search(r'data-maquina="([^"]*)"', c).group(1): c for c in re.findall(r'<a class="cartao maquina.*?</a>', html, re.S)}
state = lambda h: re.search(r'data-estado="(\w+)"', card[h]).group(1)
check("/maquinas: todas, inclusive a da config que nunca mandou dado", st == 200 and set(card) >= {"vm", "cheia", "parada", "so-agente", "calada", "buraco"})
check("estados: ligada, sem medidas e desligada", (state("vm"), state("so-agente"), state("parada"), state("calada")) == ("on", "unmeasured", "off", "off"))
check("desligada que devia estar sempre ligada: sem sinal; a outra, desligada", "sem sinal" in card["calada"] and "desligada" in card["parada"])
check("última leitura sem processador: vale a anterior", 'data-medida="Processador" data-frac="0.2000"' in card["vm"])
check("memória e disco altos: atenção, e só neles", "atenção" in card["cheia"] and len(re.findall('class="medidor alto"', card["cheia"])) == 2 and "atenção" not in card["vm"])
check("nome da config no cartão e no menu", "VM de teste" in card["vm"] and re.search(r'href="/maquina\?id=vm"[^>]*>.*<span>VM de teste</span>', html) is not None)
check("nome inválido na config: fica de fora, com o motivo", any("ruim" in e for e in cfg.errors) and "ruim" not in cfg.machine_names)
check("sessões: só as com sinal nos últimos 15 min", 'data-sessoes="2"' in card["vm"] and "c-velha" not in html
      and re.findall(r'<tr data-conversa="([^"]+)"', html) == ["c-2", "c-3", "c-1"])
check("nome de host é escapado", "<img" not in html and "SEGREDO" not in html)
check("linha do tempo: ligada e trabalhando", re.search(r'data-maquina="vm" data-ligada="[1-9]\d*" data-trabalho="[1-9]\d*"', html) is not None)

live = re.search(r'id="maquinas" hx-get="([^"]+)" hx-trigger="every 15s"', html).group(1).replace("&amp;", "&")
db.st.write({M.TABLE: [sample("nova", 1)]})
path, _, query = live.partition("?")
st, block = raw_get(app, path, query, headers=(("HX-Request", "true"),))
check("bloco que se atualiza: lê de novo e volta igual ao que troca", st == 200 and 'data-maquina="nova"' in block and block.lstrip().startswith('<section class="vivo" id="maquinas"')
      and 'every 15s' in block and "<html" not in block)

st, html = get(app, "/maquina", "id=vm")
peaks = {k: float(v) for k, v in re.findall(r'data-grafico="(\w+)" data-pontos="[1-9]\d*" data-pico="([^"]+)"', html)}
check("/maquina: os quatro gráficos", st == 200 and set(peaks) == {"cpu", "mem", "swap", "disk"})
check("o pico de uma leitura só aparece no período longo", near(peaks["mem"], 0.99 * 8 * G))
check("menu: a máquina aberta fica marcada, e só ela", re.findall(r'<a class="nav-item" href="([^"]+)" aria-current="page"', html) == ["/maquina?id=vm"])
check("/maquina: só o que roda nela", re.findall(r'<tr data-conversa="([^"]+)"', html) == ["c-2", "c-1"])
check("período escolhido leva o id junto", '<input type="hidden" name="id" value="vm">' in html and "id=vm" in re.search(r'<nav class="janelas".*?</nav>', html, re.S).group(0))
st, html = get(app, "/maquina", "id=parada")
check("desligada: diz há quanto tempo e guarda o histórico", st == 200 and 'data-estado="off"' in html and re.search(r'Último dado há 4 h', html) is not None and 'data-leituras="1"' in html)
st, html = get(app, "/maquina", "id=calada")
check("sem dado nenhum: a página abre vazia", st == 200 and "Nenhum dado até agora" in html and html.count('data-pontos="0"') == 4)
check("máquina desconhecida = 404; sem id = 400", raw_get(app, "/maquina", "id=nada&full=1")[0] == 404 and raw_get(app, "/maquina")[0] == 400)
check("período inválido = 400", raw_get(app, "/maquinas", "hours=0")[0] == 400)
hist = M.history(db.st.con, "buraco", now - 2 * 3600 * SEC, now, TZ.UTC)
check("máquina desligada no meio: o traço tem corte", hist["charts"][0]["avg_path"].count("M") == 2)
st, body = raw_get(create_app(Broken(), TOKEN, config=cfg), "/maquinas", "full=1")
check("leitura que falha = 500, sem a causa", st == 500 and "segredo-da-falha" not in body)
last = AL.last_data(db.st.con, 0, now)
check("medida conta como dado da máquina no alerta de host sem dado", "nova" in last)
PY
rc=$?; check "o roteiro em Python terminou" test "$rc" = 0
[[ "$rc" == 0 ]] || tail -5 "$TMP/py.err"
check_py_lines "$TMP/py.out"
check_end
