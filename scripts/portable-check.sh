#!/bin/bash
# Builds and tests the portable packages on Linux, and builds the Linux agent placeholder
# (ADR 0034). Runs on the development Mac or a CI runner with Docker.
#
# Usage: scripts/portable-check.sh [--in-container]
#   --in-container  Run the checks in the current shell; the image entry point uses it.
#
# Trust boundary: the checked code runs as root in the container with network access (to
# fetch pinned packages). The repository is mounted read-only, the container drops every
# capability and cannot gain privileges, and the image is pinned by digest. Build products
# stay in one named volume per branch, so a hostile branch cannot poison another branch's
# build cache; `docker volume ls --filter name=wardaxis-portable` lists them for removal.
# Dependencies come only at the versions pinned in each Package.resolved
# (--force-resolved-versions).

set -euo pipefail

readonly IMAGE="swift:6.4-noble@sha256:2bc2056cd84d930f86b8a292858f7696b0e469e95d06cd74f4a542666dd32222"
readonly PACKAGES=(
    WardAxisCore
    WardAxisPolicy
    WardAxisDNS
    WardAxisFilter
    WardAxisTelemetry
    WardAxisManagementAPI
    WardAxisManagement
)

run_checks() {
    local package
    for package in "${PACKAGES[@]}"; do
        echo "== ${package}"
        swift test --force-resolved-versions \
            --package-path "Packages/${package}" --scratch-path "/build/${package}"
    done
    echo "== Agents/Linux"
    swift build --force-resolved-versions \
        --package-path Agents/Linux --scratch-path /build/AgentLinux
}

if [[ "${1:-}" == "--in-container" ]]; then
    run_checks
    exit 0
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
readonly ROOT
# Docker volume names allow [a-zA-Z0-9_.-] only.
BRANCH="$(git -C "${ROOT}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo detached)"
VOLUME="wardaxis-portable-$(printf '%s' "${BRANCH}" | tr -c 'a-zA-Z0-9_.-' '-')"
readonly BRANCH VOLUME

docker run --rm \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    --volume "${ROOT}:/src:ro" \
    --volume "${VOLUME}:/build" \
    --workdir /src \
    "${IMAGE}" \
    bash scripts/portable-check.sh --in-container
