#!/usr/bin/env bash
# Testes do `oute-studio up` e do `down`, com o docker falso: não sobe com outro studio na máquina, sem o banco, sem a
# rede do coletor nem sem a imagem; o `down` nunca toca no studio de outro projeto.
# Uso: tests/oute-studio-up.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
. "$ROOT/tests/lib/check.sh"

BIN="$TMP/bin"; mkdir -p "$BIN" "$TMP/home/.oute" "$TMP/repo/scripts" "$TMP/duck" "$TMP/surreal"
cat > "$BIN/docker" <<'SH'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "$F_LOG"
case "$1 $2" in
  "inspect -f") [[ -n "${F_DONO:-}" ]] && echo "$F_DONO" || exit 1 ;;
  "network inspect") [[ "$3" == "${F_REDE:-oute-agent_oute}" ]] ;;
  "image inspect") [[ "${F_IMAGEM:-1}" == 1 ]] ;;
  "login ghcr.io") cat >/dev/null ;;
  "pull -q") [[ "${F_PULL:-1}" == 1 ]] ;;
  "logout ghcr.io"|"compose "*) ;;
  *) exit 9 ;;
esac
SH
chmod +x "$BIN/docker"
cp "$ROOT/scripts/oute-studio" "$TMP/repo/scripts/"; cp "$ROOT/VERSAO" "$TMP/repo/"
SEG="$(python3 -c 'import secrets; print(secrets.token_hex(12))')"
printf 'export AGENT_STUDIO_READ_TOKEN=l%s\nexport GHCR_TOKEN=g%s\n' "$SEG" "$SEG" > "$TMP/home/.oute/agent.env"
printf 'export AGENT_STUDIO_INGEST_TOKEN=i%s\nexport AGENT_STUDIO_SURREAL_PASS=s%s\n' "$SEG" "$SEG" > "$TMP/home/.oute/services.env"
export F_LOG="$TMP/log"
cli() {
  : > "$F_LOG"
  OUT="$(env -i PATH="$BIN:$PATH" HOME="$TMP/home" F_LOG="$F_LOG" OUTE_AGENT_STUDIO=1 CONTAINER_UID="$(id -u)" \
    OUTE_AGENT_STUDIO_DIR="$TMP/duck" OUTE_SURREALDB_DIR="$TMP/surreal" ${FENV[@]+"${FENV[@]}"} "$TMP/repo/scripts/oute-studio" "$@" 2>&1)"; RC=$?
}
subiu() { grep -q '^docker compose .* up -d --no-build --wait$' "$F_LOG"; }
recusou() { [[ "$RC" == 1 ]] && ! subiu && grep -q "$1" <<<"$OUT"; }

FENV=(); cli up
check "pasta sem o banco: não sobe, e ensina o --novo"           recusou "não há agent-studio.duckdb.*--novo"
cli up --novo
check "--novo: sobe com a pasta vazia"                           subiu
echo x > "$TMP/duck/agent-studio.duckdb"; cli up
check "com o banco: sobe"                                        subiu
check "nenhum segredo na saída nem nas chamadas"                 bash -c '! grep -qF "$1" "$2" <<<"$3" && ! grep -qF "$1" <<<"$3"' _ "$SEG" "$F_LOG" "$OUT"
FENV=(F_DONO=oute-agent); cli up
check "studio do oute-agent na máquina: não sobe"                recusou "é do projeto oute-agent"
cli down
check "down não toca no studio do oute-agent"                    bash -c '[ "$1" = 1 ] && ! grep -q "^docker compose" "$2"' _ "$RC" "$F_LOG"
FENV=(F_DONO=oute-studio); cli up
check "o próprio studio já de pé: atualiza"                      subiu
cli down
check "down do próprio studio"                                   grep -q '^docker compose .* down$' "$F_LOG"
FENV=(F_REDE=outra); cli up
check "sem a rede do coletor: não sobe"                          recusou "a rede oute-agent_oute não existe"
FENV=(F_REDE=outra OUTE_NET=outra); cli up
check "rede com outro nome no .env: sobe"                        subiu
FENV=(F_IMAGEM=0); cli up
check "sem a imagem: baixa a da versão, sai do ghcr e sobe"      bash -c 'grep -q "^docker pull -q ghcr.io/renatobardi/oute-studio:$2$" "$1" && grep -q "^docker logout" "$1"' _ "$F_LOG" "$(cat "$ROOT/VERSAO")"
FENV=(F_IMAGEM=0 F_PULL=0); cli up
check "imagem que não existe: não sobe, e sai do ghcr"           bash -c 'grep -q "não baixei" <<<"$1" && grep -q "^docker logout" "$2" && ! grep -q "^docker compose" "$2"' _ "$OUT" "$F_LOG"
FENV=(OUTE_AGENT_STUDIO=0); cli up
check "máquina que não roda o studio: recusa"                    recusou "não roda o agent-studio"
FENV=(); cli up --outra
check "opção desconhecida: rc 2"                                 test "$RC" = 2
check_end
