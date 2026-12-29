# syntax=docker/dockerfile:1.7
# Só o agent-studio: Python, as bibliotecas fixadas por hash e o código. Os caminhos são os mesmos de quando ele morava
# na imagem do oute-agent, para os comandos de cópia, replay e leitura não mudarem.
FROM python:3.14-slim-trixie@sha256:6d1ef73b35eb9aa9e2e268517bc82e2e8ec7a74dbac397b46c70b020331084d0
ENV TZ=America/Sao_Paulo PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
# 10001: o dono das pastas de dados no servidor
RUN groupadd -g 10001 oute && useradd -M -u 10001 -g 10001 -s /usr/sbin/nologin oute \
    && mkdir -p /data/agent-studio && chown 10001:10001 /data/agent-studio
# só wheels: nenhum setup.py roda na montagem. O pip sai no fim: só serve aqui
COPY docker/agent-studio/requirements.txt /opt/agent-studio/requirements.txt
RUN python -m venv --without-pip /opt/agent-studio/venv \
    && pip --python /opt/agent-studio/venv/bin/python install -q --only-binary :all: --require-hashes -r /opt/agent-studio/requirements.txt \
    && pip uninstall -q -y --root-user-action=ignore pip
COPY docker/agent-studio/agent_studio /opt/agent-studio/app/agent_studio
LABEL org.opencontainers.image.source=https://github.com/renatobardi/oute-studio
ENV PYTHONPATH=/opt/agent-studio/app
USER 10001:10001
ENTRYPOINT ["/opt/agent-studio/venv/bin/python", "-m", "agent_studio"]
