#!/bin/bash
# Build and install the apt-repo-policy package, then this machine's allow-lists
# (needs root). Idempotent. Tests are not run here: see tests/container.sh.
# Policy violations only warn (postinst), so they never fail `chezmoi apply`.
set -euo pipefail
cd "$(dirname "$0")"

# Before the package existed, this script copied the tools to /usr/local/sbin.
rm -f /usr/local/sbin/apt-repo-audit /usr/local/sbin/apt-repo-allow

# Allow-lists first, so the audit in postinst sees them.
install -m 644 etc/apt/preferences.d/50-*.pref /etc/apt/preferences.d/

out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
chmod 755 "$out"   # apt reads local .debs as _apt
deb=$(./build.sh "$out")
# --force-confnew: the conffiles are the policy itself. When the package changes
# one that was also edited locally, the package wins and the edit is kept as
# *.dpkg-old, instead of a prompt that would fail a non-interactive run. The
# same goes for the unowned copies the old install.sh wrote.
DEBIAN_FRONTEND=noninteractive apt-get -qq install --yes \
	-o Dpkg::Options::=--force-confnew "$deb"
