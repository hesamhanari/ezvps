# ezvps

A bash TUI/CLI VPS manager for the **Debian and Ubuntu LTS families**, run as
**root**. One script, no extra dependencies.

![ezvps main menu](docs/screenshot.png)

> **Status: v0.0.1 in development — all twelve menu items work.** Full detail
> is in [SPEC.md](SPEC.md).

## Install

One line, as root:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/hesamhanari/ezvps/main/install.sh)
```

The installer downloads the `ezvps` script from this repo, verifies it
(`bash -n` plus the version string, read as text — the download is never
executed or piped into a shell) and installs it to `/usr/local/bin/ezvps`.
On a first install it also installs the programs ezvps needs (`git`, `curl`,
`diffutils`) without asking; ones already present are skipped.

Or from a clone:

```bash
git clone https://github.com/hesamhanari/ezvps.git ezvps
cd ezvps
sudo bash install.sh
```

Either way, `install.sh` refuses any system that is not in the supported list
below. It is safe to re-run: an identical install is left alone, a changed one
is backed up to `/var/backups/ezvps/` before being replaced. An existing
ezl2tp install is never touched. It also records what it installed (version,
commit, the repository it came from, a checksum) in
`/var/lib/ezvps/install.state`, so Check For Updates can tell whether you are
current.

## Supported systems

| System | Version | Codename |
|--------|---------|----------|
| Debian | 12 | `bookworm` |
| Debian | 13 | `trixie` |
| Ubuntu | 22.04 LTS | `jammy` |
| Ubuntu | 24.04 LTS | `noble` |
| Ubuntu | 26.04 LTS | `resolute` |

Anything else is rejected with one message listing the supported systems, and
nothing is changed. The system is detected from `/etc/os-release` (`ID`,
`VERSION_ID`, `VERSION_CODENAME`; parsed, never sourced) against an exact
allowlist, and **all three values must agree**. `ID_LIKE` is ignored, so
derivatives such as Linux Mint are rejected.

### Per module

| Module | Debian 12 | Debian 13 | Ubuntu 22.04 | Ubuntu 24.04 | Ubuntu 26.04 |
|--------|-----------|-----------|--------------|--------------|--------------|
| 3x-ui | yes | yes | yes | yes | yes |
| Nginx (nginx.org stable 1.30+) | yes | yes | yes | yes | yes |
| Certificates (acme.sh) | yes | yes | yes | yes | yes |
| Backpack, ctunnel, Lazyports (x86_64 and aarch64 only) | yes | yes | yes | yes | yes |
| SSH and Users | yes | yes | yes | yes | yes |
| Firewall (ufw, firewalld, nftables or iptables, whichever is present) | yes | yes | yes | yes | yes |
| Backup, Check For Updates, Uninstall (ezvps itself) | yes | yes | yes | yes | yes |
| L2TP | see below | yes | see below | see below | see below |

**L2TP is gated separately.** It launches the separate ezl2tp product, which
is currently **Debian 13 only**. On every other supported system the L2TP item
prints a clear message, installs and launches nothing, and returns to the
menu.

## Modules

| # | Module | What it does |
|---|--------|--------------|
| 1 | L2TP | Launches [ezl2tp](https://github.com/hesamhanari/easyl2tp); if it is missing, shows the pinned source and offers to install it (pinned commit, SHA-256 verified). Debian 13 only. |
| 2 | 3x-ui | Installs and manages the [3x-ui](https://github.com/MHSanaei/3x-ui) panel from its pinned official installer: status, restart, panel info, change password. **A default install uses `admin` / `Admin123` on plain HTTP — change the password right after.** |
| 3 | Backpack | Lifecycle for [Backpack](https://github.com/AminMGMT/BackPack): install, status, update, uninstall, run. Tunnels stay in Backpack's own interface. |
| 4 | ctunnel | Lifecycle for [ctunnel](https://github.com/alienrobotarmy/ctunnel): install (built from a pinned commit), status, update, uninstall, run (`ctunnel -h` only). |
| 5 | Nginx | Installs nginx **only from nginx.org stable** (never the distro package, never mainline); list/add/remove sites in `conf.d`, one file per domain. |
| 6 | Certificates | Free Let's Encrypt certificates via [acme.sh](https://github.com/acmesh-official/acme.sh), HTTP-01 through nginx; can switch an ezvps site to HTTPS. |
| 7 | Lazyports | Lifecycle for [Lazyports](https://github.com/hesamhanari/LazyPorts): prebuilt binary from the fork (no Go needed), status, update, uninstall, run. |
| 8 | SSH and Users | List/add/delete users, sudo, SSH port / PermitRootLogin / PasswordAuthentication, add SSH keys. Warns before anything that can lock you out. |
| 9 | Firewall | Uses the firewall already on the server (never installs one): status, list rules, allow port, remove rule — with a second confirmation for rules that keep SSH reachable. |
| 10 | Backup | Create/list/restore backups of ezvps itself: the script, its state, ezvps-made nginx sites and the certificate store. |
| 11 | Check For Updates | Checks and updates ezvps from the repository recorded at install time; offers the update on the spot when one is available. |
| 12 | Uninstall | Removes only `/usr/local/bin/ezvps` and its state files. Backups are never deleted. |

Every download is pinned and verified before use, and nothing is ever piped
into a shell. Configs are backed up to `/var/backups/ezvps/` (root-only)
before being overwritten. Details, pins and limits: [SPEC.md](SPEC.md).

## Use

```bash
sudo ezvps            # interactive menu
sudo ezvps l2tp       # jump straight to a module
ezvps --version
ezvps --help
```

On an interactive terminal: `Up`/`Down` (or `j`/`k`) move, `Enter` selects,
digits jump straight to an item, `q` or `Esc` goes back. Each service module
carries a status dot — green installed and running, yellow installed, red not
installed. Menus fit narrow terminals (a phone SSH client in portrait) and
short ones. The banner animates at startup and wipes on exit
(`EZVPS_NO_ANIM=1` turns both off); `install.sh` starts ezvps automatically
on an interactive terminal (`EZVPS_NO_AUTORUN=1` opts out). On a non-TTY the
same menus fall back to a numbered list with a `Select:` prompt.

## Principles

Check before installing. Back up before overwriting. Idempotent re-runs. No
hardcoded secrets. No real IPs, secrets or usernames in this repo (tests use
fake data only).

## Development

```bash
bash tests/lint.sh          # bash -n + shellcheck + hygiene scan
bash tests/smoke-test.sh    # all modules against fakes
bash tests/tui-test.sh      # PTY menu tests
```

`tests/fresh-vps-test.md` is the manual checklist for a throwaway VPS.
Contributor and agent rules are in [AGENTS.md](AGENTS.md).
