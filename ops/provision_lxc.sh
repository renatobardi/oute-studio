#!/usr/bin/env bash
# Cria e prepara, no servidor, o LXC em que o studio roda. Roda da máquina que tem ssh para o servidor (o MacBook).
#   ops/provision_lxc.sh --check           # só confere; não muda nada
#   ops/provision_lxc.sh                   # cria ou completa: LXC, volume dos dados, Docker, firewall, checkout e .env
#   ops/provision_lxc.sh --up              # baixa a imagem, sobe e confere. Precisa do banco já no volume
#   ops/provision_lxc.sh --print-firewall  # só mostra as regras
# Pode repetir: guarda o LXC, os dados, o checkout e cada valor que já está no .env. Nunca apaga nada.
#
# Dados: o DuckDB fica num volume do LXD só dele, montado em /srv/studio. Sobrevive ao LXC e não entra nos snapshots dele.
# Segredos: os que o servidor já tem em ~/.oute (lidos do cofre) passam de lá para o LXC sem sair da máquina. A senha do
# SurrealDB é pedida no terminal, sem eco. Todos andam por stdin e ficam no /opt/app/.env (0600); nada é mostrado.
# Firewall: dentro do LXC, a porta do studio só aceita o nginx do servidor e o monitor, e o container só alcança a
# internet e o SurrealDB, nunca os vizinhos.
set -euo pipefail

LOCAL="$(cd "$(dirname "$0")" && pwd)/local.env"
if [[ -f "$LOCAL" ]]; then
  while IFS='=' read -r k v || [[ -n "$k" ]]; do
    case "$k" in ''|*[!A-Z0-9_]*|[0-9]*) continue ;; esac
    [[ -n "${!k:-}" ]] || printf -v "$k" '%s' "$v"
  done < "$LOCAL"
fi
ok()  { printf '  [ok]   %s\n' "$*"; }
die() { printf '  [ERRO] %s\n' "$*" >&2; exit 1; }
MODE="${1:-provision}"
case "$MODE" in provision|--check|--up|--print-firewall) ;; *) echo "uso: $0 [--check|--up|--print-firewall]" >&2; exit 2 ;; esac

