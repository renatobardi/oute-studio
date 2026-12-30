#!/usr/bin/env bash
# Testes da issue de cada conversa e do gasto por issue (oute-studio#10): cada origem do número e a ordem entre elas, a etapa, a
# conversa retomada noutra sessão, a tabela só de acréscimo (repetir não muda nada; pista nova acrescenta), os lotes, a mudança de regra,
# a soma igual à do `usage.aggregate` nos dois modos de custo, e o `GET /v1/issues`. Sem Docker e sem rede.
# Uso: tests/agent-studio-issues.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
. "$ROOT/tests/lib/check.sh"
. "$ROOT/tests/lib/agent-studio.sh"
trap 'studio_stop; rm -rf "${TMP:?}"' EXIT
studio_init

PYTHONPATH="$ROOT/tests/lib:$ROOT/docker/agent-studio" "$STUDIO_PY" - "$TMP" "$ROOT" > "$TMP/py.out" 2>&1 <<'PY'
import math, sys
from datetime import datetime, timezone

from agent_studio import config as CF, issues as I, planos, tz as TZ, usage as U
from pycheck import check
from studio_db import StudioDB

tmp, root = sys.argv[1], sys.argv[2]
cfg = CF.load(f"{root}/config/agent-studio/config.toml")
SEC = 10**9
ts = lambda s: int(datetime.fromisoformat(s).replace(tzinfo=timezone.utc).timestamp()) * SEC
FROM, TO = ts("2026-11-01T00:00:00"), ts("2026-11-08T00:00:00")

# ---------------------------------------------------------------- a decisão
d = I.decide
got = lambda **sig: (lambda r: r and (r["number"], r["origin"], r["stage"], r["pr"]))(d(sig))
check("origem 1: oute.task.issue no resource", got(res={"oute.task.issue": "577"}) == (577, "conversa", "escrever", None))
check("origem 2: oute.task.issue na abertura", got(opened={"oute.task.issue": "578"}) == (578, "abertura", "escrever", None))
check("origem 3: número no começo do nome", got(res={"oute.task.slug": "579-ajusta"}) == (579, "nome", "escrever", None))
check("origem 3: o nome também vale pela abertura", got(opened={"oute.task.slug": "580-ajusta"}) == (580, "nome", "escrever", None))
check("origem 4: oute.swarm.issue da rodada", got(res={"oute.swarm.session": "kaizen"}, spawned=581) == (581, "rodada", "escrever", None))
check("origem 4: sem o evento, o número do nome da sessão da rodada", got(res={"oute.swarm.session": "582-x"}) == (582, "rodada", "escrever", None))
check("discordância: a do resource vence a da abertura, a do nome e a da rodada",
      got(res={"oute.task.issue": "1", "oute.task.slug": "3-x"}, opened={"oute.task.issue": "2"}, spawned=4) == (1, "conversa", "escrever", None))
check("discordância: sem o resource, a abertura vence o nome", got(res={"oute.task.slug": "3-x"}, opened={"oute.task.issue": "2"}, spawned=4)[:2] == (2, "abertura"))
check("discordância: o nome vence a rodada", got(res={"oute.task.slug": "3-x"}, spawned=4)[:2] == (3, "nome"))
check("valor que não é número não vale e não derruba", got(res={"oute.task.issue": "x'; DROP", "oute.task.slug": "7-a"})[:2] == (7, "nome")
      and I.number("007") is None and I.number(0) is None and I.number(True) is None and I.number("9" * 30) is None)
check("sem pista nenhuma: nada", d({}) is None and d({"res": {"oute.task.slug": "principal"}}) is None)
check("etapa: oute.phase=qa é auditar, e leva o PR", got(res={"oute.task.issue": "577", "oute.task.pr": "602", "oute.phase": "qa"}) == (577, "conversa", "auditar", 602))
check("etapa: sessão com PR é corrigir", got(res={"oute.task.issue": "577", "oute.task.pr": "602", "oute.phase": "build"})[2] == "corrigir")
check("pasta corrige-<repo>-<pr>: o número é de PR, nunca de issue", got(res={"oute.task.slug": "corrige-bardi__oute-draw-602"}) == (None, None, "corrigir", 602)
      and got(res={"oute.task.slug": "corrige-603"}) == (None, None, "corrigir", 603))
check("pasta audita-<repo>-<pr>: auditar", got(res={"oute.task.slug": "audita-bardi__oute-draw-602"}) == (None, None, "auditar", 602))
check("nome cortado pelo kit: o número do fim não vale", d({"res": {"oute.task.slug": ("corrige-" + "x" * 80)[:77] + "-60"}}) is None)

