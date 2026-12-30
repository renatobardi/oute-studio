/* A vista em grafo (oute-studio#18) num navegador, com um canal de mentira que o teste controla. Uso: URL=… TOKEN=… node pulso_grafo_tela.cjs */
const {chromium} = require("playwright");
const {URL: U, TOKEN} = process.env;
let falhas = 0;
const check = (nome, ok) => { process.stdout.write((ok ? "ok   " : "FAIL ") + nome + "\n"); if (!ok) falhas++; };
const T0 = Date.now(), iso = s => new Date(T0 + s * 1000).toISOString();
const ESTADOS = ["queued", "running", "waiting", "blocked", "failed", "done", "unknown"], TIPOS = ["agent", "issue", "run", "artifact", "gate"];
const no = (id, kind, status, data = {}) => ({id, kind, status, label: id, group: null, origin: "declared", rev: 1, data: {...{
  agent: {role: "autora", host: "maquina-a", runs: 1}, issue: {repo: "exemplo", number: 1, title: null, priority: null}, artifact: {type: "pr", repo: "exemplo", number: 2, commit: null},
  gate: {type: "request", host: "maquina-a", since: iso(-60)},
  run: {type: "session", host: "maquina-a", role: "autora", model: "modelo-x", state: "pensando", tool: null, station: "claude", started_at: iso(-90), since: iso(-60), ended_at: null, tokens: null, cost_usd: null, duration_ms: 1}}[kind], ...data}});
const liga = (kind, a, b) => ({id: `${kind}|${a}|${b}`, kind, from: a, to: b, origin: "declared", since: iso(0)});
const foto = (nodes, edges, ordem = 1) => ({ordem, agora: iso(0), maquinas: [{id: "maquina-a", ultimo_dado: iso(0), bpm: 1, esperando: 0}], sessoes: [], ultima_sessao: null, chamadas: [], acoes: [], grafo: {nodes, edges}});
const issue = (n, status, repo = "exemplo") => no(`issue:${repo}/${n}`, "issue", status, {repo, number: n});

