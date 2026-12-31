# apt-repo-policy

Keeps third-party APT repositories on this Debian machine on a short leash. The
policy holds for repositories you add later, not just the ones present today.

## The policy

Every repository that isn't Debian's must:

1. **Be a DEB822 `.sources` file** in `/etc/apt/sources.list.d/`. No one-line
   `.list` files, and no third-party lines in `/etc/apt/sources.list`.
2. **Name its own key** with `Signed-By:`, stored under `/etc/apt/keyrings/` or
   `/usr/share/keyrings/`, or inline. An empty `Signed-By:` and `Trusted: yes`
   are both errors. No key may sit in `/etc/apt/trusted.gpg` or
   `/etc/apt/trusted.gpg.d/`, because APT trusts keys there for *every*
   repository. The only keys allowed there are `debian-archive-*`.
3. **List its `Components:`**. A flat repository can't be scoped to one component.
4. **Supply only allow-listed packages.** `zz-default-deny.pref` gives every
   non-Debian origin priority -1. A repository supplies nothing until
   `apt-repo-allow` names the packages it may provide. This makes the policy
   fail closed: if you add a repository and forget the rest, nothing gets
   installed from it.
5. **Not compete with Debian.** A name Debian also ships is refused, because
   dpkg knows packages by name alone: at equal priority APT installs whichever
   version is higher, silently swapping one for the other. When the repository's
   package is different software that happens to share Debian's name, use
   `apt-repo-allow --replace-debian`. It allows the name and pins Debian's copy
   to -1, so only the repository supplies it.

`apt-repo-audit` checks points 1 to 5, plus the pin files themselves. For
point 5 it reads apt's effective priorities (`apt-cache policy`), not the pin
files: a Debian copy pinned below 0 counts as replaced, however it was pinned. It runs
after every successful `apt update` through `APT::Update::Post-Invoke-Success`,
and after every dpkg run that apt drives, through `DPkg::Post-Invoke`. It only
warns, so it never blocks unattended-upgrades.

### Legacy sources are converted when safe

Before each of those dpkg-run audits, and when the package is installed,
`apt-repo-modernize` converts one-line entries in `sources.list` and `*.list` with
`apt modernize-sources`, keeping the originals as `*.bak`. That command is
not safe on its own. When it cannot find a key, it writes an empty
`Signed-By:` and still succeeds. It also silently drops bracket options other
than `signed-by` and `trusted`, such as `arch=`. So `apt-repo-modernize`
dry-runs the conversion on a copy of `/etc/apt` and audits the copy. It
converts for real only if that audit passes and no option would be dropped.
Otherwise it changes nothing and prints the reason. `modernize-sources` converts
every file at once, so one bad entry blocks the rest. Fix it by hand, or run
`apt-repo-modernize` again.

## Files

Everything except the allow-lists ships in the `apt-repo-policy` package
(Debian 13+, `Depends: apt (>= 3.0)`).

| Path | Installed to | Role |
|---|---|---|
| `etc/apt/preferences.d/00-debian.pref` | `/etc/apt/preferences.d/` (conffile) | Debian origin at 500 |
| `etc/apt/preferences.d/zz-default-deny.pref` | `/etc/apt/preferences.d/` (conffile) | every other origin at -1 |
| `etc/apt/apt.conf.d/99apt-repo-audit` | `/etc/apt/apt.conf.d/` (conffile) | the two apt hooks |
| `sbin/apt-repo-audit` | `/usr/sbin/` | policy checker |
| `sbin/apt-repo-allow` | `/usr/sbin/` | writes `50-<name>.pref` allow-lists |
| `sbin/apt-repo-modernize` | `/usr/sbin/` | guarded `apt modernize-sources` |
| `pkg/DEBIAN/` | — | control file and maintainer scripts; `preinst` refuses any `ID` but `debian` |
| `etc/apt/preferences.d/50-*.pref` | `/etc/apt/preferences.d/`, by `install.sh`, not packaged | per-repo allow-lists, inert when the repo is absent |
| `build.sh` | — | builds `apt-repo-policy_0.<UTC timestamp>_all.deb` with `dpkg-deb` |
| `install.sh` | — | allow-lists, then build and `apt-get install` |
| `tests/run.sh` | — | fixture-tree tests for audit and allow |
| `tests/container.sh` | — | package, hook and modernize tests, run in a Debian 13 container |