# ---------------------------------------------------------------- o banco
db = StudioDB(tmp, "a")
n = [0]


def call(conv, day, task=None, cost=0.5, repo="oute-draw", rnd=None, model="claude-sonnet-5", sub=None, agent="claude", **res):
    n[0] += 1
    db.span(ts(f"2026-11-0{day}T10:00:00") + n[0] * SEC, 1, model=model, conv=conv, task=task, repo=repo, rnd=rnd, sub=sub, agent=agent,
            input=1000, output=100, cost_usd=cost, res={f"oute.{k.replace('__', '.')}": v for k, v in res.items()})


def event(name, day, task=None, rnd=None, **attrs):
    db.log(ts(f"2026-11-0{day}T09:00:00"), name, {f"oute.{k.replace('__', '.')}": v for k, v in attrs.items()}, task=task, rnd=rnd)


call("escreve", 1, "t1", task__issue="577", task__slug="577-desenho")
call("audita", 2, "t2", cost=0.25, task__issue="577", task__pr="602", task__slug="audita-b__oute-draw-602", phase="qa")
call("corrige", 3, "t3", cost=0.125, model="claude-opus-5", task__issue="577", task__pr="602", task__slug="corrige-602")
event("oute.task.opened", 1, "t4", task__slug="589-colar", task__repo="oute-draw")
call("antiga", 1, "t4")
event("oute.swarm.session.spawned", 1, rnd="r1", swarm__session="kaizen-a", swarm__issue=590)
call("rodada", 1, "t5", rnd="r1", swarm__session="kaizen-a")
call("solta", 1)
call("retomada", 1, "t6", task__issue="591")
call("retomada", 2, "t7", task__issue="592")
call(None, 2, "t8", task__issue="593")
call("outro-repo", 2, "t9", repo="oute-kit", task__issue="577")
call("antiga", 6, "t4")                  # dia 6 em diante: a janela de um lote não pode perder a pista
db.span(ts("2026-11-02T11:00:00"), 1, name="ai_memory.llm_request", model="openai/gpt-oss-120b", agent="ai-memory", input=10, output=5, cost_usd=0.01)
call("sem-custo", 2, "t10", cost=None, task__issue="594")
st = db.flush()
SQL = "SELECT conversation, task, rule, repo, number, pr, origin, stage, name FROM conversation_issue ORDER BY ALL"
check("a primeira passada lê tudo", st.classify_issues() is True)
rows = st.con.execute(SQL).fetchall()
now = {(r[0], r[1]): r[3:] for r in rows}
check("escrita, auditoria e correção do mesmo PR caem na mesma issue", [now[k][1:5] for k in (("escreve", "t1"), ("audita", "t2"), ("corrige", "t3"))]
      == [(577, None, "conversa", "escrever"), (577, 602, "conversa", "auditar"), (577, 602, "conversa", "corrigir")])
check("abertura sem issue: o número do nome, deduzido", now[("antiga", "t4")] == ("oute-draw", 589, None, "nome", "escrever", "589-colar"))
check("rodada: o oute.swarm.issue do evento", now[("rodada", "t5")][1:4] == (590, None, "rodada"))
check("conversa retomada noutra sessão: cada parte com a sua issue", (now[("retomada", "t6")][1], now[("retomada", "t7")][1]) == (591, 592))
check("chamada com sessão e sem conversa também conta", now[("", "t8")][1] == 593)
check("conversa sem pista não ganha linha", not [k for k in now if k[0] == "solta"])

st.classify_issues(force=True); st.classify_issues(force=True)
check("rodar de novo não muda nada", st.con.execute(SQL).fetchall() == rows)
st.con.execute("DELETE FROM issue_progress")
I.BATCH, whole = 2, I.BATCH
st.classify_issues(force=True)
check("reler o histórico, em lotes de 2, dá o mesmo resultado e nenhuma linha a mais", st.con.execute(SQL).fetchall() == rows)
I.BATCH = whole


# ---------------------------------------------------------------- a soma
def usd(c):
    return sum(c[k] or 0 for k in ("real_usd", "listed_usd", "estimated_usd"))


