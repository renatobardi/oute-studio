#!/usr/bin/env bash
# O studio num LXC próprio: scripts/oute-studio com OUTE_STUDIO_LXC (o docker de lá, a credencial do bucket só aqui),
# `carrega` (nunca apaga nem põe um arquivo pela metade), deploy/compose.yaml e as regras do ops/provision_lxc.sh.
# O `lxc` falso roda o comando nesta máquina, com a pasta dos dados trocada por uma temporária.
# Uso: tests/oute-studio-lxc.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
. "$ROOT/tests/lib/check.sh"

BIN="$TMP/bin"; DENTRO="$TMP/dentro"; mkdir -p "$BIN" "$DENTRO" "$TMP/home/.oute" "$TMP/repo/scripts" "$TMP/dados" "$TMP/velho" "$TMP/bucket"
cat > "$BIN/lxc" <<'SH'
#!/usr/bin/env bash
printf 'lxc %s\n' "$*" | head -1 >> "$F_LOG"
[[ "$1 $2 $3 $4" == "exec studio-teste -T --" ]] || exit 9
shift 4; a=(); for x in "$@"; do a+=("${x//\/srv\/studio\/dados/$F_DADOS}"); done
PATH="$F_DENTRO:$PATH" exec "${a[@]}"
SH
# o docker do LXC
cat > "$DENTRO/docker" <<'SH'
#!/usr/bin/env bash
printf 'dentro: docker %s\n' "$*" >> "$F_LOG"
case "$1 $2" in
  "ps -q") [[ "${F_DE_PE:-0}" != 1 ]] || echo abc ;;
  "exec -i") printf 'stdin: %s\n' "$(cat | wc -c | tr -d ' ')" >> "$F_LOG"; echo '{"bytes": 1, "rows": {"spans": 7, "logs": 3, "metrics": 9}}' ;;
  "compose -f") ;;
  *) exit 9 ;;
esac
SH
# o docker desta máquina
cat > "$BIN/docker" <<'SH'
#!/usr/bin/env bash
printf 'fora: docker %s\n' "$*" >> "$F_LOG"
[[ "$1" == ps && "${F_ANTIGO:-0}" == 1 ]] && echo abc
exit 0
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$DENTRO/chown"
printf '#!/usr/bin/env bash\nexec "$@"\n' > "$BIN/sudo"
cat > "$BIN/rclone" <<'SH'
#!/usr/bin/env bash
p="$F_BUCKET/${*: -1}"; p="${p/oci:/}"
case "$1" in
  lsf) for f in "$p"/*; do [[ -f "$f" ]] && printf '%s;%d\n' "${f##*/}" "$(wc -c < "$f")"; done; exit 0 ;;
  cat) if [[ "${F_CORTA:-0}" == 1 ]]; then head -c 3 "$p"; else cat "$p"; fi ;;
