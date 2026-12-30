/* Textos do Pulso (pulso.js), chamados direto pelo node, sem DOM nem dependência. */
const T = require("../../docker/agent-studio/agent_studio/static/pulso.js");
const F = "America/Sao_Paulo", at = s => Date.parse(`2026-01-02T${s}Z`);
let falhas = 0;
const check = (nome, ok) => { process.stdout.write((ok ? "ok   " : "FAIL ") + nome + "\n"); if (!ok) falhas++; };
const con = x => T.conexao({caiu: null, cheio: false, entrar: false, atraso: null, ...x}, F);
check("nenhuma sessão, com a hora da última no fuso da config", T.vazio(at("00:40:00"), F) === "Nenhum agente trabalhando agora. A última sessão terminou às 21:40.");
check("nenhuma sessão e nenhuma antes", T.vazio(null, F) === "Nenhum agente trabalhando agora.");
check("conexão caiu", con({caiu: at("01:21:00")}) === "Sem conexão desde 22:21. Tentando de novo.");
check("ao vivo, com e sem atraso medido", con({}) === "Ao vivo" && con({atraso: 12000}) === "Ao vivo, com 12 s de atraso");
check("login vencido e telas demais têm texto próprio", /Entre de novo/.test(con({entrar: true, caiu: 1})) && /8 telas/.test(con({cheio: true})));
check("máquina sem dado há mais de 15 min", T.semDado("Notebook", at("15:10:00"), at("15:26:00"), F) === "Sem dados de Notebook desde 12:10.");
check("máquina com dado recente não avisa", T.semDado("Notebook", at("15:10:00"), at("15:20:00"), F) === "");
const faz = (estado, estacao, ferramenta) => T.fazendo({estado, estacao, ferramenta});
check("o que cada sessão faz", faz("ferramenta", "testes", "Bash") === "Rodando testes" && faz("ferramenta", "arquivos", "Read") === "Nos arquivos (Read)"
  && faz("ferramenta", "outras", "WebFetch") === "Usando WebFetch" && faz("esperando", "claude", null) === "Esperando você" && faz("erro") === "Deu erro");
check("fatos", T.fato({acao: "ferramenta", ferramenta: "Bash", ok: false, duracao_ms: 41000}) === "Bash falhou em 41 s" && T.fato({acao: "prompt"}) === "Recebeu um pedido");
process.exit(falhas ? 1 : 0);
