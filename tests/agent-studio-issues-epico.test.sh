#!/usr/bin/env bash
# Testes dos épicos na página Issues (oute-studio#12): árvore, mãe noutro repositório ou ausente, ciclo, mudança de mãe, PR que fecha várias issues,
# estado e soma do épico; e a medida do "sem issue" (`pistas.py`). Pelo ASGI, sem Docker nem rede.
# Uso: tests/agent-studio-issues-epico.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
. "$ROOT/tests/lib/check.sh"
. "$ROOT/tests/lib/agent-studio.sh"
trap 'rm -rf "${TMP:?}"' EXIT
studio_init

PYTHONPATH="$ROOT/tests/lib:$ROOT/docker/agent-studio" "$STUDIO_PY" - "$TMP" "$ROOT" > "$TMP/py.out" 2>&1 <<'PY'
import json, re, sys
from datetime import datetime, timezone

from agent_studio import config as CF, pistas, retratos
from agent_studio.app import create_app
from pycheck import check
from studio_asgi import TOKEN, get
from studio_db import StudioDB

tmp, root = sys.argv[1], sys.argv[2]
cfg = CF.load(f"{root}/config/agent-studio/config.toml")
SEC = 10**9
ts = lambda s: int(datetime.fromisoformat(s).replace(tzinfo=timezone.utc).timestamp()) * SEC
A, B = ts("2026-11-01T00:00:00"), ts("2026-11-08T00:00:00")
Q = "from=2026-11-01T00%3A00%3A00Z&to=2026-11-08T00%3A00%3A00Z"
near = lambda a, b: abs(a - b) < 1e-6
db, n = StudioDB(tmp, "a"), [0]


def call(conv, cost, repo="loja", task=True, folder=None, **res):
    n[0] += 1
    at = ts("2026-11-02T15:00:00") + n[0] * SEC
    r = {f"oute.{k.replace('__', '.')}": v for k, v in res.items()}
    db.span(at, 1, model="claude-opus-5-5", conv=conv, task=conv if task else None, repo=repo, sub="claude", input=1000, output=100, cost_usd=cost, res=r)
    if folder:
        db.span(at, 1, name="claude_code.tool", conv=conv, task=conv if task else None, repo=repo, attrs={"file_path": folder})


def snap(kind, num, repo="loja", at=0, **a):
    db.log(ts("2026-10-01T00:00:00") + at * SEC, f"oute.{kind}.snapshot", {"oute.github.repo": f"exemplo/{repo}", f"oute.{kind}.number": num,
                                                                           **{f"oute.{kind}.{k}": v for k, v in a.items()}})


# loja#10 (épico) > loja#11 (épico) > loja#12, agenda#5 (outro repositório); loja#13 sem gasto. agenda#7 tem mãe sem retrato. 20 e 21 em ciclo.
snap("issue", 10, title="Busca <b>nova</b>", state="open")
snap("issue", 11, title="Filtros", state="open", parent="exemplo/loja#10")
snap("issue", 12, title="Filtro antigo", state="open", parent="exemplo/loja#99")
snap("issue", 12, at=60, title="Filtro por etiqueta", state="closed", parent="exemplo/loja#11", labels='["area:tela"]')
snap("issue", 5, repo="agenda", title="Convite", state="closed", parent="exemplo/loja#11")
snap("issue", 13, title="Ainda por fazer", state="open", parent="exemplo/loja#10")
snap("issue", 7, repo="agenda", title="Lembrete", state="open", parent="exemplo/fora#3")
snap("issue", 20, title="Volta A", state="open", parent="exemplo/loja#21")
snap("issue", 21, title="Volta B", state="open", parent="exemplo/loja#20")
for k in (565, 566, 483):
    snap("issue", k, title=f"Parte {k}", state="closed", parent="exemplo/loja#10")
snap("pr", 587, state="merged", closes="[565, 566, 483]")
snap("pr", 700, state="merged", closes="[12]")
snap("issue", 30, title="Repositório torto", state="open")
db.log(ts("2026-10-01T00:00:00"), "oute.issue.snapshot", {"oute.github.repo": "javascript:alert(1)", "oute.issue.number": 31, "oute.issue.title": "x", "oute.issue.labels": "["})

