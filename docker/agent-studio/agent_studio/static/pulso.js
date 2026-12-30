/* Pulso (oute-studio#4): mantém a página com o canal /pulso/eventos (SSE). Sem biblioteca. Tudo o que vem de evento entra com
   `textContent`. A tela é refeita no máximo 2 vezes por segundo, na mesma linha de cada sessão: a ordem não muda e o foco fica. */
(function (raiz) {
  "use strict";
  const MIN = 60000, SEM_DADO = 15 * MIN, JANELA = 5 * MIN, TAXA = 10000, SILENCIO = 40000, FATOS = 12, TENTA = 15000;

  // ------------------------------------------------ textos (sem DOM: o teste os chama direto)
  const num = n => new Intl.NumberFormat("pt-BR", {maximumFractionDigits: n < 10 ? 1 : 0}).format(n);
  const curto = n => n < 10000 ? num(n) : new Intl.NumberFormat("pt-BR", {notation: "compact", maximumFractionDigits: 1}).format(n);
  const dolar = n => new Intl.NumberFormat("pt-BR", {style: "currency", currency: "USD"}).format(n);
  const relogio = (ms, fuso) => new Intl.DateTimeFormat("pt-BR", {hour: "2-digit", minute: "2-digit", timeZone: fuso}).format(ms);
  const ha = ms => {
    const s = Math.max(0, Math.round(ms / 1000));
    return s < 60 ? `${s} s` : s < 3600 ? `${Math.floor(s / 60)} min` : `${Math.floor(s / 3600)} h`;
  };
  const NA_ESTACAO = {testes: "Rodando testes", pacotes: "Instalando pacotes", github: "Falando com o GitHub", memoria: "Consultando a memória", terminal: "No terminal"};
  const fazendo = s => ({
    ferramenta: NA_ESTACAO[s.estacao] || (s.estacao === "arquivos" ? `Nos arquivos (${s.ferramenta})` : `Usando ${s.ferramenta}`),
    esperando: "Esperando você", erro: "Deu erro", pensando: "Pensando", quieta: "Quieta"})[s.estado] || "—";
  const vazio = (ultima, fuso) => "Nenhum agente trabalhando agora." + (ultima ? ` A última sessão terminou às ${relogio(ultima, fuso)}.` : "");
  const conexao = (c, fuso) => c.entrar ? "Sua entrada venceu. Entre de novo para continuar."
    : c.cheio ? "Já há 8 telas ao vivo abertas. Esta atualiza a cada 15 s."
    : c.caiu ? `Sem conexão desde ${relogio(c.caiu, fuso)}. Tentando de novo.`
    : c.atraso === null ? "Ao vivo" : `Ao vivo, com ${ha(c.atraso)} de atraso`;
  const semDado = (nome, ultimo, agora, fuso) => agora - ultimo > SEM_DADO ? `Sem dados de ${nome} desde ${relogio(ultimo, fuso)}.` : "";
  const fato = f => f.acao === "prompt" ? "Recebeu um pedido"
    : f.acao === "ferramenta" ? `${f.ferramenta} ${f.ok ? "terminou" : "falhou"}${f.duracao_ms ? ` em ${f.duracao_ms < 1000 ? "menos de 1 s" : ha(f.duracao_ms)}` : ""}`
    : `Resposta do modelo: ${curto(f.entrada)} tokens lidos, ${curto(f.saida)} escritos`;
  const textos = {num, curto, ha, fazendo, vazio, conexao, semDado, fato, relogio};
  if (typeof module !== "undefined") { module.exports = textos; return; }

  // ------------------------------------------------ estado
  const $ = id => document.getElementById(id);
  const pag = $("pulso");
  if (!pag || !raiz.EventSource) return;
  const fuso = pag.dataset.fuso, nomes = JSON.parse(pag.dataset.nomes);
  const nomeDa = h => nomes[h] || h || "máquina sem nome";
  let sessoes = new Map(), maquinas = new Map(), fatos = [], chegadas = [], ultima = null, desvio = 0, ordem = null;
  let maquina = "", escolhida = "", sujo = true;
  let vista = "grafo", no = "";   // `no` é o nó escolhido no grafo; numa sessão, é o `run:` dela
  const con = {caiu: null, cheio: false, entrar: false, atraso: null};
  const agora = () => Date.now() + desvio;
  const t = iso => Date.parse(iso);
  const guarda = f => { fatos.push(f); if (fatos.length > 1000) fatos = fatos.slice(-600); };
  const daMaquina = x => !maquina || x.maquina === maquina;

  function foto(f) {
    desvio = t(f.agora) - Date.now();
    ordem = f.ordem;
    sessoes = new Map(f.sessoes.map(s => [s.id, s]));
    maquinas = new Map(f.maquinas.map(m => [m.id, m]));
    fatos = [...f.acoes.map(a => ({...a, em: t(a.hora)})), ...f.chamadas.map(c => ({...c, em: t(c.fim)}))].sort((a, b) => a.em - b.em);
    ultima = f.ultima_sessao && t(f.ultima_sessao);
    if (maquina && !maquinas.has(maquina)) maquina = "";
    grafo?.foto(f.grafo || {nodes: [], edges: []});
    if (escolhida && !sessoes.has(escolhida)) escolhe("", false);
    sujo = true;
  }

  function mudou(f) {
    if (ordem !== null && f.ordem !== ordem + 1) { abre(); return; }  // perdeu um fato: começa de novo, por uma foto
    ordem = f.ordem;
    if (f.tipo.startsWith("node.") || f.tipo.startsWith("edge.") || f.tipo === "metric") grafo?.mudou(f);
    else if (f.tipo === "sessao") sessoes.set(f.sessao.id, f.sessao);
    else if (f.tipo === "maquina") maquinas.set(f.maquina.id, f.maquina);
    else if (f.tipo === "saiu") {
      (f.de === "sessao" ? sessoes : maquinas).delete(f.id);
      if (f.de === "sessao" && f.id === escolhida) escolhe("", false);
    } else if (f.tipo === "chamada" || f.tipo === "acao") {
      const x = f.chamada || f.acao;
      x.em = t(x.fim || x.hora);
      guarda(x);
      if (x.sessao) ultima = Math.max(ultima || 0, x.em);
      con.atraso = Math.max(0, agora() - x.em);
      if (f.chamada) chegadas.push({em: Date.now(), maquina: x.maquina, entrada: x.entrada, saida: x.saida});
    }
    sujo = true;
  }

  // ------------------------------------------------ conexão
  let fonte = null, ouvido = Date.now(), espera = null;
  const chegou = fn => e => {
    ouvido = Date.now();
    Object.assign(con, {caiu: null, cheio: false, entrar: false});
    fn(JSON.parse(e.data));
    sujo = true;
  };
  function abre() {
    clearTimeout(espera);
    if (fonte) fonte.close();
    ouvido = Date.now();
    ordem = null;
    fonte = new EventSource("/pulso/eventos");
    fonte.addEventListener("foto", chegou(foto));
    fonte.addEventListener("fato", chegou(mudou));
    fonte.addEventListener("batida", chegou(b => {
      desvio = t(b.agora) - Date.now();
      for (const m of b.maquinas) if (maquinas.has(m.id)) maquinas.get(m.id).ultimo_dado = m.ultimo_dado;
    }));
    fonte.onerror = () => {
      const fechou = fonte.readyState === EventSource.CLOSED;
      if (!con.cheio && !con.entrar) con.caiu = con.caiu || Date.now();
      sujo = true;
      if (fechou) recusado();
    };
  }
  /* o navegador não diz por que o canal foi recusado; a foto em JSON diz: login vencido, todas as vagas tomadas ou serviço fora */
  async function recusado() {
    clearTimeout(espera);
    espera = setTimeout(abre, TENTA);
    try {
      const r = await fetch("/v1/pulso");
      if (r.status === 401) { con.entrar = true; clearTimeout(espera); }
      else if (r.ok) { foto(await r.json()); Object.assign(con, {caiu: null, cheio: true, atraso: null}); }
    } catch { /* segue sem conexão */ }
    sujo = true;
  }

  // ------------------------------------------------ desenho
  const poe = (el, txt) => { if (el.textContent !== txt) el.textContent = txt; };
  const cria = (tag, classe, txt) => { const e = document.createElement(tag); if (classe) e.className = classe; if (txt !== undefined) e.textContent = txt; return e; };

  function linha(s) {
    const tr = cria("tr");
    tr.dataset.sessao = s.id;
    const nome = cria("td", "p-nome"), b = cria("button", "p-abre");
    b.type = "button";
    b.addEventListener("click", () => escolhe(escolhida === s.id ? "" : s.id, true));
    nome.append(b, cria("span", "fino"));
    const faz = cria("td", "p-agora"), ponto = cria("span", "ponto");
    ponto.setAttribute("aria-hidden", "true");
    faz.append(ponto, cria("span"), cria("span", "fino"));
    tr.append(nome, faz, cria("td", "p-repo"), cria("td", "p-modelo"), cria("td", "n p-entrada"), cria("td", "n p-saida"), cria("td", "n p-kb"));
    return tr;
  }

  function lista() {
    const corpo = $("pulso-sessoes"), vistas = [...sessoes.values()].filter(daMaquina);
    const linhas = new Map([...corpo.children].map(tr => [tr.dataset.sessao, tr]));
    for (const s of vistas) {
      let tr = linhas.get(s.id);
      if (!tr || !tr.querySelector("button")) {
        const nova = linha(s);
        if (tr) tr.replaceWith(nova); else corpo.append(nova);
        tr = nova;
      }
      linhas.delete(s.id);
      tr.dataset.estado = s.estado;
      const [nome, faz, repo, modelo, entrada, saida, kb] = tr.children, b = nome.firstChild;
      poe(b, s.nome || "Sessão sem nome");
      b.setAttribute("aria-pressed", String(s.id === escolhida));
      poe(nome.lastChild, [s.papel, maquina ? "" : nomeDa(s.maquina)].filter(Boolean).join(" · "));
      poe(faz.children[1], fazendo(s));
      poe(faz.children[2], `há ${ha(agora() - t(s.desde))}`);
      poe(repo, s.repo || "—");
      poe(modelo, s.modelo || "—");
      poe(entrada, s.tokens ? curto(s.tokens.entrada) : "—");
      poe(saida, s.tokens ? curto(s.tokens.saida) : "—");
      poe(kb, s.kb === null ? "não medido" : num(s.kb));
    }
    for (const tr of linhas.values()) {
      if (tr.contains(document.activeElement)) $("pulso-titulo").focus();
      tr.remove();
    }
    $("pulso-tabela").hidden = !vistas.length;
    $("pulso-vazio").hidden = !!vistas.length;
    poe($("pulso-vazio"), maquina ? "Nenhum agente trabalhando nesta máquina agora." : vazio(ultima, fuso));
  }

  function numeros() {
    const corte = Date.now() - TAXA;
    chegadas = chegadas.filter(c => c.em > corte);
    const da = chegadas.filter(daMaquina), taxa = k => curto(da.reduce((n, c) => n + c[k], 0) / (TAXA / 1000));
    poe($("n-entrada"), taxa("entrada"));
    poe($("n-saida"), taxa("saida"));
    poe($("n-enviado"), "não medido");
    poe($("n-recebido"), "não medido");
    poe($("n-bpm"), num([...maquinas.values()].filter(m => !maquina || m.id === maquina).reduce((n, m) => n + m.bpm, 0)));
  }

  function escolhaDeMaquina() {
    const grupo = $("pulso-maquinas"), ids = ["", ...[...maquinas.keys()].sort()];
    grupo.hidden = ids.length < 2;
    if ([...grupo.children].map(b => b.dataset.maquina).join("\n") !== ids.join("\n")) {
      const foco = grupo.contains(document.activeElement) ? document.activeElement.dataset.maquina : null;
      grupo.replaceChildren(...ids.map(id => {
        const b = cria("button", "botao", id ? nomeDa(id) : "Todas");
        b.type = "button";
        b.dataset.maquina = id;
        b.addEventListener("click", () => { maquina = id; if (escolhida && !daMaquina(sessoes.get(escolhida))) escolhe("", false); desenha(); });
        return b;
      }));
      if (foco !== null) [...grupo.children].find(b => b.dataset.maquina === foco)?.focus();
    }
    for (const b of grupo.children) b.setAttribute("aria-pressed", String(b.dataset.maquina === maquina));
    const nota = $("pulso-maquina-nota"), m = maquinas.get(maquina);
    if (m) {
      const ult = t(m.ultimo_dado), link = nota.querySelector("a") || cria("a", "", "Ver a máquina");
      link.href = `/maquina?id=${encodeURIComponent(m.id)}`;
      if (!nota.contains(link)) nota.replaceChildren(cria("span"), " ", link);
      poe(nota.firstChild, (semDado(nomeDa(m.id), ult, agora(), fuso) || `Último dado às ${relogio(ult, fuso)}.`) + (m.esperando ? ` ${m.esperando} esperando você.` : ""));
    } else {
      const calada = [...maquinas.values()].map(x => semDado(nomeDa(x.id), t(x.ultimo_dado), agora(), fuso)).filter(Boolean).join(" ");
      if (nota.textContent !== calada) nota.replaceChildren(calada);
    }
    nota.hidden = !nota.textContent;
  }

  function campos(dados) {
    const dl = $("pulso-dados"), chave = JSON.stringify(dados);
    if (dl.dataset.chave === chave) return;
    dl.dataset.chave = chave;
    dl.replaceChildren(...dados.flatMap(([k, v]) => [cria("dt", "", k), cria("dd", "", v)]));
  }

  function itens(ul, dados, monta, vazia) {
    const chave = JSON.stringify(dados);
    if (ul.dataset.chave === chave) return;
    ul.dataset.chave = chave;
    ul.replaceChildren(...(dados.length ? dados.map(monta) : [cria("li", "nota", vazia)]));
  }

  /* o painel de um nó que não é sessão: agente, issue, PR, pedido ou subagente */
  function painelDoNo(d) {
    for (const id of ["pulso-ferramentas-titulo", "pulso-ferramentas", "pulso-fatos-titulo", "pulso-fatos"]) $(id).hidden = !!d;
    const ligados = d ? d.ligados : [];
    $("grafo-ligados").hidden = $("grafo-ligados-titulo").hidden = !d;
    itens($("grafo-ligados"), ligados, x => {
      const li = cria("li"), b = cria("button", "grafo-ligado");
      b.type = "button";
      b.append(cria("span", "fino", x.como + (x.deduzida ? " (deduzida)" : "")), cria("span", "", x.nome), cria("span", "fino", x.estado));
      b.addEventListener("click", () => doGrafo(x.id, true));
      li.append(b);
      return li;
    }, "Nenhuma ligação conhecida.");
  }

  function painel() {
    const g = vista === "grafo" && no ? grafo.detalhe(no) : null;
    $("grafo-modos").hidden = !g;
    for (const b of $("grafo-modos").children) b.setAttribute("aria-pressed", String(!!g && b.dataset.modo === grafo.modoDeAgora()));
    painelDoNo(g && !escolhida ? g : null);
    if (g && !escolhida) {
      poe($("pulso-painel-titulo"), g.titulo);
      $("pulso-voltar").hidden = false;
      $("pulso-link").hidden = !g.issue;
      if (g.issue) { const a = $("pulso-link").firstChild; a.href = `/issues?busca=${encodeURIComponent(g.issue.number)}`; poe(a, "Ver o gasto na página Issues"); }
      campos(g.dados);
      return;
    }
    const s = sessoes.get(escolhida), desde = agora() - JANELA;
    const meus = fatos.filter(f => f.em > desde && (s ? f.sessao === s.id : daMaquina(f)));
    poe($("pulso-painel-titulo"), s ? s.nome || "Sessão sem nome" : "Últimos 5 minutos");
    $("pulso-voltar").hidden = $("pulso-link").hidden = !s;
    const dados = s ? [["Contexto", s.contexto === null ? "—" : `${curto(s.contexto)} tokens`],
                       ["Vindo do cache", s.tokens && s.tokens.entrada ? `${Math.floor(100 * s.tokens.cache / s.tokens.entrada)}%` : "—"],
                       ["Custo estimado", s.custo === null ? "—" : dolar(s.custo)],
                       ["Aberta às", relogio(t(s.abriu), fuso)]] : [];
    campos(dados);
    if (s) { const a = $("pulso-link").firstChild; a.href = `/conversa?id=${encodeURIComponent(s.id)}`; poe(a, "Abrir a conversa"); }
    const conta = new Map();
    for (const f of meus) if (f.acao === "ferramenta") conta.set(f.ferramenta, (conta.get(f.ferramenta) || 0) + 1);
    itens($("pulso-ferramentas"), [...conta].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).slice(0, 8),
      ([nome, n]) => { const li = cria("li"); li.append(cria("span", "", nome), cria("strong", "", num(n))); return li; }, "Nenhuma.");
    itens($("pulso-fatos"), meus.slice(-FATOS).reverse().map(f => [relogio(f.em, fuso), s ? "" : (sessoes.get(f.sessao)?.nome || (f.destino === "openrouter" ? "Memória" : "")), fato(f), f.ok === false]),
      ([hora, quem, oque, falhou]) => {
        const li = cria("li", falhou ? "falhou" : ""), corpo = cria("span");
        if (quem) corpo.append(cria("strong", "", quem), " · ");
        corpo.append(oque);
        li.append(cria("span", "hora", hora), corpo);
        return li;
      }, "Nada nos últimos 5 minutos.");
  }

  function escolhe(id, foco) {
    const antes = escolhida, noAntes = no;
    escolhida = id;
    no = id ? `run:${id}` : "";
    grafo?.escolhe(no);
    desenha();
    if (!foco) return;
    if (id) $("pulso-painel-titulo").focus({preventScroll: vista === "grafo"});
    else if (vista === "grafo") grafo.foca(noAntes);
    else [...$("pulso-sessoes").children].find(tr => tr.dataset.sessao === antes)?.querySelector("button")?.focus();
  }

  /* clique num nó: a sessão é a mesma da lista; o resto só existe no grafo */
  function doGrafo(id, foco) {
    const sessao = id.startsWith("run:") ? id.slice(4) : "";
    if (!id || sessoes.has(sessao)) { escolhe(sessao, foco); return; }
    escolhida = "";
    no = id;
    grafo.escolhe(id);
    desenha();
    if (foco) $("pulso-painel-titulo").focus({preventScroll: true});
  }

  function trocaVista(v) {
    vista = v;
    for (const b of document.querySelectorAll("[data-vista]")) b.setAttribute("aria-pressed", String(b.dataset.vista === v));
    $("pulso-grafo").hidden = v !== "grafo";
    $("pulso-lista").hidden = v !== "lista";
    pag.dataset.vista = v;
    if (v === "lista" && !escolhida) no = "";
    desenha();
  }

  function desenha() {
    sujo = false;
    escolhaDeMaquina();
    numeros();
    lista();
    if (grafo && vista === "grafo") {
      if (no && !escolhida && !grafo.tem(no)) { no = ""; grafo.escolhe(""); }
      grafo.maquina(maquina);
      grafo.desenha();
    } else $("grafo-trava").hidden = true;
    painel();
    pag.toggleAttribute("data-escolhido", !!no);
    const sem = !!(con.caiu || con.entrar);
    pag.classList.toggle("sem-conexao", sem);
    $("pulso-conexao").dataset.conexao = sem ? "caiu" : con.cheio ? "parada" : "viva";
    poe($("pulso-conexao-texto"), conexao(con, fuso));
  }

  /* a linha de baixo do cartão de cada nó */
  function resumo(n) {
    const d = n.data, ha_ = iso => `há ${ha(agora() - t(iso))}`;
    if (n.kind === "agent") return `${maquina ? "" : nomeDa(d.host) + " · "}${d.runs} ${d.runs === 1 ? "sessão" : "sessões"}`;
    if (n.kind === "issue") return d.title || d.repo;
    if (n.kind === "artifact") return [raiz.PULSO_SITUACAO[d.state], d.title || d.repo].filter(Boolean).join(" · ");
    if (n.kind === "gate") return `Espera sua resposta ${ha_(d.since)}`;
    if (d.ended_at) return `Terminou ${ha_(d.ended_at)}`;
    const custo = d.cost_usd === null || d.cost_usd === undefined ? "" : ` · ${dolar(d.cost_usd)}`;
    return `${fazendo({estado: d.state, estacao: d.station, ferramenta: d.tool})} ${ha_(d.since)}${custo}`;
  }
  const grafo = raiz.PulsoGrafo ? raiz.PulsoGrafo({escolheu: id => doGrafo(id, true), resumo, nomeDa, ha, agora, lado: () => vista === "grafo"}) : null;
  for (const b of document.querySelectorAll("[data-vista]")) b.addEventListener("click", () => trocaVista(b.dataset.vista));
  for (const b of $("grafo-modos").children) b.addEventListener("click", () => { grafo.modo(b.dataset.modo); painel(); });

  $("pulso-titulo").tabIndex = -1;
  $("pulso-voltar").addEventListener("click", () => escolhe("", true));
  pag.addEventListener("keydown", e => { if (e.key === "Escape" && no) escolhe("", true); else if (e.key === "Escape" && grafo) grafo.limpa(); });
  let ultimo = 0;
  setInterval(() => {
    if (!con.caiu && !con.cheio && !con.entrar && Date.now() - ouvido > SILENCIO) { con.caiu = ouvido; abre(); }
    if (ordem === null && !con.cheio && !con.caiu) return;   // ainda sem foto: fica a lista que veio com a página
    if (sujo || Date.now() - ultimo >= 1000) { ultimo = Date.now(); desenha(); }
  }, 500);
  addEventListener("pagehide", () => fonte && fonte.close());
  addEventListener("pageshow", e => { if (e.persisted) abre(); });
  $("pulso-numeros").hidden = $("pulso-painel").hidden = false;
  $("pulso-vistas").hidden = !grafo;
  poe($("pulso-conexao-texto"), "Conectando…");
  if (grafo) trocaVista("grafo");
  abre();
})(typeof window === "undefined" ? globalThis : window);
