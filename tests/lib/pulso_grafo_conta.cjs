/* As contas da vista em grafo (pulso_grafo.js), chamadas direto pelo node: mudanças do canal, faixas, trava, foco e tempo. */
const G = require("../../docker/agent-studio/agent_studio/static/pulso_grafo.js");
let falhas = 0;
const check = (nome, ok) => { process.stdout.write((ok ? "ok   " : "FAIL ") + nome + "\n"); if (!ok) falhas++; };
const hora = i => new Date(1767225600000 + i * 1000).toISOString();
const no = (id, kind, status = "running", data = {}, i = 0) => ({id, kind, status, label: id, group: null, origin: "declared", rev: 1, data: {...(kind === "issue" ? {repo: "exemplo", number: 1} : {}), started_at: hora(i), ...data}});
const liga = (kind, a, b) => ({id: `${kind}|${a}|${b}`, kind, from: a, to: b, origin: "declared", since: hora(0)});
const monta = (nodes, edges) => G.daFoto({nodes, edges});
const arruma = (g, fechados = new Set(), ordem = new Map()) => G.organiza(g, fechados, ordem);
const issue = (n, s, repo = "exemplo") => no(`issue:${repo}/${n}`, "issue", s, {repo, number: n}, n), run = (n, s, tipo = "session", i = n) => no(`run:${n}`, "run", s, {type: tipo}, i);

