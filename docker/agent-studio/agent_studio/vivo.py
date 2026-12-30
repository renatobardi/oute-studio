"""Estado vivo do Pulso (oute-studio#3): o que cada sessão está fazendo **agora**, em memória, e o canal que leva isso ao
navegador (`GET /pulso/eventos`, SSE) e a quem lê JSON (`GET /v1/pulso`).

**De onde vem.** Depois do commit de cada lote, `aplica` recebe as mesmas linhas que foram ao DuckDB. Nada aqui é fonte de
verdade: na subida o estado é refeito do banco (`aquece`), e falha aqui nunca muda a resposta ao coletor (`app.py` engole e avisa).

**Regras.** O estado de uma sessão não é guardado: é calculado (`_estado`) das horas dos últimos fatos, então a ordem de chegada
dos lotes não importa. Vale a **hora do fato**: fato com mais de `SOME_NS` não cria sessão. Só o aviso de erro conta da chegada,
porque o lote leva até uns 15 s e os 8 s do aviso acabariam antes de alguém ver.

**Tokens.** Total da sessão = o que o DuckDB tem antes de um corte + o que chegou depois dele. Chamada atrasada, de antes do corte,
não é somada na mão: a sessão é contada de novo no banco (`reconta`). Por isso o reenvio de um lote não conta em dobro. Até a
primeira contagem, `tokens` é `null` (não medido).

**O que sai.** Só os campos montados em `_publico`, `_maquina`, `_chamada` e `_acao`. Prompt, comando, caminho, resultado e mensagem de erro
não são guardados; nome que não tem cara de nome (`_nome`) não sai.

**Canal.** Cada cliente tem uma fila de `FILA` mensagens. Encheu, a fila é jogada fora e ele recebe uma `foto` nova. As mensagens
são texto pronto, o mesmo objeto para todos. O campo `tipo` do `fato` é aberto: os nós e as ligações do grafo (`grafo.py`, #17)
entram por ele.
"""
import asyncio
import contextlib
import json
import logging
import re
import threading
import time
from collections import OrderedDict, deque
from urllib.parse import quote

from fastapi import Request
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import JSONResponse, RedirectResponse, Response

from . import estacao as est_mod, retratos as retratos_mod
from . import grafo as grafo_mod
from .issues import number
from .state import SNAPSHOT_EVENT, SNAPSHOT_MAX, iso
from .store import EVENTS

detail = logging.getLogger("agent_studio_detail")

SEC = 1_000_000_000
ERRO_NS = 8 * SEC            # quanto o erro fica à vista
QUIETA_NS = 120 * SEC        # sem fato
SOME_NS = 900 * SEC          # sem fato: sai da tela
FERRAMENTA_NS = 1800 * SEC   # ferramenta sem fim deixa de contar como em uso
GUARDA_NS = 1800 * SEC       # quanto as chamadas ficam na memória, para refazer a soma na recontagem
CHAMADA_NS = 300 * SEC       # chamadas e ações que a foto leva
CONTA_NS = 7 * 86400 * SEC   # até onde a contagem de tokens volta: sem limite, ela leria o histórico inteiro do disco
MAQUINA_NS = 86400 * SEC     # máquina sem dado há mais que isto sai da lista
PEDIDO_NS = 7 * 86400 * SEC  # pedido sem decisão há mais que isto deixa de contar
PERGUNTA_NS = 86400 * SEC    # pergunta da rodada mais velha que isto não segura mais a coordenadora: segue à vista, solta
FOLGA_NS = 60 * SEC          # a lista da outbox só derruba o pedido mais velho que ela por esta folga (a regra do proposals.py)
FUTURO_NS = 300 * SEC        # hora à frente do studio além disto: relógio errado, o fato é ignorado
BATIMENTO_NS = 60 * SEC      # a janela do `bpm`: respostas e ferramentas que terminaram no último minuto
MAX_SESSOES, MAX_PEDIDOS, MAX_ABERTAS, MAX_CHAMADAS, MAX_VISTOS, MAX_SUBS = 500, 2000, 200, 200, 200_000, 50

BATIDA_S = 15.0
ENVIO_S = 30.0               # cliente que não recebe nada por este tempo é desligado
CLIENTES = 8
FILA = 256
TIQUE_S = 1.0
RECONTA_S = 2.0

FERRAMENTA, ESPERANDO, ERRO, PENSANDO, QUIETA = "ferramenta", "esperando", "erro", "pensando", "quieta"

PROMPT, DECISAO, RESULTADO, CHAMADA, FALHA, CONCLUIU = "user_prompt", "tool_decision", "tool_result", "api_request", "api_error", "subagent_completed"
_CLAUDE = (PROMPT, DECISAO, RESULTADO, CHAMADA, FALHA, CONCLUIU)
_EVENTOS = {**{e: e for e in _CLAUDE}, **{f"claude_code.{e}": e for e in _CLAUDE}}
PROPOSTO, DECIDIDO = "oute.canal.proposed", "oute.canal.decided"
PERGUNTA, RESPOSTA, FECHADA = "oute.swarm.round.asked", "oute.swarm.round.answered", "oute.swarm.round.closed"
ABERTA, REMOVIDA = "oute.swarm.session.spawned", "oute.task.removed"   # quem abriu a sessão, e a tarefa que acabou
_GATE = (PROPOSTO, DECIDIDO, PERGUNTA, RESPOSTA, FECHADA, SNAPSHOT_EVENT, ABERTA, REMOVIDA)
_PROXY = "ai_memory.llm_request"   # o span do oute-llm-proxy: a única chamada que vai ao OpenRouter