esac
SH
chmod +x "$BIN"/* "$DENTRO"/*
cp "$ROOT/scripts/oute-studio" "$TMP/repo/scripts/"; cp "$ROOT/VERSAO" "$TMP/repo/"
B="$TMP/bucket/oute-observability/backups/agent-studio"; mkdir -p "$B"
printf 'copia velha' > "$B/srv-oute-agent-20260101T000000Z.duckdb"; printf 'copia nova do bucket' > "$B/srv-oute-agent-20260102T000000Z.duckdb"
FENV=()
cli() {
  : > "$TMP/log"
  OUT="$(env -i PATH="$BIN:$PATH" HOME="$TMP/home" TMPDIR="$TMP" F_LOG="$TMP/log" F_DADOS="$TMP/dados" F_DENTRO="$DENTRO" F_BUCKET="$TMP/bucket" \
    OCI_S3_ACCESS_KEY=k OCI_S3_SECRET_KEY=s OCI_S3_ENDPOINT=e OCI_S3_REGION=r OUTE_HOST=srv OUTE_AGENT_STUDIO=1 OUTE_STUDIO_LXC=studio-teste \
    ${FENV[@]+"${FENV[@]}"} "$TMP/repo/scripts/oute-studio" "$@" 2>&1)"; RC=$?
}
db="$TMP/dados/agent-studio.duckdb"
guardados() { find "$TMP/dados" -name 'antes-*-agent-studio.duckdb' | wc -l | tr -d ' '; }

cli carrega latest
check "carrega latest: a cópia mais nova vira o banco"          bash -c '[ "$1" = 0 ] && [ "$(cat "$2")" = "copia nova do bucket" ]' _ "$RC" "$db"
check "e o docker desta máquina nem é chamado"                   bash -c '! grep -q "^fora:" "$1"' _ "$TMP/log"
FENV=(F_CORTA=1); cli carrega latest
check "download cortado: recusa e o banco fica como estava"      bash -c '[ "$1" = 1 ] && [ "$(cat "$2")" = "copia nova do bucket" ] && [ "$3" = 0 ]' _ "$RC" "$db" "$(guardados)"
FENV=(F_DE_PE=1); cli carrega latest
check "studio do LXC de pé: recusa"                              bash -c '[ "$1" = 1 ] && grep -q "está de pé" <<<"$2"' _ "$RC" "$OUT"
printf 'o banco do dia' > "$TMP/velho/agent-studio.duckdb"
FENV=(F_ANTIGO=1); cli carrega --da-pasta "$TMP/velho"
check "studio antigo ainda gravando: recusa"                     bash -c '[ "$1" = 1 ] && grep -q "ainda está gravando" <<<"$2" && [ "$(cat "$3")" = "copia nova do bucket" ]' _ "$RC" "$OUT" "$db"
FENV=(); printf x > "$TMP/velho/agent-studio.duckdb.wal"; cli carrega --da-pasta "$TMP/velho"
check "banco antigo não fechado (wal): recusa"                   bash -c '[ "$1" = 1 ] && grep -q "não fechou o banco" <<<"$2"' _ "$RC" "$OUT"
: > "$TMP/velho/agent-studio.duckdb.wal"; cli carrega --da-pasta "$TMP/velho"
check "da pasta: o banco do dia entra e o anterior fica guardado" bash -c '[ "$1" = 0 ] && [ "$(cat "$2")" = "o banco do dia" ] && [ "$3" = 1 ]' _ "$RC" "$db" "$(guardados)"
check "a pasta de origem não muda"                               test "$(cat "$TMP/velho/agent-studio.duckdb")" = "o banco do dia"
cli carrega --da-pasta "$TMP/vazia"
check "pasta sem banco: recusa"                                  test "$RC" = 1

for c in up pull; do cli "$c"; check "$c no LXC: recusa e diz quem sobe" bash -c '[ "$1" = 1 ] && grep -q "deploy automático" <<<"$2"' _ "$RC" "$OUT"; done
FENV=(F_DE_PE=1); cli backup --check latest
check "backup --check: a cópia inteira entra pelo stdin"         bash -c '[ "$1" = 0 ] && grep -qx "stdin: 20" "$2"' _ "$RC" "$TMP/log"
FENV=(); cli rebuild-state
check "rebuild-state: para, remonta e sobe, com o compose do LXC" bash -c '[ "$1" = 0 ] && [ "$(sed -n "s/^dentro: docker compose -f \/opt\/app\/deploy\/compose.yaml --env-file \/opt\/app\/.env \([a-z]*\).*/\1/p" "$2" | tr "\n" " ")" = "stop run up " ]' _ "$RC" "$TMP/log"
FENV=(OUTE_STUDIO_LXC='x; rm -rf y'); cli status
check "nome de LXC estranho: recusa"                             bash -c '[ "$1" = 1 ] && [ ! -s "$2" ]' _ "$RC" "$TMP/log"

