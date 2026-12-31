#!/bin/bash
# Writes a stub of this system's sandbox tool, sandbox-exec or bwrap, into a directory of the
# test's PATH, for the suites that stub terraform and test something else. It answers the canary of
# ladder-pass.sh with the lines of a proven sandbox and runs any other command with the environment
# the real tool would give it, confined by nothing. A file canary.fail beside it makes the canary
# fail as on a host with no usable sandbox, an empty file canary.once every canary after the first,
# and a file canary.slow makes it take that many seconds. tests/verify-sandbox-test.sh runs the real tool.
# Usage: bash tests/sandbox-stub/make.sh <bin-dir>
set -eu
case "$(uname -s)" in Darwin) tool=sandbox-exec ;; *) tool=bwrap ;; esac
cat > "$1/$tool" <<'EOF'
#!/bin/bash
for a in "$@"; do case "$a" in *LADDER-CANARY*)
  [ ! -f "${0%/*}/canary.slow" ] || sleep "$(cat "${0%/*}/canary.slow")"
  if [ -f "${0%/*}/canary.once" ]; then
    [ ! -s "${0%/*}/canary.once" ] || { echo "stub: Operation not permitted" >&2; exit 1; }
    echo used > "${0%/*}/canary.once"
  fi
  [ ! -f "${0%/*}/canary.fail" ] || { echo "stub: Operation not permitted" >&2; exit 1; }
  for c in ipv4 ipv6 link-local loopback dns read write exec unix; do echo "denied $c x EPERM"; done
  printf 'ok scratch-read\nok unix-pt\nok netns net:[2]\nok interfaces lo\nend canary\n'
  exit 0 ;; esac; done
if [ "$1" = -f ]; then shift 2; exec "$@"; fi
dir=/; kv=()
while [ $# -gt 0 ]; do case "$1" in
  --chdir) dir=$2; shift 2 ;; --setenv) kv+=("$2=$3"); shift 3 ;; --) shift; break ;; *) shift ;;
esac; done
cd "$dir" && exec env -i "${kv[@]}" "$@"
EOF
chmod +x "$1/$tool"
