# AGENTS.md

Guidance for AI agents and contributors working on ezvps. Read `SPEC.md`
first; it is the source of truth for scope.

## Project

`ezvps` is a single bash script (`ezvps`) that gives a TUI menu and CLI for
managing a Debian (12, 13) or Ubuntu LTS (22.04, 24.04, 26.04) VPS as root. `install.sh` installs it to
`/usr/local/bin/ezvps`. Same principles as easyl2tp.

## Rules that must never be broken

1. **Check before installing.** Detect existing commands/packages/services
   first; skip or ask.
2. **Backup before overwriting** any config or binary
   (`/var/backups/ezvps/<name>.<timestamp>`).
3. **Idempotent re-runs.** Running anything twice must not duplicate or
   break state.
4. **No hardcoded secrets.** Generate, prompt, or read from the environment.
   (The 3x-ui default credentials in SPEC 6.2 are the one owner-approved
   exception, always with a change-password warning.)
5. **No real data in the repo or its history:** no real server IPs, secrets,
   tokens, hostnames or usernames, in code, docs, tests, fixtures or commit
   messages. Use `192.0.2.x`, `198.51.100.x`, `203.0.113.x`, `example.com`,
   `testuser`, `<owner>`.
6. **ezl2tp is separate.** Never copy or rewrite the ezl2tp installer into
   this repo. The L2TP module launches an installed `ezl2tp`; when it is
   missing (Debian 13 only), it shows the pinned source and offers to
   install it: easyl2tp's own `install.sh` from the public
   `hesamhanari/easyl2tp` repo at a pinned commit, SHA-256- and
   `bash -n`-verified before it runs (`l2tp_fetch_installer`). `install.sh`
   must never modify an existing ezl2tp install.
7. **Never fail the menu.** Modules return 0 to the menu; show a clear
   message instead of crashing. A module added to the registry before it is
   built prints `<Label> is not implemented yet.` and returns
   (`module_not_implemented`); all twelve are built as of PR 12.
8. **Menu labels are clean:** just the item name, no description text.

## Layout

```
ezvps                    the panel script (bash; menu + L2TP launcher are builtins-only)
install.sh               installer
tests/lint.sh            bash -n + shellcheck + hygiene scan
tests/smoke-test.sh      automated smoke test (fake data, stubs, temp dirs)
tests/fresh-vps-test.md  manual fresh-VPS checklist
SPEC.md  README.md  AGENTS.md
```

## Code conventions

* `#!/usr/bin/env bash`, `set -uo pipefail` (no blanket `set -e`; handle
  errors explicitly so the menu survives).
* Must pass `shellcheck` clean. Quote everything; use `[[ ]]`; `local`
  variables; functions named `module_<key>` for modules.
