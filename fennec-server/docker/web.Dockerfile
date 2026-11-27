# The web interface: built with Vite, served as static files by nginx.
FROM ghcr.io/convex/convex-backend:cf39368b85da10d95522e27960d57833c048ea56 AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
COPY vite.config.ts ./
COPY convex ./convex
COPY web ./web
ARG CONVEX_URL=http://127.0.0.1:3210
RUN VITE_CONVEX_URL=$CONVEX_URL npx vite build

FROM nginx:1.30.8-alpine-slim
COPY docker/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/web/dist /usr/share/nginx/html
