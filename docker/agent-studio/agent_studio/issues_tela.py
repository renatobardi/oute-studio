"""Página Issues (oute-studio#11): os números, os três gráficos e a tabela, tirados do gasto fino do `issues.fine`. Só soma, filtro e proporção:
a regra de custo é do `usage.aggregate` e a de qual issue é cada conversa, do `issues.py`.

Os filtros valem para tudo o que a página mostra, por isso números, gráficos e tabela dão sempre a mesma soma:
- `etapa` e `modelo` escolhem **chamadas**; `origem`, `voltas` (mínimo de auditorias) e `busca` escolhem **issues**, e com um destes o que não
  tem issue sai da conta;
- a visão pronta é só um endereço com filtros e ordem (`VIEWS`).

Sem filtro, o total é o da página Uso: issues, conversas sem issue e, no custo pago, a mensalidade dos dias sem uso.
**Auditorias** = conversas de auditoria da issue na janela (o kit abre uma por volta; a que caiu e recomeçou conta de novo). Não muda com `etapa`
nem com `modelo`.

**Com o retrato do GitHub** (`retratos.py`, oute-studio#12) entram o título, o estado e o épico:
- **Por épico** (`visao=epico`, a de abertura quando há épico): cada épico com tudo o que está abaixo, também o que não gastou nada. O total dele é a
  soma do que aparece mais o dele próprio. Com filtro, a linha diz quantas das issues entraram.
- **PR que fecha várias issues:** o que é dele (correção e auditoria) se divide por igual entre elas; a escrita, só com as que não têm sessão de
  escrita própria. A conversa que só sabia o PR ganha a issue por aqui, como deduzida. Nenhuma chamada conta duas vezes.
"""
import datetime as dt
import math
import re

from . import issues as issues_mod, rateio, retratos
from .tabela import Col, Table, _sort

STAGES = issues_mod.STAGES
LABELS = {"escrever": "Escrever", "corrigir": "Corrigir", "auditar": "Auditar", "resto": "Sem issue"}
SOURCES = (issues_mod.MEASURED, issues_mod.DEDUCED)
ROUNDS = ("1", "2", "4", "7")
SEARCH_MAX = 100
TOP, LOOSE = 8, 10
BANDS = ((0, 0, "nenhuma"), (1, 1, "1"), (2, 3, "2 e 3"), (4, 6, "4 a 6"), (7, None, "7 ou mais"))
PARAMS = ("etapa", "modelo", "estado", "origem", "voltas", "busca", "epico")
STATES = ("aberta", "fechada")
VIEW_MODES = ("epico", "lista")
FOUND = 10              # quantas issues sem gasto a busca mostra
NO_EPIC = "nenhum"      # `epico=nenhum`: só as issues que não estão em épico
_EPIC = re.compile(r"[A-Za-z0-9_.-]{1,100}#[1-9][0-9]{0,8}\Z")

TABLE = Table([Col("issue", "text", lambda r: (r["repo"] or "", r["number"])), Col("estado", "text", lambda r: r["state"]),
               *[Col(s, "num", lambda r, s=s: r["stages"].get(s)) for s in STAGES],
               Col("auditorias", "num", lambda r: r["audits"]), Col("total", "num", lambda r: r["usd"] or None), Col("ultimo", "time", lambda r: r["last_day"])],
              default=("total", "desc"))
# visões prontas: (nome, o que ela muda na URL). As segundas, só com o retrato do GitHub
VIEWS = (("Mais caras", {}), ("Muitas voltas", {"voltas": "4", "ord": "auditorias", "dir": "desc"}), ("Número deduzido", {"origem": issues_mod.DEDUCED}))
VIEWS_GITHUB = (("Por épico", {"visao": "epico"}), *((n, {"visao": "lista", **c}) for n, c in VIEWS[:2]),
                ("Abertas com gasto", {"visao": "lista", "estado": "aberta"}), (VIEWS[2][0], {"visao": "lista", **VIEWS[2][1]}))


