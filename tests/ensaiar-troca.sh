#!/usr/bin/env bash
# Prova o admin/ensaiar-troca com Docker de verdade e um bucket falso (o rclone daqui lê uma pasta): passa com uma cópia boa,
# para com uma cópia estragada, e nos dois casos não deixa nada para trás nem toca no container que está no ar.
# Precisa do Docker; por isso não é um *.test.sh. Uso: tests/ensaiar-troca.sh <imagem nova> <imagem que está no ar>
set -euo pipefail
cd "$(dirname "$0")/.."
nova="$1" antiga="$2"
if docker container inspect oute-agent-studio >/dev/null 2>&1; then echo "já existe um oute-agent-studio aqui: não rode este teste nesta máquina"; exit 1; fi
TMP="$(mktemp -d)"; trap 'docker rm -f oute-agent-studio >/dev/null 2>&1; docker volume rm studio-teste-ensaio >/dev/null 2>&1; rm -rf "${TMP:?}"' EXIT
diz() { echo "FALHOU: $1"; cat "$TMP/out"; exit 1; }
mkdir -p "$TMP/bin" "$TMP/bucket"
cat >"$TMP/bin/rclone" <<'R'
#!/usr/bin/env bash
case "$1" in
  lsf) for f in "$FALSO"/*; do printf '%s;%s\n' "${f##*/}" "$(wc -c <"$f" | tr -d ' ')"; done ;;
  cat) cat "$FALSO/${2##*/}" ;;
  *) echo "o ensaio só pode ler do bucket: $1" >&2; exit 9 ;;
esac
R
chmod +x "$TMP/bin/rclone"
# um banco com o esquema da versão que está no ar e uma linha
docker run --rm -i --user 10001:10001 -v studio-teste-ensaio:/data/agent-studio -e PYTHONPATH=/opt/agent-studio/app --entrypoint /opt/agent-studio/venv/bin/python "$antiga" - <<'P'
from agent_studio import store
st = store.Store("/data/agent-studio/agent-studio.duckdb")
st.con.execute("INSERT INTO logs (dedupe_key, time, time_unix_nano, received_at, received_unix_nano) VALUES ('a', now(), 1798000000000000000, now(), 1798000000000000000)")
st.con.execute("CHECKPOINT")
P
docker run --rm -v studio-teste-ensaio:/d:ro --entrypoint cat "$antiga" /d/agent-studio.duckdb >"$TMP/bucket/vm-a-20261229T030000Z.duckdb"
echo lixo >"$TMP/bucket/vm-a-20261228T030000Z.duckdb"   # mais velha: não pode ser a escolhida
docker create --name oute-agent-studio "$antiga" >/dev/null
roda() { FALSO="$TMP/bucket" OCI_S3_ACCESS_KEY=x ENSAIO_IMAGEM="$nova" OUTE_HOME="$TMP" PATH="$TMP/bin:$PATH" bash -s <admin/ensaiar-troca >"$TMP/out" 2>&1; }
sobra() { [[ -n "$(docker ps -aq --filter name=studio-ensaio-; docker volume ls -q --filter name=studio-ensaio-; docker network ls -q --filter name=studio-ensaio-)" ]]; }
roda || diz "o ensaio com a cópia boa não passou"
cat "$TMP/out"
grep -q '^Ensaio completo: pode trocar.$' "$TMP/out" && grep -q 'a volta funciona' "$TMP/out" || diz "faltou uma etapa"
grep -q 'sem issue: .* do gasto' "$TMP/out" || diz "não mediu os motivos do sem issue"
sobra && diz "deixou algo para trás"
[[ "$(docker inspect -f '{{.State.Status}}' oute-agent-studio)" == created ]] || diz "mexeu no container que está no ar"
if ENSAIO_TETO="0 0" roda; then diz "aceitou tela acima do teto"; fi
grep -q 'passou do teto' "$TMP/out" || diz "não disse que passou do teto"
sobra && diz "deixou algo para trás depois da tela lenta"
echo lixo >"$TMP/bucket/vm-a-20261230T030000Z.duckdb"
if roda; then diz "aceitou uma cópia estragada"; fi
sobra && diz "deixou algo para trás depois de falhar"
echo "ensaio ok"
