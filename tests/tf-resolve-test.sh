#!/bin/bash
# shellcheck disable=SC2016 # stub programs and perl substitutions are single-quoted on purpose
# Self-check for the terraform resolver of terraform-module-pr-review, references/tf-resolve.sh. The
# version managers are stubs in the layout and with the commands of the real ones; the terraform
# binaries are small native programs, so it needs a C compiler. Without one it is skipped with a
# note, and with CI set the skip fails. No network.
# Run: tests/tf-resolve-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
TR="$SRC/.agents/skills/terraform-module-pr-review/references/tf-resolve.sh"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/tf-resolve-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
fails=0
check() { # name, command status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
command -v cc > /dev/null 2>&1 || {
  [ -z "${CI:-}" ] || { echo "FAIL no C compiler, and CI is set"; exit 1; }
  echo "skip: tf-resolve-test.sh needs a C compiler"; exit 0; }
unset MTF_TERRAFORM TFENV_ROOT TFENV_CONFIG_DIR TENV_ROOT XDG_CONFIG_HOME ASDF_DATA_DIR TFENV_TERRAFORM_VERSION ASDF_TERRAFORM_VERSION MISE_TERRAFORM_VERSION
NT="$(printf '\t')"

# A native terraform: prints its version, and logs each start with its own path.
cat > "$TMP/tf.c" <<'EOF'
#include <stdio.h>
#include <string.h>
static const char *mark = MARK;
int main(int argc, char **argv) {
  FILE *f = fopen(LOG, "a"); if (f) { fprintf(f, "%s%s\n", argv[0], mark); fclose(f); }
  if (argc > 1 && !strcmp(argv[1], "version")) printf("{\"terraform_version\":\"%s\"}\n", VER);
  return 0;
}
EOF
native() { # version, file, [text in the binary]
  mkdir -p "${2%/*}" && cc -DLOG="\"$TMP/started\"" -DVER="\"$1\"" -DMARK="\"${3:-}\"" -o "$2" "$TMP/tf.c"
}
native 1.16.3 "$TMP/n/1.16.3/terraform"; native 1.17.0 "$TMP/n/1.17.0/terraform"
script() { mkdir -p "${1%/*}"; cat > "$1"; chmod +x "$1"; } # file, the text on standard input
SYS=/usr/bin:/bin
N=0
res() { # PATH, [clone], assignments...: sets ST, A and B, the three fields; WHERE is the caller's directory
  N=$((N + 1)); mkdir "$TMP/e$N"; : > "$TMP/started"; : > "$TMP/asked"; local p=$1 c=${2:-}; shift; [ $# = 0 ] || shift
  (cd "${WHERE:-$TMP}" && env ${1+"$@"} PATH="$p" bash "${RS:-$TR}" "$TMP/e$N" $c) > "$TMP/out" 2> "$TMP/err"
  IFS="$NT" read -r ST A B < "$TMP/out" || ST=
}
is() { [ "$ST" = ok ] && [ "$A" = "$1" ] && [ "$B" = "$2" ]; } # version, path
isno() { [ "$ST" = no ] && [ "$A" = "$1" ] && case "$B" in *"$2"*"MTF_TERRAFORM to the absolute path of the real terraform binary") ;; *) false ;; esac; } # code, text of the message
clone() { # name, version file, its text: a repository whose root pins a version
  mkdir -p "$TMP/$1" && git -C "$TMP/$1" init -q && printf '%s\n' "$3" > "$TMP/$1/$2" && git -C "$TMP/$1" add -A &&
    git -C "$TMP/$1" -c user.name=t -c user.email=t@example.invalid commit -qm pin
}

