#!/bin/sh
# The smoke test of an installed geex (ADR-0041 §6): install it into a temporary HOME the way a
# user would, then run it for real.
#
#   rel/smoke.sh [--version VERSION]
#
# By default it installs from GitHub: `curl …/releases/latest/download/install.sh | sh`, or, with
# --version, that release's own install.sh. With GEEX_DOWNLOAD_URL set (a build's _build/package
# as a file:// URL) it installs from there with this checkout's install.sh, so a release job can
# check its tarball before publishing it. Needs network for `geex install json` (the catalog).
#
# Checks:
#   - `geex --version` is `geex VERSION` (or any `geex X.Y.Z` with no --version);
#   - $XDG_DATA_HOME/geex/integrations/geex-attest.sh links to this version's captAInHook
#     payload, which runs;
#   - the release has geex's licence and notice, and the licences of what others made in it;
#   - `geex --frob` exits 2;
#   - in a folder that was deleted, geex says so, exits 1 and leaves no crash dump;
#   - `geex install json` installs the JSON grammar from the catalog;
#   - `geex highlight` prints a JSON file in colour, and the same text without the colour;
#   - on Linux, in the C locale and in a UTF-8 one: it prints a file whose name isn't UTF-8, and one
#     whose name is but isn't ASCII, and an option that isn't UTF-8 exits 2; in a folder whose name
#     isn't UTF-8 it says so, exits 1 and leaves no crash dump, and from above it prints a file there;
#   - where tmux is installed: geex opens the file in a terminal; a `!` command's output shows in
#     the output pane with its exit, `q` closes it, and `!vim` is refused (ADR-0042); Ctrl-X quits
#     with status 0;
#   - on Linux, with tmux and inotifywait: a SIGKILLed geex leaves no file watcher running;
#   - `geex self prune` keeps the current version, and an old one while a geex runs from it
#     (tmux), then removes the old one (a copy of this version stands in for it: one build);
#   - from GitHub only: `geex self update` fetches the release's install.sh, which finds this
#     version already installed;
#   - `geex self uninstall` removes it, and the payload's link.
set -eu

REPO=LoganBresnahan/geex
here=$(cd "$(dirname "$0")/.." && pwd -P)
version=
while [ $# -gt 0 ]; do
  case $1 in
    --version) version=${2#v}; shift 2 ;;
    *) echo "usage: $0 [--version VERSION]" >&2; exit 2 ;;
  esac
done

fail() { echo "smoke: FAIL: $*" >&2; exit 1; }
ok() { echo "smoke: ok: $*"; }

# The geex in tmux shows PATTERN within 10 s (`shows`), or stops showing it (`gone`).
pane() { tmux -L geex-smoke capture-pane -p -t g; }
shows() {
  i=0
  until pane | grep -q -- "$1"; do
    i=$((i + 1))
    [ $i -lt 100 ] || fail "$2: $(pane)"
    sleep 0.1
  done
}
gone() {
  i=0
  while pane | grep -q -- "$1"; do
    i=$((i + 1))
    [ $i -lt 100 ] || fail "$2: $(pane)"
    sleep 0.1
  done
}

box=$(mktemp -d)
trap 'tmux -L geex-smoke kill-server 2>/dev/null || true; rm -rf "$box"' EXIT
HOME=$box/home
XDG_DATA_HOME=$HOME/.local/share
XDG_CONFIG_HOME=$HOME/.config
XDG_STATE_HOME=$HOME/.local/state
XDG_CACHE_HOME=$HOME/.cache
TMPDIR=$box/tmp
# The attestation discovery file goes here: a SIGKILLed geex (below) can't remove its own.
XDG_RUNTIME_DIR=$box/run
unset GEEX_INSTALL_DIR GEEX_BIN_DIR
export HOME XDG_DATA_HOME XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME TMPDIR XDG_RUNTIME_DIR
mkdir -p "$HOME" "$TMPDIR" "$box/work"
mkdir -m 700 "$XDG_RUNTIME_DIR"

if [ -n "${GEEX_DOWNLOAD_URL:-}" ]; then
  [ -n "$version" ] || fail "GEEX_DOWNLOAD_URL needs --version"
  sh "$here/install.sh" --version "$version"
elif [ -n "$version" ]; then
  curl -fsSL "https://github.com/$REPO/releases/download/v$version/install.sh" | sh -s -- --version "$version"
