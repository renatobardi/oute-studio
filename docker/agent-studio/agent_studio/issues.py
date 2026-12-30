"""Issue de cada conversa e gasto por issue (oute-studio#10): `GET /v1/issues`.

A telemetria não traz "a issue": ela traz pistas, que mudaram com o tempo. Este módulo as lê, decide e guarda a decisão.

**Chave: conversa + sessão** (`session.id` + `oute.task.id`; o que falta vale vazio). A conversa retomada noutra worktree tem fatos em
duas sessões, às vezes de issues diferentes: cada parte fica com a sua.

**Origem do número**, a primeira que tiver decide:
1. `conversa`: `oute.task.issue` no resource das chamadas (oute-kit 1.11 em diante);
2. `abertura`: `oute.task.issue` no `oute.task.opened`/`reopened` da sessão;
3. `nome`: o número no começo do nome da sessão (`602-ajusta-x`), a regra que o `phase.py` já usa;
4. `rodada`: o `oute.swarm.issue` do evento que abriu a sessão na rodada, ou o número no começo do nome dela.
As duas primeiras são **medidas** (o kit disse); as outras, **deduzidas** (o número do nome pode ser de um PR). A pasta no
`file_path` das ferramentas ficou de fora: não há prova em dados reais de que ela acerte.

**Etapa:** `auditar` = `oute.phase=qa` no resource ou pasta `audita-…`; `corrigir` = a sessão tem PR (o kit só o anota na correção e
na auditoria) ou a pasta é `corrige-…`; `escrever` = o resto. A correção feita na mesma sessão que escreveu não se distingue: fica em
`escrever`. Conversa sem issue nem PR não tem etapa.

- **Guarda** em `conversation_issue`, **só de acréscimo**: linha nova quando a decisão muda; vale a de regra e hora mais novas. `RULE`
  é a versão da regra: mudou a regra, sobe o número, e o histórico é refeito em lotes na primeira passada.
- **O que lê:** só as chamadas ao modelo (é delas que sai custo), o resource delas e os eventos `oute.*`. Nenhum texto de conversa.
- **Custo:** o do `usage.aggregate`, sem regra nova; as chaves são `issue` (`<repo>#<número>`), `issue_source` e `stage`.
- **No SQL:** valores sempre em parâmetro; nomes e regras são constantes deste módulo.
"""
import json
import re

from . import retratos
from .cost import MODEL_CALL_PARAMS, MODEL_CALL_SQL

RULE = 1
STAGES = ("escrever", "corrigir", "auditar")
ORIGINS = ("conversa", "abertura", "nome", "rodada")
MEASURED, DEDUCED = "medida", "deduzida"
SOURCE = {"conversa": MEASURED, "abertura": MEASURED, "nome": DEDUCED, "rodada": DEDUCED}
BATCH = 500                    # chaves por lote
MARGIN_NS = 10 * 60 * 10**9    # folga da marca de progresso: a gravação termina depois da hora de chegada que ela leva
SLUG_MAX = 80                  # o kit corta o nome da sessão aqui: o número no fim de um nome cortado não vale

SCHEMA = (
    """CREATE TABLE IF NOT EXISTS conversation_issue (
        conversation VARCHAR NOT NULL, task VARCHAR NOT NULL, rule INTEGER NOT NULL, decided_unix_nano UBIGINT NOT NULL,
        repo VARCHAR, number INTEGER, pr INTEGER, origin VARCHAR, stage VARCHAR, name VARCHAR,
        PRIMARY KEY (conversation, task, rule, decided_unix_nano))""",
    # até que hora de chegada cada regra já leu; não é dado, é a posição da leitura
    "CREATE TABLE IF NOT EXISTS issue_progress (rule INTEGER PRIMARY KEY, received_unix_nano UBIGINT NOT NULL)",
)
FIELDS = ("repo", "number", "pr", "origin", "stage", "name")

_CURRENT = ("(SELECT * FROM conversation_issue QUALIFY row_number() OVER "
            "(PARTITION BY conversation, task ORDER BY rule DESC, decided_unix_nano DESC) = 1)")