# --- a native executable, and what is none
mkdir -p "$TMP/l1" "$TMP/l2"; ln -s "$TMP/n/1.17.0/terraform" "$TMP/l1/terraform"; ln -s ../l1/terraform "$TMP/l2/terraform"
t_native() { res "$TMP/l2:$TMP/n/1.16.3:$SYS"; is 1.17.0 "$TMP/n/1.17.0/terraform"; }
t_native; check "a native executable is the one, with every link followed and the version it prints" $?
res "$SYS:$TMP/none"; check "no terraform on PATH is absent" "$([ "$ST" = absent ]; echo $?)"
# The reproduction: a wrapper that logs a bare name, answers 1.16.3 in one directory and runs 1.17.0 in another.
script "$TMP/wrap/terraform" <<EOF
#!/bin/sh
echo wrapper >> "$TMP/started"
echo '[INFO]  CLI args: []string{"terraform", "version"}' >&2
[ -f main.tf ] && exec "$TMP/n/1.17.0/terraform" "\$@"; exec "$TMP/n/1.16.3/terraform" "\$@"
EOF
t_wrap() { res "$TMP/wrap:$TMP/n/1.17.0:$SYS"; isno unknown-file "$TMP/wrap/terraform is neither a native executable" && [ ! -s "$TMP/started" ]; }
t_wrap; check "a wrapper script is refused by its name and never started, and the next terraform on PATH is not taken" $?

