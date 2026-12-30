/* A vista em grafo do Pulso (oute-studio#18). Sem biblioteca: HTML para os nós, SVG para as ligações, canvas para o mapa pequeno.
   A primeira parte é só conta (quem fica onde, o que trava o quê) e o teste a chama direto. A segunda desenha e cuida da câmera.
   O dado vem do `pulso.js`, que é dono do canal. Tudo o que vem de evento entra com `textContent`.

   Forma é o tipo e cor é o estado. Cada issue tem a própria faixa: fato novo só mexe na altura dela, nunca na horizontal das outras.
   Ligação de agente, e a que cruza faixas, só aparece no foco. */
(function (raiz) {
  "use strict";
  const L = 216, A = 76, GX = 56, GY = 16, MARGEM = 18, TOPO = 52, ENTRE = 30, ABERTOS = 300, LEGIVEL = .85;
  const FECHADO = {w: 420, h: 128};

  // ------------------------------------------------ conta
  const novo = () => ({nos: new Map(), ligas: new Map()});
  function daFoto(f) {
    const g = novo();
    for (const n of f.nodes) g.nos.set(n.id, n);
    for (const e of f.edges) g.ligas.set(e.id, e);
    return g;
  }
  /* Uma mudança do canal. Devolve "forma" (o desenho muda), "dado" (só texto) ou "" (repetida ou de nó que não existe). */
  function aplica(g, d) {
    if (d.tipo === "edge.upsert") { g.ligas.set(d.edge.id, d.edge); return "forma"; }
    if (d.tipo === "edge.remove") return g.ligas.delete(d.id) ? "forma" : "";
    if (d.tipo === "node.upsert") {
      if ((g.nos.get(d.node.id)?.rev || 0) >= d.node.rev) return "";
      g.nos.set(d.node.id, d.node);
      return "forma";
    }
    const n = g.nos.get(d.id);
    if (!n || d.rev <= n.rev) return "";
    if (d.tipo === "node.remove") { g.nos.delete(d.id); return "forma"; }
    if (d.tipo === "metric") {
      g.nos.set(d.id, {...n, rev: d.rev, data: {...n.data, tokens: d.tokens, cost_usd: d.cost_usd, duration_ms: d.duration_ms}});
      return "dado";
    }
    if (d.tipo !== "node.patch") return "";
    g.nos.set(d.id, {...n, ...d.set, rev: d.rev, data: {...n.data, ...d.set.data}});
    return "forma";
  }

  function indice(g) {
    const sai = new Map(), entra = new Map(), poe = (m, k, e) => { const l = m.get(k); if (l) l.push(e); else m.set(k, [e]); };
    for (const e of g.ligas.values()) if (g.nos.has(e.from) && g.nos.has(e.to)) { poe(sai, e.from, e); poe(entra, e.to, e); }
    return {sai: id => sai.get(id) || [], entra: id => entra.get(id) || []};
  }

  /* Em que faixa e grupo cada nó fica. A faixa é a issue; o que não tem issue ganha a sua, no grupo "Sem issue". */
  function faixas(g, ix) {
    const de = new Map(), nos = [...g.nos.values()];
    const cedo = (a, b) => a < b ? -1 : a > b ? 1 : 0;
    const quem = (id, visto = new Set()) => {
      if (de.has(id)) return de.get(id);
      const n = g.nos.get(id);
      let f = id;
      visto.add(id);
      if (n.kind === "agent") f = "equipe";
      else if (n.kind === "run") {
        const pais = ix.entra(id).filter(e => e.kind === "SPAWNED").map(e => e.from).sort(cedo), issue = pais.find(p => g.nos.get(p).kind === "issue");
        const mae = n.data.type === "subagent" && pais.find(p => !visto.has(p));
        f = issue || (mae ? quem(mae, visto) : id);
      } else if (n.kind === "artifact" || n.kind === "gate") {
        const vem = k => ix.entra(id).filter(e => k.includes(e.kind)).map(e => e.from).sort(cedo).find(p => !visto.has(p));
        const run = vem(["PRODUCES"]) || vem(["CONSUMES", "ASKS"]);
        if (run) f = quem(run, visto);
      }
      de.set(id, f);
      return f;
    };
    for (const n of nos) quem(n.id);
    return de;
  }
  function grupoDa(g, faixa) {
    if (faixa === "equipe") return "equipe";
    const n = g.nos.get(faixa);
    return n.kind === "issue" ? n.group || `repo:${n.data.repo}` : "soltas";
  }
  const tituloDo = id => id === "equipe" ? "Equipe" : id === "soltas" ? "Sem issue" : id.replace(/^repo:/, "");

  /* `ordem` guarda a vez em que cada nó apareceu: quem chega vai para o fim da própria coluna, e ninguém troca de lugar. */
  function organiza(g, fechados, ordem) {
    const ix = indice(g), de = faixas(g, ix);
    for (const id of ordem.keys()) if (!g.nos.has(id)) ordem.delete(id);
    const hora = n => n.data.started_at || n.data.since || "";
    let vez = Math.max(0, ...ordem.values());
    for (const n of [...g.nos.values()].filter(n => !ordem.has(n.id)).sort((a, b) => hora(a) < hora(b) ? -1 : hora(a) > hora(b) ? 1 : a.id < b.id ? -1 : 1)) ordem.set(n.id, ++vez);
    const nos = [...g.nos.values()].sort((a, b) => ordem.get(a.id) - ordem.get(b.id));

    const grupos = new Map(), daFaixa = new Map();
    for (const n of nos) {
      const f = de.get(n.id);
      if (!daFaixa.has(f)) {
        daFaixa.set(f, []);
        const k = grupoDa(g, f);
        if (!grupos.has(k)) grupos.set(k, {id: k, titulo: tituloDo(k), faixas: [], ids: []});
        grupos.get(k).faixas.push(f);
      }
      daFaixa.get(f).push(n);
      grupos.get(grupoDa(g, f)).ids.push(n.id);
    }
    const lugar = k => k === "equipe" ? 0 : k === "soltas" ? 2 : 1;
    const pos = new Map(), lista = [...grupos.values()].sort((a, b) => lugar(a.id) - lugar(b.id));
    const leitoras = new Set([...g.ligas.values()].filter(e => e.kind === "CONSUMES").map(e => e.from));
    let y = 0, larga = 0;
    for (const gr of lista) {
      gr.x = 0; gr.y = y; gr.fechado = fechados.has(gr.id);
      if (gr.fechado) Object.assign(gr, FECHADO);
      else {
        let alto = 0, w = L;
        for (const f of gr.faixas) {
          const cheia = new Map(), col = new Map(), membros = daFaixa.get(f), temIssue = g.nos.get(f)?.kind === "issue";
          const coluna = (n, fundo = 0) => {
            if (col.has(n.id)) return col.get(n.id);
            let c = temIssue ? 1 : 0;
            if (gr.id === "equipe") c = gr.colunas = (gr.colunas ?? -1) + 1;
            else if (n.kind === "issue") c = 0;
            else if (n.kind === "artifact") c = 2;
            else if (leitoras.has(n.id)) c = 3;
            else if (fundo < 30) {
              const mae = ix.entra(n.id).find(e => (e.kind === "ASKS" || (e.kind === "SPAWNED" && n.data.type === "subagent")) && de.get(e.from) === f);
              if (mae) c = coluna(g.nos.get(mae.from), fundo + 1) + 1;
            }
            col.set(n.id, c);
            return c;
          };
          let linhas = 1;
          for (const n of membros) {
            let c = coluna(n), l = 0;
            if (gr.id === "equipe") { l = Math.floor(c / 5); c %= 5; }
            else { l = cheia.get(c) || 0; cheia.set(c, l + 1); }
            pos.set(n.id, [MARGEM + c * (L + GX), y + TOPO + alto + l * (A + GY)]);
            linhas = Math.max(linhas, l + 1);
            w = Math.max(w, c * (L + GX) + L);
          }
          alto += linhas * (A + GY);
        }
        gr.w = w + 2 * MARGEM;
        gr.h = TOPO + alto - GY + MARGEM;
      }
      larga = Math.max(larga, gr.w);
      y += gr.h + ENTRE;
    }
    for (const gr of lista) if (!gr.fechado) gr.w = larga;
    return {pos, grupos: lista, faixa: de, w: larga, h: Math.max(0, y - ENTRE), ix};
  }

  /* Grupos que se fecham sozinhos acima de `ABERTOS` nós: primeiro os sem trabalho vivo, do maior para o menor. */
  const VIVO = new Set(["running", "waiting", "failed"]);
  function fechaSozinhos(g, grupos, fechados, mexidos) {
    let abertos = grupos.reduce((n, x) => n + (fechados.has(x.id) ? 0 : x.ids.length), 0);
    const vivos = x => x.ids.filter(i => VIVO.has(g.nos.get(i).status)).length;
    const fila = grupos.filter(x => !fechados.has(x.id) && !mexidos.has(x.id) && x.id !== "equipe").map(x => [vivos(x) ? 1 : 0, -x.ids.length, x]).sort((a, b) => a[0] - b[0] || a[1] - b[1]);
    const sai = [];
    for (const [, , x] of fila) if (abertos > ABERTOS) { sai.push(x.id); abertos -= x.ids.length; }
    return sai;
  }

  /* Por quem este nó espera agora. */
  function espera(g, ix, id) {
    const n = g.nos.get(id), r = [];
    if (!n || n.status === "done") return r;
    for (const e of ix.entra(id)) if (e.kind === "BLOCKS" && g.nos.get(e.from).status !== "done") r.push(e.from);
    for (const e of ix.sai(id)) {
      const b = g.nos.get(e.to);
      if (e.kind === "ASKS" || (n.kind === "issue" && e.kind === "SPAWNED" && (b.status === "waiting" || b.status === "failed" || b.status === "blocked"))) r.push(e.to);
    }
    return r;
  }
  /* A corrente mais longa de esperas a partir do nó, até a causa. Ciclo não trava: a volta é cortada e os nós dele saem em `ciclo`. */
  function caminhos(g, ix) {
    const pronto = new Map(), pilha = [], ciclo = new Set();
    const peso = c => { const n = g.nos.get(c[c.length - 1]); return c.length + (n.kind === "gate" ? .5 : n.status === "failed" ? .25 : 0); };
    const de = id => {
      if (pronto.has(id)) return pronto.get(id);
      const volta = pilha.indexOf(id);
      if (volta >= 0) { pilha.slice(volta).forEach(x => ciclo.add(x)); return null; }
      pilha.push(id);
      let melhor = [];
      for (const p of espera(g, ix, id)) {
        const c = de(p);
        if (c && (!melhor.length || peso(c) > peso(melhor))) melhor = c;
      }
      pilha.pop();
      const r = [id, ...melhor];
      pronto.set(id, r);
      return r;
    };
    return {de, ciclo, peso};
  }
  /* -> {caminho, causa, presas} da corrente mais longa, ou `null` se nada medido está travado. */
  function maiorTrava(g, ix) {
    const c = caminhos(g, ix), presas = new Map();
    let melhor = null;
    for (const n of g.nos.values()) {
      if (n.kind !== "issue" && n.kind !== "run") continue;
      const p = c.de(n.id), causa = g.nos.get(p[p.length - 1]);
      if (p.length < 2 && causa.status !== "failed") continue;
      if (n.kind === "issue") presas.set(causa.id, (presas.get(causa.id) || 0) + 1);
      if (!melhor || c.peso(p) > c.peso(melhor)) melhor = p;
    }
    return melhor && {caminho: melhor, causa: melhor[melhor.length - 1], presas: presas.get(melhor[melhor.length - 1]) || 0, ciclo: c.ciclo};
  }
  /* Os nós que ficam acesos quando `id` está em foco. */
  function acesos(g, ix, id, modo) {
    const s = new Set([id]);
    if (modo === "trava") { caminhos(g, ix).de(id).forEach(x => s.add(x)); return s; }
    if (modo === "antes" || modo === "depois") {
      const fila = [id];
      while (fila.length) {
        const x = fila.pop();
        for (const e of modo === "antes" ? ix.entra(x) : ix.sai(x)) {
          const y = modo === "antes" ? e.from : e.to;
          if (e.kind !== "EXECUTES" && !s.has(y)) { s.add(y); fila.push(y); }
        }
      }
      return s;
    }
    for (const e of ix.sai(id)) if (e.kind !== "EXECUTES" || g.nos.get(e.to).status !== "done") s.add(e.to);
    for (const e of ix.entra(id)) s.add(e.from);
    return s;
  }

  // ------------------------------------------------ textos
  const TIPO = {agent: "Agente", issue: "Issue", run: "Execução", artifact: "Artefato", gate: "Pedido"};
  const ESTADO = {queued: "Na fila", running: "Rodando", waiting: "Esperando você", blocked: "Bloqueada", failed: "Falhou", done: "Concluída", unknown: "Sem novidade"};
  const RUN = {session: "Sessão", audit: "Auditoria", fix: "Correção", review: "Revisão", subagent: "Subagente"};
  const LIGA = {SPAWNED: ["abriu", "aberta por"], EXECUTES: ["executa", "executada por"], ASKS: ["pediu", "pedido de"], CONSUMES: ["lê", "lido por"], PRODUCES: ["levou a", "vem de"], BLOCKS: ["bloqueia", "bloqueada por"]};
  const SITUACAO = {open: "Aberto", merged: "Entrou na main", closed: "Fechado sem entrar"};
  const nomeDo = n => n.kind === "agent" ? n.label[0].toUpperCase() + n.label.slice(1)
    : n.kind !== "run" ? n.label
    : n.data.type === "subagent" ? n.label : n.label ? `${RUN[n.data.type] || "Sessão"} · ${n.label}` : RUN[n.data.type] || "Sessão";
  /* Um eixo da câmera (`x` = onde o desenho começa, `s` = o tamanho dele na tela, `v` = o da vista) sem perder o desenho de vista:
     ele cobre sempre boa parte dela, ou aparece inteiro se for menor. */
  const aVista = (x, s, v) => { const m = Math.min(v * .4, s); return Math.max(m - s, Math.min(v - m, x)); };
  /* Até onde a roda leva: a borda do desenho, com folga. Se ele cabe, não anda. Quem já está além da borda não é puxado de volta. */
  const rola = (x, d, s, v) => s + 40 <= v ? x : Math.max(Math.min(x, v - s - 20), Math.min(Math.max(x, 20), x - d));
  const conta = {SITUACAO, aVista, rola, novo, daFoto, aplica, indice, faixas, organiza, fechaSozinhos, espera, caminhos, maiorTrava, acesos, nomeDo, ESTADO, TIPO, L, A, ABERTOS};
  if (typeof module !== "undefined") { module.exports = conta; return; }

  // ------------------------------------------------ desenho
  const SVG = "http://www.w3.org/2000/svg", $ = id => document.getElementById(id);
  const ICONE = {agent: "sparkles", issue: "circle-dot", run: "terminal", artifact: "archive", gate: "hand"};
  const MARCA = {queued: "minus", running: "activity", waiting: "timer", blocked: "lock", failed: "circle-alert", done: "check", unknown: "minus"};
  const poe = (el, txt) => { if (el.textContent !== txt) el.textContent = txt; };
  const cria = (tag, classe, txt) => { const e = document.createElement(tag); if (classe) e.className = classe; if (txt !== undefined) e.textContent = txt; return e; };
  const preso = (x, a, b) => Math.max(a, Math.min(b, x));
  function icone(classe) {
    const s = document.createElementNS(SVG, "svg");
    s.setAttribute("class", classe);
    s.setAttribute("aria-hidden", "true");
    s.append(document.createElementNS(SVG, "use"));
    return s;
  }
  const glifo = (s, nome) => { const h = `/static/lucide.svg#${nome}`; if (s.firstChild.getAttribute("href") !== h) s.firstChild.setAttribute("href", h); };

  raiz.PULSO_SITUACAO = SITUACAO;
  raiz.PulsoGrafo = function ({escolheu, resumo, nomeDa, ha, agora, lado}) {
    const palco = $("grafo-palco"), mundo = $("grafo-mundo"), camadaN = $("grafo-nos"), camadaG = $("grafo-grupos"), camadaE = document.createElementNS(SVG, "svg"), mapa = $("grafo-mapa");
    camadaE.setAttribute("class", "grafo-ligas");
    camadaE.setAttribute("aria-hidden", "true");
    camadaN.before(camadaE);
    const calmo = matchMedia("(prefers-reduced-motion: reduce)");
    const ordem = new Map(), fechados = new Set(), mexidos = new Set(), semTipo = new Set();
    const elN = new Map(), elG = new Map(), elE = new Map();
    let g = novo(), D = organiza(g, fechados, ordem), P = new Map(), sel = "", foco = "", modo = "viz", soTrava = false, trava = null, maquina = "";
    let mudou = true, enquadrado = false, tocou = false, cam = {x: 0, y: 0, k: 1}, nivel = "", viagem = 0, passo = 0;

    // -------------------------------- câmera
    function camera() {
      if (D.w && palco.clientWidth) cam = {...cam, x: aVista(cam.x, D.w * cam.k, palco.clientWidth), y: aVista(cam.y, D.h * cam.k, palco.clientHeight)};
      mundo.style.transform = `translate(${cam.x}px,${cam.y}px) scale(${cam.k})`;
      mundo.style.setProperty("--z", 1 / cam.k);
      const p = preso(24 * cam.k, 14, 40);
      palco.style.backgroundSize = `${p}px ${p}px`;
      palco.style.backgroundPosition = `${cam.x}px ${cam.y}px`;
      const n = cam.k < .34 ? "longe" : cam.k < LEGIVEL ? "meio" : "perto";
      if (n !== nivel) { nivel = mundo.dataset.nivel = n; pinta(); }
      miniatura();
    }
    function vai(alvo, anda) {
      cancelAnimationFrame(viagem);
      if (!anda || calmo.matches) { cam = alvo; camera(); return; }
      const de = {...cam}, t0 = performance.now();
      const um = t => {
        const p = preso((t - t0) / 260, 0, 1), e = 1 - (1 - p) ** 3;
        cam = {x: de.x + (alvo.x - de.x) * e, y: de.y + (alvo.y - de.y) * e, k: de.k + (alvo.k - de.k) * e};
        camera();
        if (p < 1) viagem = requestAnimationFrame(um);
      };
      viagem = requestAnimationFrame(um);
    }
    function caixa(x, y, w, h, anda = true, teto = 1.1, chao = .06) {
      const vw = palco.clientWidth, vh = palco.clientHeight, k = preso(Math.min((vw - 40) / w, (vh - 40) / h), chao, teto);
      vai({k, x: w * k > vw - 40 ? 20 - x * k : (vw - w * k) / 2 - x * k, y: h * k > vh - 40 ? 20 - y * k : (vh - h * k) / 2 - y * k}, anda);
    }
    const tudo = anda => caixa(0, 0, Math.max(D.w, L), Math.max(D.h, A), anda);
    /* A primeira vista: tudo, se der para ler; senão a largura toda, a partir do alto. O que não couber fica para baixo. */
    function comeco() {
      const vw = palco.clientWidth, vh = palco.clientHeight, w = Math.max(D.w, L), h = Math.max(D.h, A), larga = preso((vw - 40) / w, .45, 1), k = Math.max(Math.min(larga, (vh - 40) / h), Math.min(larga, LEGIVEL));
      vai({k, x: Math.max(20, (vw - w * k) / 2), y: Math.max(20, (vh - h * k) / 2)}, false);
    }
    function zoom(f, x = palco.clientWidth / 2, y = palco.clientHeight / 2, anda = false) {
      const k = preso(cam.k * f, .06, 2);
      tocou = true;
      vai({k, x: x - (x - cam.x) * k / cam.k, y: y - (y - cam.y) * k / cam.k}, anda);
    }
    function mostra(id) {   // traz o nó para dentro da tela, sem mudar o zoom se der para ler
      const p = P.get(id);
      if (!p) return;
      const k = Math.max(cam.k, LEGIVEL), x = p[0] * k + cam.x, y = p[1] * k + cam.y, m = 16;
      if (k === cam.k && x >= m && y >= m && x + L * k <= palco.clientWidth - m && y + A * k <= palco.clientHeight - m) return;
      vai({k, x: palco.clientWidth / 2 - (p[0] + L / 2) * k, y: palco.clientHeight / 2 - (p[1] + A / 2) * k}, true);
    }
    const dedos = new Map();
    let pega = null, arrastou = false;
    palco.addEventListener("pointerdown", e => {
      if (e.button || e.target.closest(".grafo-fixo")) return;
      const r = palco.getBoundingClientRect();
      dedos.set(e.pointerId, [e.clientX - r.left, e.clientY - r.top]);
      cancelAnimationFrame(viagem);
      if (dedos.size === 1) arrastou = false;
      pega = null;
    });
    addEventListener("pointermove", e => {
      if (!dedos.has(e.pointerId)) return;
      const r = palco.getBoundingClientRect(), ponto = [e.clientX - r.left, e.clientY - r.top];
      const antes = [...dedos.values()];
      const meio = v => v.length > 1 ? [(v[0][0] + v[1][0]) / 2, (v[0][1] + v[1][1]) / 2] : v[0], vao = v => v.length > 1 ? Math.hypot(v[0][0] - v[1][0], v[0][1] - v[1][1]) : 1;
      if (!pega) pega = {m: meio(antes), v: vao(antes) || 1, cam: {...cam}};
      dedos.set(e.pointerId, ponto);
      const v = [...dedos.values()], m = meio(v), f = vao(v) / pega.v;
      if (!arrastou && Math.hypot(m[0] - pega.m[0], m[1] - pega.m[1]) < 5 && Math.abs(f - 1) < .02) return;
      arrastou = tocou = true;
      palco.classList.add("pega");
      const k = preso(pega.cam.k * f, .06, 2);
      cam = {k, x: m[0] - (pega.m[0] - pega.cam.x) * k / pega.cam.k, y: m[1] - (pega.m[1] - pega.cam.y) * k / pega.cam.k};
      camera();
    });
    const solta = e => { dedos.delete(e.pointerId); pega = null; if (!dedos.size) palco.classList.remove("pega"); };
    addEventListener("pointerup", solta);
    addEventListener("pointercancel", solta);
    palco.addEventListener("click", e => { if (arrastou) { e.stopPropagation(); e.preventDefault(); arrastou = false; } }, true);
    palco.addEventListener("wheel", e => {
      const r = palco.getBoundingClientRect(), un = e.deltaMode ? 16 : 1;
      if (e.ctrlKey || e.metaKey) { e.preventDefault(); zoom(Math.exp(-preso(e.deltaY * un, -60, 60) * .01), e.clientX - r.left, e.clientY - r.top); return; }
      const x = rola(cam.x, (e.shiftKey ? e.deltaY || e.deltaX : e.deltaX) * un, D.w * cam.k, palco.clientWidth), y = rola(cam.y, (e.shiftKey ? 0 : e.deltaY) * un, D.h * cam.k, palco.clientHeight);
      if (x === cam.x && y === cam.y) return;   // nada a andar aqui: quem rola é a página
      e.preventDefault();
      tocou = true;
      cancelAnimationFrame(viagem);
      cam = {...cam, x, y};
      camera();
    }, {passive: false});
    /* o navegador rola o palco para mostrar o botão que ganhou foco; quem anda aqui é a câmera */
    palco.addEventListener("scroll", () => { palco.scrollLeft = palco.scrollTop = 0; });

    // -------------------------------- o que acende
    const filtrando = () => $("grafo-busca").value.trim() || $("grafo-estado").value || maquina;
    const maquinasDo = n => n.data.host !== undefined ? [n.data.host] : [...D.ix.sai(n.id), ...D.ix.entra(n.id)].map(e => g.nos.get(e.from === n.id ? e.to : e.from).data.host);
    function passa(n) {
      const q = $("grafo-busca").value.trim().toLowerCase(), e = $("grafo-estado").value;
      return (!q || `${nomeDo(n)} ${n.data.repo || ""}`.toLowerCase().includes(q))
        && (!e || (e === "travado" ? ["waiting", "failed", "blocked"].includes(n.status) : n.status === e))
        && (!maquina || maquinasDo(n).includes(maquina));
    }
    function luz() {
      const f = foco || sel;
      if (soTrava && !foco && trava) return new Set(trava.caminho);
      return f && g.nos.has(f) ? acesos(g, D.ix, f, foco && foco !== sel ? "viz" : modo) : null;
    }

    // -------------------------------- nós, grupos e ligações
    function no(id) {
      const b = cria("button", "no");
      b.type = "button";
      b.dataset.no = id;
      const q = cria("span", "no-tipo");
      q.append(icone("no-icone"));
      b.append(q, cria("span", "no-nome"), icone("no-marca"), cria("span", "no-texto"));
      b.addEventListener("click", () => { soTrava = false; escolheu(sel === id ? "" : id); });
      b.addEventListener("pointerenter", e => { if (e.pointerType === "mouse" && !dedos.size) { foco = id; pinta(); } });
      b.addEventListener("pointerleave", () => { if (foco === id) { foco = ""; pinta(); } });
      b.addEventListener("focus", () => { if (b.matches(":focus-visible")) mostra(id); });
      return b;
    }
    const curto = n => n.kind === "issue" || n.kind === "artifact" ? String(n.data.number) : n.kind === "run" ? RUN[n.data.type] || "Sessão" : n.kind === "gate" ? "Pedido" : nomeDo(n);

    function pinta() {
      const s = luz(), filtra = filtrando();
      for (const [id, b] of elN) {
        const n = g.nos.get(id), quem = nomeDo(n), texto = resumo(n);
        const apagado = s ? !s.has(id) : filtra ? !passa(n) : false;
        const classe = `no no-${n.kind}${apagado ? " apagado" : ""}${sel === id ? " escolhido" : ""}`;
        if (b.className !== classe) b.className = classe;
        if (b.dataset.estado !== n.status) { b.dataset.estado = n.status; glifo(b.children[2], MARCA[n.status] || "minus"); }
        glifo(b.children[0].firstChild, ICONE[n.kind]);
        b.hidden = semTipo.has(n.kind);
        poe(b.children[1], nivel === "meio" ? curto(n) : quem);
        poe(b.children[3], texto);
        const voz = `${TIPO[n.kind]}: ${quem}. ${ESTADO[n.status] || ESTADO.unknown}. ${texto}`;
        if (b.getAttribute("aria-label") !== voz) b.setAttribute("aria-label", voz);
        b.setAttribute("aria-pressed", String(sel === id));
      }
      const crit = soTrava && trava ? new Set(trava.caminho) : null;
      const quer = new Set();
      for (const e of g.ligas.values()) {
        const a = P.get(e.from), b = P.get(e.to), na = g.nos.get(e.from), nb = g.nos.get(e.to);
        if (!a || !b || semTipo.has(na.kind) || semTipo.has(nb.kind)) continue;
        const noFoco = s && s.has(e.from) && s.has(e.to);
        const sempre = e.kind !== "EXECUTES" && D.faixa.get(e.from) === D.faixa.get(e.to) && !(na.kind === "issue" && nb.data.type === "audit") || e.kind === "BLOCKS";
        if (!sempre && !(noFoco && (e.kind !== "EXECUTES" || nb.status !== "done"))) continue;
        quer.add(e.id);
        let p = elE.get(e.id);
        if (!p) { p = document.createElementNS(SVG, "path"); elE.set(e.id, p); camadaE.append(p); }
        /* o PR é lido pela auditoria: a seta segue o caminho do trabalho, do artefato para quem o lê */
        const [i, f] = e.kind === "CONSUMES" ? [b, a] : [a, b], x1 = i[0] + L, y1 = i[1] + A / 2, x2 = f[0], y2 = f[1] + A / 2, c = Math.max(28, Math.abs(x2 - x1) / 2);
        const d = `M${x1.toFixed(1)} ${y1.toFixed(1)}C${(x1 + c).toFixed(1)} ${y1.toFixed(1)} ${(x2 - c).toFixed(1)} ${y2.toFixed(1)} ${x2.toFixed(1)} ${y2.toFixed(1)}`;
        if (p.getAttribute("d") !== d) p.setAttribute("d", d);
        const vivo = nb.status === "running" && e.kind === "SPAWNED" || e.kind === "PRODUCES" && na.kind === "run" && na.status === "running" || e.kind === "CONSUMES" && na.status === "running";
        const classe = `liga liga-${e.kind}${s && !noFoco ? " apagado" : ""}${noFoco && s ? " acesa" : ""}${crit && crit.has(e.from) && crit.has(e.to) ? " trava" : ""}${vivo ? " viva" : ""}${e.origin === "inferred" ? " deduzida" : ""}`;
        if (p.getAttribute("class") !== classe) p.setAttribute("class", classe);
      }
      for (const [id, p] of elE) if (!quer.has(id)) { p.remove(); elE.delete(id); }
    }

    function grupos() {
      const tem = new Set(D.grupos.map(x => x.id));
      for (const [id, el] of elG) if (!tem.has(id)) { el.remove(); elG.delete(id); }
      for (const gr of D.grupos) {
        let el = elG.get(gr.id);
        if (!el) {
          el = cria("div", "grupo");
          const b = cria("button", "grupo-titulo");
          b.type = "button";
          b.append(cria("strong"), cria("span"));
          b.addEventListener("click", () => {
            const x = D.grupos.find(y => y.id === gr.id);
            if (!x) return;
            if (nivel === "longe" && !x.fechado) { tocou = true; caixa(x.x, x.y, x.w, x.h, true, 1, .4); return; }
            mexidos.add(gr.id);
            if (!fechados.delete(gr.id)) fechados.add(gr.id);
            mudou = true;
            desenha();
          });
          b.addEventListener("focus", () => { const x = D.grupos.find(y => y.id === gr.id); if (x && b.matches(":focus-visible")) { const t = x.y * cam.k + cam.y; if (t < 0 || t > palco.clientHeight - 40) vai({...cam, y: 20 - x.y * cam.k}, true); } });
          el.append(b, cria("div", "grupo-pontos"));
          camadaG.append(el);
          elG.set(gr.id, el);
        }
        el.style.transform = `translate(${gr.x}px,${gr.y}px)`;
        el.style.width = `${gr.w}px`;
        el.style.height = `${gr.h}px`;
        el.classList.toggle("fechado", gr.fechado);
        const estados = gr.ids.map(i => g.nos.get(i)), quantos = k => estados.filter(n => n.kind === "run" && n.status === k).length;
        const issues = estados.filter(n => n.kind === "issue").length, partes = [];
        if (issues) partes.push(`${issues} ${issues === 1 ? "issue" : "issues"}`);
        if (quantos("running")) partes.push(`${quantos("running")} rodando`);
        if (quantos("waiting")) partes.push(`${quantos("waiting")} esperando você`);
        if (quantos("failed")) partes.push(`${quantos("failed")} com erro`);
        const [tit, pontos] = el.children;
        poe(tit.firstChild, gr.titulo);
        poe(tit.lastChild, partes.join(", "));
        tit.setAttribute("aria-expanded", String(!gr.fechado));
        const chave = estados.slice(0, 120).map(n => n.status).join();
        if (pontos.dataset.chave !== chave) {
          pontos.dataset.chave = chave;
          pontos.replaceChildren(...estados.slice(0, 120).map(n => { const i = cria("i"); i.dataset.estado = n.status; return i; }));
        }
      }
    }

    /* Quem mudou de lugar vai até ele em 220 ms, com as ligações junto. */
    function coloca() {
      cancelAnimationFrame(passo);
      const de = new Map(), t0 = performance.now(), quem = [];
      for (const [id, b] of elN) if (!D.pos.has(id) || !g.nos.has(id)) { b.remove(); elN.delete(id); P.delete(id); }
      for (const [id, q] of D.pos) {
        let b = elN.get(id);
        if (!b) { b = no(id); elN.set(id, b); camadaN.append(b); }
        const a = P.get(id);
        if (a && (a[0] !== q[0] || a[1] !== q[1]) && !calmo.matches) { de.set(id, a); quem.push(id); }
        else { P.set(id, q); b.style.transform = `translate(${q[0]}px,${q[1]}px)`; }
      }
      const um = t => {
        const p = preso((t - t0) / 220, 0, 1), e = 1 - (1 - p) ** 3;
        for (const id of quem) {
          const a = de.get(id), q = D.pos.get(id), x = p < 1 ? [a[0] + (q[0] - a[0]) * e, a[1] + (q[1] - a[1]) * e] : q;
          P.set(id, x);
          elN.get(id).style.transform = `translate(${x[0]}px,${x[1]}px)`;
        }
        pinta();
        if (p < 1) passo = requestAnimationFrame(um);
      };
      if (quem.length) passo = requestAnimationFrame(um);
    }

    function miniatura() {
      const c = mapa.getContext("2d"), dpr = devicePixelRatio || 1, w = mapa.clientWidth, h = mapa.clientHeight;
      if (!w || !D.w) return;
      const [x0, y0, x1, y1] = [cam.x, cam.y, cam.x + D.w * cam.k, cam.y + D.h * cam.k];
      mapa.classList.toggle("sobra", x0 >= 0 && y0 >= 0 && x1 <= palco.clientWidth && y1 <= palco.clientHeight);   // tudo à vista: o mapa só taparia nós
      if (mapa.width !== w * dpr) { mapa.width = w * dpr; mapa.height = h * dpr; }
      const k = Math.min((w - 12) / D.w, (h - 12) / D.h), cor = getComputedStyle(mapa), estilo = v => cor.getPropertyValue(v);
      c.setTransform(dpr, 0, 0, dpr, 0, 0);
      c.clearRect(0, 0, w, h);
      c.translate(6, 6);
      c.fillStyle = estilo("--muted");
      for (const x of D.grupos) c.fillRect(x.x * k, x.y * k, x.w * k, Math.max(1, x.h * k));
      const cores = {running: estilo("--g-rodando"), waiting: estilo("--gate"), failed: estilo("--destructive"), done: estilo("--g-feito")}, resto = estilo("--muted-foreground");
      for (const [id, p] of P) { c.fillStyle = cores[g.nos.get(id)?.status] || resto; c.fillRect(p[0] * k, p[1] * k, Math.max(2, L * k), Math.max(2, A * k)); }
      c.strokeStyle = estilo("--foreground");
      c.strokeRect(-cam.x / cam.k * k, -cam.y / cam.k * k, palco.clientWidth / cam.k * k, palco.clientHeight / cam.k * k);
    }
    mapa.addEventListener("click", e => {
      const r = mapa.getBoundingClientRect(), k = Math.min((r.width - 12) / D.w, (r.height - 12) / D.h);
      tocou = true;
      vai({...cam, x: palco.clientWidth / 2 - (e.clientX - r.left - 6) / k * cam.k, y: palco.clientHeight / 2 - (e.clientY - r.top - 6) / k * cam.k}, true);
    });

    function topo() {
      const b = $("grafo-trava");
      b.hidden = !trava;
      if (!trava) { soTrava = false; return; }
      const causa = g.nos.get(trava.causa), quem = causa.kind === "gate" ? causa.label.toLowerCase() : nomeDo(causa);
      const desde = causa.data.since ? ` há ${ha(agora() - Date.parse(causa.data.since))}` : "";
      poe(b, `Maior trava: ${quem}${causa.status === "failed" ? " com erro" : causa.kind === "gate" ? " sem resposta" : ""}${desde}` + (trava.presas ? `, segura ${trava.presas} ${trava.presas === 1 ? "issue" : "issues"}` : ""));
      b.dataset.estado = causa.status;
      b.setAttribute("aria-pressed", String(soTrava));
    }

    function desenha() {
      if (!palco.clientWidth) return;   // a vista está escondida: o dado segue em dia, o desenho espera
      if (mudou) {
        mudou = false;
        D = organiza(g, fechados, ordem);
        const some = fechaSozinhos(g, D.grupos, fechados, mexidos);
        if (some.length) { some.forEach(x => fechados.add(x)); D = organiza(g, fechados, ordem); }
        for (const x of fechados) if (!D.grupos.some(y => y.id === x)) { fechados.delete(x); mexidos.delete(x); }
        trava = maiorTrava(g, D.ix);
        if (foco && !D.pos.has(foco)) foco = "";
        const tinha = document.activeElement?.closest?.("#grafo-nos");
        coloca();
        if (tinha && !document.activeElement?.closest?.("#grafo-palco")) palco.focus({preventScroll: true});
        grupos();
        if (g.nos.size && !tocou && !sel && !enquadrado) { enquadrado = true; comeco(); }
        if (!g.nos.size) enquadrado = false;
        mundo.style.width = `${D.w}px`;
        mundo.style.height = `${D.h}px`;
        camera();
      }
      $("grafo-vazio").hidden = !!g.nos.size;
      topo();
      pinta();
    }

    // -------------------------------- controles
    for (const b of document.querySelectorAll("[data-zoom]")) b.addEventListener("click", () => { const f = Number(b.dataset.zoom); if (f) zoom(f, undefined, undefined, true); else { tocou = true; tudo(true); } });
    for (const b of document.querySelectorAll("[data-tipo]")) b.addEventListener("click", () => {
      if (!semTipo.delete(b.dataset.tipo)) semTipo.add(b.dataset.tipo);
      b.setAttribute("aria-pressed", String(!semTipo.has(b.dataset.tipo)));
      pinta();
    });
    $("grafo-busca").addEventListener("input", pinta);
    $("grafo-busca").addEventListener("keydown", e => {
      if (e.key !== "Enter") return;
      const n = [...elN.keys()].map(i => g.nos.get(i)).find(passa);
      if (n && filtrando()) { tocou = true; escolheu(n.id); mostra(n.id); }
    });
    $("grafo-estado").addEventListener("change", pinta);
    $("grafo-trava").addEventListener("click", () => {
      soTrava = !soTrava;
      escolheu("");
      if (soTrava) {
        for (const i of trava.caminho) for (const x of D.grupos) if (x.fechado && x.ids.includes(i)) { fechados.delete(x.id); mexidos.add(x.id); mudou = true; }
        desenha();
        const ps = trava.caminho.map(i => D.pos.get(i)).filter(Boolean), xs = ps.map(p => p[0]), ys = ps.map(p => p[1]);
        tocou = true;
        caixa(Math.min(...xs), Math.min(...ys), Math.max(...xs) - Math.min(...xs) + L, Math.max(...ys) - Math.min(...ys) + A);
      }
      desenha();
    });
    new ResizeObserver(() => { if (!palco.clientWidth) return; if (g.nos.size && !tocou && !sel) comeco(); else camera(); }).observe(palco);

    return {
      foto(f) { g = daFoto(f); mudou = true; },
      mudou(d) { if (aplica(g, d) === "forma") mudou = true; },
      desenha,
      maquina(m) { maquina = m; },
      tem: id => g.nos.has(id),
      no: id => g.nos.get(id),
      escolhe(id) { sel = id; if (id) soTrava = false; modo = "viz"; if (id && lado()) mostra(id); desenha(); },
      modo(m) { modo = m; pinta(); },
      modoDeAgora: () => modo,
      foca(id) { const b = elN.get(id); if (b) b.focus({preventScroll: true}); else palco.focus({preventScroll: true}); },
      limpa() { soTrava = false; foco = ""; desenha(); },
      travando: () => soTrava,
      /* o que o painel mostra de um nó: estado, campos do tipo e quem está ligado a ele */
      detalhe(id) {
        const n = g.nos.get(id);
        if (!n) return null;
        const d = n.data, dados = [["Tipo", TIPO[n.kind]], ["Estado", ESTADO[n.status] || ESTADO.unknown]];
        if (d.repo) dados.push(["Repositório", d.repo]);
        if (d.host !== undefined) dados.push(["Máquina", nomeDa(d.host)]);
        if (n.kind === "agent") dados.push(["Sessões agora", String(d.runs)]);
        if (n.kind === "artifact") dados.push(["No GitHub", SITUACAO[d.state] || "ainda não chega ao studio"], ["Título", d.title || "ainda não chega ao studio"], ["Commit", d.commit || "não medido"]);
        if (n.kind === "issue") dados.push(["No GitHub", d.state ? d.state[0].toUpperCase() + d.state.slice(1) : "ainda não chega ao studio"], ["Título", d.title || "ainda não chega ao studio"]);
        if (d.type === "subagent") dados.push(["Modelo", d.model || "—"], ["Tokens", "somam na sessão que o abriu"]);
        if (d.since && n.kind === "gate") dados.push(["Esperando há", ha(agora() - Date.parse(d.since))]);
        const ligados = [...D.ix.sai(id).map(e => [LIGA[e.kind]?.[0] || e.kind, e.to, e.origin]), ...D.ix.entra(id).map(e => [LIGA[e.kind]?.[1] || e.kind, e.from, e.origin])];
        return {titulo: nomeDo(n), dados, issue: n.kind === "issue" ? d : null,
          ligados: ligados.map(([como, outro, origem]) => ({como, id: outro, nome: nomeDo(g.nos.get(outro)), deduzida: origem === "inferred", estado: ESTADO[g.nos.get(outro).status]}))};
      }
    };
  };
})(typeof window === "undefined" ? globalThis : window);
