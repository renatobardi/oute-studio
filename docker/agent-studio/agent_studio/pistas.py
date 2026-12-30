"""Por que um gasto ficou "sem issue", e se a pasta dos arquivos acertaria o número (oute-studio#12). Só mede: não grava nem muda regra.

O `admin/ensaiar-troca` o roda sobre a cópia do banco, com o studio parado: `python -m agent_studio.pistas <banco>`. Sai em texto só com motivos e
percentuais, sem nome de conversa, de pasta nem de repositório.

**Pasta:** o número da worktree (`/workspace/.worktrees/<espaço>/<repo>-<número>-…`) no `file_path` das ferramentas. Vale o que tem mais da metade dos
votos da conversa. O acerto se mede onde a issue já é conhecida; a pasta costuma nascer do mesmo nome da sessão, então o acerto que vale é o das
conversas em que o número é **medido** (o kit disse).
"""
import re
import sys
import time

from . import config as config_mod, issues, rateio
from .repo_infer import TOOL_SPAN

DAY_NS = 86400 * 10**9
_FOLDER = re.compile(r"/workspace/\.worktrees/(?:[^/]+/)?(?P<repo>[^/]+?)-(?P<num>[1-9][0-9]{0,8})-[^/]*/")
_PATHS = ("SELECT session_id, json_extract_string(attributes, '$.file_path') AS path, count(*) FROM spans "
          "WHERE name = ? AND time_unix_nano >= ? AND time_unix_nano < ? AND session_id IS NOT NULL AND path LIKE '/workspace/.worktrees/%' GROUP BY ALL")
_TASKS = ("SELECT session_id, bool_or(oute_task_id IS NOT NULL) FROM spans WHERE time_unix_nano >= ? AND time_unix_nano < ? AND session_id IS NOT NULL "
          "GROUP BY ALL")
REASONS = ("auditoria ou correção de PR sem issue ligada", "auditoria sem PR nem issue", "sessão do kit sem número no nome", "conversa fora de uma sessão do kit",
           "chamada sem conversa (serviço)")


def folders(con, from_ns, to_ns):
    """`{conversa: número}` que a pasta dos arquivos aponta, por maioria."""
    votes = {}
    for conv, path, n in con.execute(_PATHS, [TOOL_SPAN, from_ns, to_ns]).fetchall():
        m = _FOLDER.match(path)
        tally = votes.setdefault(conv, {})
        key = int(m["num"]) if m else None
        tally[key] = tally.get(key, 0) + n
    out = {}
    for conv, tally in votes.items():
        best = max(tally, key=lambda k: (tally[k], k or 0))
        if best and tally[best] * 2 > sum(tally.values()):
            out[conv] = best
    return out


def _reason(f, in_task):
    if f["pr"]:
        return REASONS[0]
    if f["stage"]:
        return REASONS[1]
    if not f["conversation"]:
        return REASONS[4]
    return REASONS[2] if in_task.get(f["conversation"]) else REASONS[3]


def measure(con, from_ns, to_ns, prices, tz):
    """`{"total", "rest", "reasons": {motivo: usd}, "folder": {"rest": usd, "medida": (acertos, casos), "deduzida": (acertos, casos)}}`."""
    facts = [f for f in issues.fine(con, from_ns, to_ns, prices, tz)["fine"] if f["issue"] != rateio.NO_USE]
    by_folder = folders(con, from_ns, to_ns)
    in_task = dict(con.execute(_TASKS, [from_ns, to_ns]).fetchall())
    reasons, known, reach = dict.fromkeys(REASONS, 0), {}, 0
    for f in facts:
        if f["issue"] is None:
            reasons[_reason(f, in_task)] += f["usd"]
            reach += f["usd"] if f["conversation"] in by_folder else 0
        elif f["conversation"]:
            known.setdefault(f["source"], {}).setdefault(f["conversation"], set()).add(issues.split_id(f["issue"])[1])
    folder = {"rest": reach}
    for source in (issues.MEASURED, issues.DEDUCED):
        cases = [by_folder[c] in nums for c, nums in known.get(source, {}).items() if c in by_folder]
        folder[source] = (sum(cases), len(cases))
    return {"total": sum(f["usd"] for f in facts), "rest": sum(reasons.values()), "reasons": reasons, "folder": folder}


def text(m):
    pct = lambda a, b: f"{100 * a / b:.0f}%" if b else "sem casos"   # noqa: E731
    out = [f"sem issue: {pct(m['rest'], m['total'])} do gasto. Motivos, em parte do que ficou sem issue:"]
    out += [f"  {pct(usd, m['rest'])}  {name}" for name, usd in sorted(m["reasons"].items(), key=lambda x: -x[1]) if usd]
    out.append(f"pelo número da pasta: alcança {pct(m['folder']['rest'], m['rest'])} do que ficou sem issue")
    out += [f"  acerto contra issue {s}: {pct(*m['folder'][s])}" + (f" ({m['folder'][s][0]} de {m['folder'][s][1]} conversas)" if m["folder"][s][1] else "")
            for s in (issues.MEASURED, issues.DEDUCED)]
    return "\n".join(out)


def main(path, days=90):
    import duckdb
    cfg, now = config_mod.load(), time.time_ns()
    with duckdb.connect(path, read_only=True) as con:
        print(text(measure(con, now - days * DAY_NS, now, cfg.prices, cfg.tz)))


if __name__ == "__main__":
    main(sys.argv[1])