ID_SQL = "COALESCE(ci.repo, '') || '#' || ci.number"
_SOURCE_SQL = "CASE " + " ".join(f"WHEN ci.origin = '{o}' THEN '{s}'" for o, s in SOURCE.items()) + " END"
# para o `usage`: `@TABLE@` = a tabela ou a subconsulta dos fatos
SCOPE = (f"(SELECT t.*, {ID_SQL} AS issue, CASE WHEN ci.number IS NOT NULL THEN {_SOURCE_SQL} END AS issue_source, ci.stage AS stage, ci.pr AS issue_pr "
         f"FROM @TABLE@ t LEFT JOIN {_CURRENT} ci ON ci.conversation = COALESCE(t.session_id, '') AND ci.task = COALESCE(t.oute_task_id, ''))")
KEYS = ("issue", "issue_source", "stage", "issue_pr")

_OPENED = ("oute.task.opened", "oute.task.reopened")
_SPAWNED = "oute.swarm.session.spawned"
_NUMBER = re.compile(r"[1-9][0-9]{0,8}\Z")
_LEADING = re.compile(r"([1-9][0-9]{0,8})-")
_FOLDER = re.compile(r"(audita|corrige)-(?:.*-)?([1-9][0-9]{0,8})\Z")


def create(con):
    for sql in SCHEMA:
        con.execute(sql)


# ---------------------------------------------------------------- a decisão (pura)
def number(value):
    """O número de issue ou de PR de um atributo (texto ou inteiro), ou `None`."""
    text = str(value) if isinstance(value, (int, str)) and not isinstance(value, bool) else ""
    return int(text) if _NUMBER.match(text) else None


def leading(name):
    """O número no começo do nome de uma sessão (`602-ajusta-x`), ou `None`."""
    m = _LEADING.match(name) if isinstance(name, str) else None
    return int(m[1]) if m else None


def decide(sig):
    """Os sinais de uma chave -> `{repo, number, pr, origin, stage, name}`, ou `None` se nada liga a conversa a issue, PR ou auditoria.
    `sig`: `res` (atributos do resource), `opened` (atributos da abertura), `spawned` (`oute.swarm.issue` da sessão na rodada), `repo`."""
    res, opened = sig.get("res") or {}, sig.get("opened") or {}
    slug = res.get("oute.task.slug") or opened.get("oute.task.slug")
    session = res.get("oute.swarm.session") or opened.get("oute.swarm.session")
    found = (("conversa", number(res.get("oute.task.issue"))), ("abertura", number(opened.get("oute.task.issue"))),
             ("nome", leading(slug)), ("rodada", number(sig.get("spawned")) or leading(session)))
    origin, num = next(((o, n) for o, n in found if n), (None, None))
    folder = _FOLDER.match(slug) if isinstance(slug, str) and len(slug) < SLUG_MAX else None
    pr = number(res.get("oute.task.pr")) or number(opened.get("oute.task.pr")) or (int(folder[2]) if folder else None)
    audit = res.get("oute.phase") == "qa" or bool(folder and folder[1] == "audita")
    if num is None and pr is None and not audit:
        return None
    return {"repo": sig.get("repo") or opened.get("oute.task.repo") or None, "number": num, "pr": pr, "origin": origin,
            "stage": "auditar" if audit else "corrigir" if pr else "escrever", "name": slug or session or None}


# ---------------------------------------------------------------- a leitura
def _rows(con, sql, params=()):
    return con.execute(sql, list(params)).fetchall()


def mark(con):
    """Até que hora de chegada a regra atual já leu (0 = nunca leu)."""
    row = con.execute("SELECT received_unix_nano FROM issue_progress WHERE rule = ?", [RULE]).fetchone()
    return int(row[0]) if row else 0