_NOME = re.compile(r"[\w][\w .:/@#+\[\]-]{0,79}\Z")


def _nome(v):
    """Texto curto com cara de nome, ou `None`. O que não tem (quebra de linha, aspas, texto longo) não sai pelo canal."""
    v = str(v) if isinstance(v, (str, int)) and not isinstance(v, bool) else ""
    return v if _NOME.match(v) else None


def _int(v):
    try:
        return max(0, int(float(v)))
    except (TypeError, ValueError, OverflowError):
        return 0


def _usd(v):
    try:
        v = float(v)
    except (TypeError, ValueError):
        return 0.0
    return v if 0 <= v < 1e6 else 0.0


def _seq(a):
    return _int(a.get("event.sequence"))


class Sessao:
    __slots__ = ("id", "maquina", "tarefa", "rodada", "repo", "nome", "papel", "modelo", "modelo_ns", "contexto", "ultimo", "pensa", "respondeu",
                 "abertas", "fechadas", "resultado", "falhou", "falhou_visto", "estacao", "estacao_ns", "chamadas", "base", "soma", "corte", "suja", "abriu",
                 "issue", "pr", "fase", "slug", "subs", "pai", "fim")

    def __init__(self, sid):
        self.id = sid
        self.maquina = self.tarefa = self.rodada = self.repo = self.nome = self.papel = self.modelo = self.contexto = None
        self.ultimo = self.pensa = self.respondeu = self.resultado = self.falhou_visto = self.estacao_ns = self.modelo_ns = self.corte = 0
        self.falhou = False
        self.abriu = None               # o primeiro fato visto; a contagem no banco acha o da sessão que já vinha de antes
        self.abertas = {}               # tool_use_id -> (início, nome, estação)
        self.fechadas = OrderedDict()   # tool_use_id já terminado: a decisão que chegar depois não reabre
        self.estacao = est_mod.CLAUDE
        self.chamadas = deque()         # (hora, entrada, cache, saída, custo) das últimas `GUARDA_NS`
        self.base = None                # a soma do DuckDB antes do corte; `None` = ainda não contada
        self.soma = [0, 0, 0, 0.0]
        self.suja = True
        self.issue = self.pr = self.fase = self.slug = None
        self.subs = {}                  # agent_id -> `Sessao` do subagente: só para o grafo, os números dele somam na mãe
        self.pai, self.fim = None, 0    # do subagente: quem o abriu (`None` = a sessão) e a hora em que terminou


class Cliente:
    """A fila de uma conexão. Quem põe segura a trava do `Vivo`; quem tira é o laço de eventos."""

    def __init__(self, laco):
        self.laco, self.fila, self.atrasado, self.tem = laco, deque(), True, asyncio.Event()

    def poe(self, msg):
        if self.atrasado:
            return
        if len(self.fila) >= FILA:
            self.fila.clear()
            self.atrasado = True
        else:
            self.fila.append(msg)

    def acorda(self):
        with contextlib.suppress(RuntimeError):  # o laço já fechou (parada do serviço)
            self.laco.call_soon_threadsafe(self.tem.set)


def mensagem(evento, dado):
    return f"event: {evento}\ndata: {json.dumps(dado, ensure_ascii=False, separators=(',', ':'))}\n\n".encode()