call("e10", 1.0, task__issue="10", task__slug="10-busca")
call("e12", 4.0, task__issue="12", task__slug="12-filtro", folder="/workspace/.worktrees/w/loja-12-filtro/a.py")
call("a12", 0.5, task__pr="700", phase="qa", task__slug="audita-x-700", folder="/workspace/.worktrees/w/loja-88-outra/a.py")
call("e5", 2.0, repo="agenda", task__issue="5", task__slug="5-convite")
call("e7", 0.25, repo="agenda", task__issue="7", task__slug="7-lembrete")
call("e20", 0.5, task__issue="20", task__slug="20-volta")
call("e40", 3.0, task__issue="40", task__slug="40-sozinha")
call("e565", 6.0, task__issue="565", task__slug="565-parte")
call("e483", 1.5, task__issue="483", task__slug="483-parte")
call("a587", 0.9, task__issue="565", task__pr="587", phase="qa", task__slug="audita-x-587")
call("b587", 0.3, task__pr="587", phase="qa", task__slug="audita-y-587")
call("solta", 0.7, task=False, folder="/workspace/.worktrees/w/loja-12-filtro/b.py")
call("cond", 0.1, task__slug="condutor")
call("pr9", 0.3, task__pr="9", phase="qa", task__slug="audita-x-9")
st = db.flush()
st.classify_issues(force=True)
app = create_app(st, TOKEN, config=cfg)
page = lambda extra="": get(app, "/issues", Q + extra)


def seen(html):
    """`{épico: total}`, `{issue: total}` das linhas e o total dos cartões."""
    f = lambda pat: re.findall(pat, html)
    return ({k: float(v) for k, v in f(r'data-epico="([^"]*)" data-usd="([^"]*)"')}, {k: float(v) for k, v in f(r'<tr data-issue="([^"]*)" data-usd="([^"]*)"')},
            float(f(r'id="total" data-usd="([^"]*)"')[0]))


status, html = page()
ep, rows, total = seen(html)
check("abre na visão por épico", status == 200 and 'aria-current="true">Por épico<' in html)
check("o épico soma ele e tudo abaixo, em qualquer nível e repositório", near(ep["loja#10"], 1 + 4.5 + 2 + 8.7) and near(ep["loja#11"], 6.5))
check("o gasto do próprio épico tem linha", re.search(r'data-issue="loja#10" data-usd="1\.0"[^>]*data-proprio', html) is not None)
check("a issue sem gasto aparece no épico, com traço", rows["loja#13"] == 0 and "Ainda por fazer" in html)
check("vale o retrato mais novo: título, estado e só a mãe atual", "Filtro por etiqueta" in html and "Filtro antigo" not in html and html.count('data-issue="loja#12"') == 1)
check("mãe sem retrato: o épico aparece pelo número", near(ep["fora#3"], 0.25))
check("ciclo não trava nem conta duas vezes", near(ep["loja#20"] if "loja#20" in ep else ep["loja#21"], 0.5) and html.count('data-issue="loja#20"') == 1)
check("fora de épico", re.search(r'data-sem-epico data-usd="3\.0"', html) is not None and "loja#40" in rows)
check("PR que fecha três: cada escrita se divide só com a que não tem sessão, a auditoria com as três", near(rows["loja#565"], 3 + 0.4) and near(rows["loja#566"], 3 + 0.75 + 0.4)
      and near(rows["loja#483"], 0.75 + 0.4) and html.count("dividido, PR 587") == 3)
check("a auditoria que só sabia o PR vai para a issue que ele fecha", near(rows["loja#12"], 4.5))
usage = st.usage(A, B, cfg.prices, cfg.tz)["totals"]["cost"]
want = sum(usage[k] or 0 for k in ("real_usd", "listed_usd", "estimated_usd"))
rest = sum(float(x) for x in re.findall(r'data-sem-issue="([^"]*)"', html))
check("nenhuma chamada conta duas vezes: linhas, sem issue e página Uso fecham", near(total, want) and near(sum(rows.values()) + rest, want) and near(rest, 1.1))
check("o título do GitHub sai escapado", "Busca &lt;b&gt;nova&lt;/b&gt;" in html and "<b>nova" not in html)
check("só repositório bem formado vira link", 'href="https://github.com/exemplo/loja/issues/12"' in html and "javascript:" not in html)
check("sem estilo na tag", " style=" not in html[html.index('class="pagina"'):])

ep, rows, total = seen(page("&epico=loja%2311")[1])
check("a tela do épico: números só dele", near(total, 6.5) and set(ep) == {"loja#11"} and set(rows) == {"loja#12", "agenda#5"})
h = page("&visao=epico&etapa=auditar")[1]
check("com filtro, o épico soma o que aparece e diz quantas", near(seen(h)[0]["loja#11"], 0.5) and "1 de 2 com o filtro" in h)
for k in ("total", "auditorias", "auditar", "ultimo", "issue", "estado"):
    check(f"os épicos ordenam por {k}", page(f"&ord={k}&dir=asc")[0] == 200)
got = lambda extra: set(re.findall(r'<tr data-issue="([^"]*)"', page("&visao=lista" + extra)[1]))
check("lista por estado", got("&estado=fechada") == {"loja#12", "agenda#5", "loja#565", "loja#566", "loja#483"} and got("&estado=aberta") == {"loja#10", "agenda#7", "loja#20"})
check("busca por título e por label", got("&busca=convite") == {"agenda#5"} and got("&busca=area:tela") == {"loja#12"})
check("lista só do que está fora de épico", got("&epico=nenhum") == {"loja#40"})
check("filtro por repositório", got("&repo=agenda") == {"agenda#5", "agenda#7"} and page("&repo=agenda")[0] == 200)
check("média por issue fechada", "Média por issue fechada" in html and "5 fechadas com gasto" in html)
for bad in ("visao=x", "estado=x", "epico=x", "epico=a%23b"):
    check(f"valor fora da lista ({bad}): 400", page("&" + bad)[0] == 400)