def pending(con):
    """`(chaves, marca nova)`: as chaves `(conversa, sessão, primeira hora, última hora)` com chamada nova, ou com abertura nova da sessão ou
    da rodada delas, em ordem de hora. Lê só colunas pequenas, nunca o JSON."""
    since = max(mark(con) - MARGIN_NS, 0)
    events = _rows(con, "SELECT oute_task_id, oute_swarm_round, received_unix_nano, event_name FROM logs WHERE received_unix_nano >= ? "
                        "AND event_name IN (?, ?, ?)", [since, *_OPENED, _SPAWNED])
    tasks = sorted({t for t, _, _, name in events if t and name != _SPAWNED})
    rounds = sorted({r for _, r, _, name in events if r and name == _SPAWNED})
    keys = _rows(con, "SELECT COALESCE(session_id, '') AS c, COALESCE(oute_task_id, '') AS k, min(time_unix_nano) AS first, max(time_unix_nano) "
                      f"FROM spans WHERE {MODEL_CALL_SQL} AND (session_id IS NOT NULL OR oute_task_id IS NOT NULL) GROUP BY c, k "
                      "HAVING max(received_unix_nano) >= ? OR list_contains(?::VARCHAR[], k) "
                      "OR bool_or(list_contains(?::VARCHAR[], oute_swarm_round)) ORDER BY first, c, k",
                 [*MODEL_CALL_PARAMS, since, tasks, rounds])
    last = con.execute("SELECT max(received_unix_nano) FROM spans").fetchone()[0] or 0
    return keys, max([since, mark(con), int(last), *(int(e[2]) for e in events)])


def _json(text):
    try:
        out = json.loads(text) if text else {}
    except ValueError:
        return {}
    return out if isinstance(out, dict) else {}


def _merge(into, attrs):
    """Fica o primeiro valor de cada atributo (as linhas vêm em ordem de hora)."""
    for k, v in attrs.items():
        if v not in (None, ""):
            into.setdefault(k, v)


def _opened(con):
    out = {}
    for task, rnd, attrs in _rows(con, "SELECT oute_task_id, oute_swarm_round, attributes FROM oute_events WHERE event_name IN (?, ?) "
                                       "AND oute_task_id IS NOT NULL ORDER BY time_unix_nano, dedupe_key", _OPENED):
        got = out.setdefault(task, {})
        _merge(got, _json(attrs))
        _merge(got, {"oute.swarm.round": rnd})
    return out


def _spawned(con):
    out = {}
    for rnd, attrs in _rows(con, "SELECT oute_swarm_round, attributes FROM oute_events WHERE event_name = ? AND oute_swarm_round IS NOT NULL "
                                 "ORDER BY time_unix_nano, dedupe_key", [_SPAWNED]):
        a = _json(attrs)
        if a.get("oute.swarm.session") and a.get("oute.swarm.issue"):
            out.setdefault((rnd, a["oute.swarm.session"]), a["oute.swarm.issue"])
    return out


def compute(con, keys):
    """Só leitura: `{(conversa, sessão): decisão ou None}` das `keys` do `pending`. A janela de hora do lote limita o que sai do disco."""
    if not keys:
        return {}
    rows = _rows(con, "SELECT q.c, q.k, s.oute_repo, s.oute_swarm_round, CAST(s.resource_attributes AS VARCHAR) AS res, min(s.time_unix_nano) AS first "
                      f"FROM (SELECT * FROM spans WHERE time_unix_nano BETWEEN ? AND ? AND {MODEL_CALL_SQL}) s "
                      "JOIN (SELECT unnest(?::VARCHAR[]) AS c, unnest(?::VARCHAR[]) AS k) q "
                      "ON q.c = COALESCE(s.session_id, '') AND q.k = COALESCE(s.oute_task_id, '') GROUP BY ALL ORDER BY first, res",
                 [min(k[2] for k in keys), max(k[3] for k in keys), *MODEL_CALL_PARAMS, [k[0] for k in keys], [k[1] for k in keys]])
    opened, spawned = _opened(con), _spawned(con)
    sigs = {(k[0], k[1]): {"res": {}, "repo": None, "round": None} for k in keys}
    for conv, task, repo, rnd, res, _ in rows:
        sig = sigs[(conv, task)]
        _merge(sig["res"], _json(res))
        sig["repo"], sig["round"] = sig["repo"] or repo, sig["round"] or rnd
    out = {}
    for (conv, task), sig in sigs.items():
        sig["opened"] = opened.get(task) or {}
        rnd = sig["round"] or sig["opened"].get("oute.swarm.round")
        session = sig["res"].get("oute.swarm.session") or sig["opened"].get("oute.swarm.session")
        sig["spawned"] = spawned.get((rnd, session))
        out[(conv, task)] = decide(sig)
    return out


_NONE = dict.fromkeys(FIELDS)


