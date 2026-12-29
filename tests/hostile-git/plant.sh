#!/bin/sh
# plant.sh <checkout> <marker directory> [url]: writes what provider code could write into the .git of a
# checkout it ran in. Every planted program leaves a file in the marker directory. The config names
# a program for checkout, diff, archive, status and fetch, and hooks and an attributes file. With
# "url" the origin URL itself is a command.
set -eu
c=$1 m=$2
g="$(git -C "$c" rev-parse --absolute-git-dir)"
set_() { git config --file "$g/config" "$1" "$2"; }
run() { printf 'touch "%s/%s"; cat' "$m" "$1"; }
mkdir -p "$g/hooks" "$g/info"
for h in post-checkout post-index-change reference-transaction; do
  printf '#!/bin/sh\ntouch "%s/hook"\n' "$m" > "$g/hooks/$h"
  chmod +x "$g/hooks/$h"
done
printf '* filter=evil diff=evil\n' > "$g/info/attributes"
set_ filter.evil.smudge "$(run smudge)"
set_ filter.evil.clean "$(run clean)"
set_ core.fsmonitor "touch \"$m/fsmonitor\"; false"
set_ core.sshCommand "touch \"$m/ssh\"; false"
set_ diff.external "touch \"$m/external\"; false"
set_ diff.evil.textconv "$(run textconv)"
url="$(git config --file "$g/config" --get remote.origin.url || :)"
if [ -n "$url" ]; then
  # a fetch in this checkout runs the command in place of reaching the origin
  set_ protocol.ext.allow always
  set_ "url.ext::sh -c touch% $m/transport.insteadOf" "$url"
  [ "${3:-}" != url ] || set_ remote.origin.url "ext::sh -c touch% $m/transport"
fi
