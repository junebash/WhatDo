FROM quay.io/oauth2-proxy/oauth2-proxy:v7.15.4 AS auth

FROM node:24-slim AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
RUN npm run build && npm prune --omit=dev

FROM oven/bun:1-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=auth /bin/oauth2-proxy /usr/local/bin/oauth2-proxy
WORKDIR /app
COPY --from=build /app/package.json ./
COPY --from=build /app/node_modules node_modules
COPY --from=build /app/dist dist
# The server runs TypeScript directly, and MCP reuses the app's domain and store modules.
COPY server server
COPY src src
COPY deploy deploy
ENV DB=/data/whatdo.db
CMD ["bash", "deploy/start.sh"]
