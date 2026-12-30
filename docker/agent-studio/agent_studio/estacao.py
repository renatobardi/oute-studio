"""Estação do Pulso: em que tipo de trabalho a ferramenta em uso está (`claude`, `arquivos`, `memoria`, `testes`, `github`,
`pacotes`, `terminal` ou `outras`).

O comando do Bash é lido **só aqui**, para escolher um nome desta lista fixa, e é descartado em seguida: nada dele sai desta
função nem fica no estado. Comando composto (`cd x && npm ci`) vale pelo passo mais específico, nesta ordem: testes, pacotes,
GitHub, memória. Na dúvida, `terminal`.
"""
import os
import re
import shlex

CLAUDE, ARQUIVOS, MEMORIA, TESTES, GITHUB, PACOTES, TERMINAL, OUTRAS = (
    "claude", "arquivos", "memoria", "testes", "github", "pacotes", "terminal", "outras")
ESTACOES = (CLAUDE, ARQUIVOS, MEMORIA, TESTES, GITHUB, PACOTES, TERMINAL, OUTRAS)
_ORDEM = (TESTES, PACOTES, GITHUB, MEMORIA)

_ARQUIVOS = {"Read", "Edit", "MultiEdit", "Write", "NotebookEdit", "NotebookRead", "Grep", "Glob", "LS"}
_SHELL = {"Bash", "PowerShell"}
MAX_COMANDO = 4000   # o começo do comando basta para escolher; o resto pode ser um arquivo inteiro num heredoc

_HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_]\w*)\1.*?(?:\n[ \t]*\2[ \t]*(?=\n|\Z)|\Z)", re.S)
_VARIAVEL = re.compile(r"[A-Za-z_]\w*=")
_ALVO = re.compile(r"(?:^|[-_.:/])(?:test|tests|teste|testes|testar|lint|check|typecheck|e2e|coverage|spec)(?:$|[-_.:/])")
_TESTADORES = {"pytest", "vitest", "jest", "eslint", "tsc", "ruff", "mypy", "pyright", "shellcheck", "bats", "tox", "nox", "biome", "mocha",
               "golangci-lint", "staticcheck", "ansible-lint", "yamllint", "molecule", "playwright", "cypress", "svelte-check", "oxlint"}
_JS = {"npm", "pnpm", "yarn", "bun"}
# programa que só chama outro: quantas palavras dele pular (o `timeout` leva o prazo)
_CASCAS = {"sudo": 0, "env": 0, "time": 0, "nice": 0, "nohup": 0, "command": 0, "exec": 0, "stdbuf": 0, "timeout": 1, "npx": 0, "bunx": 0, "uvx": 0}
_INSTALA = {
    "npm": {"ci", "i", "install", "add", "update", "uninstall"}, "pnpm": {"i", "install", "add", "update", "remove", "fetch"},
    "yarn": {"install", "add", "upgrade", "remove"}, "bun": {"i", "install", "add", "update", "remove"},
    "pip": {"install", "download", "wheel"}, "pip3": {"install", "download", "wheel"}, "uv": {"sync", "add", "lock", "pip", "tool", "remove"},
    "poetry": {"install", "add", "update", "lock"}, "go": {"get", "install", "mod"}, "cargo": {"add", "install", "fetch", "update"},
    "apt": {"install", "update", "upgrade"}, "apt-get": {"install", "update", "upgrade"}, "brew": {"install", "upgrade", "update"},
    "bundle": {"install", "update"}, "gem": {"install"}, "rustup": {"update", "toolchain", "component", "target"}}


def _palavras(args):
    """Os argumentos que não são opção (`-x`, `--x`)."""
    return [a for a in args if not a.startswith("-")]


def _simples(palavras):
    """Um comando simples (lista de palavras) -> estação, ou `None` se não é de nenhuma das específicas."""
    p = list(palavras)
    while p:
        if _VARIAVEL.match(p[0]):
            p.pop(0)
            continue
        casca = _CASCAS.get(os.path.basename(p[0]))
        if casca is None:
            break
        p.pop(0)
        while p and p[0].startswith("-"):
            p.pop(0)
        del p[:casca]
    if not p:
        return None
    prog, args = os.path.basename(p[0]), p[1:]
    nus = _palavras(args)
    sub = nus[0] if nus else ""
    if prog in ("bash", "sh", "zsh") and sub:
        return TESTES if _ALVO.search(sub.lower()) else None
    if prog.startswith("python") and "-m" in args:
        resto = args[args.index("-m") + 1:]
        return _simples(resto) if resto and resto[0] != "unittest" else (TESTES if resto else None)
    if (prog == "uv" and sub == "run") or (prog in ("pnpm", "yarn", "npm") and sub in ("exec", "dlx")):
        resto = args[args.index(sub) + 1:]
        while resto and resto[0].startswith("-"):
            resto = resto[1:]
        return _simples(resto)
    if prog in _TESTADORES:
        return TESTES
    if prog in _JS:
        alvo = nus[1] if sub in ("run", "run-script") and len(nus) > 1 else sub
        if alvo == "t" or alvo in _TESTADORES or _ALVO.search(alvo.lower()):
            return TESTES
    if prog == "prettier" and "--check" in args:
        return TESTES
    if (prog == "go" and sub in ("test", "vet")) or (prog == "cargo" and sub in ("test", "clippy", "check", "nextest")):
        return TESTES
    if prog in ("make", "just", "task") and any(_ALVO.search(a.lower()) for a in nus):
        return TESTES
    if "/" in p[0] and _ALVO.search(p[0].lower()):
        return TESTES
    if sub in _INSTALA.get(prog, ()) or (prog == "yarn" and not args):
        return PACOTES
    if prog in ("gh", "oute-gh"):
        return GITHUB
    if prog == "git":
        i = 0
        while i < len(args) and args[i].startswith("-"):
            i += 2 if args[i] in ("-C", "-c") else 1
        return GITHUB if i < len(args) and args[i] in ("push", "fetch", "pull", "clone") else None
    return MEMORIA if prog == "ai-memory" else None


def do_comando(comando):
    """Texto do Bash -> estação. Comando que não dá para ler (aspas abertas) = `terminal`."""
    if not isinstance(comando, str) or not comando.strip():
        return TERMINAL
    try:
        lex = shlex.shlex(_HEREDOC.sub(" ", comando[:MAX_COMANDO]).replace("\\\n", " ").replace("\n", " ; "), posix=True, punctuation_chars=";&|()")
        lex.whitespace_split = True
        lex.commenters = ""
        partes, atual = [], []
        for palavra in lex:
            if palavra and set(palavra) <= set(";&|()"):
                partes.append(atual)
                atual = []
            else:
                atual.append(palavra)
        partes.append(atual)
    except ValueError:
        return TERMINAL
    achadas = {_simples(p) for p in partes}
    return next((e for e in _ORDEM if e in achadas), TERMINAL)


def da_ferramenta(nome, servidor=None, comando=None):
    """Nome da ferramenta, servidor MCP (se for de um) e comando (se for o Bash) -> estação."""
    if servidor:
        s = servidor.lower()
        return MEMORIA if "memory" in s else GITHUB if "github" in s else OUTRAS
    if nome in _SHELL:
        return do_comando(comando)
    return ARQUIVOS if nome in _ARQUIVOS else OUTRAS
