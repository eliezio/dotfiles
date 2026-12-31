#!/bin/bash
# Package and modernize-guard tests. Runs as root inside a throwaway Debian 13
# container, because it installs packages and rewrites the real /etc/apt:
#
#   mise run apt-policy-test
#
# Also runs the offline tests (tests/run.sh), which need GNU sed and apt-cache.
set -u
SRC=$(cd "$(dirname "$0")/.." && pwd)
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
WORK=$(mktemp -d); chmod 755 "$WORK"
pass=0 failed=0
check() {     # check <description> -- cmd...   (passes when cmd succeeds)
	local desc=$1; shift 2
	if out=$("$@" 2>&1); then pass=$((pass + 1)); echo "ok   $desc"
	else failed=$((failed + 1)); echo "FAIL $desc"; sed 's/^/     /' <<<"$out"; fi
}
installed() { [ "$(dpkg-query -W -f '${db:Status-Status}' apt-repo-policy 2>/dev/null)" = installed ]; }
dummy() {     # dummy <name> <postinst body>: build a throwaway package
	mkdir -p "$WORK/$1/DEBIAN"
	printf 'Package: %s\nVersion: 1\nArchitecture: all\nMaintainer: t <t@localhost>\nDescription: t\n' "$1" >"$WORK/$1/DEBIAN/control"
	printf '#!/bin/sh\n%s\n' "$2" >"$WORK/$1/DEBIAN/postinst"; chmod 755 "$WORK/$1/DEBIAN/postinst"
	dpkg-deb --root-owner-group -b "$WORK/$1" "$WORK/$1.deb" >/dev/null; echo "$WORK/$1.deb"
}

apt-get -qq update
bash "$SRC/tests/run.sh" || failed=$((failed + 1))

