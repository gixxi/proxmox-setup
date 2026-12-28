# Local agentic runtime: Mistral Vibe CLI + shell tooling for mounted workflows.
FROM debian:bookworm-slim

ARG INSTALL_GCLOUD=0

ENV DEBIAN_FRONTEND=noninteractive \
    VIBE_AUTH_MECHANISM=api_key \
    VIBE_CLI_OIDC_ENABLED=0 \
    PATH="/home/agent/.local/bin:/usr/local/bin:${PATH}"

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        zsh \
        emacs-nox \
        tmux \
        cron \
        git \
        curl \
        ca-certificates \
        openssl \
        python3-minimal \
        gosu \
        procps \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --create-home --shell /bin/bash --uid 1000 agent

# Official Vibe installer (installs uv + mistral-vibe). Run as agent so tools land in ~/.local/bin.
USER agent
WORKDIR /home/agent
RUN curl -LsSf https://mistral.ai/vibe/install.sh | bash

USER root
WORKDIR /

RUN if [ "$INSTALL_GCLOUD" = "1" ]; then \
      apt-get update \
      && apt-get install -y --no-install-recommends python3 python3-pip \
      && pip3 install --break-system-packages --no-cache-dir google-api-python-client google-auth-httplib2 google-auth-oauthlib \
      && curl -fsSL https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-linux-x86_64.tar.gz \
           | tar -xz -C /opt \
      && /opt/google-cloud-sdk/install.sh --quiet --path-update=false \
      && ln -s /opt/google-cloud-sdk/bin/gcloud /usr/local/bin/gcloud \
      && apt-get purge -y python3-pip \
      && apt-get autoremove -y \
      && rm -rf /var/lib/apt/lists/*; \
    fi

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 755 /usr/local/bin/entrypoint.sh \
    && mkdir -p /workflows /run/secrets \
    && chown -R agent:agent /workflows /run/secrets

WORKDIR /workflows

USER root
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["supervisor"]