def save(con, result, now_ns):
    """Acrescenta as decisões que mudaram (na transação do chamador). -> quantas linhas entraram. Quem nunca teve issue e segue sem não
    ganha linha; quem tinha e deixou de ter ganha uma vazia."""
    if not result:
        return 0
    have = {(r[0], r[1]): (int(r[2]), dict(zip(FIELDS, r[3:]))) for r in _rows(
        con, f"SELECT conversation, task, decided_unix_nano, {', '.join(FIELDS)} FROM {_CURRENT} WHERE list_contains(?::VARCHAR[], conversation)",
        [sorted({c for c, _ in result})])}
    n = 0
    for (conv, task), new in result.items():
        at, old = have.get((conv, task), (0, _NONE))
        new = new or _NONE
        if new == old:
            continue
        con.execute(f"INSERT INTO conversation_issue (conversation, task, rule, decided_unix_nano, {', '.join(FIELDS)}) "
                    f"VALUES ({', '.join('?' * (4 + len(FIELDS)))})", [conv, task, RULE, max(now_ns, at + 1), *(new[f] for f in FIELDS)])
        n += 1
    return n


def advance(con, received_ns):
    con.execute("INSERT OR REPLACE INTO issue_progress VALUES (?, ?)", [RULE, received_ns])


# ---------------------------------------------------------------- GET /v1/issues
def split_id(issue):
    """`<repo>#<número>` -> (repositório ou None, número)."""
    repo, _, num = issue.rpartition("#")
    return repo or None, int(num)


def catalog(con):
    """`{issue: {"name", "prs"}}` do que as decisões guardam: o nome da sessão que a escreveu (sem ela, o da primeira) e os PRs."""
    out = {}
    for issue, name, prs in _rows(
            con, f"SELECT {ID_SQL} AS issue, COALESCE(arg_min(name, decided_unix_nano) FILTER (WHERE stage = 'escrever'), "
                 "arg_min(name, decided_unix_nano)), list_sort(list(DISTINCT pr) FILTER (WHERE pr IS NOT NULL)) "
                 f"FROM {_CURRENT} ci WHERE number IS NOT NULL GROUP BY issue"):
        out[issue] = {"name": name, "prs": prs or []}
    return out


_FINE = ("issue", "issue_source", "stage", "model", "day")
_SCREEN = (*_FINE, "conversation", "issue_pr", "repo")


def fine(con, from_ns, to_ns, prices, tz, repo=None, paid=False):
    """O gasto da janela no corte mais fino, para a página Issues (`issues_tela.py`): `{"fine": [...], "known": catalog, "issues", "prs"}` (os dois últimos, do `retratos.read`). A soma é a do
    `usage.aggregate`; no custo pago, a mensalidade de dia sem uso vem com `issue` = `rateio.NO_USE`."""
    from . import usage   # como no `report`
    out = []
    for k, a in usage._sorted(usage.aggregate(con, from_ns, to_ns, prices, _SCREEN, tz, p95=False, repo=repo, paid=paid)):
        if not a["calls"] and a["real_usd"] is None:
            continue   # só log de erro: não é gasto
        out.append({**dict(zip(("issue", "source", "stage", "model", "day", "conversation", "pr", "repo"), k)), "calls": a["calls"], "unpriced": a["unpriced_calls"],
                    "estimated": a["estimated_usd"] is not None, "usd": sum(a[c] or 0 for c in ("real_usd", "listed_usd", "estimated_usd"))})
    return {"fine": out, "known": catalog(con), "audited_since": audited_since(con, tz), "about": about(con, out, from_ns, to_ns), **retratos.read(con)}


def audited_since(con, tz):
    """O dia da primeira auditoria registrada no banco, ou `None`. Antes dele, "nenhuma auditoria" é falta de registro."""
    from .usage import local_expr
    row = con.execute(f"SELECT CAST({local_expr(tz)} AS DATE) FROM spans WHERE time_unix_nano = (SELECT min(s.time_unix_nano) FROM spans s JOIN "
                      f"(SELECT DISTINCT conversation, task FROM {_CURRENT} WHERE stage = 'auditar') a ON a.conversation = COALESCE(s.session_id, '') "
                      "AND a.task = COALESCE(s.oute_task_id, '')) LIMIT 1").fetchone()
    return row[0] if row else None


