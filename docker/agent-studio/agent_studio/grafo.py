"""O grafo do Pulso (oute-studio#17): nós e ligações calculados do mesmo estado do `vivo.py`, sem uma segunda conta.

**Como funciona.** `calcula` olha o estado vivo e devolve o grafo inteiro de agora. `Grafo.atualiza` compara com o que os clientes
têm e manda só a diferença, pelo canal que já existe. Por isso a ordem em que os lotes chegam não importa, e a foto mais as mudanças
dão sempre uma foto nova.

**Nós:** `agent:<máquina>/<papel>`, `issue:<repo>/<n>`, `run:<session.id>`, `run:<session.id>/<agent_id>` (subagente),
`pr:<repo>/<n>` e `gate:<id do pedido>`. O commit do PR ainda não chega (oute-kit#60): quando chegar, o id ganha `@<commit>`.

**Ligações:** só o que um fato diz. Ponta que ainda não chegou segura a ligação, e fato sem sessão vira nó sozinho.
`PRODUCES` vai da execução que escreve ou corrige para o PR. Sem ela na tela, vai da issue: declarada se o retrato do GitHub diz que o PR a
fecha, deduzida se só a auditoria liga os dois. Título e estado de issue e PR vêm desse retrato (oute-kit 1.17); sem ele, `null`.
`origin` diz se foi declarada por um evento (`declared`) ou deduzida (`inferred`).

**Mudanças** (`tipo` do `fato`): `node.upsert`, `node.patch`, `node.remove`, `edge.upsert`, `edge.remove` e `metric`. A ordem geral é a
`ordem` do canal. O `rev` do nó é a `ordem` da última mudança dele: só cresce, mesmo se o nó sair e voltar. No `node.patch`, `set.data`
traz só os campos que mudaram. Tokens, custo e duração saem em `metric`, no máximo um por segundo para cada execução.

O que não foi medido é `null` ou `unknown`. Título de pedido, comando e prompt não entram: os rótulos são montados aqui.
"""
from .retratos import ISSUE, PR
from .state import iso

SEC = 1_000_000_000
METRICA_NS = SEC
METRICAS = ("tokens", "cost_usd", "duration_ms")
_STATUS = {"esperando": "waiting", "erro": "failed", "ferramenta": "running", "pensando": "running", "quieta": "unknown"}
_SEM = (0, None, None, ())       # issue ou PR sem retrato do GitHub
_LEITORAS = ("auditora", "revisora")
_TIPO = {"auditora": "audit", "corretora": "fix", "revisora": "review"}


def _no(i, kind, status, label, origin, data):
    return {"id": i, "kind": kind, "status": status, "label": label, "group": None, "origin": origin, "data": data}


def _junta(estados):
    """O estado de quem agrupa execuções: vale o que mais pede atenção."""
    estados = set(estados)
    return next((e for e in ("waiting", "running", "failed") if e in estados), "done" if estados == {"done"} else "unknown")


