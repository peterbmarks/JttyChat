#!/usr/bin/env bash
# Builds JttyChat and packages it as a Debian package (.deb).
#
# Usage: scripts/build_deb.sh
#
# Unlike the AppImage, the .deb doesn't bundle Qt/Hamlib/FFTW: it declares
# them as dependencies (worked out by dpkg-shlibdeps) and apt installs them.
# That makes it small, but tied to the library versions of the distro it was
# built on - build it on (or in a container of) the release you target. See
# scripts/build_deb_container.sh for a Debian 12 build.
#
# Requires the build dependencies listed in README.md plus dpkg-dev
# (dpkg-deb, dpkg-shlibdeps) and fakeroot.
#
# Environment overrides:
#   BUILD_DIR      CMake build dir (default: build-deb)
#   DEB_REVISION   Debian revision appended to the version (default: 1)
#   DEBFULLNAME    Maintainer name  (default: git config user.name)
#   DEBEMAIL       Maintainer email (default: git config user.email)
#
# Output: dist/jttychat_<version>-<revision>_<arch>.deb

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${PROJECT_ROOT}/build-deb}"
DIST_DIR="${PROJECT_ROOT}/dist"
PKG_NAME="jttychat"

log() { printf '==> %s\n' "$1"; }
die() { printf 'error: %s\n' "$1" >&2; exit 1; }

for tool in dpkg-deb dpkg-shlibdeps dpkg-architecture fakeroot; do
    command -v "${tool}" >/dev/null 2>&1 \
        || die "${tool} not found (sudo apt-get install dpkg-dev fakeroot)"
done

VERSION="$(sed -nE 's/^project\(JttyChat VERSION ([0-9.]+).*/\1/p' "${PROJECT_ROOT}/CMakeLists.txt")"
[ -n "${VERSION}" ] || die "couldn't read the version from CMakeLists.txt"
DEB_VERSION="${VERSION}-${DEB_REVISION:-1}"
ARCH="$(dpkg --print-architecture)"
MULTIARCH="$(dpkg-architecture -qDEB_HOST_MULTIARCH)"

MAINT_NAME="${DEBFULLNAME:-$(git -C "${PROJECT_ROOT}" config user.name 2>/dev/null || true)}"
MAINT_EMAIL="${DEBEMAIL:-$(git -C "${PROJECT_ROOT}" config user.email 2>/dev/null || true)}"
MAINTAINER="${MAINT_NAME:-JttyChat maintainer} <${MAINT_EMAIL:-unknown@localhost}>"

STAGE="${BUILD_DIR}/debroot"
PKG_ROOT="${STAGE}/${PKG_NAME}"
DOC_DIR="${PKG_ROOT}/usr/share/doc/${PKG_NAME}"

log "Configuring (CMake, Release, prefix /usr)"
cmake -S "${PROJECT_ROOT}" -B "${BUILD_DIR}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr

log "Building"
cmake --build "${BUILD_DIR}" --config Release -j"$(nproc)"

log "Staging package tree"
rm -rf "${STAGE}"
DESTDIR="${PKG_ROOT}" cmake --install "${BUILD_DIR}" --strip

# Docs Debian policy expects in every package.
install -d -m 0755 "${DOC_DIR}"
{
    echo "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/"
    echo "Upstream-Name: JttyChat"
    echo
    echo "Files: *"
    echo "License: GPL-3+"
    echo
    echo "Files: thirdparty/jtty_codec/*"
    echo "Copyright: The WSJT Development Team"
    echo "License: GPL-3+"
    echo
    echo "License: GPL-3+"
    echo " On Debian systems, the full text of the GNU General Public License"
    echo " version 3 can be found in /usr/share/common-licenses/GPL-3."
} > "${DOC_DIR}/copyright"
{
    echo "${PKG_NAME} (${DEB_VERSION}) unstable; urgency=medium"
    echo
    echo "  * Release ${VERSION}."
    echo
    echo " -- ${MAINTAINER}  $(date -R)"
} | gzip -9n > "${DOC_DIR}/changelog.gz"
gzip -9nc "${PROJECT_ROOT}/README.md" > "${DOC_DIR}/README.md.gz"

# Normalise permissions (umask on the build host shouldn't leak into the .deb).
find "${PKG_ROOT}" -type d -exec chmod 0755 {} +
find "${PKG_ROOT}" -type f -exec chmod 0644 {} +
chmod 0755 "${PKG_ROOT}/usr/bin/JttyChat"

log "Working out runtime dependencies (dpkg-shlibdeps)"
# dpkg-shlibdeps insists on a debian/control in the current directory; give
# it a minimal throwaway one.
SHLIB_WORK="${STAGE}/shlibdeps"
mkdir -p "${SHLIB_WORK}/debian"
printf 'Source: %s\n\nPackage: %s\nArchitecture: any\n' "${PKG_NAME}" "${PKG_NAME}" \
    > "${SHLIB_WORK}/debian/control"
DEPENDS="$(cd "${SHLIB_WORK}" \
    && dpkg-shlibdeps -O -l"/usr/lib/${MULTIARCH}" "${PKG_ROOT}/usr/bin/JttyChat" 2>/dev/null \
    | sed -n 's/^shlibs:Depends=//p')"
[ -n "${DEPENDS}" ] || die "dpkg-shlibdeps found no dependencies"

# Qt loads its platform backends (xcb/wayland) as plugins, which shlibdeps
# can't see; without them the app won't start. (The multimedia backend ships
# inside libqt6multimedia6, which shlibdeps already found.)
DEPENDS="${DEPENDS}, qt6-qpa-plugins"

INSTALLED_SIZE="$(du -sk --exclude=DEBIAN "${PKG_ROOT}" | cut -f1)"

install -d -m 0755 "${PKG_ROOT}/DEBIAN"
cat > "${PKG_ROOT}/DEBIAN/control" <<EOF
Package: ${PKG_NAME}
Version: ${DEB_VERSION}
Section: hamradio
Priority: optional
Architecture: ${ARCH}
Maintainer: ${MAINTAINER}
Installed-Size: ${INSTALLED_SIZE}
Depends: ${DEPENDS}
Description: iMessage-style chat client for the JTTY amateur radio mode
 JttyChat is a small Qt6 desktop chat application for the JTTY amateur
 radio digital mode. Typed messages are encoded to JTTY audio and sent
 through your transceiver (with PTT via Hamlib); received JTTY signals are
 decoded and shown as incoming chat bubbles.
EOF

(cd "${PKG_ROOT}" && find usr -type f -print0 | sort -z | xargs -0 md5sum) \
    > "${PKG_ROOT}/DEBIAN/md5sums"
chmod 0644 "${PKG_ROOT}/DEBIAN/control" "${PKG_ROOT}/DEBIAN/md5sums"

mkdir -p "${DIST_DIR}"
OUTPUT="${DIST_DIR}/${PKG_NAME}_${DEB_VERSION}_${ARCH}.deb"

log "Building ${OUTPUT##*/}"
fakeroot dpkg-deb --build -Zxz "${PKG_ROOT}" "${OUTPUT}" >/dev/null

log "Done: ${OUTPUT}"
log "Depends: ${DEPENDS}"
log "Install with: sudo apt install ./${OUTPUT#"${PROJECT_ROOT}"/}"
