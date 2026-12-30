"""Página Issues (oute-studio#11): os números, os três gráficos e a tabela, tirados do gasto fino do `issues.fine`. Só soma, filtro e proporção:
a regra de custo é do `usage.aggregate` e a de qual issue é cada conversa, do `issues.py`.

Os filtros valem para tudo o que a página mostra, por isso números, gráficos e tabela dão sempre a mesma soma:
- `etapa` e `modelo` escolhem **chamadas**; `origem`, `voltas` (mínimo de auditorias) e `busca` escolhem **issues**, e com um destes o que não
  tem issue sai da conta;
- a visão pronta é só um endereço com filtros e ordem (`VIEWS`).

Sem filtro, o total é o da página Uso: issues, conversas sem issue e, no custo pago, a mensalidade dos dias sem uso.
**Auditorias** = conversas de auditoria da issue na janela (o kit abre uma por volta; a que caiu e recomeçou conta de novo). Não muda com `etapa`
nem com `modelo`.
"""
import datetime as dt
import math
import re

from . import issues as issues_mod, rateio
from .tabela import Col, Table

STAGES = issues_mod.STAGES
LABELS = {"escrever": "Escrever", "corrigir": "Corrigir", "auditar": "Auditar", "resto": "Sem issue"}
SOURCES = (issues_mod.MEASURED, issues_mod.DEDUCED)
ROUNDS = ("1", "2", "4", "7")
SEARCH_MAX = 100
TOP, LOOSE = 8, 10
BANDS = ((0, 0, "nenhuma"), (1, 1, "1"), (2, 3, "2 e 3"), (4, 6, "4 a 6"), (7, None, "7 ou mais"))
PARAMS = ("etapa", "modelo", "origem", "voltas", "busca")

TABLE = Table([Col("issue", "text", lambda r: (r["repo"] or "", r["number"])),
               *[Col(s, "num", lambda r, s=s: r["stages"].get(s)) for s in STAGES],
               Col("auditorias", "num", lambda r: r["audits"]), Col("total", "num", lambda r: r["usd"]), Col("ultimo", "time", lambda r: r["last_day"])],
              default=("total", "desc"))
# visões prontas: (nome, o que ela muda na URL)
VIEWS = (("Mais caras", {}), ("Muitas voltas", {"voltas": "4", "ord": "auditorias", "dir": "desc"}), ("Número deduzido", {"origem": issues_mod.DEDUCED}))


def parse(q):
    """Os filtros da URL, ou `ValueError` (400) para o que está fora da lista."""
    f = {k: q.get(k, "").strip() for k in PARAMS}
    if f["etapa"] and f["etapa"] not in STAGES:
        raise ValueError("etapa inválida: use escrever, corrigir ou auditar")
    if f["origem"] and f["origem"] not in SOURCES:
        raise ValueError("origem inválida: use medida ou deduzida")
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
    return text in f"{row['title'] or ''} {row['name'] or ''} {row['issue']}".lower()


def _source(got):
    return issues_mod.DEDUCED if issues_mod.DEDUCED in got else issues_mod.MEASURED


def _rows(fine, known):
    """Uma linha por issue, com os fatos dela."""
    out = {}
    for f in fine:
        if f["issue"] is None or f["issue"] == rateio.NO_USE:
            continue
        r = out.get(f["issue"])
        if r is None:
            repo, number = issues_mod.split_id(f["issue"])
            info = known.get(f["issue"], {"name": None, "prs": []})
            r = out[f["issue"]] = {"issue": f["issue"], "repo": repo, "number": number, **info, "title": title(info["name"]), "facts": [],
                                   "audited": set(), "sources": set()}
        r["facts"].append(f)
        r["sources"].add(f["source"])
        if f["stage"] == "auditar":
            r["audited"].add(f["conversation"])
    for r in out.values():
        r["audits"], r["source"] = len(r.pop("audited")), _source(r.pop("sources"))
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
    for low, high, label in BANDS:
        got = [r for r in rows if r["audits"] >= low and (high is None or r["audits"] <= high)]
        if got:
            stages = {s: sum(r["stages"].get(s) or 0 for r in got) / len(got) for s in STAGES}
            out.append({"label": label, "issues": len(got), "stages": stages, "usd": sum(stages.values())})
    return _bars(out)


def _loose(rest):
    """As conversas sem issue que mais gastaram (a chamada de serviço não tem conversa)."""
    acc = {}
    for f in rest:
        if f["conversation"]:
            acc[f["conversation"]] = acc.get(f["conversation"], 0) + f["usd"]
    return sorted(({"conversation": c, "usd": v} for c, v in acc.items() if v > 0), key=lambda r: (-r["usd"], r["conversation"]))[:LOOSE]


def build(data, f):
    """Tudo o que a página mostra com os filtros `f` (do `parse`). `data` = `store.issues_fine`."""
    fine = data["fine"]
    models = sorted({x["model"] for x in fine if x["model"] and x["model"] != rateio.NO_USE} | ({f["modelo"]} if f["modelo"] else set()))
    keep = lambda x: (not f["etapa"] or x["stage"] == f["etapa"]) and (not f["modelo"] or x["model"] == f["modelo"])   # noqa: E731
    rows = []
    for r in _rows(fine, data["known"]):
        facts = [x for x in r["facts"] if keep(x)]
        if not facts or (f["origem"] and r["source"] != f["origem"]) or (f["voltas"] and r["audits"] < int(f["voltas"])) or (f["busca"] and not _matches(r, f["busca"])):
            continue
        stages = _stages(facts)
        rows.append({**r, "facts": facts, "stages": stages, "usd": sum(stages.values()), "last_day": max(x["day"] for x in facts).isoformat(),
                     "unpriced": sum(x["unpriced"] for x in facts)})
    by_issue = bool(f["origem"] or f["voltas"] or f["busca"])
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
    return {"rows": rows, "models": models, "by_issue": by_issue, "any": bool(fine), "stages": spent, "issues_usd": issues_usd, "total": total,
            "rest": {"usd": rest_usd, "calls": sum(x["calls"] for x in rest), "idle_usd": idle_usd, "loose": _loose(rest)},
            "mean": issues_usd / len(rows) if rows else None, "review_share": (spent["corrigir"] + spent["auditar"]) / issues_usd if issues_usd else None,
            "rest_share": rest_usd / total if total and not by_issue else None, "deduced": sum(r["source"] == issues_mod.DEDUCED for r in rows),
            "unpriced": sum(x["unpriced"] for x in everything), "estimated": any(x["estimated"] for x in everything),
            "days": _days(facts, [*rest, *idle]), "top": _bars(ranked[:TOP]), "bands": _bands(rows)}


def views(pairs, q):
    """As visões prontas como links: `[(nome, query, atual?)]`. Mudam os filtros de issue e a ordem; a janela, o repositório, o custo, a etapa e o
    modelo ficam."""
    own = ("origem", "voltas", "busca", "ord", "dir", "pag")
    base = [(k, v) for k, v in pairs if k not in own]
    now = {k: q.get(k) for k in own if q.get(k) and k != "pag"}
    return [(name, [*base, *change.items()], now == change) for name, change in VIEWS]