# The path is the file's, byte for byte; only a message is cleaned.
AKE="$TMP/$(printf '\303\205ke')" # a name outside ASCII
native 1.17.0 "$AKE/bin/terraform"; native 1.17.0 "$TMP/a${NT}b/terraform"; native 1.17.0 "$TMP/a
b/terraform"
t_bytes() { res "$AKE/bin:$SYS"; is 1.17.0 "$AKE/bin/terraform" && { res "$SYS" "" "MTF_TERRAFORM=$AKE/bin/terraform"; is 1.17.0 "$AKE/bin/terraform"; }; }
t_bytes; check "a path outside ASCII is kept byte for byte" $?
t_delim() { local x; for x in "$TMP/a${NT}b" "$TMP/a
b"; do res "$x:$SYS"; isno unknown-file "/a?b/terraform cannot be read" && [ "$(wc -l < "$TMP/out" | tr -d ' ')" = 1 ] && [ ! -s "$TMP/started" ] || return 1; done; }
t_delim; check "a path that holds a tab or a line break is refused, in one line" $?

# --- the caller's directory
mkdir -p "$TMP/here"; native 1.16.3 "$TMP/here/bin/terraform"; native 1.16.3 "$TMP/here/terraform"
WHERE="$TMP/here"
t_rel() { local x; for x in "bin:" ".:" ":" "./bin:"; do res "$x$TMP/n/1.17.0:$SYS"; isno relative-path "no absolute path" && [ ! -s "$TMP/started" ] || { echo "$x $ST $A $B"; return 1; }; done; }
t_rel; check "terraform found through bin, . or an empty entry is refused, and none is started" $?
WHERE="$TMP"
t_relunused() { local x; for x in "~/.dotnet/tools:$TMP/n/1.17.0:$SYS" ":$TMP/n/1.17.0:$SYS" "$TMP/n/1.17.0:$SYS:" "nosuch:$TMP/n/1.17.0::$SYS"; do res "$x"; is 1.17.0 "$TMP/n/1.17.0/terraform" || { echo "$x $ST $A $B"; return 1; }; done; }
t_relunused; check "a relative or empty entry that holds no terraform changes nothing" $?
WHERE="$TMP/here"; res "$TMP/n/1.17.0:$SYS:."; WHERE=
check "a relative entry behind the terraform that is found changes nothing" "$(is 1.17.0 "$TMP/n/1.17.0/terraform"; echo $?)"

# --- the version managers. Each stub logs its directory; ANSWER is its default version, a pin its
# variable. The ones that are native programs, with the marks of the real ones: asdf, mise and tenv.
cat > "$TMP/mgr.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static const char *mark = MARK;
int main(int argc, char **argv) {
  char d[4096]; const char *v = getenv(PIN); FILE *f = fopen(LOG, "a");
  if (f) { fprintf(f, "%s %s %s\n", NAME, getcwd(d, sizeof d), argc > 2 ? argv[2] : "-"); fclose(f); }
  if (!v || !*v) v = getenv("ANSWER");
  if (argc < 3 || !mark || !v || !*v) return 1;
  if (!strcmp(NAME, "tenv")) { printf("Terraform %s will be run from this directory.\n", v); return 0; }
  if (strcmp(argv[1], "which") || (strcmp(v, "1.16.3") && strcmp(v, "1.17.0") && strcmp(v, "2.0.0"))) return 1;
  printf("%s/%s/terraform\n", N, v); return 0;
}
EOF
manager() { # name, file, variable of a pin, mark
  mkdir -p "${2%/*}" && cc -DNAME="\"$1\"" -DPIN="\"$3\"" -DMARK="\"$4\"" -DLOG="\"$TMP/asked\"" -DN="\"$TMP/n\"" -o "$2" "$TMP/mgr.c"
}
gomark() { printf '\\npath\\tgithub.com/%s\\n' "$1"; } # as the build information of a Go program names its command
# tfenv, as a clone, through a link to it, and as Homebrew installs it
script "$TMP/tfenv/bin/tfenv" <<EOF
#!/bin/bash
echo "tfenv \$PWD \$*" >> "$TMP/asked"; [ "\$1" = version-name ] || exit 1
v="\${TFENV_TERRAFORM_VERSION:-\${ANSWER:-}}"; [ -n "\$v" ] || { echo "tfenv: [ERROR] Version could not be resolved" >&2; exit 1; }; echo "\$v"
EOF
script "$TMP/tfenv/bin/terraform" <<EOF
#!/usr/bin/env bash
echo shim >> "$TMP/started"
EOF
script "$TMP/tfenv/libexec/tfenv-version-name" < /dev/null
for v in 1.16.3 1.17.0; do native $v "$TMP/tfenv/versions/$v/terraform"; done
mkdir -p "$TMP/linked"; ln -s ../tfenv/bin/terraform "$TMP/linked/terraform"
mkdir -p "$TMP/cellar/libexec" "$TMP/xdg/tfenv"; cp "$TMP/tfenv/bin/"* "$TMP/tfenv/libexec/"* "$TMP/cellar/libexec/"; cp -R "$TMP/tfenv/versions" "$TMP/xdg/tfenv/"
for f in terraform tfenv tfenv-version-name; do
  printf '#!/bin/bash\nTFENV_CONFIG_DIR="${TFENV_CONFIG_DIR:-${XDG_CONFIG_HOME:-${HOME}/.config}/tfenv}" exec "%s"  "$@"\n' "$TMP/cellar/libexec/$f" | script "$TMP/cellar/bin/$f"
done
# The resolver knows tfenv's shim by its content, which is not copied here: the runs below use a copy
# of it that knows the stub's too.
cp "${TR%/*}/facts-resolve.sh" "$TMP/facts-resolve.sh"
perl -pe 's/^(TFENV_SHIMS=")/${1}'"$(git hash-object --no-filters "$TMP/tfenv/bin/terraform")"' /' "$TR" > "$TMP/knows.sh"; SHIPPED=$TR
RS=; res "$TMP/tfenv/bin:$SYS" "" ANSWER=1.17.0
check "tfenv: a shim whose content no known release ships is refused" "$(isno ambiguous "looks like a shim of tfenv" && [ ! -s "$TMP/asked" ]; echo $?)"
TR="$TMP/knows.sh"; check "the copy that knows the stub's shim differs from the resolver by that alone" "$([ "$(diff "$SHIPPED" "$TR" | grep -c '^>')" = 1 ]; echo $?)"
# asdf, the Go program and the bash one before it
manager asdf "$TMP/asdf/bin/asdf" ASDF_TERRAFORM_VERSION "$(gomark asdf-vm/asdf/cmd/asdf)"
printf '#!/usr/bin/env bash\n# asdf-plugin: terraform 1.17.0\n# asdf-plugin: terraform 1.16.3\nexec asdf exec "terraform" "$@"' | script "$TMP/asdf/shims/terraform"
script "$TMP/asdfold/bin/asdf" <<EOF
#!/bin/bash
echo "asdf \$PWD \$*" >> "$TMP/asked"; [ "\$1 \$2" = "which terraform" ] || exit 1
v="\${ASDF_TERRAFORM_VERSION:-\${ANSWER:-}}"; [ -x "$TMP/n/\$v/terraform" ] && echo "$TMP/n/\$v/terraform" || { echo "No version is set"; exit 1; }
EOF
script "$TMP/asdfold/lib/commands/command-exec.bash" < /dev/null
printf '#!/usr/bin/env bash\n# asdf-plugin: terraform 1.17.0\nexec %s exec "terraform" "$@" # asdf_allow: '"' asdf '"'\n' "$TMP/asdfold/bin/asdf" | script "$TMP/asdfold/shims/terraform"
# mise answers by its own name; its shim is a link to it. tenv's terraform is a native proxy beside tenv.
manager mise "$TMP/mise/bin/mise" MISE_TERRAFORM_VERSION https://mise.jdx.dev/configuration.html
mkdir -p "$TMP/mise/shims"; ln -s ../bin/mise "$TMP/mise/shims/terraform"
manager tenv "$TMP/tenv/bin/tenv" TFENV_TERRAFORM_VERSION "$(gomark tofuutils/tenv/v4/cmd/tenv)"
native 9.9.9 "$TMP/tenv/bin/terraform" "$(gomark tofuutils/tenv/v4/cmd/terraform)"
for v in 1.16.3 1.17.0; do native $v "$TMP/tenvroot/Terraform/$v/terraform"; done

clone pin .terraform-version 1.16.3; clone tools .tool-versions 'terraform 1.16.3'
mgr() { # manager: MP, its PATH; MB, its binary of a version; ME, one more assignment
  MP="$TMP/$1/shims:$TMP/$1/bin:$SYS"; MB="$TMP/n"; ME="NOTE=1"
  case "$1" in
    tfenv) MP="$TMP/tfenv/bin:$SYS"; MB="$TMP/tfenv/versions" ;; linked) MP="$TMP/linked:$SYS"; MB="$TMP/tfenv/versions" ;;
    cellar) MP="$TMP/cellar/bin:$SYS"; MB="$TMP/xdg/tfenv/versions"; ME="XDG_CONFIG_HOME=$TMP/xdg" ;;
    asdf | asdfold) ME="ASDF_DATA_DIR=$TMP/$1" ;; tenv) MP="$TMP/tenv/bin:$SYS"; MB="$TMP/tenvroot/Terraform"; ME="TENV_ROOT=$TMP/tenvroot" ;;
  esac
}
t_mgr() { # manager: its default, then the root pin, then neither
  mgr "$1"
  res "$MP" "$TMP/pin" "$ME" ANSWER=1.17.0; is 1.17.0 "$MB/1.17.0/terraform" || { echo "default: $ST $A $B"; return 1; }
  # asked once, in the empty directory, and no shim or proxy was started
  [ "$(wc -l < "$TMP/asked" | tr -d ' ')" = 1 ] && grep -F " $TMP/e$N " "$TMP/asked" > /dev/null && ! grep -v "^$MB/1.17.0/terraform\$" "$TMP/started" > /dev/null || { echo "asked"; cat "$TMP/asked" "$TMP/started"; return 1; }
  local c; for c in pin tools; do res "$MP" "$TMP/$c" "$ME"; is 1.16.3 "$MB/1.16.3/terraform" || { echo "$c: $ST $A $B"; return 1; }; done
  res "$MP" "" "$ME"; isno no-default "terraform is a shim of" || { echo "neither: $ST $A $B"; return 1; }
  res "$MP" "$TMP/absent" "$ME"; isno no-default "Set a default version"
}
for m in tfenv linked cellar asdf asdfold mise tenv; do
  t_mgr $m; check "$m: its default version, else the installed version the clone's root pins, else none" $?