class Vivo:
    def __init__(self, agora=time.time_ns):
        self.agora = agora
        self.trava = threading.RLock()
        self.sessoes = {}
        self.maquinas = {}               # host -> hora do último dado
        self.batimentos = {}             # host -> deque das horas
        self.pedidos = {}                # id -> (hora, host, sessão ou tarefa ou rodada)
        self.resolvidos = OrderedDict()  # id -> hora da decisão
        self.listas = {}                 # host -> (hora, ids) da última lista da outbox
        self.chamadas = deque(maxlen=MAX_CHAMADAS)
        self.acoes = deque(maxlen=MAX_CHAMADAS)   # ferramentas que terminaram e prompts
        self.ultima = 0                  # o último fato de qualquer sessão, para a tela sem ninguém trabalhando
        self.abertas_por = OrderedDict() # (rodada, nome da sessão) -> (hora, repositório, issue) do `session.spawned`
        self.removidas = OrderedDict()   # tarefa -> hora em que foi removida
        self.retratos = {}               # (evento, chave) -> (hora, título, estado, issues que o PR fecha), o mais novo do GitHub
        self.grafo = grafo_mod.Grafo()
        self.vistos = OrderedDict()      # dedupe_key -> hora do fato
        self.ordem = 0
        self.publicado = {}              # ("sessao"|"maquina", id) -> o que os clientes têm
        self.clientes = set()
        self._fim = threading.Event()
        self._thread = None

    # ------------------------------------------------ entrada
    def aplica(self, tabela, linhas):
        """As linhas de um lote já gravado. `linhas` são as do `otlp.py` (com `_attrs` e `_res`)."""
        agora = self.agora()
        with self.trava:
            fatos = []
            for r in linhas:
                t, host = r["time_unix_nano"], _nome(r.get("host_name"))
                if t > agora + FUTURO_NS:
                    continue
                t = min(t, agora)
                if host and t > self.maquinas.get(host, 0):
                    self.maquinas[host] = t
                if tabela == "logs" or (tabela == "spans" and r.get("name") == _PROXY):
                    fatos.append((t, r))
            if fatos:
                fatos.sort(key=lambda f: (f[0], _seq(f[1].get("_attrs") or {})))
                for t, r in fatos:
                    if tabela == "logs":
                        self._log(t, r, agora)
                    else:
                        self._proxy(t, r, agora)
            self._publica(agora)

    def _retrato(self, nome, a, t):
        """O que o kit leu do GitHub. O título é texto de fora: sai numa linha só, com teto."""
        lido = retratos_mod.parse(nome, a)
        if not lido or t < self.retratos.get((nome, lido[0]), (0,))[0]:
            return
        titulo = a.get("oute.issue.title" if nome == retratos_mod.ISSUE else "oute.pr.title")
        titulo = " ".join(titulo.split())[:160] if isinstance(titulo, str) else ""
        self.retratos[(nome, lido[0])] = (t, titulo or None, _nome(lido[1]["state"]), tuple(lido[1].get("closes", ())))

    def _novo(self, chave, t):
        if chave in self.vistos:
            return False
        self.vistos[chave] = t
        if len(self.vistos) > MAX_VISTOS:
            self.vistos.popitem(last=False)
        return True

    def _log(self, t, r, agora):
        nome, a, res = r.get("event_name") or "", r["_attrs"], r["_res"]
        if nome in _GATE:
            if agora - t <= PEDIDO_NS:
                self._gate(nome, t, r, a, res)
            return
        if nome in (retratos_mod.ISSUE, retratos_mod.PR):
            self._retrato(nome, a, t)
            return
        sid, ev = _nome(r.get("session_id")), _EVENTOS.get(nome)
        if not sid:
            return
        s = self.sessoes.get(sid)
        if ev:
            self.ultima = max(self.ultima, t)
        if agora - t > SOME_NS and not self._de_quem_espera(r, agora):
            # atrasado: não cria sessão nem muda estado; se é uma chamada de sessão viva, o total dela é contado de novo
            if s and ev == CHAMADA:
                s.suja = True
            return
        if not ev:
            if s:
                s.ultimo = max(s.ultimo, t)
            return
        if not self._novo(r["dedupe_key"], t):
            return
        if s is None:
            if len(self.sessoes) >= MAX_SESSOES:
                esperas = self._esperas(agora)
                del self.sessoes[min(self.sessoes.values(), key=lambda x: (self._presa(x, esperas), x.ultimo)).id]
            s = self.sessoes[sid] = Sessao(sid)
        self._origem(s, t, r, res)
        s.ultimo, s.abriu = max(s.ultimo, t), min(t, s.abriu or t)
        sub = bool(a.get("agent_id")) or str(a.get("query_source") or "").startswith("agent")   # o subagente soma na sessão mãe
        if a.get("agent_id"):
            self._sub(s, t, ev, a, agora)
        if ev == CONCLUIU:
            return
        if ev == PROMPT:
            s.pensa = max(s.pensa, t)
            self._em(s, est_mod.CLAUDE, t)
            self._acao(s, t, "prompt")
        elif ev == DECISAO:
            self._decisao(s, t, a, sub)
        elif ev == RESULTADO:
            self._resultado(s, t, a, sub, agora)
        elif ev == FALHA:
            if not sub:
                s.respondeu = max(s.respondeu, t)
        else:
            self._chamada_claude(s, t, a, sub)

    def _sub(self, s, t, ev, a, agora):
        """O mesmo fato, visto pelo subagente: ele é uma execução do grafo, com o próprio estado."""
        aid = _nome(a.get("agent_id"))
        if not aid:
            return
        x = s.subs.get(aid)
        if x is None:
            if len(s.subs) >= MAX_SUBS:
                del s.subs[min(s.subs, key=lambda k: s.subs[k].ultimo)]
            x = s.subs[aid] = Sessao(f"{s.id}/{aid}")
            x.papel = "subagente"
        if t >= x.ultimo:
            x.maquina, x.pai = s.maquina, _nome(a.get("parent_agent_id"))
        x.nome = x.nome or _nome(a.get("agent.name")) or _nome(a.get("agent_type"))
        x.abriu = min(t, x.abriu or t)
        if ev == CONCLUIU:
            x.fim = max(x.fim, t)
            x.abriu = min(x.abriu, max(0, t - _int(a.get("duration_ms")) * 1_000_000))
        x.ultimo = max(x.ultimo, t)
        if ev == DECISAO:
            self._decisao(x, t, a, False)
        elif ev == RESULTADO:
            self._termina(x, t, a, False, agora)
        elif ev in (CHAMADA, FALHA):
            x.respondeu = max(x.respondeu, t)
            if ev == CHAMADA and t >= x.modelo_ns:
                x.modelo_ns, x.modelo = t, _nome(a.get("model")) or x.modelo

    @staticmethod
    def _em(s, estacao, t):
        if t >= s.estacao_ns:
            s.estacao, s.estacao_ns = estacao, t

    @staticmethod
    def _origem(s, t, r, res):
        if t < s.ultimo:
            return
        s.maquina, s.repo = _nome(r.get("host_name")) or s.maquina, _nome(r.get("oute_repo")) or s.repo
        s.tarefa, s.rodada = _nome(r.get("oute_task_id")) or s.tarefa, _nome(r.get("oute_swarm_round")) or s.rodada
        issue, pr, fase = _nome(res.get("oute.task.issue")), _nome(res.get("oute.task.pr")), res.get("oute.phase")
        s.nome = f"PR {pr}" if pr else f"Issue {issue}" if issue else _nome(res.get("oute.task.slug")) or s.nome
        s.issue, s.pr, s.fase, s.slug = number(res.get("oute.task.issue")), number(res.get("oute.task.pr")), fase, _nome(res.get("oute.swarm.session"))
        if res.get("oute.swarm.step"):
            s.papel = "revisora"
        elif fase == "qa":
            s.papel = "auditora"
        elif pr and fase == "build":
            s.papel = "corretora"
        elif res.get("oute.swarm.session") or fase == "build":
            s.papel = "autora"
        else:
            s.papel = "coordenadora" if s.rodada else "avulsa"

    def _decisao(self, s, t, a, sub):
        uso = a.get("tool_use_id")
        if a.get("decision") != "accept":
            if uso:
                s.abertas.pop(uso, None)
            if not sub and a.get("source") != "user_abort":   # recusada: a recusa volta para o modelo, que pensa de novo
                s.pensa = max(s.pensa, t)
            return
        nome, estacao = self._ferramenta(a)
        self._em(s, estacao, t)
        if uso and uso not in s.fechadas:
            s.abertas[uso] = (t, nome, estacao)
            if len(s.abertas) > MAX_ABERTAS:
                del s.abertas[min(s.abertas, key=lambda k: s.abertas[k][0])]

    @staticmethod
    def _ferramenta(a):
        """(nome que a tela mostra, estação). Ferramenta de MCP aparece pelo servidor. O comando morre aqui."""
        nome, p = _nome(a.get("tool_name")) or "ferramenta", a.get("tool_parameters")
        if isinstance(p, str):
            try:
                p = json.loads(p)
            except ValueError:
                p = None
        p = p if isinstance(p, dict) else {}
        servidor = _nome(p.get("mcp_server_name")) or (_nome(nome.split("__")[1]) if nome.startswith("mcp__") and nome.count("__") >= 2 else None)
        return servidor or nome, est_mod.da_ferramenta(nome, servidor, p.get("full_command") or p.get("bash_command"))

    def _termina(self, s, t, a, sub, agora):
        """A ferramenta terminou. -> (nome, estação)."""
        uso = a.get("tool_use_id")
        aberta = s.abertas.pop(uso, None) if uso else None
        if uso:
            s.fechadas[uso] = True
            if len(s.fechadas) > MAX_ABERTAS:
                s.fechadas.popitem(last=False)
        if t >= s.resultado:
            s.resultado, s.falhou = t, str(a.get("success")).lower() == "false"
            if s.falhou:
                s.falhou_visto = agora if agora - t < 60 * SEC else t
        nome, onde = aberta[1:] if aberta else self._ferramenta(a)
        self._em(s, onde, t)
        if not sub:
            s.pensa = max(s.pensa, t)
        return nome, onde

    def _resultado(self, s, t, a, sub, agora):
        nome, onde = self._termina(s, t, a, sub, agora)
        self._acao(s, t, "ferramenta", ferramenta=nome, estacao=onde, ok=str(a.get("success")).lower() != "false", duracao_ms=_int(a.get("duration_ms")))
        self._bate(s.maquina, t)

    def _chamada_claude(self, s, t, a, sub):
        entrada, cache, saida = _int(a.get("input_tokens")), _int(a.get("cache_read_tokens")), _int(a.get("output_tokens"))
        cheia = entrada + cache + _int(a.get("cache_creation_tokens"))
        conta = (cheia, cache, saida, _usd(a.get("cost_usd")))
        s.chamadas.append((t, *conta))
        if t >= s.corte:
            s.soma = [x + y for x, y in zip(s.soma, conta)]
        else:
            s.suja = True
        if not sub:
            if t >= s.modelo_ns:
                s.modelo_ns, s.modelo, s.contexto = t, _nome(a.get("model")) or s.modelo, cheia
            s.respondeu = max(s.respondeu, t)
            self._em(s, est_mod.CLAUDE, t)
        self._bate(s.maquina, t)
        self._chamada({"sessao": s.id, "maquina": s.maquina, "destino": "claude", "entrada": cheia, "saida": saida},
                      t - _int(a.get("duration_ms")) * 1_000_000, t)

    def _proxy(self, t, r, agora):
        fim = min(r.get("end_unix_nano") or t, agora)
        if agora - fim > SOME_NS or not self._novo(r["dedupe_key"], fim):
            return
        entrada = sum(_int(r.get(k)) for k in ("input_tokens", "cache_read_tokens", "cache_creation_tokens"))
        self._chamada({"sessao": None, "maquina": _nome(r.get("host_name")), "destino": "openrouter", "entrada": entrada,
                       "saida": _int(r.get("output_tokens"))}, t, fim)

    def _acao(self, s, t, tipo, **dado):
        if self.agora() - t > SOME_NS:   # fato antigo de quem espera: conta para o estado, não é novidade
            return
        a = {"sessao": s.id, "maquina": s.maquina, "acao": tipo, "hora": iso(t), **dado}
        self.acoes.append((t, a))
        self._fato("acao", acao=a)

    def _chamada(self, c, inicio, fim):
        if self.agora() - fim > SOME_NS:
            return
        c = {**c, "inicio": iso(max(0, inicio)), "fim": iso(fim)}
        self.chamadas.append((fim, c))
        self._fato("chamada", chamada=c)

    def _bate(self, host, t):
        if host:
            self.batimentos.setdefault(host, deque(maxlen=2000)).append(t)

    def _gate(self, nome, t, r, a, res):
        host = _nome(r.get("host_name"))
        pega = lambda k: a.get(k) if a.get(k) is not None else res.get(k)  # noqa: E731
        if nome == SNAPSHOT_EVENT:
            try:
                ids = json.loads(pega("oute.canal.ids") or "[]")
            except (TypeError, ValueError):
                return
            if host and isinstance(ids, list) and len(ids) <= SNAPSHOT_MAX and all(isinstance(i, str) for i in ids) \
                    and t >= self.listas.get(host, (0,))[0]:
                self.listas[host] = (t, set(ids))
            return
        rodada = _nome(pega("oute.swarm.round"))
        if nome in (ABERTA, REMOVIDA):
            onde = self.abertas_por if nome == ABERTA else self.removidas
            chave = (rodada, _nome(pega("oute.swarm.session"))) if nome == ABERTA else _nome(pega("oute.task.id"))
            valor = (t, _nome(pega("oute.swarm.repo")), number(pega("oute.swarm.issue"))) if nome == ABERTA else (t,)
            if chave and (nome == REMOVIDA or all(chave)) and valor[0] >= onde.get(chave, (0,))[0]:
                onde[chave] = valor
                if len(onde) > MAX_PEDIDOS:
                    onde.popitem(last=False)
            return
        chave = _nome(pega("oute.canal.id")) if nome in (PROPOSTO, DECIDIDO) else rodada and f"rodada:{rodada}"
        if not chave:
            return
        if nome in (PROPOSTO, PERGUNTA):
            if t > self.resolvidos.get(chave, -1) and (chave not in self.pedidos or nome == PERGUNTA):
                dona = _nome(pega("oute.canal.sessao")) or _nome(r.get("session_id")) if nome == PROPOSTO else _nome(r.get("session_id")) or rodada
                self.pedidos[chave] = (t, host, dona)
                if len(self.pedidos) > MAX_PEDIDOS:
                    del self.pedidos[min(self.pedidos, key=lambda k: self.pedidos[k][0])]
            return
        # um pedido decidido não volta; a pergunta seguinte da mesma rodada, sim
        fim = t if nome in (RESPOSTA, FECHADA) else 2**63
        self.resolvidos[chave] = max(fim, self.resolvidos.get(chave, 0))
        if len(self.resolvidos) > MAX_PEDIDOS:
            self.resolvidos.popitem(last=False)
        if chave in self.pedidos and self.pedidos[chave][0] <= fim:
            del self.pedidos[chave]

    # ------------------------------------------------ cálculo
    def segura(self, k, agora):
        """O pedido ainda prende quem o fez? A pergunta velha não: a rodada seguiu sem a resposta, e a ligação com ela é deduzida."""
        return not k.startswith("rodada:") or agora - self.pedidos[k][0] <= PERGUNTA_NS

    def _donas(self, agora):
        return {p[2] for k, p in self.pedidos.items() if p[2] and self.segura(k, agora)}

    def _esperas(self, agora):
        """Quem tem pedido sem decisão -> a hora do mais velho."""
        esperas = {}
        for k, (t, _, dona) in self.pedidos.items():
            if dona and self.segura(k, agora):
                esperas[dona] = min(t, esperas.get(dona, t))
        return esperas

    def espera_de(self, s, dona):
        """`declared` se o pedido diz a sessão, `inferred` se só diz a rodada (quem pergunta é a coordenadora), `None` se não é dela."""
        if dona in (s.id, s.tarefa):
            return "declared"
        return "inferred" if s.papel == "coordenadora" and s.rodada == dona else None

    def _presa(self, s, esperas):
        return not self.terminou(s) and any(self.espera_de(s, k) for k in (s.id, s.tarefa, s.rodada) if k and k in esperas)

    def terminou(self, s):
        """A hora em que a tarefa da sessão foi removida, ou 0. Fato depois disso é uma volta."""
        t = self.removidas.get(s.tarefa, (0,))[0] if s.tarefa else 0
        return t if t >= s.ultimo else 0

    def _de_quem_espera(self, r, agora):
        donas = self._donas(agora)
        sem_nome = not r["_res"].get("oute.swarm.session")
        return bool(donas & {r.get("session_id"), r.get("oute_task_id"), r.get("oute_swarm_round") if sem_nome else None})

    def _limpa(self, agora):
        for k, (t, host, _) in list(self.pedidos.items()):
            hora, ids = self.listas.get(host, (0, ()))
            sem_arquivo = not k.startswith("rodada:") and t < hora - FOLGA_NS and k not in ids
            if agora - t > PEDIDO_NS or sem_arquivo:
                del self.pedidos[k]
        esperas = self._esperas(agora)
        some = lambda s: agora - s.ultimo > SOME_NS and not self._aberta(s, agora)  # noqa: E731
        for k in [k for k, s in self.sessoes.items() if some(s) and not self._presa(s, esperas)]:
            del self.sessoes[k]
        for s in self.sessoes.values():
            for k in [k for k, x in s.subs.items() if some(x)]:
                del s.subs[k]
            while s.chamadas and agora - s.chamadas[0][0] > GUARDA_NS:
                s.chamadas.popleft()
        while self.vistos and agora - next(iter(self.vistos.values())) > SOME_NS + FUTURO_NS:
            self.vistos.popitem(last=False)
        for fila in (self.chamadas, self.acoes):
            while fila and agora - fila[0][0] > CHAMADA_NS:
                fila.popleft()
        for h in [h for h, t in self.maquinas.items() if agora - t > MAQUINA_NS]:
            del self.maquinas[h]
            self.batimentos.pop(h, None)
        return esperas

    @staticmethod
    def _aberta(s, agora):
        """A ferramenta em uso que começou por último (no mesmo instante, a que chegou por último): `(início, nome, estação)` ou `None`."""
        return max((f for f in reversed(s.abertas.values()) if agora - f[0] <= FERRAMENTA_NS), default=None, key=lambda f: f[0])

    def _estado(self, s, agora, espera):
        """-> (estado, desde, nome da ferramenta, estação)."""
        f = self._aberta(s, agora)
        nome, onde = (f[1], f[2]) if f else (None, s.estacao)
        if espera is not None:
            return ESPERANDO, espera, nome, onde
        if s.falhou and agora - s.falhou_visto < ERRO_NS:
            return ERRO, s.resultado, nome, s.estacao
        if f:
            return FERRAMENTA, f[0], nome, onde
        if s.pensa > s.respondeu and agora - s.ultimo < QUIETA_NS:
            return PENSANDO, s.pensa, None, est_mod.CLAUDE
        return QUIETA, s.ultimo, None, onde

    def _publico(self, s, agora, esperas):
        espera = next((esperas[k] for k in (s.id, s.tarefa, s.papel == "coordenadora" and s.rodada) if k and k in esperas), None)
        estado, desde, ferramenta, onde = self._estado(s, agora, espera)
        tokens = None if s.base is None else dict(zip(("entrada", "cache", "saida"), (b + x for b, x in zip(s.base[:3], s.soma))))
        return {"id": s.id, "maquina": s.maquina, "nome": s.nome, "papel": s.papel, "repo": s.repo, "modelo": s.modelo, "estado": estado,
                "ferramenta": ferramenta, "estacao": onde, "contexto": s.contexto, "desde": iso(desde), "abriu": iso(s.abriu),
                "tokens": tokens, "custo": None if s.base is None else round(s.base[3] + s.soma[3], 6), "kb": None}

    def _maquina(self, host, agora):
        b = self.batimentos.get(host, ())
        return {"id": host, "bpm": sum(1 for t in b if agora - t < BATIMENTO_NS), "esperando": sum(1 for p in self.pedidos.values() if p[1] == host)}

    # ------------------------------------------------ saída
    def _fato(self, tipo, **dado):
        self.ordem += 1
        if self.clientes:
            msg = mensagem("fato", {"ordem": self.ordem, "tipo": tipo, **dado})
            for c in self.clientes:
                c.poe(msg)

    def _publica(self, agora):
        """Compara o estado de agora com o que os clientes têm e manda só o que mudou."""
        esperas = self._limpa(agora)
        novo = {("sessao", s.id): self._publico(s, agora, esperas) for s in self.sessoes.values()}
        novo.update({("maquina", h): self._maquina(h, agora) for h in self.maquinas})
        antes, self.publicado = self.publicado, novo
        for (tipo, k), v in novo.items():
            if antes.get((tipo, k)) != v:
                self._fato(tipo, **{tipo: self._com_hora(v) if tipo == "maquina" else v})
        for tipo, k in antes.keys() - novo.keys():
            self._fato("saiu", de=tipo, id=k)
        nos, ligas = grafo_mod.calcula(self, {k: v for (tipo, k), v in novo.items() if tipo == "sessao"}, agora)
        self.grafo.atualiza(nos, ligas, agora, self._fato, lambda: self.ordem + 1)
        for c in self.clientes:
            c.acorda()

    def _com_hora(self, m):
        return {"id": m["id"], "ultimo_dado": iso(self.maquinas[m["id"]]), "bpm": m["bpm"], "esperando": m["esperando"]}

    def tique(self):
        """O que muda só com o passar do tempo: o erro que sai, a sessão que fica quieta, a que some."""
        with self.trava:
            self._publica(self.agora())

    def foto(self):
        with self.trava:
            agora = self.agora()
            self._publica(agora)
            por = lambda tipo: [v for (t, _), v in sorted(self.publicado.items()) if t == tipo]  # noqa: E731
            return {"ordem": self.ordem, "agora": iso(agora), "maquinas": [self._com_hora(m) for m in por("maquina")], 
                    "sessoes": sorted(por("sessao"), key=lambda s: (s["abriu"], s["id"])), "ultima_sessao": iso(self.ultima) if self.ultima else None,
                    "chamadas": [c for _, c in self.chamadas], "acoes": [a for _, a in self.acoes],
                    "grafo": self.grafo.foto()}

    def batida(self):
        with self.trava:
            return mensagem("batida", {"agora": iso(self.agora()), "maquinas": [{"id": h, "ultimo_dado": iso(t)} for h, t in sorted(self.maquinas.items())]})

    # ------------------------------------------------ clientes
    def entra(self):
        """Uma vaga para a conexão, ou `None` se as `CLIENTES` estão ocupadas."""
        with self.trava:
            if len(self.clientes) >= CLIENTES:
                return None
            c = Cliente(asyncio.get_running_loop())
            self.clientes.add(c)
            return c

    def sai(self, c):
        with self.trava:
            self.clientes.discard(c)

    def tira(self, c):
        """O que mandar agora: a foto, se o cliente acabou de entrar ou ficou para trás; senão, a fila."""
        with self.trava:
            c.tem.clear()
            if c.atrasado:
                foto = self.foto()   # publica antes, com o cliente ainda atrasado: nada entra na fila em dobro
                c.fila.clear()
                c.atrasado = False
                return mensagem("foto", foto)
            msgs = b"".join(c.fila)
            c.fila.clear()
            return msgs

    # ------------------------------------------------ banco
    def aquece(self, store):
        """Na subida: os fatos dos últimos 15 minutos, os pedidos sem decisão e a hora do último dado de cada máquina."""
        agora = self.agora()
        nomes = tuple(_EVENTOS)

        def le(con):
            marcas = lambda xs: ",".join("?" * len(xs))  # noqa: E731
            cols = "dedupe_key, time_unix_nano, host_name, session_id, oute_task_id, oute_swarm_round, oute_repo, event_name, attributes, resource_attributes"
            q = "SELECT {} FROM {} WHERE time_unix_nano >= ? AND event_name IN ({})"
            linhas = con.execute(q.format(cols, "logs", marcas(nomes)), [agora - SOME_NS, *nomes]).fetchall()
            # a cópia pequena dos eventos do Oute: uma semana de `logs` traria do disco os atributos dela inteira
            do_oute = cols.replace("session_id", "NULL").replace("oute_repo", "NULL").replace("resource_attributes", "NULL")
            linhas += con.execute(q.format(do_oute, EVENTS, marcas(_GATE)), [agora - PEDIDO_NS, *_GATE]).fetchall()
            hosts = con.execute("SELECT host_name, max(time_unix_nano) FROM logs WHERE time_unix_nano >= ? AND host_name IS NOT NULL GROUP BY 1",
                                [agora - MAQUINA_NS]).fetchall()
            ultima = con.execute(f"SELECT max(time_unix_nano) FROM logs WHERE time_unix_nano >= ? AND session_id IS NOT NULL AND event_name IN ({marcas(nomes)})",
                                 [agora - PEDIDO_NS, *nomes]).fetchone()[0]
            return [dict(zip(cols.split(", "), x)) for x in linhas], hosts, ultima

        linhas, hosts, ultima = store.read_free(le, "pulso")
        fotos = store.read_free(lambda con: list(retratos_mod.latest(con)), "pulso")
        for r in linhas:
            r["_attrs"], r["_res"] = json.loads(r.pop("attributes") or "{}"), json.loads(r.pop("resource_attributes") or "{}")
        with self.trava:
            self.ultima = max(self.ultima, min(ultima or 0, agora))
            for h, t in hosts:
                if _nome(h) and t <= agora + FUTURO_NS:
                    self.maquinas[h] = max(self.maquinas.get(h, 0), min(t, agora))
            for nome, a, t in fotos:
                self._retrato(nome, a, t)
            self.aplica("logs", linhas)
        self._aquece_presas(store, agora)

    def _aquece_presas(self, store, agora):
        """Quem espera o Bardi há mais de 15 minutos também volta: os últimos fatos de cada sessão com pedido aberto."""
        with self.trava:
            donas = sorted(self._donas(agora))
        if not donas:
            return
        cols = "dedupe_key, time_unix_nano, host_name, session_id, oute_task_id, oute_swarm_round, oute_repo, event_name, attributes, resource_attributes"
        nomes, marcas = tuple(_EVENTOS), ",".join("?" * len(donas))
        sql = (f"SELECT {cols} FROM logs WHERE time_unix_nano >= ? AND session_id IS NOT NULL AND event_name IN ({','.join('?' * len(nomes))}) "
               f"AND (session_id IN ({marcas}) OR oute_task_id IN ({marcas}) OR (oute_swarm_round IN ({marcas}) "
               "AND json_extract_string(resource_attributes, '$.\"oute.swarm.session\"') IS NULL)) "
               "QUALIFY row_number() OVER (PARTITION BY session_id ORDER BY time_unix_nano DESC) <= 50")
        linhas = store.read_free(lambda con: con.execute(sql, [agora - PEDIDO_NS, *nomes, *donas, *donas, *donas]).fetchall(), "pulso")
        linhas = [dict(zip(cols.split(", "), x)) for x in linhas]
        for r in linhas:
            r["_attrs"], r["_res"] = json.loads(r.pop("attributes") or "{}"), json.loads(r.pop("resource_attributes") or "{}")
        self.aplica("logs", linhas)

    def reconta(self, store):
        """O total de tokens das sessões novas ou com chamada atrasada, lido do DuckDB até o corte."""
        with self.trava:
            corte = self.agora() - SOME_NS
            ids = [s.id for s in self.sessoes.values() if s.suja]
            for i in ids:
                self.sessoes[i].suja = False
        if not ids:
            return
        num = lambda k: f"COALESCE(sum(TRY_CAST(json_extract_string(attributes, '$.{k}') AS BIGINT)), 0)"  # noqa: E731
        ev = [k for k, v in _EVENTOS.items() if v == CHAMADA]
        sql = (f"SELECT session_id, {num('input_tokens')} + {num('cache_read_tokens')} + {num('cache_creation_tokens')}, {num('cache_read_tokens')}, "
               f"{num('output_tokens')}, COALESCE(sum(TRY_CAST(json_extract_string(attributes, '$.cost_usd') AS DOUBLE)), 0), min(time_unix_nano) FROM logs WHERE session_id IN ({','.join('?' * len(ids))}) AND event_name IN (?, ?) AND time_unix_nano >= ? AND time_unix_nano < ? GROUP BY 1")
        try:
            lido = {r[0]: r[1:] for r in store.read_free(lambda con: con.execute(sql, [*ids, *ev, corte - CONTA_NS, corte]).fetchall(), "pulso")}
        except Exception:
            with self.trava:
                for i in ids:
                    if i in self.sessoes:
                        self.sessoes[i].suja = True
            raise
        with self.trava:
            for i in ids:
                if s := self.sessoes.get(i):
                    *base, primeiro = lido.get(i, (0, 0, 0, 0.0, s.abriu))
                    s.base, s.corte, s.abriu = [*map(int, base[:3]), float(base[3])], corte, min(s.abriu, primeiro)
                    s.soma = [sum(c[n] for c in s.chamadas if c[0] >= corte) for n in (1, 2, 3, 4)]
            self._publica(self.agora())

    # ------------------------------------------------ rotina
    def inicia(self, store, aviso):
        self._thread = threading.Thread(target=self._laco, args=(store, aviso), name="pulso", daemon=True)
        self._thread.start()

    def _laco(self, store, aviso):
        def tenta(o_que, fn, *args):
            try:
                fn(*args)
                return True
            except Exception as e:  # noqa: BLE001 — o Pulso nunca derruba o serviço
                detail.exception("pulso: %s falhou", o_que)
                aviso("pulso-failed", "pulso: %s falhou: %s", o_que, type(e).__name__)
                return False

        frio, proxima = True, 0.0
        while not self._fim.is_set():
            if time.monotonic() >= proxima:
                ok = tenta("refazer o estado", self.aquece, store) if frio else True
                frio = frio and not ok
                ok = tenta("contar tokens", self.reconta, store) and ok
                proxima = time.monotonic() + (RECONTA_S if ok else 30.0)
            tenta("atualizar", self.tique)
            self._fim.wait(TIQUE_S)

    def para(self):
        self._fim.set()
        if self._thread:
            self._thread.join(timeout=5)


