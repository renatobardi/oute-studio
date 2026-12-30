#!/usr/bin/env bash
# Testes da página Pulso (oute-studio#4 e #18): os textos e as contas do grafo (node), a página que o servidor manda e, onde há Playwright com um Chromium,
# a jornada num navegador. No CI, sem navegador, a jornada é pulada e o teste diz; CHROMIUM=<binário> escolhe outro.
# Uso: tests/agent-studio-pulso.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
. "$ROOT/tests/lib/check.sh"
. "$ROOT/tests/lib/agent-studio.sh"
trap 'studio_stop; rm -rf "${TMP:?}"' EXIT
studio_init

node "$ROOT/tests/lib/pulso_textos.cjs" > "$TMP/js.out" 2>&1; rc=$?
check "os textos rodaram" test "$rc" = 0
check_py_lines "$TMP/js.out"
node "$ROOT/tests/lib/pulso_grafo_conta.cjs" > "$TMP/conta.out" 2>&1; rc=$?
check "as contas do grafo rodaram" test "$rc" = 0
check_py_lines "$TMP/conta.out"

studio_start "$TMP/srv" || die "o serviço não subiu"
ler() { curl -fsS -H "Authorization: Bearer $STUDIO_TOKEN" "$STUDIO_URL$1"; }
ler /pulso > "$TMP/p.html"
check "sem login: vai para a entrada" test "$(hdr location "$STUDIO_URL/pulso")" = "/login?next=%2Fpulso"
check "o item do menu está ativo" grep -q 'href="/pulso" aria-current="page"' "$TMP/p.html"
check "sem sessão, a página diz" grep -q "Nenhum agente trabalhando agora\." "$TMP/p.html"
check "sem script nem estilo embutidos" bash -c '! grep -qiE "<script(>| [^>]*>)[^<]|<style|[ \"]style=|[ \"]on[a-z]+=\"" "$1"' _ "$TMP/p.html"
for f in studio.css pulso.js pulso_grafo.js; do
  check "$f: o endereço leva a marca do conteúdo" grep -qF "\"/static/$f?v=$(sha256sum "$ROOT/docker/agent-studio/agent_studio/static/$f" | cut -c1-12)\"" "$TMP/p.html"
done
check "arquivo de /static: o navegador confere a cada página" test "$(hdr cache-control "$STUDIO_URL/static/studio.css")" = "no-cache"
check "e, se não mudou, não baixa de novo" test "$(curl -s -o /dev/null -w '%{http_code}' -H "If-None-Match: $(hdr etag "$STUDIO_URL/static/studio.css")" "$STUDIO_URL/static/studio.css")" = 304
JS="$ROOT/docker/agent-studio/agent_studio/static/pulso.js"
check "os scripts só escrevem texto" bash -c '! grep -qE "innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|https?://" <(sed "s#http://www.w3.org/2000/svg##" "$1" "$2")' _ "$JS" "${JS%.js}_grafo.js"

# tokens iguais aos da página da conversa: o mesmo dado por dois caminhos (o log no Pulso, o span na conversa)
STUDIO_LIB="$STUDIO_LIB" python3 - "$TMP" <<'PY'
import json, os, sys, time
sys.path.insert(0, os.environ["STUDIO_LIB"])
from otlp_json import kv, rl, rs, span
R, logs, spans = {"host.name": "maquina-b", "oute.agent": "claude"}, [], []
now = time.time()
for i in range(3):
    a = {"session.id": "c-soma", "request_id": f"r{i}", "model": "modelo-x", "input_tokens": 10 + i, "cache_read_tokens": 100, "cache_creation_tokens": 7, "output_tokens": 5}
    spans.append(span("claude_code.llm_request", now - 30 + i, 1, a))
    logs.append({"timeUnixNano": str(int((now - 29 + i) * 1e9)), "body": {"stringValue": ""}, "attributes": kv({"event.name": "api_request", **a})})
json.dump({"resourceLogs": [rl(R, logs)]}, open(f"{sys.argv[1]}/l.json", "w"))
json.dump({"resourceSpans": [rs(R, spans)]}, open(f"{sys.argv[1]}/s.json", "w"))
PY
check "lotes aceitos" test "$(post logs "$TMP/l.json") $(post traces "$TMP/s.json")" = "200 200"
PULSO=""; for _ in $(seq 60); do PULSO="$(ler /v1/pulso | jq -c '.sessoes[0].tokens | select(. != null) | [.entrada, .cache, .saida]')"; [[ -n "$PULSO" ]] && break; sleep 0.1; done
USO="$(ler "/v1/usage?hours=1" | jq -c '.totals.tokens | [.input + .cache_read + .cache_creation, .cache_read, .output]')"
check "tokens do Pulso = tokens do Uso na mesma janela ($PULSO)" test "$PULSO" = "$USO" -a -n "$PULSO"

if node -e 'const p=require("playwright");process.exit(require("fs").existsSync(process.env.CHROMIUM||p.chromium.executablePath())?0:1)' 2>/dev/null; then
  studio_stop; studio_start "$TMP/tela" || die "o serviço não subiu para a tela"
  URL="$STUDIO_URL" TOKEN="$STUDIO_TOKEN" node "$ROOT/tests/lib/pulso_tela.cjs" > "$TMP/tela.out" 2>&1; rc=$?
  check "a jornada no navegador terminou" test "$rc" = 0
  check_py_lines "$TMP/tela.out"
  URL="$STUDIO_URL" TOKEN="$STUDIO_TOKEN" node "$ROOT/tests/lib/pulso_grafo_tela.cjs" > "$TMP/grafo.out" 2>&1; rc=$?
  check "o grafo no navegador terminou" test "$rc" = 0
  check_py_lines "$TMP/grafo.out"
else
  echo "pulado: sem Playwright com Chromium, a jornada no navegador não rodou"
fi
check_end
