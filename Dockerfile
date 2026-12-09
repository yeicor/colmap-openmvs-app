ARG RUNTIME_IMAGE=debian:13.4-slim
ARG BUILD_TYPE=debug

FROM rust:1.96-slim-trixie AS chef
ENV CARGO_NET_RETRY=10 \
    CARGO_HTTP_TIMEOUT=120
RUN cargo install cargo-chef --locked --version 0.1.78
WORKDIR /app

FROM chef AS planner
COPY . .
RUN cargo chef prepare --recipe-path recipe.json

FROM chef AS builder
ARG BUILD_TYPE

RUN apt-get -o Acquire::Retries=5 update && apt-get -o Acquire::Retries=5 install -y \
    curl unzip nodejs npm pkg-config libwayland-dev git \
    && rm -rf /var/lib/apt/lists/*

# Install the dx CLI version pinned by Cargo.lock instead of downloading
# install.sh from the dioxus main branch, which changes without notice.
COPY Cargo.lock /tmp/Cargo.lock
RUN set -eux; \
    DIOXUS_VERSION="$(awk '/^name = "dioxus"$/{flag=1; next} flag && /^version = /{gsub(/[",]/, "", $3); print $3; exit}' /tmp/Cargo.lock)"; \
    DX_ASSET="dx-x86_64-unknown-linux-gnu.zip"; \
    DX_BASE="https://github.com/DioxusLabs/dioxus/releases/download/v${DIOXUS_VERSION}"; \
    curl -fsSL --retry 6 --retry-all-errors --retry-delay 5 --connect-timeout 30 \
        -o /tmp/dx.zip "${DX_BASE}/${DX_ASSET}"; \
    curl -fsSL --retry 6 --retry-all-errors --retry-delay 5 --connect-timeout 30 \
        -o /tmp/dx.sha256 "${DX_BASE}/dx-x86_64-unknown-linux-gnu.sha256"; \
    EXPECTED="$(awk -v asset="$DX_ASSET" '{ name=$2; sub(/^\*/, "", name); sub(/\r$/, "", name); if (name == asset) { print $1 } }' /tmp/dx.sha256)"; \
    echo "${EXPECTED}  /tmp/dx.zip" | sha256sum -c -; \
    unzip -oq /tmp/dx.zip -d /usr/local/bin; \
    chmod +x /usr/local/bin/dx; \
    rm -f /tmp/dx.zip /tmp/dx.sha256 /tmp/Cargo.lock; \
    dx --version

COPY --from=planner /app/recipe.json recipe.json

RUN if [ "$BUILD_TYPE" = "debug" ]; then cargo chef cook --recipe-path recipe.json; \
    else cargo chef cook --release --recipe-path recipe.json; fi

COPY . .

RUN if [ "$BUILD_TYPE" = "debug" ]; then dx bundle --web; else dx bundle --web --release; fi


# ---------------------------
# Runtime selection layer
# ---------------------------
FROM ${RUNTIME_IMAGE} AS runtime

ARG BUILD_TYPE
ARG ENABLE_DOCKER=true  # proot runtime is a valid alternative to avoid messing with docker socket and too many permissions issues, but it is not as performant as docker runtime
RUN if [ "$ENABLE_DOCKER" = "true" ]; then \
    apt-get -o Acquire::Retries=5 update && apt-get -o Acquire::Retries=5 install -y docker.io && rm -rf /var/lib/apt/lists/*; \
    fi

WORKDIR /usr/local/app

# minimal deps for running binary
RUN apt-get -o Acquire::Retries=5 update && apt-get -o Acquire::Retries=5 install -y \
    ca-certificates libwayland-dev \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder \
    /app/target/dx/colmap-openmvs-app/${BUILD_TYPE}/web \
    /usr/local/app

ENV COLMAPOPENMVSAPP_DATA_DIR=/data
VOLUME /data

EXPOSE 8080

ENTRYPOINT ["/usr/local/app/server"]
