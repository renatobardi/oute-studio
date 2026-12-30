#!/usr/bin/env bash
# Testes da página Issues (oute-studio#11): números, gráficos e tabela com a mesma soma em qualquer filtro, e a mesma da página Uso sem filtro, nos
# dois modos de custo; filtros, visões prontas, ordem e páginas pela URL; a etapa dita por texto, não só pela cor; o texto de cada estado (sem gasto,
# sem resultado, histórico por ler e leitura que falhou); valor fora da lista = 400 e nome de sessão com HTML escapado. Pelo ASGI, sem Docker nem rede.
# Uso: tests/agent-studio-issues-tela.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
. "$ROOT/tests/lib/check.sh"
. "$ROOT/tests/lib/agent-studio.sh"
trap 'rm -rf "${TMP:?}"' EXIT
studio_init

PYTHONPATH="$ROOT/tests/lib:$ROOT/docker/agent-studio" "$STUDIO_PY" - "$TMP" "$ROOT" > "$TMP/py.out" 2>&1 <<'PY'
import html as H, logging, re, sys
from datetime import datetime, timezone

from agent_studio import config as CF, planos
from agent_studio.app import create_app
from pycheck import check
from studio_asgi import TOKEN, Broken, get, raw_get
from studio_db import StudioDB
from studio_form import submit

tmp, root = sys.argv[1], sys.argv[2]
cfg = CF.load(f"{root}/config/agent-studio/config.toml")
SEC = 10**9
ts = lambda s: int(datetime.fromisoformat(s).replace(tzinfo=timezone.utc).timestamp()) * SEC
Q = "from=2026-11-01T00%3A00%3A00Z&to=2026-11-08T00%3A00%3A00Z"
near = lambda a, b: abs(a - b) < 1e-6
OPUS, SONNET = "claude-opus-5-5", "claude-sonnet-5"
db, n = StudioDB(tmp, "a"), [0]


def call(conv, day, cost, repo="loja", model=OPUS, **res):
    n[0] += 1
    db.span(ts(f"2026-11-0{day}T15:00:00") + n[0] * SEC, 1, model=model, conv=conv, task=conv, repo=repo, sub="claude", input=1000, output=100, cost_usd=cost,
            res={f"oute.{k.replace('__', '.')}": v for k, v in res.items()})


# 101: escrita, 5 auditorias e uma correção; 102: só escrita, noutro repositório; 103: número deduzido, com HTML no nome; 101 da agenda: mesmo número
call("e101", 1, 4.0, task__issue="101", task__slug="101-busca-por-etiqueta")
for i in range(5):
    call(f"a101-{i}", 2, 0.5, model=SONNET, task__issue="101", task__pr="501", phase="qa", task__slug="audita-x-501")
call("a101-0", 3, 0.25, model=SONNET, task__issue="101", task__pr="501", phase="qa", task__slug="audita-x-501")
call("c101", 3, 1.5, task__issue="101", task__pr="501", task__slug="corrige-501")
call("e102", 3, 3.0, repo="agenda", task__issue="102", task__slug="102-tema-escuro")
call("e103", 5, 2.0, task__slug="103-<script>alert(1)</script>")
call("e101b", 5, 1.0, repo="agenda", task__issue="101", task__slug="101-convite")
call("solta", 5, 0.75)
call("orfa", 5, 0.5, model=SONNET, task__pr="999", phase="qa", task__slug="audita-x-999")
st = db.flush()
st.classify_issues(force=True)
app = create_app(st, TOKEN, config=cfg)
page = lambda extra="", q=Q: get(app, "/issues", q + extra)


def nums(html):
    """O que a página diz: total do cartão, do gráfico por dia e da tabela com o que não tem issue, e as linhas da tabela."""
    f = lambda pat: [float(x) for x in re.findall(pat, html)]
    rows = re.findall(r'<tr data-issue="([^"]*)" data-usd="([^"]*)" data-auditorias="([^"]*)" data-origem="([^"]*)"', html)
    return {"total": f(r'id="total" data-usd="([^"]*)"')[0], "chart": f(r'data-grafico="issues-dia" data-usd="([^"]*)"')[0],
            "days": sum(f(r'<g class="coluna" data-dia="[^"]*" data-usd="([^"]*)"')), "table": f(r'data-total-usd="([^"]*)"')[0],
            "rows": {r[0]: (float(r[1]), int(r[2]), r[3]) for r in rows}, "order": [r[0] for r in rows],
            "rest": sum(f(r'data-sem-issue="([^"]*)"')), "idle": sum(f(r'data-sem-uso="([^"]*)"'))}


def closes(html):
    x = nums(html)
    return near(x["total"], x["chart"]) and near(x["total"], x["days"]) and near(x["table"], sum(r[0] for r in x["rows"].values())) \
        and near(x["total"], x["table"] + x["rest"] + x["idle"])