def parse(q):
    """Os filtros da URL, ou `ValueError` (400) para o que está fora da lista."""
    f = {k: q.get(k, "").strip() for k in (*PARAMS, "visao")}
    if f["etapa"] and f["etapa"] not in STAGES:
        raise ValueError("etapa inválida: use escrever, corrigir ou auditar")
    if f["origem"] and f["origem"] not in SOURCES:
        raise ValueError("origem inválida: use medida ou deduzida")
    if f["estado"] and f["estado"] not in STATES:
        raise ValueError("estado inválido: use aberta ou fechada")
    if f["visao"] and f["visao"] not in VIEW_MODES:
        raise ValueError("visão inválida: use epico ou lista")
    if f["epico"] and f["epico"] != NO_EPIC and not _EPIC.match(f["epico"]):
        raise ValueError("épico fora do formato repositório#número")
    if f["voltas"] and f["voltas"] not in ROUNDS:
        raise ValueError("número de auditorias inválido")
    if len(f["busca"]) > SEARCH_MAX or len(f["modelo"]) > 200:
        raise ValueError("busca ou modelo longo demais")
    return f


def title(name):
    """O nome da sessão que escreveu (`602-ajusta-raia`) como título provisório (`ajusta raia`); a pasta de correção ou de auditoria não serve."""
    if not name or re.match(r"(corrige|audita)-", name):
        return None
    return re.sub(r"^[0-9]+-", "", name).replace("-", " ").strip() or None


def _matches(row, text):
    text = text.lower()
    if num := re.fullmatch(r"#?([0-9]+)", text):
        return int(num[1]) == row["number"] or int(num[1]) in row["prs"]
    return text in f"{row['title'] or ''} {row['name'] or ''} {row['issue']} {' '.join(row['labels'])}".lower()


def _source(got):
    return issues_mod.DEDUCED if issues_mod.DEDUCED in got else issues_mod.MEASURED


def _by_pr(fine, prs, known):
    """Os fatos com o que o retrato dos PRs sabe: a issue da conversa que só tinha o PR, e a divisão do PR que fecha várias."""
    closing = {}
    for (repo, num), p in prs.items():
        if p["state"] != "closed" and len(p["closes"]) > 1:
            for n in p["closes"]:
                closing.setdefault(f"{repo}#{n}", []).append((num, [f"{repo}#{m}" for m in p["closes"]]))
    out = []
    for f in fine:
        issue, targets, num = f["issue"], [f["issue"]], f["pr"]
        p = prs.get((f["repo"], num)) if num and issue != rateio.NO_USE else None
        if p and p["state"] != "closed":
            ids = [f"{f['repo']}#{n}" for n in p["closes"] or (p["refs"] if len(p["refs"]) == 1 else ())]
            if ids and (issue is None or issue in ids):
                targets = ids if issue is None or f["stage"] != "escrever" else [issue, *(i for i in ids if i != issue and i not in known)]
        elif issue and f["stage"] == "escrever" and len(closing.get(issue, ())) == 1:
            num, ids = closing[issue][0]
            targets = [issue, *(i for i in ids if i != issue and i not in known)]
        if targets == [issue]:
            out.append(f)
            continue
        for k, target in enumerate(targets):   # as contagens vão inteiras para a primeira: só o dólar se divide
            out.append({**f, "issue": target, "source": f["source"] or issues_mod.DEDUCED, "usd": f["usd"] / len(targets), "shared": num if len(targets) > 1 else None,
                        **({} if k == 0 else {"calls": 0, "unpriced": 0})})
    return out


def _blank(key, node, info=None):
    """A linha de uma issue sem gasto. `node` = o retrato dela, ou `None`."""
    repo, number = issues_mod.split_id(key)
    info = info or {"name": None, "prs": []}
    return {"issue": key, "repo": repo, "number": number, **info, "title": (node and node["title"]) or title(info["name"]), "github": node and node["github"],
            "state": node and node["state"], "labels": node["labels"] if node else [], "audits": 0, "source": None, "shared": [], "stages": {}, "usd": 0, "last_day": None,
            "unpriced": 0}


