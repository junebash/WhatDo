FROM quay.io/oauth2-proxy/oauth2-proxy:v7.15.4 AS auth

FROM node:24-bookworm-slim AS web
WORKDIR /app/typescript
COPY typescript/package*.json ./
COPY typescript/apps/web/package.json apps/web/package.json
COPY typescript/packages/core/package.json packages/core/package.json
RUN npm ci
COPY typescript/ ./
RUN npm run build

FROM swift:6.2.4-noble AS backend
WORKDIR /build
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY Sources Sources
COPY Tests Tests
RUN swift test --jobs 2 --filter ServerCoreTests
RUN swift build --jobs 2 -c release --product server --static-swift-stdlib

FROM ubuntu:24.04 AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl libcurl4t64 libxml2 libicu74 libatomic1 libssl3t64 tzdata \
    && apt-get clean
WORKDIR /app
COPY --from=auth /bin/oauth2-proxy /usr/local/bin/oauth2-proxy
COPY deploy /app/deploy
USER 10001:10001
EXPOSE 8080
CMD ["bash", "deploy/start.sh"]

FROM runtime AS production
COPY --from=backend /build/.build/release/server /usr/local/bin/server
COPY --from=web /app/typescript/apps/web/dist /app/web

FROM production AS auth-test
COPY --from=web /usr/local/bin/node /usr/local/bin/node
COPY typescript/packages/core/fixtures/action-slice-v1.json /app/deploy/fixture.json
CMD ["node", "deploy/auth.test.mjs"]

FROM runtime AS ci-production
COPY .fly-build/server /usr/local/bin/server
COPY .fly-build/web /app/web

FROM ci-production AS ci-auth-test
COPY --from=node:24-bookworm-slim /usr/local/bin/node /usr/local/bin/node
COPY typescript/packages/core/fixtures/action-slice-v1.json /app/deploy/fixture.json
CMD ["node", "deploy/auth.test.mjs"]

FROM production AS final
