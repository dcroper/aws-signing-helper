FROM debian:trixie-slim@sha256:353279db7fe205451ab3aaf24621c31ce51c344b72fc8a1e9e8003dc03833747

ARG TARGETARCH
# renovate: datasource=github-releases depName=aws/rolesanywhere-credential-helper
ARG SIGNING_HELPER_VERSION=1.8.7

RUN DEBIAN_FRONTEND=noninteractive apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates curl tzdata \
    && case "${TARGETARCH:-amd64}" in \
         amd64) HELPER_ARCH="X86_64" ;; \
         arm64) HELPER_ARCH="Aarch64" ;; \
         *) echo "Unsupported TARGETARCH: ${TARGETARCH:-<empty>}" >&2; exit 1 ;; \
       esac \
    && curl -fsSL "https://rolesanywhere.amazonaws.com/releases/${SIGNING_HELPER_VERSION}/${HELPER_ARCH}/Linux/Amzn2023/aws_signing_helper" \
         -o /usr/local/bin/aws-signing-helper.bin \
    && chmod +x /usr/local/bin/aws-signing-helper.bin \
    && apt-get purge -y curl && apt-get autoremove -y && rm -rf /var/lib/apt/lists/*

COPY entrypoint.sh /usr/local/bin/aws-signing-helper
RUN sed -i 's/\r$//' /usr/local/bin/aws-signing-helper \
    && chmod +x /usr/local/bin/aws-signing-helper \
    && touch /etc/aws-signing-helper.container

# Cap Go scheduler threads so container runs safely under strict pids_limit on high-core hosts.
ENV GOMAXPROCS=2

ARG PKG_REV=dev
LABEL org.opencontainers.image.title="aws-signing-helper" \
      org.opencontainers.image.description="Slim container image for the AWS IAM Roles Anywhere signing helper with automatic PEM chain splitting" \
      org.opencontainers.image.version="${SIGNING_HELPER_VERSION}-${PKG_REV}" \
      org.opencontainers.image.licenses="MIT"

ENTRYPOINT ["/usr/local/bin/aws-signing-helper"]