def _rows(fine, known, nodes, prs, since=None):
    """Uma linha por issue com gasto, com os fatos dela."""
    of_issue = {}
    for (repo, num), p in prs.items():
        for n in p["closes"]:
            of_issue.setdefault(f"{repo}#{n}", set()).add(num)
    out = {}
    for f in fine:
        if f["issue"] is None or f["issue"] == rateio.NO_USE:
            continue
        r = out.get(f["issue"])
        if r is None:
            r = out[f["issue"]] = {**_blank(f["issue"], nodes.get(f["issue"]), known.get(f["issue"])), "facts": [], "audited": set(), "sources": set(), "split": set()}
            r["prs"] = sorted({*r["prs"], *of_issue.get(f["issue"], ())})
        r["facts"].append(f)
        r["sources"].add(f["source"])
        if f.get("shared"):
            r["split"].add(f["shared"])
        if f["stage"] == "auditar":
            r["audited"].add(f["conversation"])
    for r in out.values():
        if not r["audited"] and (since is None or max(f["day"] for f in r["facts"]) < since):
            r["audited"] = None   # o gasto todo é de antes da primeira auditoria registrada: não se sabe
        r["audits"], r["source"], r["shared"] = (lambda a: a if a is None else len(a))(r.pop("audited")), _source(r.pop("sources")), sorted(r.pop("split"))
    return list(out.values())


def _stages(facts):
    out = {}
    for f in facts:
        out[f["stage"]] = out.get(f["stage"], 0) + f["usd"]
    return out


def _split(stages, top):
    """As etapas na ordem fixa como fatias da barra: `[{key, usd, x, w}]`, de 0 a 1 sobre `top`."""
    out, x = [], 0.0
    for key in (*STAGES, "resto"):
        usd = stages.get(key) or 0
        if usd > 0 and top:
            out.append({"key": key, "usd": usd, "x": x, "w": usd / top})
            x += usd / top
    return out


def _days(facts, rest, tick_max=8):
    """Um item por dia, do primeiro ao último com gasto (o dia vazio entra)."""
    acc = {}
    for f in facts:
        acc.setdefault(f["day"], []).append((f["stage"], f["usd"]))
    for f in rest:
        acc.setdefault(f["day"], []).append(("resto", f["usd"]))
    if not acc:
        return {"points": [], "max": 0}
    first, last = min(acc), max(acc)
    keys = [first + dt.timedelta(days=i) for i in range((last - first).days + 1)]
    sums = []
    for k in keys:
        s = {}
        for stage, usd in acc.get(k, ()):
            s[stage] = s.get(stage, 0) + usd
        sums.append(s)
    top, each = max(sum(s.values()) for s in sums), max(1, math.ceil(len(keys) / tick_max))
    return {"max": top, "points": [{"day": k.isoformat(), "label": f"{k:%d/%m}", "tick": f"{k:%d/%m}" if i % each == 0 else "", "usd": sum(s.values()),
                                    "parts": _split(s, top)} for i, (k, s) in enumerate(zip(keys, sums))]}


def _bars(rows):
    top = max((r["usd"] for r in rows), default=0)
    return [{**r, "parts": _split(r["stages"], top)} for r in rows]


def _bands(rows):
    out = []
    for low, high, label in ((None, None, "sem registro"), *BANDS):
        got = [r for r in rows if (r["audits"] is None if low is None else r["audits"] is not None and r["audits"] >= low and (high is None or r["audits"] <= high))]
        if got:
            stages = {s: sum(r["stages"].get(s) or 0 for r in got) / len(got) for s in STAGES}
            out.append({"label": label, "issues": len(got), "stages": stages, "usd": sum(stages.values())})
    return _bars(out)


def _loose(rest, about):
    """As conversas sem issue que mais gastaram (a chamada de serviço não tem conversa)."""
    acc = {}
    for f in rest:
        if f["conversation"]:
            acc[f["conversation"]] = acc.get(f["conversation"], 0) + f["usd"]
    top = sorted(((c, v) for c, v in acc.items() if v > 0), key=lambda r: (-r[1], r[0]))[:LOOSE]
    return [{"conversation": c, "usd": v, "work": _work(rest, c, about.get(c) or {}), **(about.get(c) or {"repo": None, "phase": None, "host": None, "first": None})}
            for c, v in top]


