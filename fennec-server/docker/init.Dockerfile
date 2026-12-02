# The init container: the Convex CLI and our functions, on the backend's own image (it has Node, and
# shares its layers, so it costs no extra disk).
FROM ghcr.io/convex/convex-backend:cf39368b85da10d95522e27960d57833c048ea56
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund && npm cache clean --force
COPY convex ./convex
COPY docker/init.sh /init.sh
# CI=1 keeps the Convex CLI from sending errors and traces to Convex's Sentry. The release workflow
# sets VERSION; a build from the repository is `dev`, which never checks for updates.
ARG VERSION=dev
ENV CI=1 NPM_CONFIG_UPDATE_NOTIFIER=false FENNEC_SERVER_VERSION=$VERSION
ENTRYPOINT ["/init.sh"]
