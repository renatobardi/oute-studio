/* O Pulso num navegador de verdade: abre a página, manda um lote e vê a sessão aparecer. Uso: node pulso_tela.cjs <url> (token em TOKEN).
   `/pulso/eventos` é trocado pelo de mentira só nos casos que precisam de um dado impossível de mandar pela ingestão. */
const {chromium} = require("playwright");
const {URL: U = process.argv[2], TOKEN} = process.env;
let falhas = 0;
const check = (nome, ok) => { process.stdout.write((ok ? "ok   " : "FAIL ") + nome + "\n"); if (!ok) falhas++; };
const kv = d => Object.entries(d).map(([key, v]) => ({key, value: typeof v === "number" ? {intValue: String(v)} : {stringValue: v}}));
let n = 0;
async function manda(evento, atributos = {}) {
  const r = await fetch(`${U}/v1/logs`, {method: "POST", headers: {Authorization: `Bearer ${TOKEN}`, "Content-Type": "application/json"}, body: JSON.stringify({resourceLogs: [{
    resource: {attributes: kv({"host.name": "maquina-a", "oute.task.issue": "7", "oute.task.repo": "exemplo"})},
    scopeLogs: [{logRecords: [{timeUnixNano: `${Date.now()}000000`, body: {stringValue: ""}, attributes: kv({"event.name": evento, "event.sequence": ++n, "session.id": "c-tela", ...atributos})}]}]}]})});
  if (r.status !== 200) throw new Error(`ingestão respondeu ${r.status}`);
}
(async () => {
  const b = await chromium.launch(process.env.CHROMIUM ? {executablePath: process.env.CHROMIUM} : {});
  const c = await b.newContext({viewport: {width: 1440, height: 900}}), p = await c.newPage(), erros = [];
  p.on("pageerror", e => erros.push(e.message));
  p.on("console", m => m.type() === "error" && /Content Security|TypeError/.test(m.text()) && erros.push(m.text()));
  await p.goto(`${U}/login`);
  await p.fill("#token", TOKEN);
  await p.click("button[type=submit]");
  await p.waitForURL(u => u.pathname === "/");
  await p.goto(`${U}/pulso`);
  await p.waitForFunction(() => /^Ao vivo/.test(document.querySelector("#pulso-conexao-texto").textContent));
  check("tela: abre no grafo", await p.isVisible("#pulso-grafo") && !(await p.isVisible("#pulso-lista")) && await p.isVisible("#grafo-vazio"));
  await p.click("[data-vista=lista]");
  check("tela: sem sessão, diz que ninguém trabalha", /^Nenhum agente trabalhando agora\./.test(await p.innerText("#pulso-vazio")));
  await manda("user_prompt");
  await p.waitForSelector("tr[data-sessao=c-tela][data-estado=pensando]", {timeout: 5000});
  check("tela: a sessão aparece sozinha", /Issue 7/.test(await p.innerText("tr[data-sessao=c-tela]")) && !(await p.isVisible("#pulso-vazio")));
  await manda("api_request", {input_tokens: 1000, cache_read_tokens: 3000, output_tokens: 50, model: "modelo-x", cost_usd: "0.5"});
  await manda("tool_decision", {tool_name: "Bash", tool_use_id: "u1", decision: "accept", tool_parameters: '{"full_command":"npm test"}'});
  await p.waitForFunction(() => /Rodando testes/.test(document.querySelector("tr[data-sessao=c-tela]").innerText) && /4\.000/.test(document.querySelector(".p-entrada").innerText), null, {timeout: 8000});
  check("tela: estado e tokens mudam sozinhos", true);
  check("tela: KB sem medida é dito, não vira zero", (await p.innerText("#n-enviado")) === "não medido");
  await p.focus(".p-abre");
  await p.keyboard.press("Enter");
  await p.waitForFunction(() => document.activeElement.id === "pulso-painel-titulo");
  check("teclado: Enter abre o painel da sessão", /75%/.test(await p.innerText("#pulso-dados")) && /0,50/.test(await p.innerText("#pulso-dados")));
  await p.waitForTimeout(1200);
  check("teclado: atualizar não rouba o foco", await p.evaluate(() => document.activeElement.id === "pulso-painel-titulo"));
  await p.keyboard.press("Escape");
  check("teclado: Esc volta para a sessão", await p.evaluate(() => document.activeElement.className === "p-abre"));
  await p.click("[data-vista=grafo]");
  await p.waitForSelector(".no-run[data-estado=running]");
  check("grafo: a issue e a sessão aparecem ligadas", (await p.locator(".no").count()) === 3 && (await p.locator(".liga").count()) === 1 && /Issue 7/.test(await p.innerText(".no-run")));
  await p.click(".no-run");
  check("grafo: o painel da sessão é o mesmo da lista", /75%/.test(await p.innerText("#pulso-dados")) && await p.isVisible("#grafo-modos"));
  await p.click("[data-vista=lista]");
  check("trocar de vista mantém a sessão escolhida", (await p.getAttribute(".p-abre", "aria-pressed")) === "true" && /75%/.test(await p.innerText("#pulso-dados")));
  await p.click("[data-vista=grafo]");
  await p.setViewportSize({width: 390, height: 844});
  check("390 px: sem rolagem lateral", await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await c.setOffline(true);
  await p.route("**/pulso/eventos", r => r.abort());
  await p.reload().catch(() => {});
  await c.setOffline(false);
  await p.goto(`${U}/pulso`);
  await p.waitForFunction(() => /^Sem conexão desde|8 telas/.test(document.querySelector("#pulso-conexao-texto").textContent), null, {timeout: 8000});
  check("sem canal: a tela diz", true);
  await p.unroute("**/pulso/eventos");

  // um nome que a ingestão não deixaria passar: a tela também não pode confiar nele
  const mau = '<img src=x onerror="window.furou=1">';
  const foto = {ordem: 1, agora: new Date().toISOString(), maquinas: [{id: mau, ultimo_dado: new Date(Date.now() - 3600e3).toISOString(), bpm: 0, esperando: 0}],
    sessoes: [{id: mau, maquina: mau, nome: mau, papel: mau, repo: mau, modelo: mau, estado: "ferramenta", ferramenta: mau, estacao: "outras", contexto: 1, desde: new Date().toISOString(),
      abriu: new Date().toISOString(), tokens: null, custo: null, kb: null}], ultima_sessao: null, chamadas: [],
    acoes: [{sessao: mau, maquina: mau, acao: "ferramenta", ferramenta: mau, estacao: "outras", ok: false, duracao_ms: 1, hora: new Date().toISOString()}]};
  await p.route("**/pulso/eventos", r => r.fulfill({contentType: "text/event-stream", body: `event: foto\ndata: ${JSON.stringify(foto)}\n\n`}));
  await p.goto(`${U}/pulso`);
  await p.click("[data-vista=lista]");
  await p.waitForSelector(".p-abre");
  await p.waitForFunction(() => document.querySelector(".p-abre").textContent.startsWith("<img"));
  await p.click(".p-abre");
  await p.waitForTimeout(300);
  check("nome com marcação aparece como texto", await p.evaluate(() => !window.furou && !document.querySelector("#pulso img")));
  check("máquina calada: diz desde quando", /Sem dados de .* desde \d\d:\d\d\./.test(await p.innerText("#pulso-maquina-nota")));
  const s = await b.newContext({javaScriptEnabled: false});
  await s.addCookies(await c.cookies());
  const q = await s.newPage();
  await q.goto(`${U}/pulso`);
  check("sem script: a lista do momento está na página", /Issue 7/.test(await q.innerText("#pulso-sessoes")) && /Recarregue/.test(await q.innerText("#pulso-conexao")));
  check(`sem erro de script nem da política de segurança ${erros.join(" | ")}`, !erros.length);
  await b.close();
  process.exit(falhas ? 1 : 0);
})().catch(e => { process.stdout.write(`FAIL tela: ${e.message.split("\n")[0]}\n`); process.exit(1); });