done
# What a pin may not do: name a path, a range, a second word, or a version that is not installed.
i=0
for x in ".tool-versions|terraform path:./evil" ".tool-versions|terraform 1.16.3 path:./evil" ".terraform-version|latest:^1" ".terraform-version|../../n/1.16.3" ".tool-versions|terraform 1.0.0"; do
  i=$((i + 1)); clone "bad$i" "${x%%|*}" "${x#*|}"
  s=0; for m in tfenv asdf mise tenv; do mgr $m; res "$MP" "$TMP/bad$i" "$ME"; isno no-default "" || s=1; done
  check "the pin \"${x#*|}\" in ${x%%|*} selects nothing with any manager" $s
done
# Another manager on PATH is never asked for a shim that is not its own.
t_other() { res "$TMP/asdf/shims:$TMP/asdf/bin:$TMP/mise/bin:$SYS" "" "ASDF_DATA_DIR=$TMP/asdf" ANSWER=; isno no-default "shim of asdf" && ! grep '^mise' "$TMP/asked" > /dev/null &&
  { res "$TMP/wrap:$TMP/mise/bin:$TMP/tenv/bin:$SYS" "" ANSWER=1.17.0; isno unknown-file "$TMP/wrap/terraform" && [ ! -s "$TMP/asked" ]; }; }
