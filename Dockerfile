# ============================================================
# STAGE 1: Base — Runtime environment (no build tools)
# ============================================================
ARG PYTHON_VERSION=3.14.2
ARG DEBIAN_BASE=bookworm
FROM python:${PYTHON_VERSION}-slim-${DEBIAN_BASE} AS base

# --- System dependencies ---
ARG WKHTMLTOPDF_VERSION=0.12.6.1-3
ARG WKHTMLTOPDF_DISTRO=bookworm
ARG NODE_VERSION=24.13.0
ENV NVM_DIR=/home/frappe/.nvm
ENV PATH=${NVM_DIR}/versions/node/v${NODE_VERSION}/bin/:${PATH}

# Copy the runtime packages list and install them
COPY docker/runtime-packages.txt /tmp/runtime-packages.txt
RUN useradd -ms /bin/bash frappe \
  && apt-get update \
  && apt-get install --no-install-recommends -y \
  $(grep -v '^#' /tmp/runtime-packages.txt | grep -v '^$') \
  && rm /tmp/runtime-packages.txt \
  # --- Install Node.js via NVM ---
  && mkdir -p ${NVM_DIR} \
  && curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.5/install.sh | bash \
  && . ${NVM_DIR}/nvm.sh \
  && nvm install ${NODE_VERSION} \
  && nvm use v${NODE_VERSION} \
  && npm install -g yarn \
  && nvm alias default v${NODE_VERSION} \
  && rm -rf ${NVM_DIR}/.cache \
  && echo 'export NVM_DIR="/home/frappe/.nvm"' >>/home/frappe/.bashrc \
  && echo '[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"' >>/home/frappe/.bashrc \
  && echo '[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"' >>/home/frappe/.bashrc \
  # --- Install wkhtmltopdf (for legacy PDF support) ---
  && if [ "$(uname -m)" = "aarch64" ]; then export ARCH=arm64; fi \
  && if [ "$(uname -m)" = "x86_64" ]; then export ARCH=amd64; fi \
  && downloaded_file=wkhtmltox_${WKHTMLTOPDF_VERSION}.${WKHTMLTOPDF_DISTRO}_${ARCH}.deb \
  && curl -sLO https://github.com/wkhtmltopdf/packaging/releases/download/$WKHTMLTOPDF_VERSION/$downloaded_file \
  && apt-get install -y ./$downloaded_file \
  && rm $downloaded_file \
  # --- Cleanup ---
  && rm -rf /var/lib/apt/lists/* \
  && rm -fr /etc/nginx/sites-enabled/default \
  # --- Install bench CLI ---
  && pip3 install frappe-bench \
  # --- Configure nginx for non-root usage ---
  && sed -i '/user www-data/d' /etc/nginx/nginx.conf \
  && ln -sf /dev/stdout /var/log/nginx/access.log \
  && ln -sf /dev/stderr /var/log/nginx/error.log \
  && touch /run/nginx.pid \
  && chown -R frappe:frappe /etc/nginx/conf.d \
  && chown -R frappe:frappe /etc/nginx/nginx.conf \
  && chown -R frappe:frappe /var/log/nginx \
  && chown -R frappe:frappe /var/lib/nginx \
  && chown -R frappe:frappe /run/nginx.pid

# Copy nginx configs into the image
COPY docker/nginx-template.conf /templates/nginx/frappe.conf.template
COPY docker/nginx-entrypoint.sh /usr/local/bin/nginx-entrypoint.sh
RUN chmod 755 /usr/local/bin/nginx-entrypoint.sh \
  && chmod 644 /templates/nginx/frappe.conf.template


# ============================================================
# STAGE 2: Builder — Install apps, build assets
# ============================================================
FROM base AS builder

# Copy the build packages list and install them
COPY docker/build-packages.txt /tmp/build-packages.txt
RUN apt-get update \
  && DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y \
  $(grep -v '^#' /tmp/build-packages.txt | grep -v '^$') \
  && rm /tmp/build-packages.txt \
  && rm -rf /var/lib/apt/lists/*

# Support for custom apps via apps.json
# Pass APPS_JSON_BASE64 at build time to install additional apps (e.g., ERPNext)
ARG APPS_JSON_BASE64
RUN if [ -n "${APPS_JSON_BASE64}" ]; then \
  mkdir /opt/frappe && echo "${APPS_JSON_BASE64}" | base64 -d > /opt/frappe/apps.json; \
  fi

USER frappe

# --- Initialize bench and install Frappe ---
# FRAPPE_PATH can point to a local path or git URL
# FRAPPE_BRANCH specifies which branch/tag to use
ARG FRAPPE_BRANCH=develop
ARG FRAPPE_PATH=https://github.com/frappe/frappe
RUN export APP_INSTALL_ARGS="" && \
  if [ -n "${APPS_JSON_BASE64}" ]; then \
  export APP_INSTALL_ARGS="--apps_path=/opt/frappe/apps.json"; \
  fi && \
  bench init ${APP_INSTALL_ARGS}\
  --frappe-branch=${FRAPPE_BRANCH} \
  --frappe-path=${FRAPPE_PATH} \
  --no-procfile \
  --no-backups \
  --skip-redis-config-generation \
  --verbose \
  /home/frappe/frappe-bench && \
  cd /home/frappe/frappe-bench && \
  echo "{}" > sites/common_site_config.json && \
  find apps -mindepth 1 -path "*/.git" | xargs rm -fr


# ============================================================
# STAGE 3: Production — Lean final image
# ============================================================
FROM base AS production

USER frappe

# Copy the fully built bench from the builder stage
COPY --from=builder --chown=frappe:frappe /home/frappe/frappe-bench /home/frappe/frappe-bench

WORKDIR /home/frappe/frappe-bench

# Backup assets so they aren't hidden by the sites volume mount
RUN cp -a /home/frappe/frappe-bench/sites/assets /home/frappe/built-assets

VOLUME [ \
  "/home/frappe/frappe-bench/sites", \
  "/home/frappe/frappe-bench/logs" \
  ]

# Default command: Run as Gunicorn web server (backend)
# This gets OVERRIDDEN in docker-compose.yaml for other roles
CMD [ \
  "/home/frappe/frappe-bench/env/bin/gunicorn", \
  "--chdir=/home/frappe/frappe-bench/sites", \
  "--bind=0.0.0.0:8000", \
  "--threads=4", \
  "--workers=2", \
  "--worker-class=gthread", \
  "--worker-tmp-dir=/dev/shm", \
  "--timeout=120", \
  "--preload", \
  "frappe.app:application" \
  ]