status, html = page()
x = nums(html)
check("abre com 200, no menu Análise, antes de Uso", status == 200 and re.search(r'href="/issues[^"]*"[^>]*aria-current="page"', html) is not None
      and html.index('href="/issues') < html.index('href="/uso'))
check("uma linha por issue, com o repositório no meio: o mesmo número em dois repositórios são duas issues",
      set(x["rows"]) == {"loja#101", "agenda#102", "loja#103", "agenda#101"})
check("o gasto e as auditorias de cada issue (a conversa de auditoria que voltou conta uma vez)", x["rows"]["loja#101"] == (8.25, 5, "medida")
      and x["rows"]["agenda#102"] == (3.0, 0, "medida") and x["rows"]["loja#103"][2] == "deduzida")
check("sem issue: a conversa avulsa e a auditoria de PR sem issue conhecida", near(x["rest"], 1.25))
check("sem filtro: cartão, gráfico, tabela e sem issue dão a mesma soma", closes(html) and near(x["total"], 15.5))
usage = st.usage(ts("2026-11-01T00:00:00"), ts("2026-11-08T00:00:00"), cfg.prices, cfg.tz)["totals"]["cost"]
check("sem filtro: é o total da página Uso", near(x["total"], sum(usage[k] or 0 for k in ("real_usd", "listed_usd", "estimated_usd"))))
check("ordem de saída: a que mais gastou primeiro", x["order"][:2] == ["loja#101", "agenda#102"])

want = {"&etapa=auditar": (2.75, {"loja#101"}), "&etapa=escrever": (10.0, set(x["rows"])), "&etapa=corrigir": (1.5, {"loja#101"}),
        f"&modelo={SONNET}": (2.75, {"loja#101"}), f"&modelo={OPUS}&etapa=corrigir": (1.5, {"loja#101"}), "&voltas=4": (8.25, {"loja#101"}),
        "&voltas=4&etapa=escrever": (4.0, {"loja#101"}), "&origem=deduzida": (2.0, {"loja#103"}), "&origem=medida": (12.25, {"loja#101", "agenda#102", "agenda#101"}),
        "&busca=101": (9.25, {"loja#101", "agenda#101"}), "&busca=%23501": (8.25, {"loja#101"}), "&busca=ETIQUETA": (8.25, {"loja#101"}),
        "&busca=agenda": (4.0, {"agenda#101", "agenda#102"}), "&repo=agenda": (4.0, {"agenda#101", "agenda#102"})}
for extra, (usd, ids) in want.items():
    s, h = page(extra)
    y = nums(h)
    check(f"filtro {extra[1:]}: as issues certas e a mesma soma em tudo", s == 200 and closes(h) and set(y["rows"]) == ids and near(y["table"], usd))
check("filtro que escolhe issue tira o que não tem issue da conta, e a página diz", 'data-sem-issue' not in page("&voltas=4")[1] and "fora do filtro" in page("&voltas=4")[1])
check("etapa e modelo valem também para o que não tem issue", near(nums(page("&etapa=auditar")[1])["rest"], 0.5))
check("o filtro de etapa não muda o número de auditorias", nums(page("&etapa=escrever")[1])["rows"]["loja#101"][1] == 5)

(s, h), sent = submit(get, app, "/issues", Q + "&ord=auditorias&dir=desc", etapa="auditar", modelo=SONNET, busca="etiqueta")
check("o formulário enviado como o navegador envia guarda filtro, ordem e período", s == 200 and nums(h)["order"] == ["loja#101"] and ("ord", "auditorias") in sent
      and re.search(r'<option value="auditar" selected>', h) is not None and 'name="busca" value="etiqueta"' in h)
links = [H.unescape(u) for u in re.findall(r'href="(/issues\?[^"]*hours=[^"]*)"', page("&etapa=auditar&voltas=1&busca=x")[1])]
check("os links das janelas guardam os filtros", links and all("etapa=auditar" in u and "voltas=1" in u and "busca=x" in u for u in links))
# corrigir e auditar só têm valor numa issue: a que não tem fica por último nos dois sentidos
for key in ("issue", "escrever", "corrigir", "auditar", "auditorias", "total", "ultimo"):
    up, down = (nums(page(f"&ord={key}&dir={d}")[1])["order"] for d in ("asc", "desc"))
    check(f"ordena por {key} nos dois sentidos", len(up) == len(down) == 4 and (up[0] == down[0] == "loja#101" if key in ("corrigir", "auditar") else up != down) and f'ord={key}' in html)

