#!/usr/bin/env bash
# Monta a imagem da versão e confere que o studio de dentro dela sobe com o usuário certo, recusa quem não tem a
# credencial e grava. Precisa do Docker; por isso não é um *.test.sh. Uso: tests/imagem.sh [imagem já montada]
set -euo pipefail
cd "$(dirname "$0")/.."
img="${1:-}"
if [[ -z "$img" ]]; then
  img="ghcr.io/renatobardi/oute-studio:$(tr -d '[:space:]' <VERSAO)"
  docker build -q -f docker/Dockerfile -t "$img" . >/dev/null
fi
c="studio-imagem-$$"; tok="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
trap 'docker rm -f "$c" >/dev/null 2>&1' EXIT
docker run -d --name "$c" -e AGENT_STUDIO_INGEST_TOKEN="$tok" -e AGENT_STUDIO_BIND=0.0.0.0 -e AGENT_STUDIO_PORT=8430 \
  -e AGENT_STUDIO_DB=/data/agent-studio/agent-studio.duckdb -p 127.0.0.1::8430 "$img" >/dev/null
url="http://$(docker port "$c" 8430/tcp)"
for _ in $(seq 40); do curl -fsS "$url/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
curl -fsS "$url/healthz" >/dev/null || { docker logs "$c"; echo "FALHOU: o studio não subiu"; exit 1; }
envia() { curl -s -o /dev/null -w '%{http_code}' -X POST "$url/v1/logs" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' \
  -d '{"resourceLogs":[{"scopeLogs":[{"logRecords":[{"timeUnixNano":"1798000000000000000","body":{"stringValue":"oi"}}]}]}]}'; }
[[ "$(envia "$tok")" == 200 ]] || { docker logs "$c"; echo "FALHOU: não gravou"; exit 1; }
[[ "$(envia errado)" == 401 ]] || { echo "FALHOU: aceitou credencial errada"; exit 1; }
[[ "$(docker exec "$c" id -u)" == 10001 ]] || { echo "FALHOU: usuário errado"; exit 1; }
echo "imagem ok: $img"
