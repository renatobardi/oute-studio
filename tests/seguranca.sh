#!/usr/bin/env bash
# Segredo no histórico e vulnerabilidade com correção na imagem. Precisa do Docker e de rede; por isso não é um *.test.sh.
# Uso: tests/seguranca.sh segredos | imagem [imagem já montada]
# As duas ferramentas não recebem credencial nem o socket do Docker. O Dependabot não vê estas versões: troque à mão.
set -euo pipefail
cd "$(dirname "$0")/.."
gitleaks=ghcr.io/gitleaks/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f
trivy=ghcr.io/aquasecurity/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36
case "${1:-}" in
  segredos)
    # num clone raso só o último commit seria lido
    [[ "$(git rev-parse --is-shallow-repository)" == false ]] || { echo "FALHOU: clone raso, sem o histórico"; exit 1; }
    # --redact: o achado não pode sair no log
    docker run --rm --network none -v "$PWD:/repo:ro" -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory \
      -e GIT_CONFIG_VALUE_0=/repo "$gitleaks" git /repo --redact --no-banner
    ;;
  imagem)
    img="${2:-ghcr.io/renatobardi/oute-studio:$(tr -d '[:space:]' <VERSAO)}"
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    docker save "$img" -o "$tmp/imagem.tar"
    # sem correção publicada não derruba: não há o que o PR possa fazer. Exceção entra no .trivyignore, com o motivo
    docker run --rm -v "$tmp:/alvo:ro" -v "$PWD/.trivyignore:/.trivyignore:ro" "$trivy" image --input /alvo/imagem.tar --scanners vuln \
      --severity CRITICAL,HIGH --ignore-unfixed --ignorefile /.trivyignore --exit-code 1 --no-progress --disable-telemetry
    ;;
  *) sed -n '2,3p' "$0" | cut -c3-; exit 2 ;;
esac