def _work(rest, conv, a):
    """Que trabalho foi a conversa sem issue, pelo que a telemetria diz dela."""
    pr = next((f["pr"] for f in rest if f["conversation"] == conv and f["pr"]), None)
    audit = any(f["stage"] == "auditar" for f in rest if f["conversation"] == conv)
    if pr:
        return f"{'Auditoria' if audit else 'Correção'} do PR {pr}, sem issue ligada"
    if a.get("slug") == "condutor":
        return "Condução de rodada"
    if a.get("slug"):
        return "Sessão " + a["slug"].replace("-", " ")
    return "Auditoria sem PR" if audit else "Conversa avulsa"


def _below(key, down):
    """A issue e tudo o que está abaixo dela."""
    out, todo = [], [key]
    while todo:
        k = todo.pop()
        out.append(k)
        todo += down.get(k, ())
    return out


def _epics(rows, f, repo, nodes, up, down):
    """Os épicos de cima, cada um com `parts` (as linhas de baixo, na mesma forma) e `own` (o gasto dele próprio). O total é a soma do que está à vista."""
    spent = {r["issue"]: r for r in rows}
    free = not (f["etapa"] or f["modelo"] or f["origem"] or f["voltas"])   # só estes exigem gasto

    def shown(key):
        node = nodes[key]
        return free and (not repo or issues_mod.split_id(key)[0] == repo) and (not f["estado"] or node["state"] == f["estado"]) \
            and (not f["busca"] or _matches(_blank(key, node), f["busca"]))

    def make(key):
        own, parts = spent.get(key), [p for p in map(make, down.get(key, ())) if p]
        if not own and not parts and not shown(key):
            return None
        row = own or _blank(key, nodes[key])
        if key not in down:
            return {**row, "parts": None}
        all_ = [*parts, *([row] if own else [])]
        stages = {s: sum(p["stages"].get(s) or 0 for p in all_) for s in STAGES if any(s in p["stages"] for p in all_)}
        under = _below(key, down)[1:]
        return {**row, "parts": parts, "own": own, "stages": stages, "usd": sum(p["usd"] for p in all_), "audits": sum(p["audits"] or 0 for p in all_),
                "last_day": max((p["last_day"] for p in all_ if p["last_day"]), default=None), "unpriced": sum(p["unpriced"] for p in all_),
                "below": len(under), "closed": sum(nodes[k]["state"] == "fechada" for k in under), "seen": sum((p.get("seen") or 0) + 1 for p in parts)}

    tops = [f["epico"]] if f["epico"] in down else [k for k in down if k not in up] if not f["epico"] else []
    got = [e for e in map(make, tops) if e]
    # sem filtro, o épico fechado em que nada se gastou no período fica de fora
    done = lambda e: e["state"] == "fechada" or (e["state"] is None and e["closed"] == e["below"])   # noqa: E731
    return [e for e in got if e["usd"] or not done(e) or f["epico"] or f["estado"] or f["busca"]]


def sort_parts(epics, state):
    """As partes na mesma ordem da tabela, em todos os níveis."""
    for e in epics:
        if e["parts"]:
            e["parts"] = sort_parts(_sort(e["parts"], TABLE.cols[state.order], state.direction), state)
    return epics