ABOUT = 40   # de quantas conversas sem issue se busca o que eram: sobra para a lista da página com qualquer filtro


def about(con, fine_, from_ns, to_ns):
    """`{conversa: {repo, slug, phase, host, first}}` das conversas sem issue que mais gastaram: nome da sessão e fase, nunca texto da conversa."""
    usd = {}
    for f in fine_:
        if f["issue"] is None and f["conversation"]:
            usd[f["conversation"]] = usd.get(f["conversation"], 0) + f["usd"]
    top = sorted(usd, key=lambda c: (-usd[c], c))[:ABOUT]
    if not top:
        return {}
    slug = "json_extract_string(s.resource_attributes, '$.\"oute.task.slug\"')"
    return {r[0]: dict(zip(("repo", "slug", "phase", "host", "first"), r[1:])) for r in _rows(
        con, f"SELECT s.session_id, arg_min(s.oute_repo, s.time_unix_nano), arg_min({slug}, s.time_unix_nano), any_value(p.phase), "
             "arg_min(s.host_name, s.time_unix_nano), min(s.time_unix_nano) FROM (SELECT session_id, oute_repo, host_name, resource_attributes, time_unix_nano "
             f"FROM spans WHERE time_unix_nano >= ? AND time_unix_nano < ? AND {MODEL_CALL_SQL} AND list_contains(?::VARCHAR[], session_id)) s "
             "LEFT JOIN conversation_phase p ON p.conversation = s.session_id GROUP BY s.session_id", [from_ns, to_ns, *MODEL_CALL_PARAMS, top])}


def _by(usage, fine, keys):
    """`{issue: [linha renderizada por keys]}` do corte `issue` + `keys`."""
    out = {}
    for k, a in usage._sorted(usage.regroup(fine, _FINE, ("issue", *keys))):
        out.setdefault(k[0], []).append(usage.render(k[1:], a, keys))
    return out


def report(con, from_ns, to_ns, prices, tz, repo=None, paid=False):
    """O gasto por issue na janela: `totals`, `coverage` (por dia: medida, deduzida, sem issue), `issues` e `no_issue`. As issues, o `no_issue`
    e o `idle` (mensalidade de dia sem uso, só no custo pago) somam o `totals`, que é o do `usage.aggregate`."""
    from . import rateio, usage   # aqui dentro: o `usage` usa o SCOPE deste módulo, e o import circular não fecha no topo
    fine = usage.aggregate(con, from_ns, to_ns, prices, _FINE, tz, p95=False, repo=repo, paid=paid)
    total = usage.rendered(usage.regroup(fine, _FINE, ()), ())
    idle = sum(a["real_usd"] or 0 for k, a in fine.items() if k[0] == rateio.NO_USE)
    fine = {k: a for k, a in fine.items() if k[0] != rateio.NO_USE}
    stages, models, days = _by(usage, fine, ("stage",)), _by(usage, fine, ("model",)), _by(usage, fine, ("day", "stage"))
    sources = {}
    for (issue, source), _ in usage.regroup(fine, _FINE, ("issue", "issue_source")).items():
        sources.setdefault(issue, set()).add(source)
    known = catalog(con)

    def one(key, a):
        return {**usage.render((), a, ()), "by_stage": stages[key], "by_model": models[key], "series": days[key]}

    issues, none = [], None
    for (key,), a in usage._sorted(usage.regroup(fine, _FINE, ("issue",))):
        if key is None:
            none = one(None, a)
            continue
        name, num = split_id(key)
        got = sources[key]
        issues.append({"issue": key, "repo": name, "number": num, **known.get(key, {"name": None, "prs": []}),
                       "source": MEASURED if got == {MEASURED} else DEDUCED if got == {DEDUCED} else "mista",
                       "last_day": days[key][-1]["day"], **one(key, a)})
    cover = [usage.render(k, a, ("day", "issue_source")) for k, a in usage._sorted(usage.regroup(fine, _FINE, ("day", "issue_source")))]
    out = {"timezone": tz.key, "rule": RULE, "totals": total, "coverage": cover, "issues": issues, "no_issue": none}
    if paid:
        out["idle_usd"] = idle
    return out