// ---- mudanças do canal
{
  const g = monta([run("a", "running", "session", 1)], []);
  check("patch: muda só o que veio", G.aplica(g, {tipo: "node.patch", id: "run:a", rev: 3, set: {status: "failed", data: {tool: "Bash"}}}) === "forma" && g.nos.get("run:a").status === "failed" && g.nos.get("run:a").data.type === "session");
  check("rev igual ou menor é ignorado", G.aplica(g, {tipo: "node.patch", id: "run:a", rev: 3, set: {status: "done"}}) === "" && g.nos.get("run:a").status === "failed");
  check("medida não refaz o desenho", G.aplica(g, {tipo: "metric", id: "run:a", rev: 4, tokens: 5, cost_usd: 1, duration_ms: 2}) === "dado" && g.nos.get("run:a").data.tokens === 5);
  check("mudança de nó que não existe não quebra", G.aplica(g, {tipo: "node.patch", id: "run:z", rev: 9, set: {}}) === "" && G.aplica(g, {tipo: "coisa.nova", id: "run:a", rev: 9}) === "");
  check("sai", G.aplica(g, {tipo: "node.remove", id: "run:a", rev: 5}) === "forma" && !g.nos.size);
}
// ---- faixas
{
  const nos = [no("agent:m/autora", "agent"), issue(1), run(1), run(11, "running", "subagent"), issue(2), run(2), no("pr:exemplo/9", "artifact", "unknown", {repo: "exemplo", number: 9}, 20), run(3, "running", "audit"),
    no("gate:x", "gate", "waiting", {}, 20), run(4), no("gate:solto", "gate", "waiting")];
  const ls = [liga("EXECUTES", "agent:m/autora", "run:1"), liga("SPAWNED", "issue:exemplo/1", "run:1"), liga("SPAWNED", "run:1", "run:11"), liga("SPAWNED", "issue:exemplo/2", "run:2"), liga("SPAWNED", "issue:exemplo/2", "run:3"),
    liga("CONSUMES", "run:3", "pr:exemplo/9"), liga("ASKS", "run:2", "gate:x"), liga("SPAWNED", "run:4", "run:1")];
  const g = monta(nos, ls), ordem = new Map(), d = arruma(g, new Set(), ordem), x = i => d.pos.get(i)[0], y = i => d.pos.get(i)[1], f = i => d.faixa.get(i);
  check("da esquerda para a direita: issue, execução, PR, auditoria", x("issue:exemplo/2") < x("run:2") && x("run:2") < x("pr:exemplo/9") && x("pr:exemplo/9") < x("run:3"));
  check("subagente e pedido ficam à direita de quem os abriu", x("run:11") > x("run:1") && x("gate:x") > x("run:2"));
  check("PR, auditoria e pedido ficam na faixa da issue", ["run:2", "run:3", "pr:exemplo/9", "gate:x"].every(i => f(i) === "issue:exemplo/2") && f("run:11") === "issue:exemplo/1");
  check("equipe no alto e o que não tem issue no fim", d.grupos.map(z => z.id).join() === "equipe,repo:exemplo,soltas" && f("run:4") === "run:4" && f("gate:solto") === "gate:solto");
  const caixas = [...d.pos.values()];
  check("nenhum cartão em cima de outro", caixas.every((a, i) => caixas.every((b, j) => i === j || Math.abs(a[0] - b[0]) >= G.L || Math.abs(a[1] - b[1]) >= G.A)));
  for (let i = 0; i < 6; i++) { g.nos.set(`run:n${i}`, run(`n${i}`, "running", "session", 50 + i)); g.ligas.set(`n${i}`, liga("SPAWNED", "issue:exemplo/1", `run:n${i}`)); }
  g.nos.set("issue:exemplo/0", issue(0)); g.nos.set("run:0", run(0)); g.ligas.set("z", liga("SPAWNED", "issue:exemplo/0", "run:0"));
  const e = arruma(g, new Set(), ordem);
  check("fato numa faixa não muda a horizontal de ninguém", [...d.pos].every(([i, p]) => e.pos.get(i)[0] === p[0]));
  check("e só empurra para baixo: quem já estava segue na mesma ordem", e.pos.get("run:1")[1] === y("run:1") && e.pos.get("issue:exemplo/2")[1] > y("issue:exemplo/2") && e.pos.get("issue:exemplo/0")[1] > e.pos.get("issue:exemplo/2")[1]);
  const fe = arruma(g, new Set(["repo:exemplo"]), ordem);
  check("grupo fechado: os nós dele saem do desenho", !fe.pos.has("run:1") && fe.pos.has("run:4"));
  g.nos.clear(); g.ligas.clear(); arruma(g, new Set(), ordem);
  check("quem saiu não fica na memória", ordem.size === 0);
}
{
  const g = monta([run("a", "running", "subagent", 1), run("b", "running", "subagent", 2)], [liga("SPAWNED", "run:a", "run:b"), liga("SPAWNED", "run:b", "run:a")]);
  check("subagentes em círculo não travam a página", arruma(g).pos.size === 2);
}
{
  const pr = no("pr:exemplo/9", "artifact", "unknown", {repo: "exemplo", number: 9});
  let d = arruma(monta([issue(1), pr, run(3, "running", "audit")], [liga("SPAWNED", "issue:exemplo/1", "run:3"), liga("CONSUMES", "run:3", "pr:exemplo/9"), liga("PRODUCES", "issue:exemplo/1", "pr:exemplo/9")]));
  check("PR ligado à issue fica na faixa dela", d.faixa.get("pr:exemplo/9") === "issue:exemplo/1" && d.pos.get("pr:exemplo/9")[1] === d.pos.get("issue:exemplo/1")[1]);
  d = arruma(monta([issue(1), issue(2), pr, run(1), run(3, "running", "audit")], [liga("SPAWNED", "issue:exemplo/2", "run:1"), liga("PRODUCES", "run:1", "pr:exemplo/9"), liga("SPAWNED", "issue:exemplo/1", "run:3"), liga("CONSUMES", "run:3", "pr:exemplo/9")]));
  check("vale a faixa de quem escreve o PR, não a de quem o lê", d.faixa.get("pr:exemplo/9") === "issue:exemplo/2");
}
// ---- câmera
{
  const {rola, aVista} = G;
  check("roda: se tudo cabe, não anda", rola(100, 300, 500, 800) === 100 && rola(100, -300, 500, 800) === 100);
  check("roda: para na borda, dos dois lados", rola(20, 5000, 1000, 800) === -220 && rola(-100, -5000, 1000, 800) === 20 && rola(20, 100, 1000, 800) === -80);
  check("roda: quem está além da borda só volta", rola(200, -50, 1000, 800) === 200 && rola(200, 50, 1000, 800) === 150 && rola(-400, 50, 1000, 800) === -400 && rola(-400, -50, 1000, 800) === -350);
  let some = 0;
  for (const s of [50, 400, 800, 5000]) for (const x of [-1e6, -900, 0, 300, 1e6]) { const y = aVista(x, s, 800), ve = Math.min(800, y + s) - Math.max(0, y); if (ve < Math.min(320, s) - .001) some++; }
  check("a câmera nunca perde o desenho de vista", some === 0 && aVista(30, 5000, 800) === 30);
}
// ---- trava
{
  const base = () => monta([issue(1, "waiting"), run(1, "waiting"), no("gate:x", "gate", "waiting"), issue(2, "blocked"), issue(3, "blocked"), issue(4, "failed"), run(4, "failed"), issue(5)],
    [liga("SPAWNED", "issue:exemplo/1", "run:1"), liga("ASKS", "run:1", "gate:x"), liga("BLOCKS", "issue:exemplo/1", "issue:exemplo/2"), liga("BLOCKS", "issue:exemplo/2", "issue:exemplo/3"), liga("SPAWNED", "issue:exemplo/4", "run:4")]);
  let g = base(), t = G.maiorTrava(g, G.indice(g));
  check("a corrente mais longa, da issue até a causa", t.caminho.join(" ") === "issue:exemplo/3 issue:exemplo/2 issue:exemplo/1 run:1 gate:x" && t.causa === "gate:x" && t.presas === 3);
  g.ligas.set("volta", liga("BLOCKS", "issue:exemplo/3", "issue:exemplo/2"));
  t = G.maiorTrava(g, G.indice(g));
  check("ciclo de bloqueios: marca os dois e segue", t.ciclo.has("issue:exemplo/2") && t.ciclo.has("issue:exemplo/3") && t.causa === "gate:x");
  g = monta([issue(4, "failed"), run(4, "failed"), issue(5)], [liga("SPAWNED", "issue:exemplo/4", "run:4")]);
  t = G.maiorTrava(g, G.indice(g));
  check("só com erro: a causa é a execução que falhou", t.causa === "run:4" && t.presas === 1);
  g = monta([issue(5), run(5)], [liga("SPAWNED", "issue:exemplo/5", "run:5")]);
  check("nada travado: não há trava a mostrar", G.maiorTrava(g, G.indice(g)) === null);
  g = base(); const ix = G.indice(g), s = (id, m) => [...G.acesos(g, ix, id, m)].sort().join(" ");
  check("foco: vizinhos, antes, depois e trava", s("run:1", "viz") === "gate:x issue:exemplo/1 run:1" && s("gate:x", "antes") === "gate:x issue:exemplo/1 run:1" && s("issue:exemplo/2", "depois") === "issue:exemplo/2 issue:exemplo/3" && s("issue:exemplo/2", "trava") === "gate:x issue:exemplo/1 issue:exemplo/2 run:1");
}
// ---- muitos nós
{
  const nos = [], ls = [];
  for (let r = 0; r < 10; r++) for (let i = 0; i < 25; i++) {
    const n = r * 100 + i, st = r < 2 ? "running" : "unknown", repo = `repo-${r}`;
    nos.push(issue(n, st, repo), run(n, st), run(`${n}s`, st, "subagent", n), run(`${n}t`, st, "subagent", n));
    ls.push(liga("SPAWNED", `issue:${repo}/${n}`, `run:${n}`), liga("SPAWNED", `run:${n}`, `run:${n}s`), liga("SPAWNED", `run:${n}`, `run:${n}t`));
  }
  const g = monta(nos, ls), fechados = new Set(), ordem = new Map(), antes = arruma(g, fechados, ordem);
  const some = G.fechaSozinhos(g, antes.grupos, fechados, new Set());
  some.forEach(x => fechados.add(x));
  const d = arruma(g, fechados, ordem);
  check("1.000 nós: fecha grupos até sobrar no máximo 300 abertos", d.pos.size <= G.ABERTOS && d.pos.size > 0);
  check("e os que têm trabalho vivo ficam", !fechados.has("repo:repo-0") && !fechados.has("repo:repo-1"));
  check("grupo que a pessoa abriu não se fecha sozinho", !G.fechaSozinhos(g, antes.grupos, new Set(), new Set(["repo:repo-5"])).includes("repo:repo-5"));
  const t0 = process.hrtime.bigint();
  for (let i = 0; i < 20; i++) { arruma(g, fechados, ordem); G.maiorTrava(g, G.indice(g)); }
  const ms = Number(process.hrtime.bigint() - t0) / 2e7;
  check(`refazer o desenho com 1.000 nós, 300 abertos: ${ms.toFixed(1)} ms (limite 50)`, ms < 50);
}
process.exit(falhas ? 1 : 0);