t_other; check "mise on PATH is not asked about asdf's shim or an unknown script" $?
# A manager whose answer is no native terraform of that version
script "$TMP/n/2.0.0/terraform" <<EOF
#!/bin/sh
echo script >> "$TMP/started"; echo '{"terraform_version":"2.0.0"}'
EOF
t_answer() { mgr asdf; res "$MP" "" "$ME" ANSWER=2.0.0; isno no-default "" && [ ! -s "$TMP/started" ]; }
t_answer; check "a manager that names a script is refused, and the script is not started" $?
native 1.16.3 "$TMP/tfenv/versions/1.18.0/terraform"
t_lie() { mgr tfenv; res "$MP" "" ANSWER=1.18.0; isno no-default "" && { res "$MP" "" ANSWER=../../n/1.17.0; isno no-default ""; }; }
t_lie; check "tfenv: a binary of another version than the one named, or a version that is a path, is refused" $?
res "$TMP/asdf/shims:$SYS" "" ANSWER=1.17.0; check "a shim whose manager is not found is refused" "$(isno no-manager "asdf itself is not found"; echo $?)"

# A file that only looks like a shim is ambiguous: nothing is started and no manager is asked. A
# wrapper that starts 1.16.3 beside a tfenv that selects 1.17.0 is the reproduction.
wrapper() { printf '#!/bin/sh\necho wrapper >> "%s"\nexec "%s" "$@"\n' "$TMP/started" "$TMP/n/1.16.3/terraform" | script "$1"; }
wrapper "$TMP/w1/terraform"; ln -s "$TMP/tfenv/bin/tfenv" "$TMP/w1/tfenv"
wrapper "$TMP/w2/terraform"; cp "$TMP/tfenv/bin/tfenv" "$TMP/w2/tfenv"
cp -R "$TMP/tfenv" "$TMP/w3"; wrapper "$TMP/w3/bin/terraform"
cp -R "$TMP/cellar" "$TMP/w4"
mkdir -p "$TMP/w5"; cp "$TMP/tfenv/bin/"* "$TMP/w5/"
t_nottfenv() { local x; for x in w1 w2 w3/bin w4/bin w5; do res "$TMP/$x:$SYS" "" ANSWER=1.17.0; ambiguous || { echo "$x $ST $A $B"; return 1; }; done
  res "$TMP/tfenv/bin:$SYS" "" ANSWER=1.17.0 "TFENV_ROOT=$TMP/w3"; ambiguous; }
ambiguous() { isno ambiguous "looks like a shim of" && [ ! -s "$TMP/started" ] && [ ! -s "$TMP/asked" ]; }
t_nottfenv; check "a script beside tfenv, in its place, or a shim outside its installation is no shim of tfenv" $?
printf '#!/usr/bin/env bash\n[ ! -f main.tf ] || exec "%s" "$@"\nexec asdf exec "terraform" "$@"\n' "$TMP/n/1.16.3/terraform" | script "$TMP/w6/shims/terraform"
script "$TMP/w7/asdf" < "$TMP/asdfold/bin/asdf"
t_notasdf() {
  res "$TMP/w6/shims:$TMP/asdf/bin:$SYS" "" ANSWER=1.17.0 "ASDF_DATA_DIR=$TMP/w6"; ambiguous || return 1 # more than asdf writes
  res "$TMP/asdf/shims:$TMP/asdf/bin:$SYS" "" ANSWER=1.17.0 "ASDF_DATA_DIR=$TMP/asdfold"; ambiguous || return 1 # another data directory
  res "$TMP/asdf/shims:$TMP/w7:$SYS" "" ANSWER=1.17.0 "ASDF_DATA_DIR=$TMP/asdf"; ambiguous # an asdf that is none
}
t_notasdf; check "a script with more than asdf writes, outside its data directory, or for another asdf is no shim of asdf" $?
native 1.16.3 "$TMP/w8/mise"; ln -s mise "$TMP/w8/terraform"
t_notmise() { res "$TMP/w8:$SYS" "" ANSWER=1.17.0; ambiguous; }
t_notmise; check "a link to a file named mise that is not mise is no shim of mise" $?
native 1.16.3 "$TMP/w9/terraform" "$(gomark tofuutils/tenv/v4/cmd/terraform)"; script "$TMP/w9/tenv" < "$TMP/asdfold/bin/asdf"
native 1.16.3 "$TMP/w10/terraform" 'see github.com/tofuutils/tenv/v4'; cp "$TMP/tenv/bin/tenv" "$TMP/w10/tenv"
t_nottenv() { local x; for x in w9 w10; do res "$TMP/$x:$SYS" "" ANSWER=1.17.0 "TENV_ROOT=$TMP/tenvroot"; ambiguous || { echo "$x $ST $A $B"; return 1; }; done; }
t_nottenv; check "a proxy beside a tenv that is none, or a program that only names tenv, is no shim of tenv" $?