class Fluxo(Response):
    """A resposta SSE de um cliente. Termina quando ele sai, quando não recebe por `ENVIO_S`, quando perde o login (conferido a
    cada batida) ou quando o serviço está parando: conexão aberta seguraria a parada, e com ela o fechamento do DuckDB."""

    media_type = "text/event-stream"

    def __init__(self, vivo, cliente, pode, parando, headers):
        self.vivo, self.cliente, self.pode, self.parando = vivo, cliente, pode, parando
        self.status_code, self.background = 200, None
        self.init_headers(headers)

    async def __call__(self, scope, receive, send):
        async def ouve():
            while (await receive())["type"] != "http.disconnect":
                pass

        async def manda(corpo, mais=True):
            await asyncio.wait_for(send({"type": "http.response.body", "body": corpo, "more_body": mais}), ENVIO_S)

        saiu = asyncio.create_task(ouve())
        try:
            await send({"type": "http.response.start", "status": 200, "headers": [h for h in self.raw_headers if h[0] != b"content-length"]})
            await manda(b"retry: 3000\n\n")
            batida = time.monotonic() + BATIDA_S
            while not saiu.done() and not self.parando():
                if msgs := self.vivo.tira(self.cliente):
                    await manda(msgs)
                if time.monotonic() >= batida:
                    if not self.pode():
                        break
                    await manda(self.vivo.batida())
                    batida = time.monotonic() + BATIDA_S
                with contextlib.suppress(TimeoutError):
                    await asyncio.wait_for(self.cliente.tem.wait(), 1.0)
            if not saiu.done():
                await manda(b"", False)
        except (OSError, TimeoutError):
            pass   # o cliente foi embora ou parou de ler
        finally:
            self.vivo.sai(self.cliente)
            saiu.cancel()


def monta(app, auth, tel, vivo, cabecalhos):
    """As duas rotas. `app.state.parando` diz se o serviço está parando (o `__main__` liga ao uvicorn)."""
    app.state.parando = lambda: False

    @app.get("/v1/pulso")
    async def v1_pulso(request: Request):
        """A foto em JSON, com a credencial de leitura."""
        if not auth.reader(request):
            tel.warn("unauthorized", "recusado: token ausente ou errado (pulso)")
            return JSONResponse({"message": "unauthorized"}, status_code=401)
        return JSONResponse(await run_in_threadpool(vivo.foto), headers={"Cache-Control": "no-store"})

    @app.get("/pulso/eventos")
    async def eventos(request: Request):
        if not auth.reader(request):
            return RedirectResponse("/login?next=" + quote("/pulso", safe=""), status_code=303, headers=cabecalhos)
        cliente = vivo.entra()
        if cliente is None:
            return JSONResponse({"message": f"já há {CLIENTES} telas ao vivo abertas"}, status_code=503, headers={**cabecalhos, "Retry-After": "30"})
        return Fluxo(vivo, cliente, lambda: auth.reader(request), lambda: app.state.parando(), {**cabecalhos, "X-Accel-Buffering": "no"})
