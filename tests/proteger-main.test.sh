#!/usr/bin/env bash
# Testes do admin/proteger-main com o gh falso, que guarda o que recebe: liga tudo, repete sem duplicar a regra e não diz
# "ligado" quando o GitHub não guardou.
# Uso: tests/proteger-main.test.sh   (sai != 0 se algum caso falhar)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
mkdir -p "$TMP/bin"
cat >"$TMP/bin/gh" <<'SH'
#!/usr/bin/env python3
import json, os, subprocess, sys
a, d = sys.argv[2:], os.environ["F_DIR"]
met, jq, campos, rota, i = "GET", None, {}, None, 0
while i < len(a):
    if a[i] == "-X": met = a[i + 1]; i += 2
    elif a[i] == "--jq": jq = a[i + 1]; i += 2
    elif a[i] == "--input": campos = json.load(sys.stdin); i += 2
    elif a[i] in ("-f", "-F"): k, v = a[i + 1].split("=", 1); campos[k] = {"false": False, "true": True}.get(v, v); i += 2
    else: rota = a[i].split("oute-studio/", 1)[1].split("?")[0]; i += 1
arq = d + "/estado.json"
e = json.load(open(arq)) if os.path.exists(arq) else {"regras": [], "log": []}
def sai(v):
    if jq: v = subprocess.run(["jq", "-r", jq], input=json.dumps(v), text=True, capture_output=True, check=True).stdout; sys.stdout.write(v)
if met != "GET":
    e["log"].append(f"{met} {rota}")
    if rota != os.environ.get("F_RECUSA"):
        if rota == "rulesets": e["regras"].append({**campos, "id": 7})
        elif rota == "rulesets/7": e["regras"] = [{**campos, "id": 7}]
        else: e[rota] = campos
    json.dump(e, open(arq, "w")); sys.exit(rota == os.environ.get("F_RECUSA"))
if rota == "rulesets": sai([{"id": r["id"], "name": r["name"]} for r in e["regras"]])
elif rota == "rulesets/7" and e["regras"]: sai(e["regras"][0])
elif rota == "rules/branches/main": sai([r for x in e["regras"] for r in x["rules"]])
elif rota == "vulnerability-alerts": sys.exit(rota not in e)
elif rota == "automated-security-fixes": sai({"enabled": rota in e})
elif rota == "actions/permissions/workflow": sai(e.get(rota, {"default_workflow_permissions": "write", "can_approve_pull_request_reviews": False}))
else: sys.exit(1)
SH
chmod +x "$TMP/bin/gh"
. "$ROOT/tests/lib/check.sh"
cli() { mkdir -p "$TMP/$1"; OUT="$(F_DIR="$TMP/$1" F_RECUSA="${2:-}" PATH="$TMP/bin:$PATH" bash "$ROOT/admin/proteger-main" 2>&1)"; RC=$?; }
estado() { jq -e "$2" "$TMP/$1/estado.json" >/dev/null; }
tudo() { [[ "$RC" == 0 ]] && has_line "Tudo ligado." && hasnt FALTA; }

cli a
check "do zero: liga tudo e confere"                       tudo
check "a regra não deixa exceção e exige o check testes"   estado a '.regras[0] | .bypass_actors == [] and .enforcement == "active" and ([.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] == ["testes"])'
check "o check exigido é o nome do job do CI"              grep -qx '  testes:' "$ROOT/.github/workflows/ci.yml"
cli a
check "de novo: segue tudo ligado"                         tudo
check "de novo: atualiza a regra, não cria outra"          estado a '(.regras | length) == 1 and ([.log[] | select(. == "POST rulesets")] | length) == 1'
for r in rulesets vulnerability-alerts automated-security-fixes actions/permissions/workflow; do
  cli "sem-${r//\//-}" "$r"
  check "o GitHub recusa $r: diz o que falta, rc 1"        bash -c '[ "$1" = 1 ] && grep -q "^FALTA" <<<"$2" && ! grep -q "Tudo ligado" <<<"$2"' _ "$RC" "$OUT"
done
check_end