for paid in (False, True):
    if paid:
        planos.append(st.con, "claude", "Max", 300.0, "2026-10-01")
    mode = "pago" if paid else "lista"
    r = st.issues(FROM, TO, cfg.prices, paid=paid)
    whole_ = U.rendered(U.aggregate(st.con, FROM, TO, cfg.prices, (), TZ.UTC, p95=False, paid=paid), ())
    parts = [*r["issues"], r["no_issue"]]
    check(f"{mode}: o total é o do usage.aggregate", math.isclose(usd(r["totals"]["cost"]), usd(whole_["cost"])) and r["totals"]["calls"] == whole_["calls"])
    check(f"{mode}: issues + sem issue (+ dia sem uso) somam o total", math.isclose(sum(usd(p["cost"]) for p in parts) + r.get("idle_usd", 0), usd(whole_["cost"]))
          and sum(p["calls"] for p in parts) == whole_["calls"])
    check(f"{mode}: em cada linha, etapas, modelos e dias somam a linha",
          all(math.isclose(sum(usd(x["cost"]) for x in p[cut]), usd(p["cost"]), abs_tol=1e-9) for p in parts for cut in ("by_stage", "by_model", "series")))
    check(f"{mode}: a cobertura por dia soma as chamadas", sum(c["calls"] for c in r["coverage"]) == whole_["calls"])
check("pago: a mensalidade entrou, com os dias sem uso à parte", r["idle_usd"] > 0 and usd(r["totals"]["cost"]) > r["idle_usd"])

r = st.issues(FROM, TO, cfg.prices)
by = {i["issue"]: i for i in r["issues"]}
a = by["oute-draw#577"]
check("577: as três etapas com o gasto de cada uma", {s["stage"]: usd(s["cost"]) for s in a["by_stage"]} == {"escrever": 0.5, "auditar": 0.25, "corrigir": 0.125})
check("577: nome de quem escreveu, PR, origem e último dia", (a["name"], a["prs"], a["source"], a["last_day"]) == ("577-desenho", [602], "medida", "2026-11-03"))
check("577: os dois modelos", {m["model"] for m in a["by_model"]} == {"claude-sonnet-5", "claude-opus-5"})
check("o mesmo número noutro repositório é outra issue", by["oute-kit#577"]["calls"] == 1 and a["calls"] == 3)
check("deduzida é dita", by["oute-draw#589"]["source"] == "deduzida")
check("a chamada sem custo informado entra calculada, não some", by["oute-draw#594"]["cost"]["listed_calls"] == 1 and usd(by["oute-draw#594"]["cost"]) > 0)
check("sem issue: a conversa solta e a chamada de serviço", r["no_issue"]["calls"] == 2 and r["no_issue"]["by_stage"][0]["stage"] is None)
check("filtro de repositório", [i["issue"] for i in st.issues(FROM, TO, cfg.prices, repo="oute-kit")["issues"]] == ["oute-kit#577"])
empty = st.issues(0, 1, cfg.prices)
check("janela sem fato: vazio, sem erro", empty["issues"] == [] and empty["no_issue"] is None and empty["totals"]["calls"] == 0)

# ---------------------------------------------------------------- pista que chega depois, regra nova, passada em curso
db.spans.clear(); db.logs.clear()
event("oute.task.opened", 7, "t9", task__issue="1", task__repo="oute-kit")
event("oute.swarm.session.spawned", 7, rnd="r2", swarm__session="kaizen-b", swarm__issue=700)
call("tardia", 7, "t20", rnd="r2", swarm__session="kaizen-b")
call("sem-abertura", 7, "t21")
db.flush(); st.classify_issues()
check("abertura tardia que discorda do resource não troca a issue", st.con.execute(f"SELECT number FROM {I._CURRENT} WHERE task = 't9'").fetchone()[0] == 577)
check("chamada nova é lida sem reler o resto", st.con.execute(f"SELECT number FROM {I._CURRENT} WHERE conversation = 'tardia'").fetchone()[0] == 700
      and len(st.read(I.pending)[0]) < 8)
db.spans.clear(); db.logs.clear()
db.log(ts("2026-11-07T09:00:00"), "oute.task.opened", {"oute.task.issue": "701"}, task="t21")
db.logs[-1]["received_unix_nano"] = ts("2026-11-07T23:00:00")
db.flush(); st.classify_issues()
check("abertura que chega depois da conversa acrescenta a issue dela", st.con.execute(f"SELECT number, origin FROM {I._CURRENT} WHERE task = 't21'").fetchone() == (701, "abertura"))

