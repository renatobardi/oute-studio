"""Retrato das issues e dos PRs (oute-studio#12): título, estado, labels, issue mãe e o que cada PR fecha.

O studio não lê o GitHub. Quem lê é o oute-kit (1.17 em diante), que manda `oute.issue.snapshot` e `oute.pr.snapshot` a cada mudança. Vale o
mais novo de cada número; os anteriores ficam na `oute_events`, e nada é gravado aqui.

- **Id da issue:** `<repo>#<número>`, sem o dono, o mesmo do `issues.py`. A mãe pode estar noutro repositório.
- **Árvore:** cada retrato só diz a mãe direta. Mãe sem retrato (repositório que o kit não acompanha) vira um nó sem título. Um ciclo é cortado na
  menor issue dele, para a página nunca girar.
- Atributo fora do formato é ignorado: texto de fora nunca derruba a página nem vira link.
"""
import json
import re

ISSUE, PR = "oute.issue.snapshot", "oute.pr.snapshot"
_REPO = re.compile(r"[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}\Z")
_NUMBER = re.compile(r"[1-9][0-9]{0,8}\Z")
_ATTR = "json_extract_string(attributes, '$.\"%s\"')"
_SQL = ("SELECT event_name, attributes, time_unix_nano FROM oute_events WHERE event_name IN (?, ?) QUALIFY row_number() OVER (PARTITION BY event_name, "
        f"{_ATTR % 'oute.github.repo'}, COALESCE({_ATTR % 'oute.issue.number'}, {_ATTR % 'oute.pr.number'}) "
        "ORDER BY time_unix_nano DESC, dedupe_key DESC) = 1 ORDER BY time_unix_nano, dedupe_key")


def _list(text):
    try:
        out = json.loads(text) if isinstance(text, str) else []
    except ValueError:
        return []
    return out if isinstance(out, list) else []


def _numbers(text):
    return sorted({int(n) for n in _list(text) if isinstance(n, int) and not isinstance(n, bool) and n > 0})


def _short(repo, number):
    return f"{repo.split('/')[1]}#{number}"


def _parent(text):
    repo, _, num = text.rpartition("#") if isinstance(text, str) else ("", "", "")
    return (repo, int(num)) if _REPO.match(repo) and _NUMBER.match(num) else None


def parse(name, a):
    """`(chave, retrato)` de um evento, ou `None` se ele não diz de quem é. A chave da issue é o id; a do PR, `(repo, número)`."""
    repo, num = a.get("oute.github.repo"), str(a.get("oute.issue.number" if name == ISSUE else "oute.pr.number"))
    if not isinstance(repo, str) or not _REPO.match(repo) or not _NUMBER.match(num):
        return None
    if name == ISSUE:
        return _short(repo, num), {"github": repo, "number": int(num), "title": a.get("oute.issue.title") or None,
                                   "state": "aberta" if a.get("oute.issue.state") == "open" else "fechada",
                                   "labels": [x for x in _list(a.get("oute.issue.labels")) if isinstance(x, str)], "parent": _parent(a.get("oute.issue.parent"))}
    return (repo.split("/")[1], int(num)), {"state": a.get("oute.pr.state"), "closes": _numbers(a.get("oute.pr.closes")), "refs": _numbers(a.get("oute.pr.refs"))}


def latest(con):
    """`(evento, atributos, hora)` do retrato mais novo de cada issue e de cada PR."""
    for name, attrs, t in con.execute(_SQL, [ISSUE, PR]).fetchall():
        try:
            a = json.loads(attrs)
        except (TypeError, ValueError):
            continue
        if isinstance(a, dict):
            yield name, a, t


def read(con):
    """`{"issues": {id: {...}}, "prs": {(repo, número): {...}}}` do retrato mais novo de cada uma."""
    issues, prs = {}, {}
    for name, a, _ in latest(con):
        if got := parse(name, a):
            (issues if name == ISSUE else prs)[got[0]] = got[1]
    return {"issues": issues, "prs": prs}


def tree(issues):
    """`(nós, mãe de cada um, filhas de cada um)`: os retratos mais as mães que só se conhecem pelo número, sem ciclo."""
    nodes, up = dict(issues), {}
    for key, i in issues.items():
        if i["parent"]:
            repo, num = i["parent"]
            up[key] = _short(repo, num)
            nodes.setdefault(up[key], {"github": repo, "number": num, "title": None, "state": None, "labels": [], "parent": None})
    done = set()
    for start in sorted(up):
        path, key = [], start
        while key in up and key not in done and key not in path:
            path.append(key)
            key = up[key]
        if key in path:
            del up[min(path[path.index(key):])]
        done.update(path)
    down = {}
    for key, parent in up.items():
        down.setdefault(parent, []).append(key)
    return nodes, up, down