views = {H.unescape(name): H.unescape(url) for url, name in re.findall(r'<a href="(/issues\?[^"]*)"(?: aria-current="true")?>(Mais caras|Muitas voltas|Número deduzido)</a>', page("&etapa=escrever")[1])}
check("as visões prontas são endereços que guardam o período e a etapa", len(views) == 3 and all("from=" in u and "etapa=escrever" in u for u in views.values()))
s, h = get(app, "/issues", views["Muitas voltas"].split("?")[1])
check("Muitas voltas: 4 auditorias ou mais, e a página marca a visão atual", s == 200 and nums(h)["order"] == ["loja#101"] and re.search(r'aria-current="true">Muitas voltas<', h) is not None)

main = html[html.index('class="pagina"'):]
check("a etapa é dita por texto: legenda, dica do dia e rótulo da barra", "Auditar</span>" in main and re.search(r"<title>02/11 · US\$ 2,50 · Auditar US\$ 2,50</title>", main) is not None
      and re.search(r'aria-label="#101 busca por etiqueta: US\$ 8,25 · Escrever US\$ 4,00 · Corrigir US\$ 1,50 · Auditar US\$ 2,75"', main) is not None)
check("a faixa de auditorias traz a média por issue", re.search(r'aria-label="4 a 6: US\$ 8,25', main) is not None and re.search(r'aria-label="nenhuma: US\$ 2,00', main) is not None)
check("o nome da sessão vira o título, e o HTML nele sai escapado", "busca por etiqueta" in main and "<script>alert" not in html and "&lt;script&gt;alert(1)" in main)
check("o número deduzido é marcado na linha", main.count("número deduzido") == 1)
check("nenhum estilo na tag (a CSP recusa)", " style=" not in main)
check("o dólar é dito como estimativa", 'data-estimativa="lista"' in html and "É uma estimativa" in html)
check("a tela diz onde conta a correção feita na sessão que escreveu", "conta em Escrever" in html)
check("a conversa sem issue leva à página dela", re.search(r'<a href="/conversa\?id=solta[^"]*">', html) is not None)
check("a página inteira (full=1) traz os mesmos números", nums(raw_get(app, "/issues", Q + "&full=1")[1])["order"] == x["order"])

for bad in ("etapa=nada", "origem=x", "voltas=3", "ord=sql", "busca=" + "a" * 101, "tam=7", "f_x=1"):
    check(f"valor fora da lista ({bad[:12]}): 400", get(app, "/issues", Q + "&" + bad)[0] == 400)
check("sem login: não abre", raw_get(create_app(st, "outro-" + TOKEN, config=cfg), "/issues", Q)[0] in (302, 303, 401))

# ---------------------------------------------------------------- estados
empty = "from=2026-10-10T00%3A00%3A00Z&to=2026-10-11T00%3A00%3A00Z"
none, miss = page(q=empty)[1], page("&busca=nao-existe")[1]
check("sem gasto e sem resultado têm textos diferentes", "Nenhuma chamada ao modelo neste período" in none and "Nenhuma issue com estes filtros" not in none
      and "Nenhuma issue com estes filtros" in miss and "Nenhuma chamada ao modelo" not in miss and "Limpar os filtros" in miss)
logging.disable(logging.CRITICAL)   # a falha é de propósito
s, h = get(create_app(Broken(), TOKEN, config=cfg), "/issues", Q)
logging.disable(logging.NOTSET)
check("leitura que falha: diz a falha, sem a causa nem 'nenhuma'", s != 200 and "segredo-da-falha" not in h and "Nenhuma" not in h)
check("histórico lido: sem aviso", "data-incompleto" not in html)
full, st.issues_fine = st.issues_fine, lambda *a: {**type(st).issues_fine(st, *a), "complete": False}
check("histórico por ler: a página avisa que o número ainda sobe", "data-incompleto" in page()[1])
st.issues_fine = full

# ---------------------------------------------------------------- parte da mensalidade
with st.lock:
    planos.append(st.con, "claude", "exemplo", 100.0, datetime(2026, 11, 1).date())
s, h = page("&custo=pago")
p = nums(h)
paid = st.usage(ts("2026-11-01T00:00:00"), ts("2026-11-08T00:00:00"), cfg.prices, cfg.tz, None, True)["totals"]["cost"]
check("parte da mensalidade: a página explica, e a soma fecha com a da página Uso, com os dias sem uso à parte", s == 200 and closes(h) and 'data-estimativa="pago"' in h
      and p["idle"] > 0 and near(p["total"], sum(paid[k] or 0 for k in ("real_usd", "listed_usd", "estimated_usd"))) and not near(p["total"], x["total"]))
check("parte da mensalidade com filtro de etapa: segue fechando", closes(page("&custo=pago&etapa=auditar")[1]))
PY
check "o programa do teste terminou" test $? = 0
grep -v '^ok   ' "$TMP/py.out" | grep -v '^FAIL' || true
check_py_lines <(grep -E '^(ok   |FAIL )' "$TMP/py.out")
check_end
