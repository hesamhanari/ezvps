#!/usr/bin/env bash
# PTY tests for the interactive TUI (tui_select + banner). The smoke test
# only exercises the non-TTY fallback (piped stdin), so arrow keys, number
# jumps and the rendered banner need a real terminal. Needs python3; skips
# cleanly when python3 is not available.
#
# Usage: bash tests/tui-test.sh
set -u
cd "$(dirname "$0")/.." || exit 1

if ! command -v python3 >/dev/null 2>&1; then
    echo "SKIP: python3 not found; tui-test needs it for the PTY harness."
    exit 0
fi

python3 - <<'PYEOF'
import os, pty, re, select, signal, struct, sys, termios, time, fcntl

EZVPS = os.path.abspath("ezvps")
passed = failed = 0

def check(name, cond):
    global passed, failed
    if cond:
        passed += 1
        print(f"ok   - {name}")
    else:
        failed += 1
        print(f"FAIL - {name}")

def strip_ansi(b):
    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", b.decode("utf-8", "replace"))

LAST_ENV = b""

def run(rows, keys, wait=0.45, cols=80, first_wait=1.5, env=None, script=None, args=None, burst=False, exec_direct=False):
    """Run ezvps (or `script`) in a PTY of `rows`x`cols`, send `keys`, return output."""
    global LAST_ENV
    LAST_ENV = b""
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    pid = os.fork()
    if pid == 0:
        os.setsid()
        os.dup2(slave, 0); os.dup2(slave, 1); os.dup2(slave, 2)
        os.close(master); os.close(slave)
        os.environ["TERM"] = "xterm-256color"
        os.environ["LANG"] = "C.UTF-8"
        # The TUI tests must also pass for a non-root user on any distro.
        os.environ["EZVPS_ALLOW_NONROOT"] = "1"
        os.environ["EZVPS_SKIP_OS_CHECK"] = "1"
        if env:
            os.environ.update(env)
        target = script or EZVPS
        if exec_direct:
            os.execvp(target, [target] + (args or []))
        os.execv("/bin/bash", ["bash", target] + (args or []))
    os.close(slave)
    def read_all(timeout):
        out = b""
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([master], [], [], 0.2)
            if r:
                try:
                    data = os.read(master, 65536)
                except OSError:
                    break
                if not data:
                    break
                out += data
        return out
    out = read_all(first_wait)
    if burst:
        for k in keys:
            os.write(master, k)
            time.sleep(wait)
        out += read_all(0.8)
    else:
        for k in keys:
            os.write(master, k)
            time.sleep(wait)
            out += read_all(0.8)
    try:
        try:
            LAST_ENV = open(f"/proc/{pid}/environ", "rb").read()
        except OSError:
            pass
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
    except (ProcessLookupError, ChildProcessError):
        pass
    os.close(master)
    return out

# 1. Banner glyphs render, no literal '?' in the banner/menu area.
out = run(40, [])
txt = strip_ansi(out)
banner = txt.split("Main menu")[0]
check("banner has block art, no literal '?'", "\u2588" in txt and "?" not in banner)
check("rule is a horizontal line, not '?'", "\u2500" in txt)
check("hint shows arrows and Enter glyph", "\u2191/\u2193" in txt and "\u23ce" in txt)
check("prompt bullet and selection marker render", "\u203a" in txt and "\u25b8" in txt)

# 2. Down + Enter selects item 2 (3x-ui submenu opens).
out = run(40, [b"\x1b[B", b"\r"])
check("Down+Enter opens 3x-ui submenu", "Xray proxy panel" in strip_ansi(out))

# 3. '9' jumps straight to Firewall (auto-submit, no Enter needed).
out = run(40, [b"9"])
check("'9' jumps to Firewall", "backend:" in strip_ansi(out))

# 4. '13' on the 12-item menu: the '3' is ignored, Enter confirms choice 1.
out = run(40, [b"1", b"3", b"\r"])
clean = strip_ansi(out)
check("'13' never submits as invalid", "Invalid choice: 13" not in clean)
check("'13' selects item 1 instead", "L2TP" in clean)

# 5. '0' in a submenu backs out at once, no Enter needed.
out = run(40, [b"2", b"0"])
clean = strip_ansi(out)
check("'0' in a submenu: no invalid choice", "Invalid choice" not in clean)
check("'0' in a submenu: module returns at once (pause reached, no Enter sent)",
      "Press Enter to return to the menu" in clean)

# 6. '0' at the main menu exits at once, no Enter needed.
out = run(40, [b"0"], first_wait=3.0)
check("'0' at the main menu exits at once",
      b"\x1b[?25h" in out and "ezvps closed" in strip_ansi(out))