check("épico que não existe: página vazia, sem erro", page("&epico=loja%23999")[0] == 200)

check("épico no masculino, e o sem retrato diz por que falta o título", "Épico loja #10 · aberto" in html and "o oute-kit não lê este repositório" in html)
check("sem issue: cada conversa diz que trabalho foi", all(x in html for x in ("Conversa avulsa", "Auditoria do PR 9, sem issue ligada", "Condução de rodada")) and html.count("data-solta=") == 3)
check("fora de épico: diz que não têm issue mãe e quantas não têm dado", "1 issue com gasto: 0 sem issue mãe no GitHub, 1 de repositório que o oute-kit não lê" in html)

# busca sem gasto no período
h = page("&visao=lista&busca=30")[1]
check("busca de issue sem gasto: título, estado e link, sem quadros vazios", re.findall(r'data-achada="([^"]*)"', h) == ["loja#30"] and "Repositório torto" in h
      and 'href="https://github.com/exemplo/loja/issues/30"' in h and "não gastou nada" in h and "data-grafico" not in h)
h = page("&busca=30")[1]
check("a mesma busca na visão por épico", re.findall(r'data-achada="([^"]*)"', h) == ["loja#30"] and "data-grafico" not in h)
h = page("&busca=424242")[1]
check("busca que não acha nada: uma frase só", h.count("Nenhuma issue com estes filtros") == 1 and "data-achada" not in h)

# auditorias: antes da primeira registrada não é "nenhuma"
old = StudioDB(tmp, "b")
for k, (day, issue, phase) in enumerate((("2026-10-20", "1", None), ("2026-11-03", "2", None), ("2026-11-03", "3", "qa"), ("2026-11-04", "4", None))):
    old.span(ts(day + "T15:00:00"), 1, model="claude-opus-5-5", conv=f"c{k}", task=f"c{k}", repo="loja", sub="claude", input=10, output=10, cost_usd=1.0,
             res={"oute.task.issue": issue, "oute.task.slug": f"{issue}-x", **({"oute.phase": phase} if phase else {})})
so = old.flush()
so.classify_issues(force=True)
h = get(create_app(so, TOKEN, config=cfg), "/issues", "from=2026-10-15T00%3A00%3A00Z&to=2026-11-08T00%3A00%3A00Z&full=1")[1]
check("issue de antes da primeira auditoria registrada: sem registro, com a data", re.search(r'aria-label="sem registro: US\$ 1,00', h) is not None and "registrada é de 03/11/2026" in h
      and 'data-sem-registro="1"' in h and re.search(r'aria-label="nenhuma: US\$ 1,00', h) is not None)
check("filtro de auditorias não quebra com o que não tem registro", get(create_app(so, TOKEN, config=cfg), "/issues", "from=2026-10-15T00%3A00%3A00Z&to=2026-11-08T00%3A00%3A00Z&voltas=1")[0] == 200)

node = lambda parent=None: {"github": "exemplo/loja", "number": 1, "title": None, "state": None, "labels": [], "parent": parent}
_, up, _ = retratos.tree({f"loja#{i}": node(("exemplo/loja", i % 3 + 1)) for i in (1, 2, 3)} | {"loja#4": node(("exemplo/loja", 4)), "loja#5": node(("exemplo/loja", 1))})
check("ciclo de três e de uma: cortados na menor, sem mexer em quem está fora", up == {"loja#2": "loja#3", "loja#3": "loja#1", "loja#5": "loja#1"})

m = pistas.measure(st.con, A, B, cfg.prices, cfg.tz)
check("motivos do sem issue: somam o resto", near(m["rest"], sum(m["reasons"].values())) and near(m["reasons"]["conversa fora de uma sessão do kit"], 0.7)
      and near(m["reasons"]["auditoria ou correção de PR sem issue ligada"], 0.5 + 0.3 + 0.3))
check("pasta: alcance e acerto contra a issue medida", near(m["folder"]["rest"], 0.7 + 0.5) and m["folder"]["medida"] == (1, 1))
check("a saída não traz nome de conversa, pasta nem repositório", not re.search("solta|loja|workspace|a12", pistas.text(m)))
PY
check "o programa do teste terminou" test $? = 0
grep -v '^ok   ' "$TMP/py.out" | grep -v '^FAIL' || true
check_py_lines <(grep -E '^(ok   |FAIL )' "$TMP/py.out")
check_end
