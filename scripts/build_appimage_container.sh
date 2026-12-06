#!/usr/bin/env bash
# Builds the AppImage inside a Debian 12 container (see packaging/Containerfile)
# so it runs on older distros, not just ones as new as the build machine.
#
# Usage: scripts/build_appimage_container.sh
#
# Requires docker or podman. Output: dist/JttyChat-<arch>.AppImage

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

echo "==> Building AppImage inside the container"
# Separate build dir so the container's CMake cache doesn't clash with a host build.
# No FUSE in containers: make linuxdeploy and its plugins self-extract instead.
"${ENGINE}" run --rm "${USER_ARGS[@]}" \
    -v "${PROJECT_ROOT}:/src" -w /src \
    -e BUILD_DIR=/src/build-container \
    -e APPIMAGE_EXTRACT_AND_RUN=1 \
    "${IMAGE}" \
    ./scripts/build_appimage.sh