def _run(s, estado, desde, ferramenta, estacao, tipo, fim, tokens=None, custo=None):
    return {"type": tipo, "host": s.maquina, "role": s.papel, "model": s.modelo, "state": estado, "tool": ferramenta, "station": estacao,
            "started_at": iso(s.abriu), "since": desde, "ended_at": iso(fim) if fim else None,
            "tokens": tokens, "cost_usd": custo, "duration_ms": max(0, s.ultimo - s.abriu) // 1_000_000}


def calcula(vivo, publicas, agora):
    """-> (nós, ligações), por id. `publicas` são as sessões como a lista as mostra (`Vivo._publico`)."""
    nos, ligas, de = {}, {}, {}

    def liga(kind, a, b, origin, desde):
        i = f"{kind}|{a}|{b}"
        ligas[i] = {"id": i, "kind": kind, "from": a, "to": b, "origin": origin, "since": iso(desde)}

    def cresce(i, kind, label, origin, data, run):
        nos.setdefault(i, _no(i, kind, "unknown", label, origin, data))
        de.setdefault(i, []).append(run)

    autoras, lidas = set(), {}   # PRs com quem os escreve na tela; PR -> issues das auditorias dele

    coordenadoras = {}
    for s in vivo.sessoes.values():
        if s.papel == "coordenadora":
            coordenadoras.setdefault(s.rodada, []).append(s)

    for s in vivo.sessoes.values():
        p, run, fim = publicas[s.id], f"run:{s.id}", vivo.terminou(s)
        t = p["tokens"]
        nos[run] = _no(run, "run", "done" if fim else _STATUS[p["estado"]], s.nome, "declared",
                       _run(s, p["estado"], iso(fim) if fim else p["desde"], p["ferramenta"], p["estacao"], _TIPO.get(s.papel, "session"), fim,
                            t and t["entrada"] + t["saida"], p["custo"]))
        if s.maquina and s.papel:
            i = f"agent:{s.maquina}/{s.papel}"
            cresce(i, "agent", s.papel, "inferred", {"role": s.papel, "host": s.maquina}, run)
            liga("EXECUTES", i, run, "inferred", s.abriu)
        aberta = vivo.abertas_por.get((s.rodada, s.slug)) if s.rodada and s.slug else None   # (hora, repo, issue) do `session.spawned`
        repo, issue = (s.repo, s.issue) if s.issue else (s.repo or aberta[1], aberta[2]) if aberta else (None, None)
        if repo and issue:
            i = f"issue:{repo}/{issue}"
            _, titulo, situacao, _ = vivo.retratos.get((ISSUE, f"{repo}#{issue}"), _SEM)
            cresce(i, "issue", f"Issue {issue}", "declared", {"repo": repo, "number": issue, "title": titulo, "priority": None, "state": situacao}, run)
            liga("SPAWNED", i, run, "declared", s.abriu)
        # o evento diz que a rodada abriu esta sessão, mas não qual sessão é a coordenadora: com mais de uma, não há como saber
        if aberta and len(donas := coordenadoras.get(s.rodada, ())) == 1 and donas[0] is not s:
            liga("SPAWNED", f"run:{donas[0].id}", run, "inferred", aberta[0])
        if s.pr and s.repo:
            i = f"pr:{s.repo}/{s.pr}"
            _, titulo, situacao, _ = vivo.retratos.get((PR, (s.repo, s.pr)), _SEM)
            nos.setdefault(i, _no(i, "artifact", "done" if situacao == "merged" else "unknown", f"PR {s.pr}", "declared",
                                  {"type": "pr", "repo": s.repo, "number": s.pr, "commit": None, "title": titulo, "state": situacao}))
            if s.fase == "qa" or s.papel in _LEITORAS:
                liga("CONSUMES", run, i, "declared", s.abriu)
                if repo == s.repo and issue:
                    lidas.setdefault(i, {}).setdefault(issue, s.abriu)
            else:
                autoras.add(i)
                liga("PRODUCES", run, i, "declared", s.abriu)
        for x in s.subs.values():
            i, (estado, desde, ferramenta, estacao) = f"run:{x.id}", vivo._estado(x, agora, None)
            fim = x.fim if x.fim >= x.ultimo else 0
            nos[i] = _no(i, "run", "done" if fim else _STATUS[estado], x.nome or "Subagente", "declared",
                         _run(x, estado, iso(fim or desde), ferramenta, estacao, "subagent", fim))
            liga("SPAWNED", f"run:{s.id}/{x.pai}" if x.pai else run, i, "declared", x.abriu)

    for i in [i for i, x in nos.items() if x["kind"] == "artifact" and i not in autoras]:
        repo, desde = nos[i]["data"]["repo"], lidas.get(i, {})
        t, _, _, fecha = vivo.retratos.get((PR, (repo, nos[i]["data"]["number"])), _SEM)
        for issue in {*fecha, *desde}:
            liga("PRODUCES", f"issue:{repo}/{issue}", i, "declared" if issue in fecha else "inferred", desde.get(issue, t))

    for i, runs in de.items():
        nos[i]["status"] = _junta(nos[r]["status"] for r in runs)
        if nos[i]["kind"] == "agent":
            nos[i]["data"]["runs"] = len(runs)
        elif nos[i]["data"]["state"] == "fechada" and nos[i]["status"] == "unknown":
            nos[i]["status"] = "done"
    for k, (t, host, dona) in vivo.pedidos.items():
        i, pergunta = f"gate:{k}", k.startswith("rodada:")
        nos[i] = _no(i, "gate", "waiting", "Pergunta da rodada" if pergunta else "Pedido", "declared",
                     {"type": "question" if pergunta else "request", "host": host, "since": iso(t)})
        for s in vivo.sessoes.values() if dona and vivo.segura(k, agora) else ():
            if como := vivo.espera_de(s, dona):
                liga("ASKS", f"run:{s.id}", i, como, t)
    return nos, {i: e for i, e in ligas.items() if e["from"] in nos and e["to"] in nos}


class Grafo:
    """O grafo que os clientes têm, e a diferença até o de agora."""

    def __init__(self):
        self.nos, self.ligas, self.medido = {}, {}, {}

    def atualiza(self, nos, ligas, agora, emite, proxima):
        """`emite(tipo, **dado)` põe a mudança no canal; `proxima()` é a `ordem` que ela vai levar."""
        for i in [i for i in self.ligas if i not in ligas]:
            del self.ligas[i]
            emite("edge.remove", id=i)
        for i in [i for i in self.nos if i not in nos]:
            del self.nos[i]
            self.medido.pop(i, None)
            emite("node.remove", id=i, rev=proxima())
        for i, novo in nos.items():
            tem = self.nos.get(i)
            if tem is None:
                self.nos[i] = novo = {**novo, "rev": proxima()}
                self.medido[i] = agora
                emite("node.upsert", node=novo)
                continue
            muda = {k: v for k, v in novo.items() if k != "data" and tem[k] != v}
            if dado := {k: v for k, v in novo["data"].items() if k not in METRICAS and tem["data"].get(k) != v}:
                muda["data"] = dado
            if muda:
                tem = self.nos[i] = {**tem, **muda, "data": {**tem["data"], **dado}, "rev": proxima()}
                emite("node.patch", id=i, rev=tem["rev"], set=muda)
            medida = {k: novo["data"][k] for k in METRICAS if k in novo["data"]}
            if any(tem["data"][k] != v for k, v in medida.items()) and abs(agora - self.medido[i]) >= METRICA_NS:
                self.medido[i] = agora
                self.nos[i] = {**tem, "data": {**tem["data"], **medida}, "rev": proxima()}
                emite("metric", id=i, rev=self.nos[i]["rev"], **medida)
        for i, e in ligas.items():
            if self.ligas.get(i) != e:
                self.ligas[i] = e
                emite("edge.upsert", edge=e)

    def foto(self):
        return {"nodes": [self.nos[i] for i in sorted(self.nos)], "edges": [self.ligas[i] for i in sorted(self.ligas)]}
