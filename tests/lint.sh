#!/usr/bin/env bash
# Lint every shell script in the repo and check repo hygiene.
#   bash tests/lint.sh
# Needs shellcheck (apt install shellcheck). Exits non-zero on any finding.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

fail=0
note() { printf '%s\n' "$*"; }
bad() {
    printf 'FAIL: %s\n' "$*" >&2
    fail=1
}

SCRIPTS=(ezvps install.sh tests/lint.sh tests/smoke-test.sh tests/tui-test.sh)

# 1. syntax + shellcheck
if ! command -v shellcheck >/dev/null 2>&1; then
    bad "shellcheck not found (install it: apt install shellcheck)"
else
    for f in "${SCRIPTS[@]}"; do
        if [[ ! -f "$f" ]]; then
            bad "missing script: $f"
            continue
        fi
        bash -n "$f" || bad "syntax error in $f"
        shellcheck -x -s bash "$f" || bad "shellcheck findings in $f"
    done
fi

# 2. hygiene: no real IPs, key material or tokens in tracked text files.
#    Allowed IPs: loopback, 0.0.0.0 and the RFC 5737 documentation ranges.
mapfile -t files < <(git ls-files --cached --others --exclude-standard 2>/dev/null)
if ((${#files[@]} == 0)); then
    mapfile -t files < <(find . -type f -not -path './.git/*' | sed 's|^\./||')
fi

ip_re='([0-9]{1,3}\.){3}[0-9]{1,3}'
allowed_ip_re='^(127\.0\.0\.1|0\.0\.0\.0|192\.0\.2\.[0-9]+|198\.51\.100\.[0-9]+|203\.0\.113\.[0-9]+)$'
secret_re='(-----BEGIN [A-Z ]*PRIVATE KEY-----|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16})'

for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    while read -r ip; do
        [[ -z "$ip" ]] && continue
        [[ "$ip" =~ $allowed_ip_re ]] || bad "$f: non-documentation IP address: $ip"
    done < <(grep -Eoh "$ip_re" "$f" 2>/dev/null | sort -u)
    if grep -Eq "$secret_re" "$f" 2>/dev/null; then
        bad "$f: looks like a secret or key material"
    fi
done

# 3. Download rules.
#    - ezvps may call curl only from the 3x-ui download/probe functions
#      (xui_fetch_installer, xui_probe), the Nginx signing-key download
#      (ngx_fetch_key), the pinned acme.sh download (acme_fetch_script), the
#      pinned Backpack installer and Lazyports release download (lc_fetch_installer)
#      and the pinned easyl2tp installer download (l2tp_fetch_installer); never
#      from L2TP or anywhere else.
#    - git may touch the network only in lc_fetch_source (the pinned ctunnel commit) and
#      upd_fetch_latest (main of the repository recorded in install.state, with the user's own
#      authentication when needed).
#    - Nothing is ever piped or process-substituted from the network into a shell.
#    - install.sh downloads only the ezvps script itself, only in fetch_ezvps,
#      to a file, verified (bash -n + version as text) before install, never piped
#      to a shell.
bad_curl="$(awk '
    /^[A-Za-z_0-9]+\(\)[[:space:]]*\{/ { fn=$1; sub(/\(.*/, "()", fn); depth=0 }
    {
        # Count braces on a copy with quoted spans and comments removed, so
        # braces inside strings/regexes cannot end a function early. Every
        # line is inspected, top-level code included (fn == "").
        line=$0
        gsub(/'"'"'[^'"'"']*'"'"'/, "", line); gsub(/"[^"]*"/, "", line)
        sub(/(^|[[:space:]])#.*/, "", line)
        if ($0 !~ /^[[:space:]]*#/ && $0 ~ /(^|[[:space:]($`])(curl|wget)[[:space:]]+-/) {
            if (fn != "xui_fetch_installer()" && fn != "xui_probe()" && fn != "ngx_fetch_key()" && fn != "acme_fetch_script()" && fn != "lc_fetch_installer()" && fn != "l2tp_fetch_installer()") print NR": "$0
        }
        if (fn != "") {
            o=gsub(/\{/, "&", line); c=gsub(/\}/, "&", line)
            depth += o - c
            if (depth <= 0) { fn=""; depth=0 }
        }
    }' ezvps)"
if [[ -n "$bad_curl" ]]; then
    bad "ezvps: curl/wget outside xui_fetch_installer/xui_probe/ngx_fetch_key/acme_fetch_script/lc_fetch_installer/l2tp_fetch_installer:"
    printf '%s\n' "$bad_curl" >&2
fi
bad_git="$(awk '
    /^[A-Za-z_0-9]+\(\)[[:space:]]*\{/ { fn=$1; sub(/\(.*/, "()", fn); depth=0 }
    {
        line=$0
        gsub(/'"'"'[^'"'"']*'"'"'/, "", line); gsub(/"[^"]*"/, "", line)
        sub(/(^|[[:space:]])#.*/, "", line)
        if ($0 !~ /^[[:space:]]*#/ && $0 ~ /[[:space:]](fetch|clone|pull|ls-remote|submodule)[[:space:]]/ && $0 ~ /"\$\{g\[@\]\}"|git[[:space:]]+-/) {
            if (fn != "lc_fetch_source()" && fn != "upd_fetch_latest()") print NR": "$0
        }
        if (fn != "") {
            o=gsub(/\{/, "&", line); c=gsub(/\}/, "&", line)
            depth += o - c
            if (depth <= 0) { fn=""; depth=0 }
        }
    }' ezvps)"
if [[ -n "$bad_git" ]]; then
    bad "ezvps: git network access outside lc_fetch_source/upd_fetch_latest:"
    printf '%s\n' "$bad_git" >&2
fi
for f in ezvps install.sh; do
    if grep -vE '^[[:space:]]*#' "$f" | grep -qE '(curl|wget)[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|da)?sh|(ba)?sh[[:space:]]+<\(|(source|\.)[[:space:]]+<\('; then
        bad "$f: pipes a download into a shell"
    fi
done
bad_inst_curl="$(awk '
    /^[A-Za-z_0-9]+\(\)[[:space:]]*\{/ { fn=$1; sub(/\(.*/, "()", fn); depth=0 }
    {
        line=$0
        gsub(/'"'"'[^'"'"']*'"'"'/, "", line); gsub(/"[^"]*"/, "", line)
        sub(/(^|[[:space:]])#.*/, "", line)
        # A presence check (command -v curl) and a package name (pkgs+=(curl))
        # are not downloads; strip them before testing for an invocation.
        # Derive check from raw $0 (comments stripped) so quoted curl/wget
        # calls (bash -c "curl ...", eval '\''curl ...'\'', "curl") are caught,
        # while keeping quote-stripped line exclusively for brace counting.
        check=$0; sub(/(^|[[:space:]])#.*/, "", check)
        gsub(/command -v (curl|wget)/, "", check)
        gsub(/pkgs\+=\((curl|wget)\)/, "", check)
        if (check ~ /(^|[[:space:]($`"'"'"';|&])(curl|wget)([[:space:];|&)"`"'"'"']|$)/) {
            if (fn != "fetch_ezvps()") print NR": "$0
        }
        if (fn != "") {
            o=gsub(/\{/, "&", line); c=gsub(/\}/, "&", line)
            depth += o - c
            if (depth <= 0) { fn=""; depth=0 }
        }
    }' install.sh)"
if [[ -n "$bad_inst_curl" ]]; then
    bad "install.sh: curl/wget outside fetch_ezvps:"
    printf '%s\n' "$bad_inst_curl" >&2
fi
# 3x-ui installer must be fetched from a pinned tag, never a moving branch.
if grep -nE 'raw\.githubusercontent\.com/[^"]*/(master|main|HEAD)/' ezvps | grep -vE '^[0-9]+:[[:space:]]*#' | grep -q .; then
    bad "ezvps: installer URL must use a pinned tag, not master/main"
fi
if ! grep -qE '^XUI_INSTALLER_SHA256="[0-9a-f]{64}"' ezvps || ! grep -qE '^XUI_PINNED_TAG="v[0-9]+\.[0-9]+\.[0-9]+"' ezvps; then
    bad "ezvps: XUI_PINNED_TAG / XUI_INSTALLER_SHA256 pin missing or malformed"
fi
# acme.sh is installed from its official project at a pinned release tag, checked
# against a pinned SHA-256 (the tag is part of the URL, never a branch).
# shellcheck disable=SC2016 # the literal ${...} text of the URL line in ezvps
if ! grep -qE '^ACME_PINNED_TAG="[0-9]+\.[0-9]+\.[0-9]+"$' ezvps ||
    ! grep -qE '^ACME_SCRIPT_SHA256="[0-9a-f]{64}"$' ezvps ||
    ! grep -qE '^ACME_UPSTREAM="acmesh-official/acme\.sh"$' ezvps ||
    ! grep -qF 'ACME_SCRIPT_URL="https://raw.githubusercontent.com/${ACME_UPSTREAM}/${ACME_PINNED_TAG}/acme.sh"' ezvps; then
    bad "ezvps: the acme.sh pin (ACME_UPSTREAM, ACME_PINNED_TAG, ACME_SCRIPT_URL, ACME_SCRIPT_SHA256) is missing or malformed"
fi
if grep -vE '^[[:space:]]*#' ezvps | grep -qE 'get\.acme\.sh'; then
    bad "ezvps: never use get.acme.sh (it is piped into a shell and not pinned)"
fi
# Certificates validate with HTTP-01 through nginx only: no DNS API mode, no
# provider credentials, no certbot.
if grep -vE '^[[:space:]]*#' ezvps | grep -qiE -- '--dns|dns_[a-z]+|CF_Token|api_?key|certbot'; then
    bad "ezvps: DNS validation, DNS provider credentials and certbot are out of scope for the Certificates module"
fi
# Backpack, ctunnel and Lazyports: every upstream is pinned (a release tag or a full
# commit, plus a SHA-256 for the installer script or, for Lazyports, the release binary
# of each architecture), and the URLs are built from the pin, never a branch.
if ! grep -qE '^LC_BACKPACK_REPO="AminMGMT/BackPack"$' ezvps ||
    ! grep -qE '^LC_BACKPACK_TAG="v[0-9]+\.[0-9]+\.[0-9]+"$' ezvps ||
    ! grep -qE '^LC_BACKPACK_SHA256="[0-9a-f]{64}"$' ezvps ||
    ! grep -qE '^LC_CTUNNEL_REPO="alienrobotarmy/ctunnel"$' ezvps ||
    ! grep -qE '^LC_CTUNNEL_COMMIT="[0-9a-f]{40}"$' ezvps ||
    ! grep -qE '^LC_LAZYPORTS_REPO="hesamhanari/LazyPorts"$' ezvps ||
    ! grep -qE '^LC_LAZYPORTS_TAG="v[0-9]+\.[0-9]+\.[0-9]+"$' ezvps ||
    ! grep -qE '^LC_LAZYPORTS_SHA256_AMD64="[0-9a-f]{64}"$' ezvps ||
    ! grep -qE '^LC_LAZYPORTS_SHA256_ARM64="[0-9a-f]{64}"$' ezvps; then
    bad "ezvps: the Backpack/ctunnel/Lazyports pins (repo, tag or commit, sha256 per architecture for Lazyports) are missing or malformed"
fi
# easyl2tp: the installer is pinned to a full commit plus a SHA-256, and the
# URL is built from the pin, never a branch.
if ! grep -qE '^L2TP_UPSTREAM="hesamhanari/easyl2tp"$' ezvps ||
    ! grep -qE '^L2TP_PINNED_COMMIT="[0-9a-f]{40}"$' ezvps ||
    ! grep -qE '^L2TP_INSTALLER_SHA256="[0-9a-f]{64}"$' ezvps; then
    bad "ezvps: the easyl2tp pin (L2TP_UPSTREAM, L2TP_PINNED_COMMIT, L2TP_INSTALLER_SHA256) is missing or malformed"
fi
# shellcheck disable=SC2016 # the literal ${...} text of the URL line in ezvps
if ! grep -qF 'L2TP_INSTALLER_URL="https://raw.githubusercontent.com/${L2TP_UPSTREAM}/${L2TP_PINNED_COMMIT}/install.sh"' ezvps; then
    bad "ezvps: the easyl2tp installer URL must be built from the pinned commit"
fi
# shellcheck disable=SC2016 # the literal ${...} text of the URL lines in ezvps
if ! grep -qF 'LC_URL="https://raw.githubusercontent.com/${LC_BACKPACK_REPO}/${LC_BACKPACK_TAG}/install.sh"' ezvps ||
    ! grep -qF 'LC_URL="https://github.com/${LC_LAZYPORTS_REPO}/releases/download/${LC_LAZYPORTS_TAG}"' ezvps ||
    ! grep -qF 'LC_GIT_COMMIT="$LC_CTUNNEL_COMMIT"' ezvps; then
    bad "ezvps: the Backpack installer URL and the Lazyports release URL must be built from the pinned tag, and ctunnel from its pinned commit"
fi
# The upstream installers run with no terminal input (Backpack's would open its menu).
# shellcheck disable=SC2016 # the literal ${tmp} text in ezvps
if ! grep -qF 'bash "${tmp}/install.sh" </dev/null' ezvps; then
    bad "ezvps: the upstream installer must run with </dev/null so it can not open the tool"
fi
# SSH and Users: password hashes live in /etc/shadow, which ezvps never reads; a password is only
# ever asked for by the system's own passwd prompt; downloads are not part of this module.
ssh_users_code="$(awk '/^(usr_|ssh_|module_ssh)[a-z_]*\(\) \{/ {on=1} on {print} /^}/ {on=0}' ezvps | grep -vE '^[[:space:]]*#')"
if grep -q 'shadow' <<<"$ssh_users_code"; then
    bad "ezvps: the SSH and Users module must never touch /etc/shadow (password hashes)"
fi
if grep -qE '(curl|wget)' <<<"$ssh_users_code"; then
    bad "ezvps: the SSH and Users module must not download anything"
fi
if grep -qE 'read[^|]*-s[^|]*(pass|pw)' <<<"$ssh_users_code"; then
    bad "ezvps: the SSH and Users module must not read a password itself (use the system's passwd prompt)"
fi
# Firewall: only the one detected backend's documented commands, and never a command that enables,
# disables, resets or flushes a firewall, reloads firewalld, changes a default policy or zone, or
# creates/deletes an nftables table or chain. Rules are parsed in bash (no sed/awk/grep), nothing is
# downloaded.
fw_code="$(awk '/^(fw_[a-z_]+|module_firewall)\(\) \{/ {on=1} on {print} /^}/ {on=0}' ezvps | grep -vE '^[[:space:]]*#')"
if [[ -z "$fw_code" ]]; then
    bad "ezvps: the Firewall module (fw_* functions) is missing"
fi
if grep -qE '(ufw|nft|iptables|firewall-cmd)[^"]* (enable|disable|reset|flush)|ufw --force (enable|disable|reset)|iptables[^"]* -[FXZP] |nft (add|create|delete) (table|chain)|--reload|--complete-reload|--panic|--runtime-to-permanent|--set-default-zone' <<<"$fw_code"; then
    bad "ezvps: the Firewall module must never enable, disable, reset or flush a firewall, reload firewalld, or change a default policy/zone/table/chain"
fi
if grep -qE '(^|[|;&( ])(sed|awk|grep|curl|wget)[ ]' <<<"$fw_code"; then
    bad "ezvps: the Firewall module must parse in bash and download nothing (no sed, awk, grep, curl, wget)"
fi
if grep -qE '^[[:space:]]*(ufw|nft|iptables|firewall-cmd)[[:space:]]+[^|)]' <<<"$fw_code"; then
    bad "ezvps: Firewall backend commands must go through fw_run (C locale, output captured)"
fi
if ! grep -qE '^FW_BACKENDS=\(ufw firewalld nftables iptables\)' ezvps; then
    bad "ezvps: the firewall detection order must be ufw, firewalld, nftables, iptables (SPEC 6.9)"
fi
# Backup, Check For Updates and Uninstall (ezvps itself): nothing is downloaded except through git
# from the repository recorded in install.state (with the user's own authentication when needed), nothing is removed recursively
# except this run's own discarded backup and the update's temp directory, Uninstall removes only the
# script and the *.state files and touches no other tool, and no private key is ever printed.
ezb_code="$(awk '/^(ezb_[a-z_]+|upd_[a-z_]+|module_uninstall)\(\) \{/ {on=1} on {print} /^}/ {on=0}' ezvps | grep -vE '^[[:space:]]*#')"
if [[ -z "$ezb_code" ]]; then
    bad "ezvps: the Backup / Check For Updates / Uninstall code (ezb_*, upd_*, module_uninstall) is missing"
fi
if grep -qE 'curl|wget|raw\.githubusercontent|get\.acme\.sh|http://' <<<"$ezb_code"; then
    bad "ezvps: Backup, Check For Updates and Uninstall must not download anything (git against the repository recorded in install.state only)"
fi
if [[ "$(grep -c 'rm -rf' <<<"$ezb_code")" != 2 ]]; then
    bad "ezvps: rm -rf is allowed only for a discarded incomplete backup and the update temp directory"
fi
un_code="$(awk '/^module_uninstall\(\) \{/ {on=1} on {print} /^}/ {on=0}' ezvps | grep -vE '^[[:space:]]*#|info |err |warn |kept=')"
if grep -qE 'rm -[a-z]*r|systemctl|apt-get|dpkg|userdel|usermod|nginx|x-ui' <<<"$un_code"; then
    bad "ezvps: Uninstall must remove only the ezvps script and its state files, never another tool, service, package or user"
fi
if grep -qE '(cat|printf|info|echo|err|warn)[^|]*privkey|<[^<]*privkey' <<<"$ezb_code"; then
    bad "ezvps: a private key must never be printed or read by Backup/Restore"
fi
if ! grep -qF 'git -c protocol.allow=never -c protocol.https.allow=always -c protocol.ssh.allow=always' ezvps; then
    bad "ezvps: the update fetch must allow https and ssh only"
fi
# Nginx must come from the nginx.org STABLE repository: the repo URL has no
# "mainline", the key URL is https, the pin is priority 900, and the key
# fingerprints are pinned (40 hex digits each).
if ! grep -qE '^NGX_ORG_REPO_DEBIAN="https://nginx\.org/packages/debian"$' ezvps ||
    ! grep -qE '^NGX_ORG_REPO_UBUNTU="https://nginx\.org/packages/ubuntu"$' ezvps ||
    grep -vE '^[[:space:]]*#' ezvps | grep -q 'https://nginx\.org/packages/mainline'; then
    bad "ezvps: the nginx.org repo URLs must be https://nginx.org/packages/debian and .../ubuntu (stable), never mainline"
fi
# Every nginx.org repository URL in the script must be one of those two constants.
if grep -vE '^[[:space:]]*#' ezvps | grep -oE 'https://nginx\.org/packages/[a-z/]*' | sort -u |
    grep -vxE 'https://nginx\.org/packages/(debian|ubuntu)'; then
    bad "ezvps: unexpected nginx.org repository URL (only packages/debian and packages/ubuntu are allowed)"
fi
# One shared OS check: the Debian-only function must not come back, the
# allowlist must be exactly the five supported id + version + codename triples,
# and the block must be byte-identical in ezvps and install.sh.
if grep -q 'require_debian13' ezvps; then
    bad "ezvps: require_debian13 is gone; use require_supported_os"
fi
os_block() { sed -n '/^# BEGIN ezvps-os-allowlist/,/^# END ezvps-os-allowlist/p' "$1"; }
if [[ -z "$(os_block ezvps)" ]] || [[ "$(os_block ezvps)" != "$(os_block install.sh)" ]]; then
    bad "ezvps and install.sh must carry the identical '# BEGIN/END ezvps-os-allowlist' block"
fi
want_allow='    "debian 12 bookworm"
    "debian 13 trixie"
    "ubuntu 22.04 jammy"
    "ubuntu 24.04 noble"
    "ubuntu 26.04 resolute"'
got_allow="$(os_block ezvps | sed -n '/^OS_ALLOWLIST=(/,/^)/p' | sed '1d;$d')"
if [[ "$got_allow" != "$want_allow" ]]; then
    bad "ezvps: OS_ALLOWLIST must list exactly Debian 12/13 and Ubuntu 22.04/24.04/26.04 (bookworm trixie jammy noble resolute)"
fi
if grep -vE '^[[:space:]]*#' ezvps install.sh | grep -qE 'ID_LIKE|(source|\.)[[:space:]]+[^ ]*os-release'; then
    bad "os-release must be parsed, never sourced, and ID_LIKE must be ignored"
fi
# The nginx.org suite is the detected codename, never a per-distro constant.
if grep -vE '^[[:space:]]*#' ezvps | grep -E 'nginx\.org/packages|NGX_CODENAME=' | grep -E '(bookworm|trixie|jammy|noble|resolute)'; then
    bad "ezvps: the nginx.org suite must come from the detected codename, not a hardcoded one"
fi
if ! grep -qE '^NGX_ORG_KEY_URL="https://nginx\.org/keys/nginx_signing\.key"$' ezvps; then
    bad "ezvps: NGX_ORG_KEY_URL missing or changed"
fi
if [[ "$(grep -cE '^    [0-9A-F]{40}$' ezvps)" -lt 1 ]]; then
    bad "ezvps: NGX_ORG_KEY_FPRS fingerprint pins missing or malformed"
fi
if ! grep -qF '"Pin-Priority: 900"' ezvps || ! grep -qF '"Pin: origin nginx.org"' ezvps; then
    bad "ezvps: the nginx.org apt pin (origin nginx.org, priority 900) is missing"
fi

if ((fail == 0)); then
    note "lint OK"
fi
exit "$fail"
