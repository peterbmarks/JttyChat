#!/usr/bin/env bash
# Builds the .deb inside a Debian 12 container (see packaging/Containerfile)
# so it installs on Debian 12 "bookworm" (and derivatives built on it).
#
# Usage: scripts/build_deb_container.sh
#
# Requires docker or podman. Output: dist/jttychat_<version>-<revision>_<arch>.deb

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
IMAGE="jttychat-appimage-builder:bookworm"

if command -v podman >/dev/null 2>&1; then
    ENGINE=podman
    # Rootless podman maps the container's root to the invoking user, so files
    # written to the mounted tree end up owned by you.
    USER_ARGS=(--userns=keep-id)
elif command -v docker >/dev/null 2>&1; then
    ENGINE=docker
    USER_ARGS=(--user "$(id -u):$(id -g)")
else
    echo "error: need docker or podman installed" >&2
    exit 1
fi

echo "==> Building container image (${ENGINE})"
"${ENGINE}" build -t "${IMAGE}" -f "${PROJECT_ROOT}/packaging/Containerfile" "${PROJECT_ROOT}/packaging"

echo "==> Building .deb inside the container"
# Separate build dir so the container's CMake cache doesn't clash with a host build.
"${ENGINE}" run --rm "${USER_ARGS[@]}" \
    -v "${PROJECT_ROOT}:/src" -w /src \
    -e BUILD_DIR=/src/build-container-deb \
    -e DEB_REVISION="${DEB_REVISION:-1}" \
    -e DEBFULLNAME="${DEBFULLNAME:-$(git -C "${PROJECT_ROOT}" config user.name || true)}" \
    -e DEBEMAIL="${DEBEMAIL:-$(git -C "${PROJECT_ROOT}" config user.email || true)}" \
    "${IMAGE}" \
    ./scripts/build_deb.sh