(async () => {
  const b = await chromium.launch(process.env.CHROMIUM ? {executablePath: process.env.CHROMIUM} : {});
  const abre = async (opcoes, f) => {
    const c = await b.newContext({viewport: {width: 1440, height: 1000}, ...opcoes}), p = await c.newPage(), erros = [];
    p.on("pageerror", e => erros.push(e.message));
    p.on("console", m => m.type() === "error" && /Content Security|TypeError/.test(m.text()) && erros.push(m.text()));
    await c.addInitScript(() => {
      window.EventSource = class extends EventTarget {
        static CLOSED = 2;
        constructor() { super(); this.readyState = 1; window.canal = this; }
        close() {}
      };
      window.manda = (tipo, d) => window.canal.dispatchEvent(new MessageEvent(tipo, {data: JSON.stringify(d)}));
    });
    await p.goto(`${U}/login`);
    await p.fill("#token", TOKEN);
    await p.click("button[type=submit]");
    await p.waitForURL(u => u.pathname === "/");
    await p.goto(`${U}/pulso`);
    await p.waitForFunction(() => window.canal);
    const manda = (tipo, d) => p.evaluate(([t, x]) => window.manda(t, x), [tipo, d]);
    await manda("foto", f);
    await p.waitForSelector(".no", {state: "attached"});
    await p.waitForTimeout(700);
    return {c, p, erros, manda};
  };

  // ---- título, PR e o que não pode tapar nó
  {
    const {c, p, erros} = await abre({}, foto([no("issue:exemplo/1", "issue", "unknown", {title: "Título de exemplo", state: "aberta"}), no("pr:exemplo/2", "artifact", "done", {title: "PR de exemplo", state: "merged"})], [liga("PRODUCES", "issue:exemplo/1", "pr:exemplo/2")]));
    const texto = async i => p.innerText(`[data-no="${i}"] .no-texto`);
    check("o cartão traz o título da issue e a situação do PR", (await texto("issue:exemplo/1")) === "Título de exemplo" && (await texto("pr:exemplo/2")) === "Entrou na main · PR de exemplo");
    check("a ligação da issue com o PR aparece sem foco", (await p.$$(".liga-PRODUCES")).length === 1);
    check("os botões de zoom ficam fora do grafo, e o mapa some se tudo está à vista", await p.evaluate(() => !document.querySelector("#grafo-palco [data-zoom]") && document.querySelector("#grafo-mapa").classList.contains("sobra")));
    for (let i = 0; i < 6; i++) await p.click('[data-zoom="1.35"]');
    await p.waitForTimeout(400);
    check("e volta quando algo sai da vista", await p.evaluate(() => !document.querySelector("#grafo-mapa").classList.contains("sobra")));
    check("título e PR: sem erro " + erros.join(" | "), !erros.length);
    await c.close();
  }
  // ---- rolar a página com o cursor no grafo não o tira da tela
  for (const [nome, viewport, quantas] of [["janela alta, tudo cabe", {width: 1265, height: 1230}, 3], ["notebook, não cabe", {width: 1440, height: 800}, 14]]) {
    const {c, p, erros} = await abre({viewport}, foto(Array.from({length: quantas}, (_, i) => issue(i + 1, "running")), []));
    const conta = () => p.evaluate(() => {
      const r = document.querySelector("#grafo-palco").getBoundingClientRect();
      return [...document.querySelectorAll(".no")].filter(x => { const q = x.getBoundingClientRect(); return q.bottom > r.top && q.top < r.bottom && q.right > r.left && q.left < r.right; }).length;
    });
    const abriu = await conta(), y0 = await p.evaluate(() => scrollY), r = await p.$eval("#grafo-palco", x => { const q = x.getBoundingClientRect(); return [q.left + q.width / 2, q.top + 60]; });
    for (const d of [300, -300]) {
      await p.mouse.move(...r);
      for (let i = 0; i < 12; i++) { await p.mouse.wheel(0, d); await p.waitForTimeout(40); }
      if (d > 0) check(`${nome}: a página rola quando o grafo chega ao fim`, (await p.evaluate(() => scrollY)) > y0);
      check(`${nome}: rolar para ${d > 0 ? "baixo" : "cima"} deixa os nós à vista`, abriu > 0 && (await conta()) >= Math.min(abriu, 3));
      await p.evaluate(() => scrollTo(0, 0));
    }
    check(`${nome}: a barra do alto fica numa linha, e sem erro ` + erros.join(" | "), !erros.length && (await p.$eval(".grafo-filtros", x => x.clientHeight)) < 70);
    await c.close();
  }
  // ---- cada tipo e cada estado: forma, borda e voz
  {
    const nos = TIPOS.flatMap(k => ESTADOS.map(e => no(`${k}-${e}`, k, e, k === "issue" ? {number: ESTADOS.indexOf(e)} : {})));
    const {c, p, erros} = await abre({}, foto(nos, []));
    const visto = await p.evaluate(() => Object.fromEntries([...document.querySelectorAll(".no")].map(b => { const s = getComputedStyle(b); return [b.dataset.no, {raio: s.borderRadius + getComputedStyle(b.firstChild).transform, cor: s.borderTopColor, traco: s.borderTopStyle, voz: b.getAttribute("aria-label")}]; })));
    const formas = TIPOS.map(k => visto[`${k}-running`].raio);
    check("forma é o tipo: cinco formas, iguais em todo estado", new Set(formas).size === 5 && TIPOS.every(k => ESTADOS.every(e => visto[`${k}-${e}`].raio === visto[`${k}-running`].raio)));
    const cor = e => visto[`run-${e}`].cor;
    check("cor é o estado: rodando, esperando, falhou e o resto", new Set(["running", "waiting", "failed", "unknown"].map(cor)).size === 4 && cor("done") === cor("unknown"));
    check("bloqueada tem a borda tracejada, e só ela", TIPOS.every(k => ESTADOS.every(e => (visto[`${k}-${e}`].traco === "dashed") === (e === "blocked"))));
    const voz = {agent: "Agente:", issue: "Issue:", run: "Execução:", artifact: "Artefato:", gate: "Pedido:"}, est = {queued: "Na fila", running: "Rodando", waiting: "Esperando você", blocked: "Bloqueada", failed: "Falhou", done: "Concluída", unknown: "Sem novidade"};
    check("o leitor de tela ouve o tipo e o estado", TIPOS.every(k => ESTADOS.every(e => visto[`${k}-${e}`].voz.startsWith(voz[k]) && visto[`${k}-${e}`].voz.includes(`. ${est[e]}. `))));
    check("tipos e estados: sem erro " + erros.join(" | "), !erros.length);
    await c.close();
  }

  // ---- uma rodada: ligações, foco, trava, teclado, mudança e texto hostil
  {
    const mau = '<img src=x onerror="window.furou=1">';
    const nos = [no("agent:maquina-a/autora", "agent", "waiting"), issue(1, "waiting"), issue(2, "running"), no("run:a", "run", "waiting", {state: "esperando"}), no("run:b", "run", "running"), no("gate:x", "gate", "waiting"), {...no("run:mau", "run", "running", {type: "subagent", tool: mau, state: "ferramenta", station: "outras"}), label: mau}];
    const ls = [liga("EXECUTES", "agent:maquina-a/autora", "run:a"), liga("SPAWNED", "issue:exemplo/1", "run:a"), liga("SPAWNED", "issue:exemplo/2", "run:b"), liga("ASKS", "run:a", "gate:x"), liga("SPAWNED", "run:b", "run:mau")];
    const {c, p, erros, manda} = await abre({}, foto(nos, ls));
    const conta = s => p.locator(s).count(), seletor = i => `.no[data-no="${i}"]`;
    check("ligação de agente só no foco", (await conta(".liga")) === 4 && (await conta(".liga-EXECUTES")) === 0);
    await p.hover(seletor("agent:maquina-a/autora"));
    await p.waitForTimeout(100);
    check("mouse em cima do agente: a ligação dele aparece e o resto apaga", (await conta(".liga-EXECUTES")) === 1 && (await conta(".no.apagado")) === 5);
    await p.mouse.move(5, 5);
    check("maior trava no alto, com a causa e quantas issues segura", /sem resposta há 1 min, segura 1 issue$/.test(await p.innerText("#grafo-trava")));
    await p.click("#grafo-trava");
    await p.waitForTimeout(400);
    check("clique na trava mostra o caminho", (await p.$$eval(".no:not(.apagado)", x => x.map(b => b.dataset.no).sort().join())) === "gate:x,issue:exemplo/1,run:a" && (await conta(".liga.trava")) === 2);
    await p.keyboard.press("Escape");
    check("Esc limpa a trava", (await conta(".no.apagado")) === 0);

    const alcancados = new Set();
    await p.focus("#grafo-busca");
    for (let i = 0; i < 20; i++) { await p.keyboard.press("Tab"); const id = await p.evaluate(() => document.activeElement.dataset.no); if (id) alcancados.add(id); }
    check("todo nó é alcançado pelo teclado", alcancados.size === nos.length);
    await p.focus(seletor("gate:x"));
    await p.keyboard.press("Enter");
    check("Enter abre o painel do pedido", (await p.innerText("#pulso-painel-titulo")) === "gate:x" && /pedido de/.test(await p.innerText("#grafo-ligados")));
    await p.click("[data-modo=antes]");
    check("antes: tudo o que levou até ele", (await p.$$eval(".no:not(.apagado)", x => x.length)) === 3);
    await p.click(".grafo-ligado");
    check("a ligação do painel leva ao outro nó", (await p.getAttribute(seletor("run:a"), "aria-pressed")) === "true");
    await p.keyboard.press("Escape");
    check("Esc limpa o foco e volta ao nó", (await conta(".no.apagado, .no.escolhido")) === 0 && (await p.evaluate(() => document.activeElement.dataset.no)) === "run:a");

    const onde = () => p.$$eval(".no", x => Object.fromEntries(x.map(b => [b.dataset.no, b.style.transform]))), camera = () => p.evaluate(() => document.querySelector("#grafo-mundo").style.transform);
    const antes = await onde(), cam = await camera();
    await manda("fato", {ordem: 2, tipo: "node.upsert", node: {...no("run:c", "run", "running", {started_at: iso(1)}), rev: 2}});
    await manda("fato", {ordem: 3, tipo: "edge.upsert", edge: liga("SPAWNED", "issue:exemplo/1", "run:c")});
    await p.waitForSelector(seletor("run:c"));
    /* a posição só vale com os nós parados: numa máquina ocupada, a transição passa dos 220 ms */
    let agora = null;
    for (let i = 0, era = ""; i < 40; i++) {
      await p.waitForTimeout(300);
      agora = await onde();
      if (era === JSON.stringify(agora) && agora["run:b"] !== antes["run:b"]) break;
      era = JSON.stringify(agora);
    }
    const x = s => /translate\(([-\d.]+)px/.exec(s)[1];
    check("fato novo: ninguém muda na horizontal e a câmera fica", Object.keys(antes).every(i => x(antes[i]) === x(agora[i])) && cam === await camera() && antes["run:b"] !== agora["run:b"]);
    await manda("fato", {ordem: 4, tipo: "node.patch", id: "run:b", rev: 4, set: {status: "failed", data: {state: "erro"}}});
    await p.waitForSelector(`${seletor("run:b")}[data-estado=failed]`);
    check("mudança de estado chega", /Deu erro/.test(await p.innerText(seletor("run:b"))));

    await p.fill("#grafo-busca", "issue:exemplo/2");
    check("busca apaga o resto sem mover ninguém", (await p.$$eval(".no:not(.apagado)", y => y.map(z => z.dataset.no).join())) === "issue:exemplo/2" && JSON.stringify(await onde()) === JSON.stringify(agora));
    await p.fill("#grafo-busca", "");
    await p.selectOption("#grafo-estado", "travado");
    check("filtro de estado", (await p.$$eval(".no:not(.apagado)", y => y.length)) === 5);
    await p.selectOption("#grafo-estado", "");
    await p.click("[data-tipo=gate]");
    check("tipo desligado some", !(await p.isVisible(seletor("gate:x"))));
    await p.click("[data-tipo=gate]");
    await p.click(".grupo-titulo[aria-expanded=true] >> text=exemplo");
    await p.waitForTimeout(100);
    check("fechar o grupo guarda os nós dele", (await conta(seletor("run:a"))) === 0 && (await p.getAttribute(".grupo.fechado .grupo-titulo", "aria-expanded")) === "false");
    await p.click(".grupo.fechado .grupo-titulo");
    await p.waitForTimeout(100);

    const palco = await p.locator("#grafo-palco").boundingBox();
    const c0 = await camera();
    await p.mouse.move(palco.x + palco.width - 200, palco.y + 20); await p.mouse.down(); await p.mouse.move(palco.x + palco.width - 260, palco.y + 60, {steps: 4}); await p.mouse.up();
    const c1 = await camera();
    await p.keyboard.down("Control"); await p.mouse.wheel(0, 100); await p.keyboard.up("Control");
    await p.waitForTimeout(100);
    const escala = s => Number(/scale\(([\d.]+)/.exec(s)[1]);
    check("arrastar move e Ctrl com a roda dá zoom", c0 !== c1 && escala(c0) === escala(c1) && escala(await camera()) < escala(c1));
    check("nome com marcação aparece como texto", (await p.evaluate(() => !window.furou && !document.querySelector("#pulso img"))) && (await p.getAttribute(seletor("run:mau"), "aria-label")).startsWith("Execução: <img"));

    for (let i = 0; i < 14; i++) await p.click("[data-zoom='0.74']");
    await p.waitForTimeout(400);
    check("de longe: só os grupos, com um ponto por nó", !(await p.isVisible(".no")) && (await p.isVisible(".grupo-pontos i")) && (await conta(".grupo-pontos i")) === 8);

    // horas de uso em segundos: nós que entram e saem não deixam resto na página
    const resto = () => p.evaluate(() => document.querySelectorAll("#pulso *").length);
    let ordem = 4;
    const ida = async volta => {
      await p.evaluate(([o, v, modelo]) => { for (let i = 0; i < 100; i++) window.manda("fato", {ordem: o + i + 1, tipo: "node.upsert", node: {...modelo, id: `run:v${v}-${i}`, rev: o + i + 1}}); }, [ordem, volta, no("x", "run", "running")]);
      ordem += 100; await p.waitForTimeout(700);
      await p.evaluate(([o, v]) => { for (let i = 0; i < 100; i++) window.manda("fato", {ordem: o + i + 1, tipo: "node.remove", id: `run:v${v}-${i}`, rev: o + i + 1}); }, [ordem, volta]);
      ordem += 100; await p.waitForTimeout(700);
    };
    await ida(0);
    const r1 = await resto();
    for (let v = 1; v < 5; v++) await ida(v);
    check("nós que entram e saem não deixam resto", (await resto()) === r1);
    check("rodada: sem erro " + erros.join(" | "), !erros.length);
    await c.close();
  }

  // ---- movimento reduzido e celular
  {
    const {c, p} = await abre({reducedMotion: "reduce", viewport: {width: 390, height: 844}}, foto([issue(1, "running"), no("run:a", "run", "running")], [liga("SPAWNED", "issue:exemplo/1", "run:a")]));
    check("movimento reduzido: nada pulsa nem corre", await p.evaluate(() => [...document.querySelectorAll("#pulso-grafo *")].every(e => getComputedStyle(e).animationName === "none")));
    check("390 px: sem rolagem lateral no grafo", await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await c.close();
  }

  // ---- 1.000 nós, 300 abertos: quadros por segundo com a câmera andando (só mede; a máquina do teste não é um notebook)
  {
    const nos = [], ls = [];
    for (let r = 0; r < 10; r++) for (let i = 0; i < 25; i++) {
      const n = r * 100 + i, st = r < 3 ? "running" : "unknown", repo = `repo-${r}`;
      nos.push(issue(n, st, repo), ...["", "s", "t"].map(z => no(`run:${n}${z}`, "run", st, {type: z ? "subagent" : "session"})));
      ls.push(liga("SPAWNED", `issue:${repo}/${n}`, `run:${n}`), liga("SPAWNED", `run:${n}`, `run:${n}s`), liga("SPAWNED", `run:${n}`, `run:${n}t`));
    }
    const {c, p, erros} = await abre({}, foto(nos, ls));
    const abertos = await p.locator(".no").count();
    const palco = await p.locator("#grafo-palco").boundingBox();
    await p.mouse.move(palco.x + 600, palco.y + 300);
    const fps = await p.evaluate(async () => {
      const palco = document.querySelector("#grafo-palco"); let q = 0; const t0 = performance.now();
      await new Promise(ok => { const um = () => { q++; palco.dispatchEvent(new WheelEvent("wheel", {deltaY: q % 80 < 40 ? 30 : -30, cancelable: true})); if (performance.now() - t0 < 2000) requestAnimationFrame(um); else ok(); }; requestAnimationFrame(um); });
      return q / (performance.now() - t0) * 1000;
    });
    check(`1.000 nós: no máximo 300 abertos (${abertos})`, abertos > 0 && abertos <= 300);
    check(`1.000 nós: ${fps.toFixed(0)} quadros por segundo com a câmera andando, sem placa de vídeo (só medida)`, fps > 0);
    check("1.000 nós: sem erro " + erros.join(" | "), !erros.length);
    await c.close();
  }
  await b.close();
  process.exit(falhas ? 1 : 0);
})().catch(e => { process.stdout.write(`FAIL grafo: ${e.message.split("\n")[0]}\n`); process.exit(1); });
