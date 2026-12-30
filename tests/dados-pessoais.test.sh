#!/usr/bin/env bash
# O repositório é público: nome de pessoa, e-mail, endereço interno e IP privado não entram em arquivo nenhum. Os padrões
# estão partidos para este arquivo não acusar a si mesmo.
# IP de exemplo é o da RFC 5737 (192.0.2.x). As redes do Docker (172.16 a 172.31) são do compose, não da instalação.
# Uso: tests/dados-pessoais.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
. "$ROOT/tests/lib/check.sh"

D='\.'
PADRAO="Rena""to Bar""di|[a-z0-9-]+${D}ou""te${D}(pro|me)|[a-z0-9-]+${D}ts${D}net|ocid""1${D}|[a-z0-9._%+-]+@(outlook|gmail|hotmail|icloud)${D}"
PADRAO="$PADRAO|(^|[^0-9.])(10${D}[0-9]{1,3}|192${D}168|100${D}(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))${D}[0-9]{1,3}${D}[0-9]{1,3}([^0-9.]|\$)"
# faixas inteiras, como as de uma regra de firewall, não dizem nada da instalação
achados() { grep -rnIiE "$PADRAO" "$@" --exclude-dir=.git --exclude-dir=__pycache__ --exclude=.env --exclude=local.env | grep -vE '(10\.0\.0\.0/8|192\.168\.0\.0/16|100\.64\.0\.0/10)' ; }

printf 'feito por Rena%s Bar%s\n' to di > "$TMP/nome"; printf 'https://app.ou%s.pro/x\n' te > "$TMP/endereco"
printf 'servidor 10.%s.3.4\n' 9 > "$TMP/ip"; printf 'fulano@out%s.com\n' look > "$TMP/email"
for f in nome endereco ip email; do check "acusa: $f" test -n "$(achados "$TMP/$f")"; done
printf 'http://192.0.2.46:8430 172.16.10.0/24 10.0.0.0/8 versao 1.10.2.3\n' > "$TMP/limpo"
check "não acusa: IP de exemplo, rede do Docker, faixa inteira, versão" test -z "$(achados "$TMP/limpo")"
OUT="$(achados "$ROOT")"
check "nenhum arquivo do repositório traz dado pessoal ou endereço interno" test -z "$OUT"
[[ -z "$OUT" ]] || cut -c1-160 <<<"${OUT//"$ROOT/"/}" | head -20
check_end
