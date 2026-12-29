# compose_config [var=valor…]: o docker/compose.yaml resolvido, em JSON, com valores fictícios. Precisa do docker compose.
COMPOSE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export COMPOSE_ROOT
compose_config() {
  cd "$COMPOSE_ROOT" || return 1
  env -u COMPOSE_PROFILES AGENT_STUDIO_INGEST_TOKEN=i AGENT_STUDIO_READ_TOKEN=r AGENT_STUDIO_SURREAL_PASS=s \
    OUTE_AGENT_STUDIO_DIR=/dados/duck OUTE_SURREALDB_DIR=/dados/surreal "$@" \
    docker compose --project-directory . -f docker/compose.yaml config --format json
}
export -f compose_config