else
  curl -fsSL "https://github.com/$REPO/releases/latest/download/install.sh" | sh
fi

geex=$HOME/.local/bin/geex
[ -L "$geex" ] || fail "no link at $geex"
PATH=$HOME/.local/bin:$PATH
export PATH

said=$(geex --version)
if [ -n "$version" ]; then
  [ "$said" = "geex $version" ] || fail "--version says \"$said\", not \"geex $version\""
else
  case $said in
    "geex "[0-9]*) version=${said#geex } ;;
    *) fail "--version says \"$said\"" ;;
  esac
fi
ok "$said"

# The captAInHook payload (ADR-0032 step d): a link beside the versions, to this version's copy,
# which runs (with no envelope it sends nothing and exits 0).
share=$(cd "$XDG_DATA_HOME/geex" && pwd -P)
attest=$share/integrations/geex-attest.sh
[ -L "$attest" ] || fail "no link at $attest"
[ -x "$attest" ] || fail "$attest isn't executable"
[ "$(readlink "$attest")" = "$share/versions/$version/integrations/captainhook/geex-attest.sh" ] ||
  fail "$attest links to $(readlink "$attest"), not geex $version's payload"
"$attest" </dev/null || fail "$attest exited $?"
ok "the captAInHook payload is linked at $attest"

# The licences (BUG-68): one part of each kind is looked for. A local build, whose version has a +,
# is made with the machine's own Erlang/OTP, which keeps no licences to carry.
dir=$share/versions/$version
for f in LICENSE NOTICE licenses/THIRD-PARTY.txt licenses/rust-library.html; do
  [ -s "$dir/$f" ] || fail "the release has no $f"
done
for part in Erlang/OTP OpenSSL zlib Elixir bandit wasmtime; do
  case $version:$part in *+*:OpenSSL | *+*:zlib) continue ;; esac
  grep -q "^  $part [0-9]" "$dir/licenses/THIRD-PARTY.txt" || fail "THIRD-PARTY.txt doesn't list $part"
done
ok "the release carries its licences"

status=0
geex --frob >/dev/null 2>&1 || status=$?
[ "$status" -eq 2 ] || fail "geex --frob exited $status, not 2"
ok "an unknown option exits 2"

# The launcher looks before it starts the VM (BUG-58). What `pwd -P` prints in such a folder is for
# each system's sh to say, and macOS's is another one than Linux's.
status=0
(mkdir "$box/gone" && cd "$box/gone" && rmdir "$box/gone" && "$geex" --version) >"$box/out" 2>&1 || status=$?
[ "$status" -eq 1 ] || fail "in a deleted folder geex exited $status, not 1: $(cat "$box/out")"
grep -q 'was deleted' "$box/out" || fail "in a deleted folder geex said: $(cat "$box/out")"
[ ! -e "$XDG_STATE_HOME/geex/erl_crash.dump" ] || fail "a crash dump, started in a deleted folder"
ok "in a deleted folder it says so and exits 1"

geex install json || fail "geex install json"
ok "installed the JSON grammar from the catalog"

file=$box/work/smoke.json
printf '{"key": [1, true, "text"], "n": null}\n' >"$file"
geex highlight "$file" >"$box/out" || fail "geex highlight exited $?"
esc=$(printf '\033')
grep -q "$esc\[" "$box/out" || fail "geex highlight printed no colour: $(cat "$box/out")"
plain=$(sed "s/$esc\[[0-9;]*m//g" "$box/out")
[ "$plain" = "$(cat "$file")" ] || fail "geex highlight changed the text: $plain"
ok "geex highlight coloured the JSON"