# ---- deploy/compose.yaml
cfg() { env "$@" docker compose -f "$ROOT/deploy/compose.yaml" config --format json 2>&1; }
V=(STUDIO_PUBLICAR=192.0.2.46:8430 AGENT_STUDIO_INGEST_TOKEN=i AGENT_STUDIO_READ_TOKEN=r AGENT_STUDIO_SURREAL_URL=http://192.0.2.50:8000 AGENT_STUDIO_SURREAL_PASS=s)
if docker compose version >/dev/null 2>&1; then
  cfg "${V[@]}" > "$TMP/novo.json"
  j() { jq -e "$1" "$TMP/novo.json" >/dev/null; }
  check "compose do LXC: porta só no endereço dado"              j '.services["agent-studio"].ports | length == 1 and .[0].host_ip == "192.0.2.46"'
  # o Compose do CI omite o `false` e o novo omite o `true`: vale o que ele entendeu, comparado com o mesmo arquivo em `true`
  sed 's/create_host_path: false/create_host_path: true/' "$ROOT/deploy/compose.yaml" > "$TMP/cria.yaml"
  dados() { jq -ce '[.services["agent-studio"].volumes[] | select(.source == "/srv/studio/dados")] | select(length == 1) | .[0].bind' "$1"; }
  env "${V[@]}" docker compose -f "$TMP/cria.yaml" config --format json > "$TMP/cria.json" 2>&1
  nao_cria() { local a b; a="$(dados "$TMP/novo.json")" && b="$(dados "$TMP/cria.json")" && [ "$a" != "$b" ]; }
  check "compose do LXC: sem o volume montado, não cria pasta"   nao_cria
  check "compose do LXC: um usuário só do banco do studio"       j '.services["agent-studio"].environment | .AGENT_STUDIO_SURREAL_AUTH == "database" and .AGENT_STUDIO_SURREAL_USER == "app_prd"'
  for k in "${!V[@]}"; do
    o=("${V[@]}"); unset "o[$k]"
    check "compose do LXC: sem ${V[$k]%%=*}, não sobe"           bash -c '! env "${@:2}" docker compose -f "$1" config >/dev/null 2>&1' _ "$ROOT/deploy/compose.yaml" "${o[@]}"
  done
  # variável nova do studio não pode entrar num compose só; a telemetria própria depende do coletor, que não está no LXC
  bash -c '. "$1/tests/lib/compose-config.sh"; compose_config' _ "$ROOT" | jq -r '.services["agent-studio"].environment | keys[]' | grep -vE '^(OTEL_|PYTHONPATH$)' | sort > "$TMP/a"
  jq -r '.services["agent-studio"].environment | keys[]' "$TMP/novo.json" | grep -vE '_SURREAL_(AUTH|NS|DB|USER)$' | sort > "$TMP/b"
  check "os dois composes passam as mesmas variáveis"            diff "$TMP/a" "$TMP/b"
else echo "pulado: sem docker compose"; fi

# ---- ops/provision_lxc.sh
mkdir "$TMP/ops"; cp "$ROOT/ops/provision_lxc.sh" "$TMP/ops/"
R="$(env HOST_GW_IP=192.0.2.1 MONITOR_IP=192.0.2.31 DB_HOST=192.0.2.50 "$TMP/ops/provision_lxc.sh" --print-firewall)"
check "firewall: só o nginx e o monitor entram"                  bash -c 'grep -q "ip saddr { 192.0.2.1, 192.0.2.31 } tcp dport 8430 accept" <<<"$1" && grep -q "iifname \"eth0\" counter drop" <<<"$1"' _ "$R"
check "firewall: das redes internas, só o SurrealDB"             bash -c 'grep -q "ip daddr 192.0.2.50 tcp dport 8000 accept" <<<"$1" && grep -q "ip daddr @internas counter drop" <<<"$1"' _ "$R"
check "endereço que não é IPv4: recusa"                          bash -c '! env HOST_GW_IP="1; x" MONITOR_IP=192.0.2.31 DB_HOST=192.0.2.50 "$1" --print-firewall >/dev/null 2>&1' _ "$TMP/ops/provision_lxc.sh"
check "sem o ops/local.env: diz o que falta"                     bash -c 'env -u HOST_GW_IP "$1" --check 2>&1 | grep -q "falta:.*LXC_IP"' _ "$TMP/ops/provision_lxc.sh"
check_end