* Menu and the L2TP launcher use bash builtins only (the L2TP install path
  uses `curl` + `sha256sum` for the pinned easyl2tp installer, like the
  other installer modules). Module code may use coreutils and
  the few external commands its SPEC section lists (3x-ui: `systemctl`,
  `sha256sum`, `curl`, optionally `ss`/`sqlite3`/`hostname`; Nginx:
  `systemctl`, `apt-get`, `apt-cache`, `nginx`, `gpg`, `curl` (key only),
  `dpkg-query`, optionally `ss`; Certificates: `nginx`, `systemctl`,
  `curl` and `sha256sum` (acme.sh download only), the installed `acme.sh`
  itself, optionally `openssl` (expiry dates), `crontab` (presence check and
  backup) and `ss`; Backpack, ctunnel and Lazyports: `uname`, `bash`, `sha256sum`,
  `curl` (installer and Lazyports binary download), `git`/`make`/`gcc` (ctunnel build), `apt-get` (offered packages) and optionally `systemctl`
  (Backpack's `backpack-*.service` units); SSH and Users: `useradd`, `usermod`,
  `userdel`, `passwd`, `chown`, `sshd` (`-t`/`-T`), `systemctl`, optionally `ss` and `apt-get`;
  no `sed`/`awk`/`grep`/`ssh-keygen`: passwd, group and sshd_config are parsed in bash; Firewall:
  only the one detected backend's own command (`ufw`, `firewall-cmd`, `nft` or `iptables`), plus
  `ss` and `sshd` when present, `date`/`mkdir`/`chmod` for the rule listing copy, and no
  `sed`/`awk`/`grep`: backend output is parsed in bash; Backup, Check For Updates, Uninstall:
  `cp`, `mv`, `rm`, `rmdir`, `mkdir`, `mktemp`, `date`, `chmod`, `stat`, `du`, `cmp`, `sha256sum`, `bash`
  (`-n` and `--version` checks), `git` (updates only), and for restoring nginx sites `nginx` and
  `systemctl`; no `sed`/`awk`/`grep`/`curl`). Shared
  helpers (`have_cmd`, `require_cmds`, `ask_yes_no`, `require_supported_os`,
  `port_in_use`, `backup_file`) are module-neutral; reuse them. Adding another
  one is a decision: check it exists (`command -v`) and degrade with a clear
  message; do not assume it.
* Downloads: `curl` is allowed only in `xui_fetch_installer` / `xui_probe`,
  in `ngx_fetch_key` (the nginx.org signing key), in `acme_fetch_script`
  (the pinned acme.sh script), in `lc_fetch_installer` (the pinned Backpack installer and
  the pinned Lazyports release binary and `SHA256SUMS`) and in
  `l2tp_fetch_installer` (the pinned easyl2tp installer); git may touch the network only in `lc_fetch_source` (the
  pinned ctunnel commit, https only) and in `upd_fetch_latest` (a shallow clone of `main` of the repository
  recorded in `install.state`, https/ssh only, with the user's own authentication when needed). Lint enforces both.
  Download to a temp file, show URL and hash, verify, ask, then run (Backpack, ctunnel
  and Lazyports show only the pinned tag/release/commit; their URLs and hashes are in
  README and SPEC 6.5-6.7, and a mismatch prints both hashes). Never
  pipe or process-substitute a download into a shell. Pin a tag/version plus
  a SHA-256 (the nginx.org key is pinned by fingerprint); never
  `master`/`main`. acme.sh is the script at a release tag with a SHA-256 (SPEC
  6.4), never `get.acme.sh`.
* Backpack, ctunnel, Lazyports are **lifecycle modules only** (Install, Status, Update,
  Uninstall, Run) on one shared flow (`lc_*`, per-tool table in `lc_load`). Tunnel setup,
  ports, tokens and every other setting stay in the tool's own interface: never rebuild
  them, never launch a tool after installing it (only Run, the user's own choice, starts
  it, with the per-tool `LC_RUN_ARGS` from `lc_load`; ctunnel gets `-h` only and never
  tunnel arguments), never ask for, store, print or log a
  tunnel token, setup link, password or key (config backups are byte-for-byte copies that
  ezvps does not read). Use only what upstream documents: no invented service name,
  version flag or update command; where upstream has none, say so and offer the
  documented reinstall (backup first). Upstream installer scripts are pinned (tag or full
  commit plus SHA-256), shown, confirmed and run with `</dev/null`. Lazyports is a prebuilt
  binary from the fork's release (tag plus one SHA-256 per architecture, also checked against
  the release `SHA256SUMS`; both must match, nothing is installed otherwise, no Go and no
  fallback to another source; existing binaries are backed up after the verification).
  Adding a tool means a new `lc_load` entry, not a new submenu. Install output stays short:
  a three-line plan (what, version, destination), one line per download, one success line;
  URLs, hashes and per-tool notes belong in README/SPEC, not on screen. Never shorten a
  warning or a failure reason (a hash mismatch still prints expected and got).
* SSH and Users (SPEC 6.8): never read `/etc/shadow`, never print, store or log a password,
  a password hash or a private key (a pasted private key is refused and discarded). A
  password is only ever asked for by the system's own `passwd` prompt. Delete user refuses
  root, UID 0, the current user, system accounts and users with running processes with no
  override prompt; a home directory is removed only with `userdel -r` after its own second
  confirmation. sshd changes: only Port, PermitRootLogin and PasswordAuthentication, backup
  first, `sshd -t` before any restart, and a rollback to the backup on any failure; verify
  with `sshd -T`/the listening port, never trust the file alone (drop-ins and socket
  activation can make a written line ineffective).
* Certificates: HTTP-01 through nginx, one domain, Let's Encrypt only. No
  wildcard, DNS API, DNS provider credentials, `stream` or certbot. A private
  key is never printed or read by ezvps; certificates live in `/etc/ssl/ezvps`
  (dir 700, key 600). Only an ezvps-made site file (valid markers) is ever
  rewritten for HTTPS or back; hand-written files are never edited.
* The site template (`ngx_render_site`) is shared by the HTTP and HTTPS forms;
  `Connection` comes from the `$connection_upgrade` map, never a hardcoded
  `"upgrade"`, and `ngx_ensure_upgrade_map` must run before any site that uses
  it is written. `nginx -t` before every reload, rollback on failure.
* nginx comes only from the nginx.org **stable** repository (never the Debian
  or Ubuntu package, never mainline) with the apt pin; do not weaken that
  (SPEC 6.3). The repository path follows the detected distro
  (`packages/debian`, `packages/ubuntu`) and the suite is the detected codename
  (`bookworm`, `trixie`, `jammy`, `noble`, `resolute`), never a per-distro constant.
* Supported systems are exactly the five `ID` + `VERSION_ID` + `VERSION_CODENAME`
  triples in SPEC 1.1 (Debian 12/13, Ubuntu 22.04/24.04/26.04); all three must
  agree. The allowlist block is duplicated verbatim in `ezvps` and `install.sh`
  and lint keeps the copies identical.
  Every module that needs a supported system calls `require_supported_os` (which
  runs `detect_os` and sets `OS_ID` / `OS_VERSION` / `OS_CODENAME`); never read
  `/etc/os-release` yourself and never add a version to the list without a
  tested module change. Where Debian and Ubuntu really differ, branch on
  `$OS_ID` with a comment saying why; where they behave the same keep one code
  path. L2TP (ezl2tp) is gated by `L2TP_SUPPORTED` (Debian 13 only) until the
  owner says otherwise; never claim L2TP works where ezl2tp does not.
* Firewall (SPEC 6.9): the backend is the first present of `ufw`, `firewalld`, `nftables`,
  `iptables` (fixed order, `FW_BACKENDS`); use only that backend's documented commands, always
  through `fw_run` (C locale, output captured), and never install a firewall tool. Never enable,
  disable, reset or flush a firewall, reload firewalld, change a default policy, zone, table or
  chain, or remove more than the one rule the user picked by ID (lint enforces the command list).
  Every change starts with `fw_change_preflight` (root, supported system, backend, and for
  `ufw`/`firewalld` an enabled firewall), validates port (1-65535, digits only) and protocol
  (`tcp`/`udp`), refuses a duplicate, asks once, saves a text copy of the listing, and re-reads the
  rules from the backend afterwards; removing a rule that allows SSH needs its own warning and
  second confirmation, and the rules are re-read to make sure the chosen rule is still the same.
  nftables/iptables changes are runtime only and say so; do not rewrite their saved configuration.
* Backup, Check For Updates and Uninstall (SPEC 6.10-6.12) manage ezvps itself and nothing else: never
  install, update, restart or remove nginx, 3x-ui, Backpack, ctunnel, Lazyports or ezl2tp, or touch their
  configs, users, SSH settings or firewall rules. A backup is `ezvps-backup.<UTC time>-NN` (mode 700) holding
  the script, `/var/lib/ezvps`, the ezvps-made nginx sites and `/etc/ssl/ezvps` (keys included, copied, never
  read or printed); ezvps never deletes a backup. Every item runs `ezb_preflight` first (root, supported
  system, commands, and a writable backup dir for anything that writes), asks for the exact word `YES` where
  the spec says so (`IFS= read`), backs up **before** it writes, and **verifies the result on the file system**
  (byte compare, modes, `bash -n`, `--version`), never on a copy's success alone. Update fetches only with
  `git` (with the user's own authentication when needed) from the repository `install.sh` recorded (`install.state`),
  never `curl`; a refused address is never echoed (it may hold a token). An install whose
  commit is not recorded and verified is **unknown**, never "up to date". Restore never overwrites a
  hand-written nginx site, runs `nginx -t` before any reload and rolls back on a failure. Uninstall removes
  only the script and the `*.state` files.
* Output goes through `info` / `warn` / `err`. Colour only on a TTY and
  honour `NO_COLOR`.
* Test-only switches are environment variables documented in `SPEC.md`
  section 7a (`EZVPS_ALLOW_NONROOT`, `EZVPS_XUI_DIR`, `EZVPS_ACME_HOME`,
  `EZVPS_CERT_DIR`, `EZVPS_TOOL_PREFIX`, `EZVPS_BACKPACK_CONF_DIR`, `EZVPS_PASSWD_FILE`,
  `EZVPS_SSHD_CONFIG`, `EZVPS_BIN_DIR`, `EZVPS_STATE_DIR`, ...). Do not add switches that weaken real behaviour.

## Adding a module

1. Write `module_<key>` and wire it in `run_module` (replace the
   `module_not_implemented` entry).
2. Follow the module contract in `SPEC.md` section 5.
3. Extend `tests/smoke-test.sh` with stubs/fakes: no network, no real
   system changes, fake data only (the 3x-ui section is the template: a fake
   panel CLI, stub `systemctl`/`curl`/`ss`, per-scenario temp dirs; the
   Certificates section adds a fake `acme.sh`). Remove the module from the
   not-yet-implemented loop. The test sandbox `PATH` holds only bash, a few
   coreutils and the stubs, so module code may not rely on other tools. When a
   test compares a file to a copy of itself it proves nothing: check that each
   new assertion fails when the behaviour it covers is broken.
4. Add a section to `tests/fresh-vps-test.md` and update the status table in
   `SPEC.md`.
5. One module per PR.

## Before every PR

```
bash tests/lint.sh
bash tests/smoke-test.sh
```

Both must pass. Work on a branch and open a PR; never push to `main`
directly.
