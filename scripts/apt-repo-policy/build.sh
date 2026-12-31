#!/bin/bash
# Build apt-repo-policy_<version>_all.deb into <outdir> and print its path.
# The version is the build time: chezmoi decides when to rebuild, and dpkg only
# needs each build to sort after the last. Allow-lists (50-*.pref) are not
# packaged: they are this machine's data, and apt-repo-allow rewrites them.
set -euo pipefail
out=${1:?usage: build.sh <outdir>}
cd "$(dirname "$0")"
version=0.$(date -u +%Y%m%d%H%M%S)
root=$(mktemp -d); trap 'rm -rf "$root"' EXIT

install -d "$root"/DEBIAN "$root"/usr/sbin "$root"/etc/apt/preferences.d "$root"/etc/apt/apt.conf.d
install -m 755 sbin/apt-repo-audit sbin/apt-repo-allow sbin/apt-repo-modernize "$root"/usr/sbin/
install -m 644 etc/apt/preferences.d/00-debian.pref etc/apt/preferences.d/zz-default-deny.pref "$root"/etc/apt/preferences.d/
install -m 644 etc/apt/apt.conf.d/99apt-repo-audit "$root"/etc/apt/apt.conf.d/
install -m 755 pkg/DEBIAN/preinst pkg/DEBIAN/postinst "$root"/DEBIAN/
install -m 644 pkg/DEBIAN/conffiles "$root"/DEBIAN/
sed "s/@VERSION@/$version/" pkg/DEBIAN/control >"$root"/DEBIAN/control

deb=$out/apt-repo-policy_${version}_all.deb
dpkg-deb --root-owner-group --build "$root" "$deb" >/dev/null
echo "$deb"
