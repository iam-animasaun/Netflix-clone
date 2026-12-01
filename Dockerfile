# ---- Build stage ----
FROM node:22-alpine AS build
WORKDIR /app
COPY package.json yarn.lock ./
RUN --mount=type=cache,target=/yarn-cache \
    set -e; \
    for i in 1 2 3; do \
      yarn install --frozen-lockfile --cache-folder /yarn-cache \
        --network-timeout 600000 --network-concurrency 2 && exit 0; \
      echo "yarn install failed (attempt $i), cleaning cache"; \
      yarn cache clean --cache-folder /yarn-cache; \
      sleep 10; \
    done; \
    exit 1
COPY . .
ENV VITE_APP_API_ENDPOINT_URL=https://api.themoviedb.org/3
RUN --mount=type=secret,id=tmdb_key \
    VITE_APP_TMDB_V3_API_KEY="$(cat /run/secrets/tmdb_key)" yarn build

# ---- Runtime stage: non-root nginx ----
FROM nginxinc/nginx-unprivileged:stable-alpine
USER root
RUN apk upgrade --no-cache && apk add --no-cache --upgrade nginx
USER 101
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html
EXPOSE 8080