# 7. Up wraps to Exit; Enter exits cleanly. (?25h alone proves nothing:
# it is printed on every exit path, so require the closing line too.)
out = run(40, [b"\x1b[A", b"\r"])
check("Up wraps to Exit and exits",
      b"\x1b[?25h" in out and "ezvps closed" in strip_ansi(out))

# 8. q backs out of a submenu.
out = run(40, [b"2", b"q"])
check("q backs out of a submenu", "Press Enter to return to the menu" in strip_ansi(out))

# 8b. F5 / Ctrl+Up sequences are drained whole: their digits must not
# auto-submit a menu item. Enter afterwards still picks item 1 (L2TP).
out = run(40, [b"\x1b[15~", b"\x1b[1;5A", b"\r"])
clean = strip_ansi(out)
check("F5/Ctrl+Up do not submit a menu item",
      "Install Nginx" not in clean
      and ("only for now" in clean or "easyl2tp is not installed" in clean))

# 8c. Alt+key is ignored (not treated as bare ESC = exit).
out = run(40, [b"\x1bx", b"\x1b[B", b"\r"])
check("Alt+key is ignored, menu still works", "Xray proxy panel" in strip_ansi(out))

# 8d. Under a C locale the banner still renders as block art (the script
# re-execs once with a UTF-8 locale instead of printing literal \u text).
out = run(40, [], env={"LANG": "C", "LC_ALL": "C"})
txt = strip_ansi(out)
check("C locale: banner art renders, no literal \\u text",
      "\u2588" in txt and "\\u2588" not in txt)