The file names matter. Among the catch-all `Package: *` records, the **first
match wins**, and APT reads `preferences.d` in alphabetical order. So
`00-debian` must sort before `zz-default-deny`. The per-package records in
`50-*.pref` override both, whatever their position.

## Adding a repository

The vendor's instructions usually say `curl | gpg --dearmor > /etc/apt/trusted.gpg.d/...`
plus a `.list` line. Do this instead:

```sh
# 1. key: dedicated file; check its fingerprint against the vendor's docs
curl -fsSL https://apt.example.com/key.asc | sudo tee /etc/apt/keyrings/example.asc >/dev/null
gpg --show-keys /etc/apt/keyrings/example.asc

# 2. source: DEB822, scoped
sudo tee /etc/apt/sources.list.d/example.sources <<'EOF'
X-Repolib-Name: Example
Enabled: yes
Types: deb
URIs: https://apt.example.com/debian
Suites: stable
Components: main
Architectures: amd64
Signed-By: /etc/apt/keyrings/example.asc
EOF

# 3. fetch the index; the audit warns that the host has no allow-list yet
sudo apt update

# 4. see what the repository offers, then allow only what you need
apt-repo-allow --list apt.example.com
sudo apt-repo-allow example apt.example.com example-tool example-tool-cli

sudo apt install example-tool
```

If `--list` marks a package `COLLIDES with Debian` and the repository's package
is different software with the same name (pkgs.superlogical.com's `rex` is a
multiplexer; Debian's `rex` is a Perl deployment tool), replace Debian's:

```sh
sudo apt-repo-allow --replace-debian rex pkgs.superlogical.com rex
```

You can't have both installed. If you need Debian's package, leave the
repository's blocked.

The host is the hostname in `URIs:`, which is what APT's `origin` pin matches.
Two repositories on the same host, such as Claude Code and Claude Desktop on
`downloads.claude.ai`, share one allow-list.

## Troubleshooting

- **"has no installation candidate"**, or an upgrade fails on a missing
  dependency: the vendor added a package. Check `apt-repo-allow --list <host>`,
  then rerun `apt-repo-allow` with the full list. The command replaces the
  file, so include the existing names too.
- **Checking a package's priority:** `apt-cache policy <pkg>`. The number next
  to each version is that version's real priority. The indented number under it
  is the repository's priority, which stays at -1 for third-party repos even
  when the package is allowed.
- **A package installer recreated a `.list` file or a key in `trusted.gpg.d`:**
  the audit reports it on the next `apt update`. Delete it, since the `.sources`
  file already covers it.
  `claude-desktop` and `brave-keyring` both detect an existing `.sources` file
  and leave it alone. Set `CLAUDE_DESKTOP_ADD_REPO=false` in
  `/etc/default/claude-desktop` to make that certain.

## Install / test

```sh
mise run apt-policy-test   # from the repo root: both test suites in a throwaway debian:13 container
sudo ./install.sh          # allow-lists, then build and install the package (it audits)
```

The tests need GNU `sed` and `apt-cache`, so they don't run on macOS directly.

`apt remove apt-repo-policy` keeps the two catch-all pins, so a removed policy
still denies third-party packages and the system stays fail-closed. The hooks
do nothing once the tools are gone. `apt purge` deletes the pins. When an
upgrade changes a conffile you also edited, the package's version wins and
yours is saved as `*.dpkg-old` (`install.sh` passes `--force-confnew`).

## chezmoi

This directory lives in the dotfiles source under `scripts/`, which
`.chezmoiignore` keeps out of `$HOME`. `run_onchange_after_20_apt_repo_policy.sh.tmpl`
runs `install.sh` with `sudo` whenever a file here changes (outside `tests/`), on
Debian proper only. It also deletes the `/usr/local/sbin` copies that the
pre-package `install.sh` left. It must not run on Ubuntu: its archive has `o=Ubuntu`, so
`zz-default-deny.pref` would pin the whole distribution to -1.

`apt-repo-allow` writes to `/etc`, so after using it copy the result back:

```sh
cp /etc/apt/preferences.d/50-<name>.pref scripts/apt-repo-policy/etc/apt/preferences.d/
```

The run script hashes the directory by glob, so new files re-trigger it with no
edit. Deleting an allow-list here does not delete it from `/etc`.