# A manager that hangs in a child of its own, which holds the output open: ended with its child, asked
# once, and the answer comes in time. A copy with a limit of 2 seconds.
script "$TMP/hang/bin/tfenv" <<EOF
#!/bin/sh
echo "tfenv \$*" >> "$TMP/asked"; sleep 23.$$; echo 1.17.0
EOF
cp "$TMP/tfenv/bin/terraform" "$TMP/hang/bin/terraform"; script "$TMP/hang/libexec/tfenv-version-name" < /dev/null
sed 's/^LIMIT=10$/LIMIT=2/' "$TR" > "$TMP/quick.sh"
pkill_own() { left_pids | while read -r p; do kill -KILL "$p"; done; } # what a mutation left, by its exact pid
left_pids() { ps -Ao pid,command | grep -F "sleep 23.$$" | grep -v grep | awk '{print $1}'; }
left_alive() { ps -Ao command | grep -F "sleep 23.$$" | grep -v grep; }
t_hang() {
  local t=$SECONDS; res "$TMP/hang/bin:$SYS" "$TMP/pin"
  isno manager-timeout "gave no answer in" && [ $((SECONDS - t)) -le 8 ] && [ "$(wc -l < "$TMP/asked" | tr -d ' ')" = 1 ] && [ -z "$(left_alive)" ]
}
RS="$TMP/quick.sh"; t_hang; check "a manager that hangs is ended with its child and asked once" $?; RS=
# A resolver that is killed with its own process group, as verify-pass.sh does when it is stopped or its
# budget is spent, leaves no manager behind.
t_killed() { # a directory of PATH
  local p n=0; mkdir -p "$TMP/k"; rm -f "$TMP/k/"* ; : > "$TMP/asked"
  PATH="$1:$SYS" perl -e 'setpgrp(0, 0); exec @ARGV' bash "${RS:-$TR}" "$TMP/k" > /dev/null 2>&1 & p=$!
  while [ -z "$(left_alive)" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
  [ -n "$(left_alive)" ] || return 2 # it never started: the case proves nothing
  kill -KILL -- "-$p"; wait "$p" 2> /dev/null; n=0
  while [ -n "$(left_alive)" ] && [ $n -lt 20 ]; do sleep 0.1; n=$((n + 1)); done
  [ -z "$(left_alive)" ]
}
t_killed "$TMP/hang/bin" 2> /dev/null; check "a resolver that is killed leaves no manager behind" $?
printf '#include <unistd.h>\nint main(void) { execl("/bin/sleep", "sleep", "23.%s", (char *)0); return 1; }\n' "$$" > "$TMP/sleeps.c"
mkdir -p "$TMP/hangtf"; cc -o "$TMP/hangtf/terraform" "$TMP/sleeps.c"
t_killed "$TMP/hangtf" 2> /dev/null; check "a resolver that is killed leaves no terraform it asked for its version behind" $?
# A capture that fails is no answer, whatever it holds: facts_run with status 126 after a whole one.
sed 's/^LIMIT=10$/LIMIT=10; eval "real_$(declare -f facts_run)"; facts_run() { real_facts_run "$@"; case "$*" in *"$FAILS"*) return 126 ;; esac; }/' "$TR" > "$TMP/fails.sh"
t_failed() {
  res "$TMP/n/1.17.0:$SYS" "" "FAILS=version -json"; isno no-version "prints no terraform version" || return 1
  res "$TMP/tfenv/bin:$SYS" "" "FAILS=version-name" ANSWER=1.17.0; isno no-default "" || return 1
  res "$TMP/n/1.17.0:$SYS" "" "FAILS=nothing"; is 1.17.0 "$TMP/n/1.17.0/terraform"
}
RS="$TMP/fails.sh"; t_failed; check "an answer whose capture failed is none, from terraform and from a manager" $?; RS=
# Two answers are none, and an answer that cannot be written is no exit 0.
script "$TMP/two.sh" <<'EOF'
#!/bin/sh
echo '{"terraform_version":"1.16.3"}'; echo '{"terraform_version":"1.17.0"}'
EOF
mkdir -p "$TMP/two"; bash "$SRC/tests/native-stub/make.sh" "$TMP/two.sh" "$TMP/two/terraform"
res "$TMP/two:$SYS"; check "a terraform that prints two answers has no version" "$(isno no-version ""; echo $?)"
mkdir -p "$TMP/w"; check "an answer that cannot be written is status 2" "$(PATH="$TMP/n/1.17.0:$SYS" bash "$TR" "$TMP/w" 2> /dev/null >&-; [ $? = 2 ]; echo $?)"
# The usual case starts no manager, with every one of them on PATH.
t_main() {
  res "$TMP/l2:$TMP/tfenv/bin:$TMP/asdf/bin:$TMP/mise/bin:$TMP/tenv/bin:$SYS" "$TMP/pin" ANSWER=1.16.3
  is 1.17.0 "$TMP/n/1.17.0/terraform" && [ ! -s "$TMP/asked" ] && [ "$(wc -l < "$TMP/started" | tr -d ' ')" = 1 ]
}
t_main; check "a native terraform starts no manager, and itself once" $?
check "the empty directory stays empty" "$([ -z "$(ls -A "$TMP/e$N")" ]; echo $?)"

# --- MTF_TERRAFORM, the user's own word
t_set() {
  res "$TMP/wrap:$SYS" "" "MTF_TERRAFORM=$TMP/l2/terraform"; is 1.17.0 "$TMP/n/1.17.0/terraform" || return 1
  WHERE="$TMP/here"; res ".:$SYS" "" "MTF_TERRAFORM=$TMP/n/1.17.0/terraform"; WHERE=; is 1.17.0 "$TMP/n/1.17.0/terraform" || return 1
  res "$SYS" "" "MTF_TERRAFORM=$TMP/n/1.17.0/terraform"; is 1.17.0 "$TMP/n/1.17.0/terraform"
}
t_set; check "MTF_TERRAFORM is taken over a wrapper, a relative entry and no terraform at all" $?
t_setbad() { local x; for x in n/1.17.0/terraform "$TMP/nosuch" "$TMP/n" "$TMP/a${NT}b/terraform" "$TMP/tfenv/bin/terraform" "$TMP/asdf/shims/terraform" "$TMP/mise/shims/terraform" "$TMP/tenv/bin/terraform" /bin/ls; do
  res "$TMP/n/1.16.3:$SYS" "" "MTF_TERRAFORM=$x" ANSWER=1.17.0; isno setting-unusable "MTF_TERRAFORM" || { echo "$x $ST $A $B"; return 1; }; done; }
# The reproduction: a wrapper that answers 1.16.3 here and runs 1.17.0 in an example.
t_setwrap() { res "$TMP/n/1.16.3:$SYS" "" "MTF_TERRAFORM=$TMP/wrap/terraform"; isno setting-unusable "that is no native executable" && [ ! -s "$TMP/started" ]; }
t_setwrap; check "MTF_TERRAFORM that names a script is refused, and the script is not started" $?
t_setbad; check "MTF_TERRAFORM that is relative, missing, a directory, a manager's shim or no terraform is refused, with no fallback" $?
mkdir -p "$TMP/full"; : > "$TMP/full/x"
check "a directory that is not empty is a usage error" "$(PATH="$TMP/n/1.17.0:$SYS" bash "$SHIPPED" "$TMP/full" > /dev/null 2>&1; [ $? = 2 ]; echo $?)"

# --- the negative self-check: each weakened copy must fail its case
mut() { # name, perl substitution, case...
  local n=$1; perl -0pe "$2" "$TR" > "$TMP/mut.sh"; shift 2
  RS="$TMP/mut.sh"; "$@" > /dev/null 2>&1; local s=$?; RS=; WHERE=
  check "self-check: $n is caught" "$(! cmp -s "$TR" "$TMP/mut.sh" && bash -n "$TMP/mut.sh" && [ "$s" != 0 ]; echo $?)"
}
mut "a limit that ends the manager alone" 's/^LIMIT=10$/LIMIT=2/m; s/FACTS_RUN_NOERR=1 facts_run "\$LIMIT" 65536 perl -e "\$WATCH_PL" \$\$ "\$C" "\$\@"/perl -e "alarm 2; exec \\\@ARGV" "\$C" "\$\@"/' t_hang
mut "a manager that outlives the resolver" 's/perl -e "\$WATCH_PL" \$\$ "\$C"/"\$C"/' t_killed "$TMP/hang/bin"; pkill_own
mut "a terraform that outlives the resolver" 's/perl -e "\$WATCH_PL" \$\$ env -i/env -i/' t_killed "$TMP/hangtf"; pkill_own
mut "a script beside tfenv taken as its shim" 's/^own \|\| no ambiguous[^\n]*\n//m' t_nottfenv
mut "a shim of tfenv known by its place alone" 's/\*" \$d "\*\) ;; \*\) false ;; esac/*) ;; esac/' t_nottfenv
mut "a script known as asdf's by its last line" 's/  d="\$\(grep -vE [^\n]*\n/  d="\$(tail -n 1 "\$R")"\n/' t_notasdf
mut "any file named mise taken as mise" 's/marked "\$C" .https[^\n]* ;;/: ;;/' t_notmise
mut "a program that names tenv taken as its proxy" 's/gopath "\$R" [^&]*&& //' t_nottenv
mut "any tenv taken as tenv" 's/ && gopath "\$\(real "\$C"\)" [^;]*;;/ ;;/' t_nottenv
mut "a script taken in MTF_TERRAFORM" 's/  native "\$R" \|\| no setting-unusable[^\n]*\n//' t_setwrap
mut "a path cleaned like a message" 's/"\$1" "\$2" "\$3" \|\| exit 2;/"\$1" "\$2" "\$(printf %s "\$3" | LC_ALL=C tr -c " -~" "?")";/' t_bytes
mut "a delimiter kept in a path" 's/ && \$r !~ [^;]*?\]\/(?=\x27)//' t_delim
mut "a script taken as the binary" 's/  native "\$R" \|\| no unknown-file[^\n]*\n//' t_wrap
mut "a relative entry not looked at" 's/\|\| REL=\$\{p:-an empty entry\}/|| :/' t_rel
mut "every relative entry refused" 's/\[ -n "\$F\$REL" \] \|\| ! exe "\$CALLER\/\$\{p:-\.\}\/terraform" \|\| REL/REL/' t_relunused
mut "mise asked for any shim" 's/(\n    \[ -z "\$c" \] \|\| echo "asdf \$c")/$1\n    ! command -v mise > \/dev\/null || echo "mise \$(command -v mise)"/' t_other
mut "tenv's proxy taken as the binary" 's/github\.com\/tofuutils\/tenv\//no-such-text/' t_mgr tenv
mut "mise's shim taken as the binary" 's/= mise \]; then echo/= none ]; then echo/' t_mgr mise
mut "a manager's script taken" 's/exe "\$b" && native "\$b"/exe "\$b"/' t_answer
mut "a version other than the one named taken" 's/  \[ -z "\$v" \] \|\| \[ "\$v" = "\$V" \] \|\| return 1\n//' t_lie
mut "the root pin not read" 's/ && \[ -n "\$CLONE" \] &&/ \&\& false \&\&/' t_mgr asdf
mut "a shim accepted in MTF_TERRAFORM" 's/  \[ -z "\$\(manager "\$MTF_TERRAFORM"[^\n]*\n//; s/  native "\$R" \|\| no setting-unusable[^\n]*\n//' t_setbad

[ "$fails" = 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" = 0 ]
