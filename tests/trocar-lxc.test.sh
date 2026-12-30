#!/usr/bin/env bash
# admin/trocar-lxc com docker, lxc, sudo e curl falsos: a ordem dos passos, a volta sozinha quando algo falha, e o que
# nunca pode acontecer (parar o studio antigo sem cópia, mexer no oute-agent, apagar alguma coisa).
# Uso: tests/trocar-lxc.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
. "$ROOT/tests/lib/check.sh"

BIN="$TMP/bin"; mkdir -p "$BIN" "$TMP/repo/admin" "$TMP/repo/scripts" "$TMP/home/oute-agent/scripts" "$TMP/home/.oute" "$TMP/pe"
cp "$ROOT/admin/trocar-lxc" "$TMP/repo/admin/"
printf 'OUTE_STUDIO_LXC=studio-teste\n' > "$TMP/repo/.env"
cat > "$BIN/docker" <<'S'
#!/usr/bin/env bash
echo "docker $*" >> "$F/log"
case "$1" in
  ps) n="${4#name=^}"; [[ ! -e "$F/pe/${n%\$}" ]] || echo abc ;;
  stop) rm -f "$F/pe/${*: -1}" ;;
  start) touch "$F/pe/$2" ;;
  image) [[ -e "$F/imagem" ]] ;;
  tag) echo "$2 $3" > "$F/imagem" ;;
  inspect) case "$3" in *Health*) echo healthy ;; *StartedAt*) echo ontem ;; *.Image*) echo sha256:rodando ;; *Env*) echo "AGENT_STUDIO_URL=$(cat "$F/coletor")" ;; esac ;;