before = st.con.execute("SELECT count(*) FROM conversation_issue").fetchone()[0]
I.RULE, old = 2, I.decide
I.decide = lambda sig: {**(old(sig) or dict.fromkeys(I.FIELDS)), "number": None, "origin": None} if (old(sig) or {}).get("origin") == "nome" else old(sig)
st.classify_issues()
check("regra nova: relê o histórico, acrescenta só o que mudou e guarda a decisão de antes",
      st.con.execute("SELECT count(*) FROM conversation_issue").fetchone()[0] == before + 1
      and st.con.execute("SELECT rule, number FROM conversation_issue WHERE conversation = 'antiga' ORDER BY rule").fetchall() == [(1, 589), (2, None)]
      and "oute-draw#589" not in [i["issue"] for i in st.issues(FROM, TO, cfg.prices)["issues"]])
I.RULE, I.decide = 1, old

st._issue_lock.acquire()
r = st.issues(FROM, TO, cfg.prices)
check("com a rotina lendo o histórico, a consulta não espera e diz que está incompleta", r["complete"] is False and r["issues"])
st._issue_lock.release()
check("sem rotina em curso: completa", st.issues(FROM, TO, cfg.prices)["complete"] is True)
real = I.compute
def boom(con, keys):
    raise RuntimeError("falha no meio")
st.con.execute("DELETE FROM issue_progress"); I.compute = boom
try:
    st.classify_issues(force=True); fell = False
except RuntimeError:
    fell = True
I.compute = real
check("passada que falha não anda a marca e solta a vez", fell and I.mark(st.con) == 0 and st.classify_issues(force=True) and I.mark(st.con) > 0)
st.close()
print("FIM")
PY
grep -v '^ok   ' "$TMP/py.out" | grep -v '^FAIL\|^FIM' || true
check_py_lines <(grep -E '^(ok   |FAIL )' "$TMP/py.out")
check "o Python rodou até o fim" grep -qx FIM "$TMP/py.out"

# ---------------------------------------------------------------- a rota
READ_T="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
now="$(python3 -c 'import time; print(time.time_ns())')"
jq -n --arg t "$now" '{resourceSpans: [{resource: {attributes: ([["session.id", "c1"], ["oute.agent", "claude"], ["oute.task.id", "t1"], ["oute.task.repo", "oute-draw"],
  ["oute.task.issue", "577"]] | map({key: .[0], value: {stringValue: .[1]}}))}, scopeSpans: [{spans: [{traceId: ("a" * 32), spanId: ("b" * 16), name: "claude_code.llm_request",
  startTimeUnixNano: $t, endTimeUnixNano: $t, attributes: [{key: "model", value: {stringValue: "claude-sonnet-5"}}, {key: "input_tokens", value: {intValue: "1000"}},
  {key: "cost_usd", value: {doubleValue: 0.5}}]}]}]}]}' > "$TMP/span.json"
studio_start "$TMP/srv" AGENT_STUDIO_READ_TOKEN="$READ_T" AGENT_STUDIO_ISSUE_JOB=0 || die "o studio não subiu"
check "ingestão: 200" test "$(post traces "$TMP/span.json")" = 200
api() { curl -s -H "Authorization: Bearer $READ_T" "$STUDIO_URL/v1/issues$1"; }
api_code() { code -H "Authorization: Bearer $READ_T" "$STUDIO_URL/v1/issues$1"; }
api "" > "$TMP/r.json"
check "GET /v1/issues: a issue da chamada que acabou de chegar" jqe '.complete and .issues[0].issue == "oute-draw#577" and .issues[0].number == 577 and .issues[0].source == "medida" and .totals.calls == 1' "$TMP/r.json"
check "GET /v1/issues: janela, regra e fuso na resposta" jqe '.from and .to and .rule == 1 and .timezone' "$TMP/r.json"
check "custo=pago: 200" test "$(api_code '?hours=24&custo=pago')" = 200
check "custo inválido: 400" test "$(api_code '?custo=gratis')" = 400
check "janela inválida: 400" test "$(api_code '?hours=0')" = 400
check "fuso inválido: 400" test "$(api_code '?tz=x/../y')" = 400
check "sem credencial: 401" test "$(code "$STUDIO_URL/v1/issues")" = 401
check "a credencial de ingestão não lê: 401" test "$(code -H "Authorization: Bearer $STUDIO_TOKEN" "$STUDIO_URL/v1/issues")" = 401
studio_stop
studio_start "$TMP/srv2" AGENT_STUDIO_PHASE_INTERVAL_S=1 || die "o studio não subiu"
post traces "$TMP/span.json" >/dev/null; sleep 3; studio_stop
check "a rotina acha a issue sem ninguém abrir nada" test "$(studio_sql "$TMP/srv2/db.duckdb" 'SELECT number FROM conversation_issue' | jq .number)" = 577

check_end
