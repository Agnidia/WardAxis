# syntax=docker/dockerfile:1
#
# The PIR server for the URL filter (ADR 0038 D5). Build from the repository root, because the
# database tool depends on Packages/WardAxisPolicy by path:
#   docker build -f Server/PIR/Dockerfile -t wardaxis-pir .
#   docker build -f Server/PIR/Dockerfile --build-arg POLICY_FILE=Server/PIR/my-policy.json -t wardaxis-pir .
# Server/compose.yaml sets that context for you (profile `pir`).
#
# POLICY_FILE must sit under Server/PIR/: Server/PIR/Dockerfile.dockerignore lets only that
# directory, the packages and Server/ sources into the build context, so a policy elsewhere is not found.
#
# The policy is baked into the image: a policy change needs a new image (ADR 0038 D5).

ARG SWIFT_IMAGE=swift:6.4-noble
ARG RUNTIME_IMAGE=swift:6.4-noble-slim

# ---- Keywords: the policy through the app's own compiler ----
FROM ${SWIFT_IMAGE} AS keywords
WORKDIR /workspace

# The manifest of Server/ names the other packages by path, so resolution needs all of them.
COPY Packages/WardAxisCore ./Packages/WardAxisCore
COPY Packages/WardAxisManagementAPI ./Packages/WardAxisManagementAPI
COPY Packages/WardAxisPolicy ./Packages/WardAxisPolicy
COPY Server/Package.swift Server/Package.resolved ./Server/
RUN cd Server && swift package resolve --force-resolved-versions

# SwiftPM rejects a declared target without its directory. Only URLFilterDatabase is built.
COPY Server/Sources ./Server/Sources
COPY Server/Tests ./Server/Tests
RUN cd Server && swift build -c release --product URLFilterDatabase

# The build fails here for a policy the tool refuses, so no image carries a database that blocks nothing.
ARG POLICY_FILE=Server/PIR/policy.example.json
COPY ${POLICY_FILE} /input/policy.json
RUN mkdir /out \
    && "$(cd Server && swift build -c release --show-bin-path)/URLFilterDatabase" /input/policy.json /out/input.txtpb

# ---- PIR tools: built from source at pinned revisions ----
FROM ${SWIFT_IMAGE} AS pir
WORKDIR /pir-build

# Fetch one exact commit and refuse any other, so a moved branch cannot change what is built.
ARG HE_REVISION=a791290fea39e0e3e5bf461ac2caeeda660d4916
ARG PIR_SERVICE_REVISION=00d107f46d587a889f0d5555034c02b8a71e2bdb
RUN set -eu; \
    for spec in "swift-homomorphic-encryption ${HE_REVISION}" "pir-service-example ${PIR_SERVICE_REVISION}"; do \
        set -- ${spec}; \
        git init -q "$1" && cd "$1" \
        && git fetch -q --depth 1 "https://github.com/apple/$1.git" "$2" \
        && git checkout -q FETCH_HEAD \
        && [ "$(git rev-parse HEAD)" = "$2" ] \
        && cd ..; \
    done

RUN cd swift-homomorphic-encryption \
    && swift build -c release --product PIRProcessDatabase --force-resolved-versions
# The service resolves swift-homomorphic-encryption from its own Package.resolved. The database tool
# above is built from HE_REVISION, so both must name that revision or the database and the service
# could disagree on the format. The build stops here when they do not.
RUN set -eu; \
    resolved="$(awk '/"identity" *: *"swift-homomorphic-encryption"/ {found=1} found && /"revision"/ {gsub(/"/, "", $3); print $3; exit}' pir-service-example/Package.resolved)"; \
    [ "${resolved}" = "${HE_REVISION}" ] \
    || { echo "pir-service-example resolves swift-homomorphic-encryption to '${resolved}', not ${HE_REVISION}" >&2; exit 1; }
RUN cd pir-service-example \
    && swift build -c release --product PIRService --force-resolved-versions

COPY --from=keywords /out/input.txtpb /data/input.txtpb
COPY Server/PIR/url-config.json /data/url-config.json
RUN cd /data \
    && /pir-build/swift-homomorphic-encryption/.build/release/PIRProcessDatabase url-config.json \
    && ls url-*.bin url-*.params.txtpb

# ---- Runtime ----
FROM ${RUNTIME_IMAGE}

RUN export DEBIAN_FRONTEND=noninteractive \
    && apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --system --user-group --no-create-home --home-dir /pir --shell /usr/sbin/nologin pir
WORKDIR /pir
# The service opens url-<shard>.bin and url-<shard>.params.txtpb in its working directory.
COPY --from=pir --chown=root:root --chmod=0755 /pir-build/pir-service-example/.build/release/PIRService /pir/bin/PIRService
COPY --from=pir --chown=root:root --chmod=0444 /data/url-*.bin /data/url-*.params.txtpb /pir/
COPY --chown=root:root --chmod=0755 Server/PIR/entrypoint.sh /pir/entrypoint.sh

USER pir:pir
EXPOSE 8081

# The directory of the issuer needs no token, so the probe sends none. The query marks the request
# in the log: scripts/device/device-check.sh counts the requests of a device without the probes.
HEALTHCHECK --interval=10s --timeout=5s --start-period=20s --retries=3 \
    CMD curl -fsS --noproxy '*' --max-time 4 -o /dev/null "http://127.0.0.1:8081/.well-known/private-token-issuer-directory?probe=container" || exit 1

ENTRYPOINT ["/pir/entrypoint.sh"]