def build(data, f, repo=""):
    """Tudo o que a página mostra com os filtros `f` (do `parse`). `data` = `store.issues_fine`; `repo` = o da URL."""
    fine = _by_pr(data["fine"], data["prs"], data["known"])
    nodes, up, down = retratos.tree(data["issues"])
    mode = f["visao"] or ("epico" if down else "lista")
    inside = set(_below(f["epico"], down)) if f["epico"] and f["epico"] != NO_EPIC else None
    models = sorted({x["model"] for x in fine if x["model"] and x["model"] != rateio.NO_USE} | ({f["modelo"]} if f["modelo"] else set()))
    keep = lambda x: (not f["etapa"] or x["stage"] == f["etapa"]) and (not f["modelo"] or x["model"] == f["modelo"])   # noqa: E731
    rows = []
    for r in _rows(fine, data["known"], nodes, data["prs"], data["audited_since"]):
        facts = [x for x in r["facts"] if keep(x)]
        if not facts or (f["origem"] and r["source"] != f["origem"]) or (f["voltas"] and (r["audits"] or 0) < int(f["voltas"])) or (f["busca"] and not _matches(r, f["busca"])) \
                or (f["estado"] and r["state"] != f["estado"]) or (inside is not None and r["issue"] not in inside) \
                or (f["epico"] == NO_EPIC and (r["issue"] in up or r["issue"] in down)):
            continue
        stages = _stages(facts)
        rows.append({**r, "facts": facts, "stages": stages, "usd": sum(stages.values()), "last_day": max(x["day"] for x in facts).isoformat(),
                     "unpriced": sum(x["unpriced"] for x in facts)})
    by_issue = bool(f["origem"] or f["voltas"] or f["busca"] or f["estado"] or f["epico"])
    rest = [] if by_issue else [x for x in fine if x["issue"] is None and keep(x)]
    idle = [] if by_issue or f["etapa"] or f["modelo"] else [x for x in fine if x["issue"] == rateio.NO_USE]
    facts = [x for r in rows for x in r["facts"]]
    spent = {s: sum(r["stages"].get(s) or 0 for r in rows) for s in STAGES}
    issues_usd, rest_usd, idle_usd = sum(r["usd"] for r in rows), sum(x["usd"] for x in rest), sum(x["usd"] for x in idle)
    total = issues_usd + rest_usd + idle_usd
    everything = [*facts, *rest, *idle]
    ranked = sorted(rows, key=lambda r: (-r["usd"], r["issue"]))
    for r in rows:
        r.pop("facts")
    closed = [r["usd"] for r in rows if r["state"] == "fechada"]
    epics = _epics(rows, f, repo, nodes, up, down) if mode == "epico" else []
    under = _below(f["epico"], down)[1:] if inside is not None and f["epico"] in nodes else []
    empty = not rows and not rest and not idle
    # busca sem gasto no período: a issue pode existir no GitHub e só não ter gastado
    found = [_blank(k, n) for k, n in sorted(data["issues"].items()) if _matches(_blank(k, n), f["busca"]) and (not repo or issues_mod.split_id(k)[0] == repo)
             and (not f["estado"] or n["state"] == f["estado"])] if empty and f["busca"] and not epics else []
    return {"empty": empty, "found": found[:FOUND], "found_n": len(found), "rows": rows, "models": models, "by_issue": by_issue, "any": bool(fine), "stages": spent, "issues_usd": issues_usd, "total": total,
            "rest": {"usd": rest_usd, "calls": sum(x["calls"] for x in rest), "idle_usd": idle_usd, "loose": _loose(rest, data["about"])},
            "mean": issues_usd / len(rows) if rows else None, "review_share": (spent["corrigir"] + spent["auditar"]) / issues_usd if issues_usd else None,
            "rest_share": rest_usd / total if total and not by_issue else None, "deduced": sum(r["source"] == issues_mod.DEDUCED for r in rows),
            "unpriced": sum(x["unpriced"] for x in everything), "estimated": any(x["estimated"] for x in everything),
            "days": _days(facts, [*rest, *idle]), "top": _bars(ranked[:TOP]), "bands": _bands(rows),
            "github": bool(nodes), "since": data["audited_since"], "unrecorded": sum(r["audits"] is None for r in rows), "mode": mode, "epics": epics, "no_epic": [r for r in ranked if r["issue"] not in up and r["issue"] not in down],
            "closed": {"n": len(closed), "mean": sum(closed) / len(closed) if closed else None},
            "epic": {**_blank(f["epico"], nodes[f["epico"]]), "below": len(under), "closed": sum(nodes[k]["state"] == "fechada" for k in under)}
            if inside is not None and f["epico"] in nodes else None}


def views(pairs, q, github=False, mode="lista"):
    """As visões prontas como links: `[(nome, query, atual?)]`. Mudam os filtros de issue e a ordem; a janela, o repositório, o custo, a etapa e o
    modelo ficam."""
    own = ("origem", "voltas", "busca", "estado", "epico", "visao", "ord", "dir", "pag")
    base = [(k, v) for k, v in pairs if k not in own]
    now = {k: q.get(k) for k in own if q.get(k) and k != "pag"}
    if github:
        now["visao"] = mode
    return [(name, [*base, *change.items()], now == change) for name, change in (VIEWS_GITHUB if github else VIEWS)]