falta=""
precisa="HOST_GW_IP MONITOR_IP DB_HOST"; [[ "$MODE" == --print-firewall ]] || precisa="$precisa OUTE_HOST LXC_NAME LXC_IP"
for k in $precisa; do [[ -n "${!k:-}" ]] || falta="$falta $k"; done
[[ -z "$falta" ]] || { echo "falta:$falta. Copie ops/local.env.example para ops/local.env e preencha." >&2; exit 2; }
for k in HOST_GW_IP MONITOR_IP DB_HOST LXC_IP; do
  [[ -z "${!k:-}" || "${!k}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "$k não é um IPv4"
done
DB_PORT="${DB_PORT:-8000}"; [[ "$DB_PORT" =~ ^[0-9]+$ ]] || die "DB_PORT não é um número"
PORT=8430
APP=/opt/app
VOLUME="${STUDIO_VOLUME:-studio-dados}"
# o container tem teto de 6 GB; o resto é do Docker e do sistema
LXC_MEM="${LXC_MEM:-7GiB}"
REPO_URL="${REPO_URL:-https://github.com/renatobardi/oute-studio}"

# O forward vê a porta depois do DNAT do Docker, que é a mesma. A resposta ao nginx passa por established.
regras() {
  cat <<NFT
#!/usr/sbin/nft -f
# Escrito pelo ops/provision_lxc.sh do oute-studio. Tabela própria: não mexe nas regras do Docker.
add table inet oute_studio
delete table inet oute_studio
table inet oute_studio {
  set internas {
    type ipv4_addr; flags interval
    elements = { 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 }
  }
  chain studio_forward {
    type filter hook forward priority -10; policy accept;
    ct state established,related accept
    iifname "eth0" ip saddr { ${HOST_GW_IP}, ${MONITOR_IP} } tcp dport ${PORT} accept
    iifname "eth0" counter drop
    oifname "eth0" ip daddr ${DB_HOST} tcp dport ${DB_PORT} accept
    oifname "eth0" ip daddr @internas counter drop
  }
}
NFT
}
if [[ "$MODE" == --print-firewall ]]; then regras; exit 0; fi
[[ "$LXC_NAME" =~ ^[a-z][a-z0-9-]*$ && "$VOLUME" =~ ^[a-z][a-z0-9-]*$ ]] || die "nome de LXC ou de volume inválido"

SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10)
r() { "${SSH[@]}" "$OUTE_HOST" "$@"; }                       # no servidor
q() { r "$@" </dev/null; }                                   # idem, sem stdin
x() { r "lxc exec $LXC_NAME -T -- bash -s"; }                # no LXC, o script vem por stdin

# KEY=VALOR de stdin para o .env do LXC. keep: só o que falta; set: sempre. Nenhum valor passa por argumento
MERGE='import os, sys
mode, path = sys.argv[1], sys.argv[2]
new = dict(l.rstrip("\n").split("=", 1) for l in sys.stdin if "=" in l)
old = open(path).readlines() if os.path.exists(path) else []
have = {l.split("=", 1)[0]: l.split("=", 1)[1].strip() for l in old if "=" in l and not l.startswith("#")}
new = {k: v for k, v in new.items() if mode == "set" or not have.get(k)}
out = [l for l in old if l.split("=", 1)[0] not in new] + [k + "=" + v + "\n" for k, v in new.items()]
fd = os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f: f.write("".join(out))
os.replace(path + ".new", path)'
env_merge() { r "lxc exec $LXC_NAME -T -- python3 -c '$MERGE' $1 $APP/.env"; }
env_has() { q "lxc exec $LXC_NAME -T -- grep -Eq '^$1=.+' $APP/.env" 2>/dev/null; }

echo ">> Conferência"
q true 2>/dev/null || die "sem ssh para '$OUTE_HOST'"
q "command -v lxc >/dev/null" || die "o servidor não tem o comando lxc"
existe=0; q "lxc info $LXC_NAME >/dev/null 2>&1" && existe=1
if [[ $existe == 0 ]]; then
  q "lxc list -c4 -f csv | grep -Eq '(^|[^0-9.])${LXC_IP//./\\.}([^0-9.]|\$)'" && die "o IP $LXC_IP já é de outro LXC"
  ok "o LXC $LXC_NAME ainda não existe e o IP $LXC_IP está livre"
else ok "o LXC $LXC_NAME já existe"; fi
POOL="${STORAGE_POOL:-$(q "lxc profile device get default root pool")}"
[[ "$POOL" =~ ^[A-Za-z0-9_.-]+$ ]] || die "não achei o pool de discos do LXD; defina STORAGE_POOL"
ok "pool $POOL; memória livre no servidor: $(q "free -m | awk '/^Mem:/{print \$7}'") MB (o LXC pode usar até $LXC_MEM)"
q "lxc storage info $POOL" | grep -E 'space used|total space' || true
[[ "$MODE" != --check ]] || { echo ">> Nada foi mudado."; exit 0; }

if [[ "$MODE" == --up ]]; then
  [[ $existe == 1 ]] || die "o LXC não existe: rode sem --up antes"
  q "lxc exec $LXC_NAME -T -- test -s /srv/studio/dados/agent-studio.duckdb" \
    || die "não há banco no volume. No servidor: scripts/oute-studio carrega latest"
  for k in STUDIO_PUBLICAR AGENT_STUDIO_INGEST_TOKEN AGENT_STUDIO_READ_TOKEN AGENT_STUDIO_SURREAL_URL AGENT_STUDIO_SURREAL_PASS; do
    env_has "$k" || die "$k está vazio no $APP/.env: rode sem --up antes"
  done
  c="cd $APP && docker compose -f deploy/compose.yaml --env-file .env"
  q "lxc exec $LXC_NAME -T -- bash -c '$c pull -q'" || die "não baixei a imagem. O pacote no GitHub está público?"
  q "lxc exec $LXC_NAME -T -- bash -c '$c up -d --wait --wait-timeout 600'" || die "o studio não ficou saudável"
  for _ in 1 2 3 4 5 6; do
    code="$(q "curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://$LXC_IP:$PORT/healthz" || true)"
    [[ "$code" != 200 ]] || break
    sleep 5
  done
  [[ "$code" == 200 ]] || die "o servidor não alcança o studio em $LXC_IP:$PORT (resposta $code)"
  ok "o studio responde em $LXC_IP:$PORT"
  exit 0
fi

echo ">> LXC e volume dos dados"
if [[ $existe == 0 ]]; then
  # com terminal: sem ele o lxc init já ficou parado no servidor
  "${SSH[@]}" -tt "$OUTE_HOST" "lxc init ubuntu:24.04 $LXC_NAME -c security.nesting=true -c boot.autostart=true -c limits.memory=$LXC_MEM -c snapshots.expiry=7d" </dev/null
fi
q "lxc config set $LXC_NAME security.nesting=true boot.autostart=true limits.memory=$LXC_MEM snapshots.expiry=7d"
if [[ "$(q "lxc config device get $LXC_NAME eth0 ipv4.address 2>/dev/null" || true)" != "$LXC_IP" ]]; then
  q "lxc config device override $LXC_NAME eth0 ipv4.address=$LXC_IP 2>/dev/null || lxc config device set $LXC_NAME eth0 ipv4.address=$LXC_IP"
fi
q "lxc storage volume show $POOL $VOLUME >/dev/null 2>&1" || q "lxc storage volume create $POOL $VOLUME"
[[ "$(q "lxc config device get $LXC_NAME dados source 2>/dev/null" || true)" == "$VOLUME" ]] \
  || q "lxc config device add $LXC_NAME dados disk pool=$POOL source=$VOLUME path=/srv/studio"
q "lxc info $LXC_NAME | grep -qi '^Status: RUNNING'" || q "lxc start $LXC_NAME"
q "lxc exec $LXC_NAME -T -- cloud-init status --wait >/dev/null 2>&1 || true"
x <<'EOS'
set -euo pipefail
for _ in $(seq 30); do getent hosts archive.ubuntu.com >/dev/null 2>&1 && break; sleep 2; done
getent hosts archive.ubuntu.com >/dev/null || { echo "sem rede no LXC" >&2; exit 1; }
mountpoint -q /srv/studio || { echo "o volume dos dados não está montado em /srv/studio" >&2; exit 1; }
[ -d /srv/studio/dados ] || install -d -o 10001 -g 10001 -m 0700 /srv/studio/dados
[ "$(stat -c %u /srv/studio/dados)" = 10001 ] || { echo "/srv/studio/dados não é do usuário 10001" >&2; exit 1; }
EOS
ok "LXC no ar, IP $LXC_IP, dados no volume $VOLUME"

echo ">> Docker, git e firewall"
x <<'EOS'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
if ! command -v docker >/dev/null || ! command -v git >/dev/null || ! command -v nft >/dev/null; then
  apt-get update -qq
  apt-get install -y -qq docker.io docker-compose-v2 git curl nftables python3 >/dev/null
fi
mkdir -p /etc/docker
[ -f /etc/docker/daemon.json ] || echo '{"dns":["1.1.1.1","1.0.0.1"]}' > /etc/docker/daemon.json
systemctl enable docker >/dev/null 2>&1
systemctl restart docker
EOS
regras | r "lxc exec $LXC_NAME -T -- tee /etc/nftables.conf.novo >/dev/null"
x <<'EOS'
set -euo pipefail
nft -c -f /etc/nftables.conf.novo
mv /etc/nftables.conf.novo /etc/nftables.conf
nft -f /etc/nftables.conf
systemctl enable nftables >/dev/null 2>&1
EOS
ok "a porta $PORT só aceita $HOST_GW_IP e $MONITOR_IP"
q "lxc exec $LXC_NAME -T -- timeout 5 bash -c '</dev/tcp/$DB_HOST/$DB_PORT'" 2>/dev/null \
  || die "o LXC não alcança o SurrealDB em $DB_HOST:$DB_PORT. Ponha $LXC_IP na lista do oute-surreal-db e rode de novo"
ok "o SurrealDB atende em $DB_HOST:$DB_PORT"

echo ">> Checkout e .env"
r "lxc exec $LXC_NAME -T -- env APP=$APP REPO_URL=$REPO_URL bash -s" <<'EOS'
set -euo pipefail
[ -d "$APP/.git" ] || git clone --quiet "$REPO_URL" "$APP"
[ -f "$APP/.env" ] || install -m 600 /dev/null "$APP/.env"
git -C "$APP" log --oneline -1
EOS
printf 'STUDIO_PUBLICAR=%s:%s\nAGENT_STUDIO_SURREAL_URL=http://%s:%s\n' "$LXC_IP" "$PORT" "$DB_HOST" "$DB_PORT" | env_merge set
# do ~/.oute do servidor direto para o LXC. Só o que o compose lê sem trocar: espaço, aspas, $, # e \ são recusados
r "bash -c 'set -eo pipefail; bash -s | lxc exec $LXC_NAME -T -- python3 -c \"\$1\" keep $APP/.env' _ $(printf '%q' "$MERGE")" <<'EOS'
set -euo pipefail
for k in AGENT_STUDIO_INGEST_TOKEN AGENT_STUDIO_READ_TOKEN AGENT_STUDIO_MARK_TOKEN AGENT_STUDIO_JEV_KEY; do unset "$k"; done
for f in "$HOME/.oute/agent.env" "$HOME/.oute/services.env"; do [ ! -s "$f" ] || . "$f"; done
for k in AGENT_STUDIO_INGEST_TOKEN AGENT_STUDIO_READ_TOKEN AGENT_STUDIO_MARK_TOKEN AGENT_STUDIO_JEV_KEY; do
  v="${!k:-}"; [ -n "$v" ] || continue
  case "$v" in *[[:space:]\$\"\'\#\\]*) echo "$k tem um caractere que o compose trocaria" >&2; exit 1 ;; esac
  printf '%s=%s\n' "$k" "$v"
done
EOS
for k in AGENT_STUDIO_INGEST_TOKEN AGENT_STUDIO_READ_TOKEN; do
  env_has "$k" || die "$k não está no ~/.oute do servidor. Rode oute secrets refresh lá e repita"
done
if ! env_has AGENT_STUDIO_SURREAL_PASS; then
  [[ -r /dev/tty ]] || die "falta a senha do SurrealDB e não há terminal para pedir"
  read -rsp "  senha do app_prd do oute_studio no SurrealDB (do cofre): " pw </dev/tty; echo
  case "$pw" in ''|*[[:space:]\$\"\'\#\\]*) die "senha vazia ou com espaço, aspas, \$, # ou \\" ;; esac
  printf 'AGENT_STUDIO_SURREAL_PASS=%s\n' "$pw" | env_merge set; unset pw
fi
ok ".env completo (0600)"
echo ">> Pronto. Falta o banco: no servidor, scripts/oute-studio carrega latest. Depois, ops/provision_lxc.sh --up"