# --- wrong distribution: preinst refuses, and nothing gets installed --------------
cp --remove-destination /usr/lib/os-release /etc/os-release
sed -i 's/^ID=.*/ID=ubuntu/' /etc/os-release
check "preinst refuses a non-Debian ID" -- bash -c '! "$0/build.sh" "$1" >/dev/null || ! apt-get -qq install -y "$1"/*.deb' "$SRC" "$WORK"
check "...and leaves nothing installed" -- bash -c '! dpkg-query -W -f "\${db:Status-Status}" apt-repo-policy 2>/dev/null | grep -qx installed'
cp --remove-destination /usr/lib/os-release /etc/os-release; rm -f "$WORK"/*.deb

# --- migration from the pre-package install.sh ---------------------------------------
cp "$SRC"/sbin/apt-repo-audit "$SRC"/sbin/apt-repo-allow /usr/local/sbin/
cp "$SRC"/etc/apt/preferences.d/*.pref /etc/apt/preferences.d/
echo 'APT::Update::Post-Invoke-Success { "/usr/local/sbin/apt-repo-audit --hook || true"; };' >/etc/apt/apt.conf.d/99apt-repo-audit
check "install.sh installs non-interactively over the old unowned files" -- bash -c '"$0/install.sh" </dev/null' "$SRC"
check "...package is installed" -- installed
check "...old /usr/local/sbin copies are gone" -- bash -c '! ls /usr/local/sbin/apt-repo-* 2>/dev/null'
check "...tools are in /usr/sbin" -- test -x /usr/sbin/apt-repo-modernize
check "...hook file is the packaged one" -- grep -q DPkg::Post-Invoke /etc/apt/apt.conf.d/99apt-repo-audit
check "...allow-lists are installed but not owned by the package" -- bash -c 'test -f /etc/apt/preferences.d/50-docker.pref && ! dpkg -S /etc/apt/preferences.d/50-docker.pref'

# --- modernize: safe conversion, triggered by a vendor package's postinst -----------
# The Debian entry's key is found because its index was fetched above; acme names its own.
rm /etc/apt/sources.list.d/debian.sources
printf 'deb http://deb.debian.org/debian trixie main\n' >/etc/apt/sources.list
touch /etc/apt/keyrings/acme.asc
deb=$(dummy vendor 'echo "deb [signed-by=/etc/apt/keyrings/acme.asc] https://apt.acme.example/debian stable main" >/etc/apt/sources.list.d/acme.list')
check "a dpkg run via apt succeeds" -- apt-get -qq install -y "$deb"
check "...DPkg::Post-Invoke converted the .list the vendor dropped" -- test -f /etc/apt/sources.list.d/acme.sources -a -f /etc/apt/sources.list.d/acme.list.bak -a ! -e /etc/apt/sources.list.d/acme.list
check "...and sources.list, with Debian's key filled in" -- grep -q '^Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg' /etc/apt/sources.list.d/debian.sources
check "...the result passes the audit" -- apt-repo-audit
check "apt still reads the sources" -- apt-cache policy bash

# --- modernize guard: unsafe entries block the conversion, nothing changes ----------
echo 'deb https://nosig.example/debian stable main' >/etc/apt/sources.list.d/nosig.list
check "an entry with no findable key is not converted" -- bash -c 'out=$(apt-repo-modernize 2>&1); grep -q "would fail the audit" <<<"$out" && grep -q "empty Signed-By" <<<"$out"'
check "...and the .list stays as it was" -- test -f /etc/apt/sources.list.d/nosig.list -a ! -e /etc/apt/sources.list.d/nosig.sources
rm /etc/apt/sources.list.d/nosig.list
echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/acme.asc] https://arch.example/debian stable main' >/etc/apt/sources.list.d/arch.list
check "an entry with an option modernize would drop is not converted" -- bash -c 'apt-repo-modernize 2>&1 | grep -q "arch.list: arch=amd64"'
check "...and the .list stays as it was" -- test -f /etc/apt/sources.list.d/arch.list -a ! -e /etc/apt/sources.list.d/arch.sources
rm /etc/apt/sources.list.d/arch.list /etc/apt/sources.list.d/acme.sources   # acme has no allow-list: the audit would warn
check "--hook is silent with nothing to convert and a clean audit" -- bash -c 'test -z "$(apt-repo-modernize --hook 2>&1)"'

# --- upgrade where the package and the admin both changed a conffile -----------------
# (dpkg only asks when both did; an edit the package leaves alone is simply kept.)
cp -r "$SRC" "$WORK/src2"; echo '# v2' >>"$WORK/src2/etc/apt/preferences.d/zz-default-deny.pref"
echo '# local edit' >>/etc/apt/preferences.d/zz-default-deny.pref
v1=$(dpkg-query -W -f '${Version}' apt-repo-policy); sleep 1
check "upgrade is non-interactive despite an edited conffile" -- bash -c '"$0/install.sh" </dev/null' "$WORK/src2"
check "...version went up" -- dpkg --compare-versions "$(dpkg-query -W -f '${Version}' apt-repo-policy)" gt "$v1"
check "...package version wins, edit kept as .dpkg-old" -- bash -c 'grep -q "# v2" /etc/apt/preferences.d/zz-default-deny.pref && grep -q "local edit" /etc/apt/preferences.d/zz-default-deny.pref.dpkg-old'
rm /etc/apt/preferences.d/zz-default-deny.pref.dpkg-old

# --- removal stays fail-closed; purge cleans up --------------------------------------
check "remove succeeds" -- apt-get -qq remove -y apt-repo-policy
check "...deny pin stays (fail-closed)" -- test -f /etc/apt/preferences.d/zz-default-deny.pref
check "...hooks are inert, apt still works" -- apt-get -qq install -y --reinstall "$deb"
check "purge removes the pins" -- bash -c 'apt-get -qq purge -y apt-repo-policy && test ! -e /etc/apt/preferences.d/zz-default-deny.pref -a ! -e /etc/apt/apt.conf.d/99apt-repo-audit'

echo "container: $pass passed, $failed failed"; [ $failed -eq 0 ]