esac
S
cat > "$BIN/lxc" <<'S'
#!/usr/bin/env bash
echo "lxc $*" >> "$F/log"; echo 192.0.2.46:8430
S
cat > "$BIN/sudo" <<'S'
#!/usr/bin/env bash
echo "sudo $*" >> "$F/log"; [[ "$2" != is-active ]]
S
cat > "$BIN/curl" <<'S'
#!/usr/bin/env bash
echo "curl ${*: -1}" >> "$F/log"; printf '%s' "${F_HTTP:-200}"
S
cat > "$TMP/repo/scripts/oute-studio" <<'S'
#!/usr/bin/env bash
echo "novo $*" >> "$F/log"; [[ "$1" != "${F_FALHA:-}" ]]
S
cat > "$TMP/home/oute-agent/scripts/oute" <<'S'
#!/usr/bin/env bash
STUDIO_REMOTE_URL=https://studio.example
echo "antigo $*" >> "$F/log"
[[ "$*" != "${F_FALHA:-}" ]] || exit 1
[[ "$1" != up || -e "$F/imagem" ]] || { echo "a imagem não existe no ghcr" >&2; exit 1; }
[[ "$1" != up ]] || { if grep -q '^OUTE_AGENT_STUDIO=1' .env; then echo http://local; else echo "$STUDIO_REMOTE_URL"; fi > "$F/coletor"; }
S
echo 0.8.14 > "$TMP/home/oute-agent/VERSION"
chmod +x "$BIN"/* "$TMP/repo/scripts/oute-studio" "$TMP/home/oute-agent/scripts/oute"
E="$TMP/home/oute-agent/.env"
zera() { printf 'OUTE_HOST=srv\nOUTE_AGENT_STUDIO=1\nOUTE_AGENT_STUDIO_DIR=/dados/duckdb\n' > "$E"; rm -f "$TMP"/pe/* "$E".*; touch "$TMP/pe/oute-agent-studio" "$TMP/pe/oute-surrealdb"; }
FENV=()
t() { : > "$TMP/log"; OUT="$(env -i PATH="$BIN:$PATH" HOME="$TMP/home" F="$TMP" TROCA_ESPERA=0 ${FENV[@]+"${FENV[@]}"} "$TMP/repo/admin/trocar-lxc" "$@" 2>&1)"; RC=$?; }
passos() { grep -E '^(novo|antigo|docker st|sudo systemctl st)' "$TMP/log" | tr '\n' ';'; }
nao_parou() { [ -e "$TMP/pe/oute-agent-studio" ] && ! grep -q '^docker stop' "$TMP/log"; }

zera; t leva
check "leva: termina bem"                                   bash -c '[ "$1" = 0 ] && grep -q "LEVA OK" <<<"$2"' _ "$RC" "$OUT"
check "a ordem: cópia, prova, parada, banco, estado"        test "$(passos)" = "antigo studio backup;antigo studio backup --check latest;sudo systemctl stop oute-studio-deploy.timer;novo down;docker stop -t 60 oute-agent-studio;novo carrega --da-pasta /dados/duckdb;novo rebuild-state;"
check "a hora da parada fica guardada"                      grep -qE '^20[0-9-]+T[0-9:]+Z$' "$TMP/home/.oute/troca-lxc.hora"
t leva; check "leva de novo, com o antigo parado: recusa"   bash -c '[ "$1" = 1 ] && grep -q "nada mudou" <<<"$2"' _ "$RC" "$OUT"

for f in "studio backup" "studio backup --check latest"; do
  zera; FENV=("F_FALHA=$f"); t leva
  check "falha em '$f': o studio antigo nem para"           nao_parou
done
for f in carrega rebuild-state; do
  zera; FENV=("F_FALHA=$f"); t leva
  check "falha em $f: o antigo volta sozinho"               bash -c '[ "$1" != 0 ] && [ -e "$2/pe/oute-agent-studio" ] && grep -q "no ar de novo" <<<"$3" && ! grep -q "LEVA OK" <<<"$3"' _ "$RC" "$TMP" "$OUT"
done
zera; FENV=(F_HTTP=503); t leva
check "o novo não responde: o antigo volta sozinho"         bash -c '[ "$1" != 0 ] && [ -e "$2/pe/oute-agent-studio" ]' _ "$RC" "$TMP"

FENV=(); zera; t coletor
check "coletor com o antigo de pé: recusa"                  bash -c '[ "$1" = 1 ] && ! grep -q "^antigo" "$2"' _ "$RC" "$TMP/log"
t leva; FENV=(F_HTTP=502); t coletor
check "coletor antes de virar o endereço: recusa"           bash -c '[ "$1" = 1 ] && grep -q "^OUTE_AGENT_STUDIO=1" "$2"' _ "$RC" "$E"
FENV=("F_FALHA=up --no-deps otel-collector"); t coletor
check "coletor que não sobe: diz PAREI, e nada mais muda"   bash -c '[ "$1" = 1 ] && grep -q "PAREI" <<<"$2" && [ -e "$3/pe/oute-surrealdb" ] && ! grep -q "start oute-studio-deploy" "$3/log"' _ "$RC" "$OUT" "$TMP"
check "sem a imagem da versão, vale a que está no servidor" test "$(cat "$TMP/imagem")" = "sha256:rodando ghcr.io/renatobardi/oute-agent:0.8.14"
FENV=(); t coletor
check "coletor: usa o endereço novo"                        bash -c '[ "$1" = 0 ] && [ "$(cat "$2/coletor")" = https://studio.example ]' _ "$RC" "$TMP"
check "só o coletor é recriado"                             test "$(grep '^antigo' "$TMP/log")" = "antigo up --no-deps otel-collector"
check "o SurrealDB antigo para e o deploy volta"            bash -c '[ ! -e "$1/pe/oute-surrealdb" ] && grep -qx "sudo systemctl start oute-studio-deploy.timer" "$1/log"' _ "$TMP"
t coletor; check "coletor pode repetir"                     test "$RC" = 0
t volta
check "volta: o antigo sobe, com o .env de antes"           bash -c '[ "$1" = 0 ] && [ -e "$2/pe/oute-agent-studio" ] && [ -e "$2/pe/oute-surrealdb" ] && cmp -s "$3" "$3.antes-da-troca"' _ "$RC" "$TMP" "$E"
check "volta: o coletor fala com o antigo, e diz o replay"  bash -c '[ "$(cat "$1/coletor")" = http://local ] && grep -q "replay --from 20" <<<"$2"' _ "$TMP" "$OUT"
check "nenhum passo remove container, volume ou arquivo do banco" bash -c '! grep -nE "docker (rm|volume)|rm -|deletefile|oute down" "$1"' _ "$ROOT/admin/trocar-lxc"
t; check "sem passo: diz o uso"                             test "$RC" = 2
check_end
