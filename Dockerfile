FROM quay.io/oauth2-proxy/oauth2-proxy:v7.15.4 AS auth

FROM swift:6.4.3-noble AS server
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY swift swift
RUN cd swift/Server && swift build -c release --static-swift-stdlib --product whatdo-server

FROM ubuntu:noble
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl libsqlite3-0 \
  && rm -rf /var/lib/apt/lists/*
COPY --from=auth /bin/oauth2-proxy /usr/local/bin/oauth2-proxy
COPY --from=server /app/swift/Server/.build/release/whatdo-server /usr/local/bin/whatdo-server
WORKDIR /app
COPY deploy deploy
ENV DB_SWIFT=/data/whatdo-swift.db
CMD ["bash", "deploy/start.sh"]
