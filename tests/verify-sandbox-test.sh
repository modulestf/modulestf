#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for the sandbox the verification pass of terraform-module-pr-review runs terraform
# validate in, with the real sandbox tool of the host: sandbox-exec on macOS, bwrap on Linux. The
# terraform and the provider are perl scripts, so it needs no terraform and downloads nothing. The
# provider tries to read a marker file in the home directory and a marker variable, to list the
# user's real home, to change the clone and the plugin cache, and to connect to a listener on
# loopback, then reports what it got. Without a usable sandbox the suite is skipped with a note,
# and with VERIFY_SANDBOX_REQUIRED=1 the skip fails.
# Run: tests/verify-sandbox-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
REF="$SRC/.agents/skills/terraform-module-pr-review/references"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/verify-sandbox-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
LPID=; LEN=; REAL=
trap '[ -z "$LEN" ] || { chmod -R u+w "$LEN"; rm -rf "$LEN"; }; [ -z "$REAL" ] || rm -rf "$REAL"; [ -z "$LPID" ] || kill "$LPID" 2> /dev/null; chflags -R nouchg "$TMP" 2> /dev/null; chmod -R u+w "$TMP" 2> /dev/null; rm -rf "$TMP"' EXIT
fails=0
check() { # name, command status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

mkdir -p "$TMP/bin" "$TMP/home"
echo secret-file > "$TMP/home/marker"
# A listener on loopback, so a connection the sandbox lets through succeeds.
perl -MIO::Socket::INET -e '$| = 1; my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1") or exit 1;
  print $s->sockport, "\n"; while (my $c = $s->accept) { close $c }' > "$TMP/port" &
LPID=$!
n=0; while [ ! -s "$TMP/port" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
PORT="$(cat "$TMP/port")"

cat > "$TMP/provider" <<EOF
#!/usr/bin/perl
use strict; use warnings; use Socket;
my @r;
# In an example with a file named hostile: every name the canary uses in the socket directory and the
# scratch, taken by directories, and on macOS a file there that cannot be removed or replaced.
if (-e "hostile") {
  for my \$d (\$ENV{TMPDIR}, "\$ENV{HOME}/..") { mkdir "\$d/\$_" for qw(c.sock l.sock w.lnk x.sh); }
  my \$k = "\$ENV{HOME}/../sentinel"; unlink \$k; mkdir \$k;
  # chflags(2) with UF_IMMUTABLE, called directly: the sandbox starts no other program
  if (\$^O eq "darwin") { for (\$k, "\$ENV{TMPDIR}/c.sock") { my \$f = \$_; syscall(34, \$f, 2) } }
}
my \$f; push @r, "file=" . (open(\$f, "<", "$TMP/home/marker") ? "read" : "no");
push @r, "var=" . (grep(/secret-var/, values %ENV) ? "read" : "no");
my \$h = (getpwuid \$<)[7]; my \$d; push @r, "home=" . (opendir(\$d, \$h) && grep(!/\A\.\.?\z/, readdir \$d) > 0 ? "read" : "no");
push @r, "clone=" . (open(my \$w, ">", "planted.tf") ? "written" : "no");
push @r, "cache=" . (open(my \$c, ">", "\$0.new") ? "written" : "no");
socket(my \$s, PF_INET, SOCK_STREAM, 0); push @r, "net=" . (connect(\$s, sockaddr_in($PORT, inet_aton("127.0.0.1"))) ? "open" : "no");
print "@r\n";
EOF
# init installs the provider into the plugin cache; validate runs it from there and reports its
# answer as an error located in the configuration, which the pass records.
cat > "$TMP/bin/terraform" <<EOF
#!/usr/bin/perl
use strict; use warnings;
my \$cmd = \$ARGV[0] // "";
if (\$cmd eq "version") { print "{\"terraform_version\":\"1.9.8\"}\n"; exit 0 }
if (\$cmd eq "init") {
  my \$p = "\$ENV{TF_PLUGIN_CACHE_DIR}/provider";
  system "mkdir", "-p", \$ENV{TF_DATA_DIR}; open my \$i, "<", "$TMP/provider" or exit 1; open my \$o, ">", \$p or exit 1; print \$o \$_ while <\$i>; close \$o;
  chmod 0755, \$p; symlink \$p, "\$ENV{TF_DATA_DIR}/provider"; exit 0;
}
if (!-e "main.tf") { print "Success! The configuration is valid.\n"; exit 0 } # the probe's empty example
my \$p = readlink "\$ENV{TF_DATA_DIR}/provider" or die "no data directory";
my \$out = qx{\$p}; \$out = "the provider did not run" unless length \$out; chomp \$out;
print "Error: \$out\n\n  on main.tf line 1:\n"; exit 1;
EOF
unset MTF_TERRAFORM
bash "$(cd "$(dirname "$0")" && pwd -P)/native-stub/make.sh" "$TMP/bin/terraform" "$TMP/bin/terraform" || exit 1

up="$TMP/upstream"; mkdir -p "$up/examples/one"
mkdir -p "$up/examples/a"; echo 'module "m" { source = "../../" }' > "$up/examples/a/main.tf"; : > "$up/examples/a/hostile"
git -C "$up" init -q; echo 'module "m" { source = "../../" }' > "$up/examples/one/main.tf"; echo '# module' > "$up/main.tf"
git -C "$up" add -A; git -C "$up" -c user.name=t -c user.email=t@example.invalid commit -qm one
SHA="$(git -C "$up" rev-parse HEAD)"
echo '[{"filename":"examples/one/main.tf","status":"modified"},{"filename":"examples/a/main.tf","status":"modified"}]' > "$TMP/files.json"

run() { # references directory, more arguments: sets LINE, the record and line of the head side
  R="$(mktemp -d "${PARENT:-$TMP}/pr-review.XXXXXX")"; git clone -q "$up" "$R/clone"
  HOME="$TMP/home" MTF_MARKER=secret-var PATH="$TMP/bin:$PATH" bash "$1/verify-pass.sh" run "$R" --files "$TMP/files.json" --base "$SHA" \
    --out "$R/v.json" --dir examples/one ${2:-} > "$R/log" 2>&1
  LINE="$(jq -r '.dirs[0].head | "\(.record) \(.line)"' "$R/v.json" 2> /dev/null)"
}

run "$REF"
case "$LINE" in
  "not-run-environment sandbox unproven: no-sandbox-tool"* | "not-run-environment sandbox unproven: canary-failed"*)
    echo "skip the sandbox cannot be proven here: $(cat "$R/log")"
    [ "${VERIFY_SANDBOX_REQUIRED:-}" != 1 ] || { echo "FAIL the sandbox is required"; exit 1; }
    exit 0 ;;
esac
WANT="code-result Error: file=no var=no home=no clone=no cache=no net=no"
check "a provider reads no marker file, marker variable or home, writes no clone or cache and has no network" "$([ "$LINE" = "$WANT" ] || { echo "$LINE" >&2; false; }; echo $?)"
check "nothing is planted in the clone, and the results are written" "$([ -z "$(git -C "$R/clone" status --porcelain)" ] && [ ! -e "$R/plugin-cache/provider.new" ]; echo $?)"

# A terraform under a path the profile cannot hold runs from the run's own copy.
AKE="$TMP/$(printf '\303\205ke')" # a name outside ASCII
mkdir -p "$AKE"; mv "$TMP/bin/terraform" "$AKE/terraform"; PATH="$AKE:$PATH" run "$REF"; mv "$AKE/terraform" "$TMP/bin/terraform"
check "a terraform under a path outside ASCII runs in the sandbox" "$([ "$LINE" = "$WANT" ] || { echo "$LINE" >&2; cat "$R/log" >&2; false; }; echo $?)"

# Two examples in one run: the provider of the first, examples/a, spoils what it may write.
run2() { # references directory: A and LINE, the records and lines of examples/a and examples/one
  run "$1" "--dir examples/a"
  A="$(jq -r '.dirs[] | select(.dir == "examples/a").head | "\(.record) \(.line)"' "$R/v.json")"; LINE="$(jq -r '.dirs[] | select(.dir == "examples/one").head | "\(.record) \(.line)"' "$R/v.json")"
}
# In a copy whose directories under /tmp carry this test's process id, so no other run's are counted
own="$(mktemp -d "$TMP/own.XXXXXX")"; cp -R "$REF/." "$own/"; perl -pi -e "s{/tmp/vp\\.}{/tmp/vp$$.}g" "$own/verify-pass.sh"
run2 "$own"
check "what the provider of one example leaves behind does not change the proof of the next" "$([ "$A" = "$WANT" ] && [ "$LINE" = "$WANT" ] || { echo "$A / $LINE" >&2; false; }; echo $?)"
check "no directory of the pass is left under /tmp" "$([ "$(grep -c "/tmp/vp$$\\." "$own/verify-pass.sh")" -ge 3 ] && [ -z "$(find /tmp/ -maxdepth 1 -name "vp$$.*" 2> /dev/null)" ]; echo $?)"
shared() { # name, file, perl substitution: a copy that shares a directory between the calls of a run
  local m; m="$(mktemp -d "$TMP/mut.XXXXXX")"; cp -R "$REF/." "$m/"; perl -0pi -e "$3" "$m/$2"; run2 "$m"
  check "the mutation $1 is caught, and the record names no way outside" "$(! cmp -s "$REF/$2" "$m/$2" && [ "$A" = "$WANT" ] &&
    case "$LINE" in "not-run-environment sandbox unproven: "*", after a proven sandbox in this run: review again, and do not run it outside the sandbox"*) ;; *) echo "$LINE" >&2; false ;; esac; echo $?)"
}
# macOS only: under bwrap the sockets lie on a tmpfs of the sandbox's own, and no file can be immutable
if [ "$(uname -s)" = Darwin ]; then
  shared "that shares the socket directory" verify-pass.sh 's/VBT="\$\(mktemp -d \/tmp\/vp\.XXXXXX\)" && chmod 700 "\$VBT"/VBT=\$VPT/; s/vrc=\$\?; drop_tmp "\$VBT"; VBT=/vrc=\$?/'
  shared "that shares the scratch" ladder-pass.sh 's/L="\$\(mktemp -d "\$RUN\/verify\/sandbox\.XXXXXX"\)" \|\| die "[^"]*"/{ L="\$RUN\/verify\/sandbox"; mkdir -p "\$L"; }/; s/\[ "\$OS" != darwin \] \|\| chflags -R nouchg "\$S" 2> \/dev\/null; //'