# An argument reaches geex as the bytes it was given as, whatever the locale: a name is any bytes on
# Linux (macOS takes only UTF-8). The VM reads the arguments, so only the program can be asked.
if [ "$(uname -s)" = Linux ]; then
  for locale in C C.UTF-8; do
    for name in "$(printf 'caf\351.json')" "$(printf 'caf\303\251.json')"; do
      cp "$file" "$box/work/$name"
      LC_ALL=$locale geex highlight "$box/work/$name" >"$box/named" 2>&1 ||
        fail "geex highlight $name, LC_ALL=$locale: $(cat "$box/named")"
      cmp -s "$box/out" "$box/named" || fail "geex highlight $name, LC_ALL=$locale, printed another text"
      rm "$box/work/$name"
    done
    status=0
    LC_ALL=$locale geex "$(printf -- '--fr\351b')" >/dev/null 2>&1 || status=$?
    [ "$status" -eq 2 ] || fail "an option that isn't UTF-8 exited $status, not 2, LC_ALL=$locale"
  done
  ok "a file is found whatever bytes its name is, in either locale"

  # The VM can't say where it is in a folder with such a name, so config/runtime.exs looks first.
  dir=$box/work/$(printf 'caf\351')
  mkdir "$dir"
  cp "$file" "$dir/in.json"
  for locale in C C.UTF-8; do
    status=0
    (cd "$dir" && LC_ALL=$locale geex in.json) >"$box/named" 2>&1 || status=$?
    [ "$status" -eq 1 ] ||
      fail "in a folder whose name isn't UTF-8 geex exited $status, not 1, LC_ALL=$locale: $(cat "$box/named")"
    grep -q "^geex: the folder you are in, .* isn't UTF-8" "$box/named" ||
      fail "in a folder whose name isn't UTF-8 geex said, LC_ALL=$locale: $(cat "$box/named")"
    LC_ALL=$locale geex highlight "$dir/in.json" | cmp -s "$box/out" - ||
      fail "geex highlight didn't print a file in a folder whose name isn't UTF-8, LC_ALL=$locale"
  done
  [ ! -e "$XDG_STATE_HOME/geex/erl_crash.dump" ] ||
    fail "a crash dump, started in a folder whose name isn't UTF-8"
  ok "in a folder whose name isn't UTF-8 it says so and exits 1, and from above it opens a file there"
fi

if command -v tmux >/dev/null 2>&1; then
  tmux -L geex-smoke new-session -d -s g -x 100 -y 20 \
    "cd '$box/work' && TERM=xterm-256color geex smoke.json; echo \"geex-exit=\$?\" >'$box/exit'; sleep 30"
  i=0
  until tmux -L geex-smoke capture-pane -p -t g | grep -q '"key"'; do
    i=$((i + 1))
    [ $i -lt 100 ] || fail "geex didn't show the file in tmux: $(tmux -L geex-smoke capture-pane -p -t g)"
    sleep 0.1
  done

  # A shell command from the minibuffer (Alt+M), its output in the output pane (ADR-0042). The
  # output, `smoke-42`, isn't the command's own text, which the pane's title shows.
  tmux -L geex-smoke send-keys -t g Escape m
  shows 'geex:' "Alt+M didn't open the minibuffer"
  # The $((…)) is for geex's shell to expand, not this one.
  # shellcheck disable=SC2016
  tmux -L geex-smoke send-keys -t g -l '!echo smoke-$((40+2))'
  tmux -L geex-smoke send-keys -t g Enter
  shows 'smoke-42' "the ! command's output didn't show"
  shows 'exit 0' "the output pane didn't show the exit"
  tmux -L geex-smoke send-keys -t g q
  gone 'smoke-42' "q didn't close the output pane"
  ok "a ! command's output showed with its exit, and q closed the pane"

  # A full-screen program isn't run: it needs a real terminal.
  tmux -L geex-smoke send-keys -t g Escape m
  shows 'geex:' "Alt+M didn't open the minibuffer"
  tmux -L geex-smoke send-keys -t g -l '!vim smoke.json'
  tmux -L geex-smoke send-keys -t g Enter
  shows 'needs a real terminal' "!vim wasn't refused"
  ok "!vim was refused: it needs a real terminal"

  tmux -L geex-smoke send-keys -t g C-x
  i=0
  until [ -s "$box/exit" ]; do
    i=$((i + 1))
    [ $i -lt 100 ] || fail "geex didn't quit on Ctrl-X"
    sleep 0.1
  done
  [ "$(cat "$box/exit")" = geex-exit=0 ] || fail "geex quit with $(cat "$box/exit")"
  log=$XDG_STATE_HOME/geex/geex.log
  [ -s "$log" ] || fail "no log at $log"
  if grep -q terminating "$log"; then fail "geex.log: $(cat "$log")"; fi
  tmux -L geex-smoke kill-server
  ok "geex opened the file in tmux and quit on Ctrl-X"
else
  echo "smoke: (no tmux here: the terminal check is skipped)"
fi