# 8e. Under en_US.UTF-8, fast bursts (Down+Enter and Down+Down+Enter with
# <50ms spacing) are not swallowed by LC_COLLATE regex ranges.
en_env = {"LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "EZVPS_NO_ANIM": "1"}
out = run(40, [b"\x1b[B", b"\r"], wait=0.02, burst=True, env=en_env)
check("en_US.UTF-8 burst (<50ms): Down+Enter opens 3x-ui submenu",
      "Xray proxy panel" in strip_ansi(out))
out = run(40, [b"\x1b[B", b"\x1b[B", b"\r"], wait=0.02, burst=True, env=en_env)
check("en_US.UTF-8 burst (<50ms): Down+Down+Enter opens Backpack submenu",
      "tool lifecycle" in strip_ansi(out))

# 8f. ESC ESC [ (Alt+F-key / rapid ESC+F5) drains the CSI sequence whole so
# no parameter digit leaks into the number-jump buffer.
out = run(40, [b"\x1b[B", b"\x1b\x1b[15~", b"\r"], env={"EZVPS_NO_ANIM": "1"})
check("ESC ESC [ 1 5 ~ followed by Enter does not jump to item 1",
      "Xray proxy panel" in strip_ansi(out))
out = run(40, [b"\x1b\x1b[5~", b"\r"], env={"EZVPS_NO_ANIM": "1"})
clean = strip_ansi(out)
check("ESC ESC [ 5 ~ followed by Enter does not jump to item 5",
      "Install Nginx" not in clean
      and ("only for now" in clean or "easyl2tp is not installed" in clean))
out = run(40, [b"2", b"\x1b\x1b[15~", b"0"], env={"EZVPS_NO_ANIM": "1"})
clean = strip_ansi(out)
check("ESC ESC [ 1 5 ~ in 6-item submenu does not auto-submit item 1",
      "Press Enter to continue" not in clean
      and "Press Enter to return to the menu" in clean)

# 8g. C-locale re-exec gating: NO_COLOR=1 / TERM=dumb / --version / --help
# skip re-exec on a TTY; symlink/PATH invocation with args still re-execs
# and preserves arguments.
import tempfile, shutil
out = run(40, [], env={"LANG": "C", "LC_ALL": "C", "NO_COLOR": "1", "EZVPS_NO_ANIM": "1"})
check("C locale + NO_COLOR=1 on TTY: skips re-exec, uses plain menu",
      b"EZVPS_UTF8_REEXEC=1" not in LAST_ENV and "Select:" in strip_ansi(out))
out = run(40, [], env={"LANG": "C", "LC_ALL": "C", "TERM": "dumb", "EZVPS_NO_ANIM": "1"})
check("C locale + TERM=dumb on TTY: skips re-exec, uses plain menu",
      b"EZVPS_UTF8_REEXEC=1" not in LAST_ENV and "Select:" in strip_ansi(out))
out = run(40, [], first_wait=0.5, env={"LANG": "C", "LC_ALL": "C"}, args=["--version"])
check("C locale + --version on TTY: prints version cleanly",
      "ezvps " in strip_ansi(out) and "\u2588" not in strip_ansi(out))
out = run(40, [], first_wait=0.5, env={"LANG": "C", "LC_ALL": "C"}, args=["--help"])
check("C locale + --help on TTY: prints usage cleanly",
      "Usage:" in strip_ansi(out) and "\u2588" not in strip_ansi(out))
symd = tempfile.mkdtemp(prefix="ezvps-sym-")
try:
    os.symlink(EZVPS, os.path.join(symd, "my-ezvps"))
    out = run(40, [], env={"LANG": "C", "LC_ALL": "C", "EZVPS_NO_ANIM": "1",
                           "PATH": symd + ":" + os.environ.get("PATH", "")},
              script="my-ezvps", args=["menu"], exec_direct=True)
    txt = strip_ansi(out)
    check("C locale symlink/PATH with arg: re-execs once and preserves 'menu'",
          b"EZVPS_UTF8_REEXEC=1" in LAST_ENV and "\u2588" in txt and "Main menu" in txt)
finally:
    shutil.rmtree(symd, ignore_errors=True)

# 9. Short terminal (<30 rows) gets the compact banner, no art.
out = run(24, [])
txt = strip_ansi(out)
check("24-row terminal gets the compact banner", "\u2588" not in txt
      and "VPS management, made simple" in txt and "Main menu" in txt)

# 10. Narrow terminal (44 cols, like a phone in portrait): no line may be
# wider than the terminal (wrapped rows garble the fixed-line redraw).
# Short (24 rows) gets the compact banner; tall gets the banner art, which
# fits 44 cols. Under 44 cols the art would wrap, so compact again.
# Navigation still works throughout.
out = run(24, [], cols=44)
txt = strip_ansi(out)
wide = [l for l in re.split(r"[\r\n]", txt) if len(l) > 44]
check("44-col terminal: no line wider than the terminal", not wide)
check("44-col short terminal: compact banner, menu present", "\u2588" not in txt
      and "Main menu" in txt and "Check For Updates" in txt)
out = run(40, [], cols=44)
txt = strip_ansi(out)
wide = [l for l in re.split(r"[\r\n]", txt) if len(l) > 44]
check("44-col tall terminal: banner art fits, nothing wraps",
      "\u2588" in txt and "Main menu" in txt and not wide)
out = run(40, [], cols=34)
txt = strip_ansi(out)
check("34-col terminal: compact banner (art would wrap)",
      "\u2588" not in txt and "Main menu" in txt)
out = run(24, [b"\x1b[B", b"\r"], cols=44)
check("44-col terminal: Down+Enter still opens 3x-ui submenu",
      "Xray proxy panel" in strip_ansi(out))

# 11. Startup animation: completes on its own (art + menu appear), a key
# during it skips to the full banner, EZVPS_NO_ANIM=1 disables it, and the
# narrow-terminal compact banner shows the spinner.
out = run(40, [], first_wait=3.0)
txt = strip_ansi(out)
check("animation completes: art and menu appear", "\u2588" in txt and "Main menu" in txt)
out = run(40, [b"x"], first_wait=0.3)
txt = strip_ansi(out)
check("keypress during animation skips to full banner", "\u2588" in txt and "Main menu" in txt)
out = run(40, [], env={"EZVPS_NO_ANIM": "1"})
txt = strip_ansi(out)
check("EZVPS_NO_ANIM=1: banner and menu still render", "\u2588" in txt and "Main menu" in txt)
out = run(40, [], cols=34, first_wait=3.0)
txt = strip_ansi(out)
check("narrow terminal: spinner frames shown, then menu",
      any(f in txt for f in "\u280b\u2819\u2839\u2838\u283c") and "Main menu" in txt)

# Exit animation: q at the main menu wipes the banner and prints the
# closing line; EZVPS_NO_ANIM=1 exits plainly.
out = run(40, [b"q"], first_wait=3.0)
txt = strip_ansi(out)
check("exit animation wipes and closes", b"\x1b[2K" in out and "ezvps closed" in txt)
out = run(40, [b"q"], env={"EZVPS_NO_ANIM": "1"})
txt = strip_ansi(out)
check("EZVPS_NO_ANIM=1: plain exit, no wipe",
      "Main menu" in txt and b"\x1b[?25h" in out and b"\x1b[2K" not in out and "ezvps closed" not in txt)

# 12. install.sh on a TTY starts ezvps automatically after installing.
import atexit, shutil, tempfile
tmpdirs = []
def _cleanup_tmpdirs():
    for d in tmpdirs:
        shutil.rmtree(d, ignore_errors=True)
atexit.register(_cleanup_tmpdirs)
tmpd = tempfile.mkdtemp(prefix="ezvps-tui-test-")
tmpdirs.append(tmpd)
inst_env = {
    "EZVPS_ALLOW_NONROOT": "1",
    "EZVPS_SKIP_OS_CHECK": "1",
    "EZVPS_BIN_DIR": tmpd + "/bin",
    "EZVPS_STATE_DIR": tmpd + "/state",
    "EZVPS_BACKUP_DIR": tmpd + "/backups",
}
out = run(40, [b"q"], first_wait=4.0, env=inst_env,
          script=os.path.abspath("install.sh"))
txt = strip_ansi(out)
check("install.sh auto-runs ezvps on a TTY",
      "Starting ezvps" in txt and "Main menu" in txt)
out = run(40, [], first_wait=3.0,
          env=dict(inst_env, EZVPS_NO_AUTORUN="1"),
          script=os.path.abspath("install.sh"))
txt = strip_ansi(out)
check("EZVPS_NO_AUTORUN=1: install.sh does not start ezvps",
      "Done. Run: ezvps" in txt and "Main menu" not in txt)

# 13. Main-menu status dots: red = not installed, yellow = installed but
# not running, green = installed and running. Detection is driven into
# temp dirs via the documented EZVPS_* switches; PATH excludes sbin so
# the Firewall backend check is deterministic too.
import subprocess
tmpd = tempfile.mkdtemp(prefix="ezvps-dots-")
tmpdirs.append(tmpd)
tools = os.path.join(tmpd, "tools")
os.makedirs(os.path.join(tools, "bin"))
os.makedirs(os.path.join(tmpd, "bin"))
acme = os.path.join(tmpd, "acme"); os.makedirs(acme)
certs = os.path.join(tmpd, "certs"); os.makedirs(certs)
dot_env = {
    "EZVPS_TOOL_PREFIX": tools,
    "EZVPS_ACME_HOME": acme,
    "EZVPS_CERT_DIR": certs,
    "HOME": tmpd,
    "PATH": os.path.join(tmpd, "bin") + ":/usr/bin:/bin",
}
out = run(40, [], env=dot_env)
check("status dots: nothing installed -> red dots",
      b"38;5;203" in out and "\u25cf".encode() in out)
check("status dots: no green/yellow when nothing installed",
      b"38;5;82" not in out and b"38;5;220" not in out)
# Installed but not running: fake acme.sh (Certificates) and a fake
# ctunnel binary -> yellow.
open(os.path.join(acme, "acme.sh"), "w").write("#!/bin/sh\n")
os.chmod(os.path.join(acme, "acme.sh"), 0o755)
open(os.path.join(tools, "bin", "ctunnel"), "w").write("#!/bin/sh\n")
os.chmod(os.path.join(tools, "bin", "ctunnel"), 0o755)
out = run(40, [], env=dot_env)
check("status dots: installed, not running -> yellow", b"38;5;220" in out)
# Running: a cert exists (Certificates) and a renamed sleep runs as
# ctunnel -> green.
os.makedirs(os.path.join(certs, "example.com"))
open(os.path.join(certs, "example.com", "fullchain.pem"), "w").write("x\n")
shutil.copy(shutil.which("sleep"), os.path.join(tools, "bin", "ctunnel"))
os.chmod(os.path.join(tools, "bin", "ctunnel"), 0o755)
proc = subprocess.Popen([os.path.join(tools, "bin", "ctunnel"), "30"])
try:
    out = run(40, [], env=dot_env)
finally:
    proc.terminate()
check("status dots: installed and running -> green", b"38;5;82" in out)
txt = strip_ansi(out)
check("status dots: dot sits on the module row",
      any("Certificates" in l and "\u25cf" in l for l in txt.split("\n")))
# Dots must not wrap a 44-col terminal either.
out = run(40, [], cols=44, env=dot_env)
txt = strip_ansi(out)
wide = [l for l in re.split(r"[\r\n]", txt) if len(l) > 44]
check("status dots: 44-col terminal, nothing wraps", not wide and "\u25cf" in txt)

# 14. The ezvps file itself stays pure ASCII (glyphs are \\u escapes).
raw = open(EZVPS, "rb").read()
check("ezvps file is pure ASCII", all(b < 128 for b in raw))

_cleanup_tmpdirs()

print(f"\n{passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PYEOF