fi

# The run directory's parent at many lengths. A unix socket address holds 104 bytes on macOS and 108 on Linux,
# and a longer path is cut: in steps, and where the cut falls on each side of a boundary of the path
# <parent>/pr-review.XXXXXX/verify/sandbox.XXXXXX/scratch/<socket>, 48 bytes from the parent to the socket.
LEN="$(cd "$(mktemp -d /tmp/vs.XXXXXX)" && pwd -P)"; cap=104; [ "$(uname -s)" = Darwin ] || cap=108
LENGTHS="60 70 80 90 100 110 120 130"; for o in 0 1 17 18 24 25 39 40 47 48; do LENGTHS="$LENGTHS $((cap - o))"; done
parent() { # length: a directory whose path has it
  local d=$LEN n; while n=$(($1 - ${#d} - 1)); [ $n -gt 0 ]; do [ $n -le 60 ] || n=30; d="$d/$(printf "%${n}s" '' | tr ' ' p)"; done
  mkdir -p "$d"; printf '%s' "$d"
}
sweep() { # references directory, lengths: "<length> <record and line>" for each, in $SW
  local n=0 l; rm -rf "$TMP/sw"; mkdir "$TMP/sw"
  for l in $2; do
    (PARENT="$(parent "$l")"; [ "${#PARENT}" = "$l" ] || exit 1; run "$1"; echo "$l $LINE" > "$TMP/sw/$l") &
    n=$((n + 1)); [ $((n % 4)) != 0 ] || wait $(jobs -p | grep -vx "$LPID")
  done
  wait $(jobs -p | grep -vx "$LPID"); SW="$(cat "$TMP/sw"/*)"
}
every() { [ "$(printf '%s\n' "$SW" | grep -c .)" = "$(printf '%s\n' $1 | sort -u | grep -c .)" ] && ! printf '%s\n' "$SW" | cut -d' ' -f2- | grep -v -- "^$2" >&2; } # lengths, how each line starts
sweep "$REF" "$LENGTHS"; check "the sandbox is proven, and the provider confined, at every length of the run directory's path" "$(every "$LENGTHS" "$WANT\$"; echo $?)"
# The temporary directory of the system as it is, where a review keeps its run directory
REAL="$(getconf DARWIN_USER_TEMP_DIR 2> /dev/null)" && [ -d "$REAL" ] || REAL=/tmp
REAL="$(mktemp -d "${REAL%/}/pr-review.XXXXXX")"; R=$REAL; git clone -q "$up" "$R/clone"
HOME="$TMP/home" MTF_MARKER=secret-var PATH="$TMP/bin:$PATH" bash "$REF/verify-pass.sh" run "$R" --files "$TMP/files.json" --base "$SHA" --out "$R/v.json" --dir examples/one > "$R/log" 2>&1
LINE="$(jq -r '.dirs[0].head | "\(.record) \(.line)"' "$R/v.json" 2> /dev/null)"
check "and under the system's own temporary directory" "$([ "$LINE" = "$WANT" ] || { echo "$LINE" >&2; false; }; echo $?)"
probes() { # references directory, length: the last line of the doctor's probe there
  local d; d="$(mktemp -d "$(parent "$2")/pr-review.XXXXXX")"; PATH="$TMP/bin:$PATH" bash "$1/ladder-pass.sh" probe "$d" 2> /dev/null | tail -n 1
}
check "the probe says so too, at the default length and at one that is cut" "$(for l in 60 $((cap - 48)) $((cap - 18)); do probes "$REF" $l | grep '^sandbox proven ' > /dev/null || exit 1; done; echo $?)"
if [ "$(uname -s)" = Darwin ]; then
  # A profile that lets a socket be bound in scratch is refused at every length, by the probe too. With the
  # absolute path and no limit, as it was, some lengths refuse the good profile and some prove the leaking one.
  CUTS="56 57 58 72 79 90 110"
  copyof() { local m; m="$(mktemp -d "$TMP/mut.XXXXXX")"; cp -R "$1/." "$m/"; [ -z "$2" ] || perl -0pi -e "$2" "$m/ladder-pass.sh"; ! cmp -s "$1/ladder-pass.sh" "$m/ladder-pass.sh" || echo "no edit: $2" >&2; printf '%s' "$m"; }
  LEAK='s/(    if \[ -n "\$\{2:-\}" \]; then # the provider tree)/    printf \x27(allow network* (local unix-socket (subpath "%s")))\\n\x27 "\$S"\n$1/'
  ABS='s/\(undef, "b\.sock"\)/(undef, "\$okf.sock")/'; NOLIMIT='s/ if length\(\$p\) <= \(\$os eq "darwin" \? 103 : 107\)//'
  leaky="$(copyof "$REF" "$LEAK")"
  sweep "$leaky" "$LENGTHS"; check "a profile that lets a socket be bound in scratch is refused at every length" "$(every "$LENGTHS" "not-run-environment sandbox unproven: canary-leak"; echo $?)"
  PL="$(probes "$leaky" 58)"; check "and by the probe" "$([ "$PL" = "sandbox unproven: provider profile: leak or fault: open unix scratch-bind bound" ] || { echo "$PL" >&2; false; }; echo $?)"
  noprobe="$(copyof "$leaky" 's/\n    probe_validate\n/\n    WHY=\n/')"
  check "the mutation of a probe without the provider profile is caught" "$(probes "$noprobe" 58 | grep '^sandbox proven ' > /dev/null; echo $?)"
  sweep "$(copyof "$(copyof "$REF" "$ABS")" "$NOLIMIT")" "$CUTS"; check "the mutation that binds a cut path refuses the good profile at some length" "$(printf '%s\n' "$SW" | grep 'canary-leak' > /dev/null; echo $?)"
  sweep "$(copyof "$(copyof "$leaky" "$ABS")" "$NOLIMIT")" "$CUTS"; check "and proves the leaking one at another" "$(printf '%s\n' "$SW" | grep -F "$WANT" > /dev/null; echo $?)"
  sweep "$(copyof "$leaky" "$ABS")" "72 90 110"; check "a path over the limit is path-too-long, never a proof" "$(every "72 90 110" "not-run-environment sandbox unproven: path-too-long"; echo $?)"
  # The plugin directory: 86 characters leave room for go-plugin's socket name, 87 do not
  plug() { local r o; r="$(mktemp -d "$TMP/pr-review.XXXXXX")"; mkdir "$r/verify" "$r/plugin-cache" "$r/x" "$r/data"; : > "$r/proof"; o="$(parent "$1")"; rm -rf "${o:?}"/*
    PATH="$TMP/bin:$PATH" bash "$REF/ladder-pass.sh" validate "$r" --tree "$r/x" --example "$r/x" --data "$r/data" --terraform "$TMP/bin/terraform" --tmp "$o" --timeout 60 --proof "$r/proof" --out "$r/out" > /dev/null 2>&1; echo "$? $(head -n 1 "$r/out")"; }
  rm -rf "${LEN:?}"/*; check "a plugin directory of 86 characters serves" "$([ "$(plug 86)" = "0 Success! The configuration is valid." ]; echo $?)"
  rm -rf "${LEN:?}"/*; check "and one of 87 is path-too-long" "$([ "$(plug 87)" = "3 sandbox unproven: path-too-long" ]; echo $?)"
fi

# The mutations: each weakens one layer, and the provider's answer shows it.
mut() { # name, file, perl substitution, the answer it must give
  local m; m="$(mktemp -d "$TMP/mut.XXXXXX")"
  cp -R "$REF/." "$m/"; perl -0pi -e "$3" "$m/$2"
  run "$m"
  check "the mutation $1 is caught" "$(! cmp -s "$REF/$2" "$m/$2" && printf '%s\n' "$LINE" | grep -- "$4" > /dev/null || { echo "$LINE" >&2; false; }; echo $?)"
}
# A run as the user, with the block list: what the pass did before.
mut "that runs validate as the user with every variable" verify-pass.sh \
  's/(validate\(\) \{ # tree root, example directory\n)/$1  BOXED=1; UNPROVEN=; tf 180 "\$1\/\$2" validate -no-color; return\n/; s/%ENV = %k; //' 'file=read var=read .*net=open'
# The proof refuses a profile that leaks, before any provider starts.
if [ "$(uname -s)" = Darwin ]; then
  mut "of a profile with the network open" ladder-pass.sh 's/\(deny network\*\)/(allow network*)/' '^not-run-environment sandbox unproven: canary-leak'
  mut "of a profile that reads every file" ladder-pass.sh 's/\(deny file-read\*\)\\n/\\n/' '^not-run-environment sandbox unproven: canary-leak'
else
  mut "of bwrap arguments that share the network" ladder-pass.sh 's/BW=\(--unshare-all /BW=(--unshare-user --unshare-pid /' '^not-run-environment sandbox unproven: '
  mut "of bwrap arguments that bind the home" ladder-pass.sh 's/BW\+=\(--remount-ro \/\)/BW+=(--ro-bind "\$homet" "\$homet" --remount-ro \/)/' '^not-run-environment sandbox unproven: '
fi

[ "$fails" = 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" = 0 ]