# The file watchers die with the VM, however it dies. On Linux geex runs each inotifywait under a
# shell of its own (Geex.Watch, BUG-34), where a process reads the port's stdin and KILLs the
# watch's process group when the VM's end closes. This guards against a change to that shell that
# drops the kill (and is why geex ships no bosun: ADR-0041 §6's amendments).
if [ "$(uname -s)" = Linux ] && command -v tmux >/dev/null 2>&1 &&
  command -v inotifywait >/dev/null 2>&1; then
  # A repository, so the tree's watcher runs too, beside the open file's and the installed one's.
  want=2
  if command -v git >/dev/null 2>&1; then
    want=3
    git -C "$box/work" init -q
    git -C "$box/work" add smoke.json
    git -C "$box/work" -c user.name=smoke -c user.email=smoke@localhost commit -qm smoke
  fi
  # This box's processes whose program is NAME (a watcher names a directory in the box).
  procs() { ps -A -ww -o pid=,args= | awk -v box="$box" -v name="$1" \
    'index($0, box) { n = split($2, p, "/"); if (p[n] == name) print $1 }'; }
  tmux -L geex-smoke new-session -d -s g -x 100 -y 20 \
    "cd '$box/work' && TERM=xterm-256color geex smoke.json; sleep 30"
  i=0
  until [ "$(procs inotifywait | wc -l)" -ge $want ]; do
    i=$((i + 1))
    [ $i -lt 100 ] || fail "geex started $(procs inotifywait | wc -l) file watchers, not $want"
    sleep 0.1
  done
  beam=$(procs beam.smp)
  [ -n "$beam" ] || fail "no beam.smp for the geex in tmux"
  kill -KILL "$beam"
  i=0
  while [ -n "$(procs inotifywait)" ]; do
    i=$((i + 1))
    [ $i -lt 50 ] || fail "a SIGKILLed geex left inotifywait running: $(procs inotifywait)"
    sleep 0.1
  done
  tmux -L geex-smoke kill-server
  ok "a SIGKILLed geex left no file watcher running"
fi

versions=$(cd "$XDG_DATA_HOME/geex/versions" && pwd -P)
old=$versions/0.0.0-smoke
cp -R "$versions/$version" "$old"
if command -v tmux >/dev/null 2>&1; then
  tmux -L geex-smoke new-session -d -s g -x 100 -y 20 \
    "cd '$box/work' && TERM=xterm-256color '$old/bin/geex' smoke.json; echo done >'$box/old-exit'; sleep 30"
  i=0
  until tmux -L geex-smoke capture-pane -p -t g | grep -q '"key"'; do
    i=$((i + 1))
    [ $i -lt 100 ] || fail "the old geex didn't show the file in tmux"
    sleep 0.1
  done
  geex self prune >"$box/out" 2>&1 || fail "geex self prune: $(cat "$box/out")"
  grep -q "kept 0.0.0-smoke: a running geex uses it" "$box/out" || fail "self prune: $(cat "$box/out")"
  [ -d "$old" ] || fail "geex self prune removed a version a running geex uses"
  tmux -L geex-smoke send-keys -t g C-x
  i=0
  until [ -s "$box/old-exit" ]; do
    i=$((i + 1))
    [ $i -lt 100 ] || fail "the old geex didn't quit on Ctrl-X"
    sleep 0.1
  done
  tmux -L geex-smoke kill-server
  ok "geex self prune kept a version a running geex uses"
fi
geex self prune >"$box/out" 2>&1 || fail "geex self prune: $(cat "$box/out")"
grep -q "kept $version (current)" "$box/out" || fail "self prune: $(cat "$box/out")"
grep -q "removed 0.0.0-smoke" "$box/out" || fail "self prune: $(cat "$box/out")"
[ ! -d "$old" ] || fail "geex self prune left 0.0.0-smoke"
[ -x "$versions/$version/bin/geex" ] || fail "geex self prune removed the current version"
ok "geex self prune removed the old version and kept the current one"

if [ -z "${GEEX_DOWNLOAD_URL:-}" ]; then
  geex self update --version "$version" >"$box/out" 2>&1 || fail "geex self update: $(cat "$box/out")"
  grep -q "geex $version is already installed" "$box/out" || fail "self update: $(cat "$box/out")"
  ok "geex self update fetched the release's install.sh"
fi

geex self uninstall || fail "geex self uninstall"
[ ! -e "$geex" ] || fail "geex self uninstall left $geex"
[ ! -e "$versions" ] || fail "geex self uninstall left $versions"
[ ! -L "$attest" ] || fail "geex self uninstall left $attest"
ok "uninstalled"
echo "smoke: geex $version passed"
