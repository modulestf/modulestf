#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for the verification pass script of terraform-module-pr-review, run under bash
# and under zsh, with terraform stubbed. No network.
# Run: tests/verify-pass-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
VP="$SRC/.agents/skills/terraform-module-pr-review/references/verify-pass.sh"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/verify-pass-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'chmod -R u+w "$TMP" 2> /dev/null; rm -rf "$TMP"' EXIT
fails=0
# The mutated copies of the script below source the resolver from their own directory.
cp "${VP%/*}/facts-resolve.sh" "$TMP/facts-resolve.sh"
cp "${VP%/*}/tf-resolve.sh" "$TMP/tf-resolve.sh"
cp "${VP%/*}/module-files.jq" "$TMP/module-files.jq"
LP="${VP%/*}/ladder-pass.sh"
cp "$LP" "$TMP/ladder-pass.sh"

check() { # name, command status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
q() { jq -e "$2" "$1" > /dev/null 2>&1; echo $?; } # results file, jq test

# The stub keys its behaviour on marker files in the example directory, logs each call, and
# logs any credential or inherited terraform setting it can see.
mkdir -p "$TMP/bin" "$TMP/none" "$TMP/planted"
bash "$SRC/tests/sandbox-stub/make.sh" "$TMP/bin"
PLANT="$(cd "$(dirname "$0")" && pwd -P)/hostile-git/plant.sh"
cat > "$TMP/bin/terraform" <<EOF
#!/bin/sh
# provider code of the head writes the clone's .git (hostile-git/plant.sh)
[ ! -f "$TMP/plant.on" ] || case "\$(git rev-parse --show-toplevel)" in */clone) sh "$PLANT" "\$(git rev-parse --show-toplevel)" "$TMP/planted" "\$(cat "$TMP/plant.on")" ;; esac
echo "\${PWD##*/} \$*" >> "$TMP/tf.log"
# tf-resolve.sh asks for its version, with a new empty directory as its home
case "\$HOME" in */tfr.??????) echo '{"terraform_version":"1.9.8"}'; exit 0 ;; esac
# every variable name terraform gets, but the ones this shell sets itself
perl -e 'print join(" ", shift, grep { !/\A(PWD|OLDPWD|SHLVL|_)\z/ } sort keys %ENV), "\n"' "\$1" >> "$TMP/env.log"
EXPECT_CACHE="\${TF_DATA_DIR%/verify/data/*}/plugin-cache"
# in the sandbox of ladder-pass.sh, whose home is its own scratch, no cache and no netrc are named
case "\$HOME" in */verify/sandbox.??????/scratch/home) boxed=1 ;; *) boxed= ;; esac
[ -n "\$boxed" ] || [ "\$TF_PLUGIN_CACHE_DIR" = "\$EXPECT_CACHE" ] || echo "cache \$TF_PLUGIN_CACHE_DIR" >> "$TMP/leak.log"
[ "\$TF_CLI_CONFIG_FILE" = /dev/null ] || [ "\$TF_CLI_CONFIG_FILE" = "\${EXPECT_CACHE%/plugin-cache}/verify/mirror.tfrc" ] \\
  || echo "cli config \$TF_CLI_CONFIG_FILE" >> "$TMP/leak.log"
# the acquired provider tree's configuration: logged with its command, and kept for the test
if [ "\$TF_CLI_CONFIG_FILE" != /dev/null ]; then
  echo "\${PWD##*/} \$1" >> "$TMP/mirror.log"; cp "\$TF_CLI_CONFIG_FILE" "$TMP/mirror.seen"
fi
[ -n "\$boxed" ] || [ "\$NETRC" = /dev/null ] || echo "netrc \$NETRC" >> "$TMP/leak.log"
[ -n "\$boxed" ] || [ "\$HOME" = "\${EXPECT_CACHE%/plugin-cache}/verify/home" ] || echo "home \$HOME" >> "$TMP/leak.log"
h="\$(git config --get credential.helper)"; [ -n "\$boxed" ] || [ -z "\$h" ] || echo "credential helper \$h" >> "$TMP/leak.log"
echo "\${TMPDIR:-}" >> "$TMP/tmpdir.log"
echo "\$PWD \$1 \${TF_DATA_DIR:-none}" >> "$TMP/dd.log"
case "\$1" in
version) # an example with version.other is one where the file named starts another terraform
  if [ -f version.other ]; then echo '{"terraform_version":"1.5.7"}'; else echo '{"terraform_version":"1.9.8","platform":"darwin_arm64"}'; fi ;;
init)
  # an init with the acquired tree fails
  if [ "\$TF_CLI_CONFIG_FILE" != /dev/null ] && [ -f "$TMP/mirror.absent" ]; then
    printf 'Error: Failed to query available provider packages\n\nhashicorp/aws: no available releases match the given constraints >= 6.80.0\n'; exit 1
  fi
  # as terraform does: the data directory, and a lock file in the working directory
  mkdir -p "\${TF_DATA_DIR:-.terraform}/modules"
  [ -e .terraform.lock.hcl ] || echo '# generated' > .terraform.lock.hcl
  if [ -f init.both ]; then
    printf 'Error: Failed to query available provider packages\n\nGet "https://registry.example.invalid/x": dial tcp: no route\n\nError: Unsupported argument\n\n  on main.tf line 1, in module "b":\n   1: module "b" { bogus = 1 }\n'; exit 1
  fi
  if [ -f init.slow ]; then
    (sleep 3; : > "$TMP/survivor") &
    sleep 30
  fi
  if [ -f init.big ]; then head -c 1100000 /dev/zero | tr '\0' x; sleep 30; fi
  if [ -f init.env ]; then
    printf 'Error: Failed to install provider\n\nfailed to instantiate provider "aws": operation not permitted\n'; exit 1
  fi
  if [ -f init.net ]; then
    h="\$(cat init.net)"
    printf 'Error: Failed to download module\n\nGet "https://%s/x": dial tcp: lookup %s: no such host\n' "\$h" "\$h"; exit 1
  fi
  if [ -f init.fail ]; then
    printf 'Error: Unsupported argument\n\n  on main.tf line 1, in module "b":\n   1: module "b" { bogus = 1 }\n'; exit 1
  fi ;;
validate)
  # A provider plugin socket at \$TMPDIR/plugin<10 digits> over macOS's 103 bytes fails as
  # terraform 1.17 fails it
  if [ \${#TMPDIR} -gt 86 ]; then
    printf 'Error: Failed to load plugin schemas\n\nError while loading schemas for plugin components: Failed to obtain provider schema: Could not load the schema for provider registry.terraform.io/hashicorp/aws: failed to instantiate provider "registry.terraform.io/hashicorp/aws" to obtain schema: Unrecognized remote plugin message:\n'; exit 1
  fi
  if [ -f validate.both ]; then
    printf 'Error: Failed to query available provider packages\n\nGet "https://registry.example.invalid/x": dial tcp: no route\n\nError: Unsupported argument\n\n  on main.tf line 1, in module "b":\n   1: module "b" { bogus = 1 }\n'; exit 1
  fi
  if [ -f validate.slow ]; then (sleep 6; : > "$TMP/survivor") & sleep 30; fi
  # output of an exact size, half on each stream, and a validate that is killed
  if [ -f validate.size ]; then n=\$(cat validate.size); head -c \$((n / 2)) /dev/zero | tr '\0' x; head -c \$((n - n / 2)) /dev/zero | tr '\0' x >&2; exit 0; fi
  if [ -f validate.own125 ]; then exit 125; fi
  if [ -f validate.kill ]; then kill -KILL \$\$; fi
  # the errors of the dependency graph, as terraform 1.17, 1.5 and both print them
  if [ -f validate.cycle ]; then printf '\nError: Cycle:\n  local.a (expand)\n  local.b (expand)\n\n'; exit 1; fi
  if [ -f validate.cycle5 ]; then printf '\nError: Cycle: local.b (expand), local.a (expand)\n\n'; exit 1; fi
  if [ -f validate.self ]; then printf '\nError: Self reference: local.a (expand)\n\n'; exit 1; fi
  if [ -f validate.unlocated ]; then
    printf 'Error: Required plugins are not installed\n\nThe installed provider plugins are not consistent.\n'; exit 1
  fi
  if [ -f validate.fail ]; then
    printf 'Error: Missing required argument\n\n  on main.tf line 1:\n   1: dial tcp\n'; exit 1
  fi ;;
esac
exit 0
EOF
unset MTF_TERRAFORM # tests/tf-resolve-test.sh has the setting and the version managers
bash "$(cd "$(dirname "$0")" && pwd -P)/native-stub/make.sh" "$TMP/bin/terraform" "$TMP/bin/terraform" || exit 1

# mtf-facts affected, stubbed: logs its arguments and prints facts.out, or fails.
mkdir -p "$TMP/facts"
# version --json prints facts.version when that file exists; else it fails as a release before
# the version report does.
cat > "$TMP/facts/mtf-facts" <<EOF
#!/bin/sh
if [ "\$1" = version ]; then
  [ "\${2:-}" = --json ] || { echo v0.8.0; exit 0; }
  [ -f "$TMP/facts.version" ] || { echo 'mtf-facts: unknown flag: --json' >&2; exit 2; }
  cat "$TMP/facts.version"; exit 0
fi
echo "\$*" >> "$TMP/facts.log"
while [ \$# -gt 0 ]; do [ "\$1" = --diff ] && cp "\$2" "$TMP/facts-diff.json"; shift; done
case "\$(cat "$TMP/facts.mode" 2> /dev/null)" in
fail) echo boom >&2; exit 2 ;;
garbage) echo 'not json' ;;
*) cat "$TMP/facts.out" ;;
esac
EOF
chmod +x "$TMP/facts/mtf-facts"
REAL='["brokenbase","bump","bumpmajor","codeok","env","initfail","net","net2","newfail","regress"]'
AFFC="$TMP/pr-review.*/affected-cache"
fresh() { rm -rf $AFFC; } # the stub changed: no report of an earlier call stands
facts() { # jq program over the real example names -> facts.out; mode
  fresh; jq -n --argjson r "$REAL" "$1" > "$TMP/facts.out"; printf '%s' "${2:-}" > "$TMP/facts.mode"
}

# The upstream repository: a base commit and a head commit.
up="$TMP/upstream"
mkdir -p "$up"
git -C "$up" init -q
commit() { git -C "$up" add -A && git -C "$up" -c user.name=t -c user.email=t@example.invalid commit -qm "$1"; }
mk() { mkdir -p "$(dirname "$up/$1")" && printf '%s\n' "$2" > "$up/$1"; }
mk main.tf 'resource "aws_s3_bucket" "this" {}'
for d in regress brokenbase bump bumpmajor; do mk "examples/$d/main.tf" 'module "b" { source = "../../" }'; done
mk examples/regress/.terraform.lock.hcl '# committed'
: > "$up/examples/brokenbase/validate.fail"
mk examples/bump/versions.tf 'terraform {
  required_version = ">= 1.5.7"
}'
mk examples/bumpmajor/versions.tf 'terraform {
  required_version = ">= 1.5.7"
}'
commit base
BASE="$(git -C "$up" rev-parse HEAD)"
for d in codeok newfail initfail env net net2; do mk "examples/$d/main.tf" 'module "b" { source = "../../" }'; done
: > "$up/examples/regress/validate.fail"
: > "$up/examples/newfail/validate.fail"
: > "$up/examples/initfail/init.fail"
: > "$up/examples/env/init.env"
mk examples/net/main.tf 'module "x" { source = "git::https://evil.example.invalid/x.git" }'
echo evil.example.invalid > "$up/examples/net/init.net"
echo other.example.invalid > "$up/examples/net2/init.net"
ln -s codeok "$up/examples/linked"
mk examples/brokenbase/main.tf 'module "b" { source = "../../" } # touched'
mk examples/bump/versions.tf 'terraform {
  required_version = ">= 1.9.0"
}'
mk examples/bumpmajor/versions.tf 'terraform {
  required_version = ">= 2.0"
}'
commit head
HEAD="$(git -C "$up" rev-parse HEAD)"

# The changed files list, as the REST files endpoint returns it.
f() { jq -cn --arg f "$1" --arg s "$2" --arg p "${3:-}" '{filename:$f, status:$s} + (if $p == "" then {} else {patch:$p} end)'; }
{
  f examples/codeok/main.tf added '@@ -0,0 +1 @@
+module "b" { source = "../../" }'
  f examples/regress/validate.fail added
  f examples/brokenbase/main.tf modified '@@ -1 +1 @@
-module "b" { source = "../../" }
+module "b" { source = "../../" } # touched'
  f examples/newfail/main.tf added
  f examples/initfail/main.tf added
  f examples/env/main.tf added
  f examples/net/main.tf added '@@ -0,0 +1 @@
+module "x" { source = "git::https://evil.example.invalid/x.git" }'
  f examples/net2/main.tf added
  f examples/linked added
  f examples/bump/versions.tf modified '@@ -1,3 +1,3 @@
 terraform {
-  required_version = ">= 1.5.7"
+  required_version   = ">= 1.9.0"
 }'
  f examples/bumpmajor/versions.tf modified '@@ -1,3 +1,3 @@
 terraform {
-  required_version = ">= 1.5.7"
+  required_version = ">= 2.0"
 }'
  f examples/README.md modified '@@ -1 +1 @@
-x
+y'
} | jq -s . > "$TMP/files.json"

newrun() { # a run directory holding a clone of upstream at the head
  R="$(mktemp -d "$TMP/pr-review.XXXXXX")"
  git clone -q "$up" "$R/clone"
  echo "$R"
}
d() { printf '.dirs[] | select(.dir == "examples/%s") | %s' "$1" "$2"; }

for sh in bash zsh; do
  # facts-resolve.sh, sourced: one line per binary state, the bounds of the version report,
  # and a binary inside a refused directory never run.
  FR="${VP%/*}/facts-resolve.sh"
  mkdir -p "$TMP/fr/bin" "$TMP/fr/refused"
  frstub() { printf '#!/bin/sh\n%s\n' "$1" > "$2/mtf-facts"; chmod +x "$2/mtf-facts"; }
  frline() { PATH="${1:-$TMP/fr/bin}:/usr/bin:/bin" "$sh" -c '. "$1"; facts_resolve "$2"; printf "%s|" "$FACTS_STATE"; facts_line' sh "$FR" "$TMP/fr/refused"; }
  frstub 'echo "{\"schema_version\":1,\"version\":\"v0.13.0\",\"features\":[\"flag:affected:module-root\",\"flag:profile-check:profile-dir\",\"claims-eval.plan-scope\"]}"' "$TMP/fr/bin"
  check "$sh: resolver: a binary with every feature is one plain line" "$([ "$(frline)" = "ok|mtf-facts: v0.13.0" ]; echo $?)"
  frstub 'echo "{\"schema_version\":1,\"version\":\"v0.11.1\",\"features\":[\"flag:profile-check:profile-dir\",\"claims-eval.plan-scope\"]}"' "$TMP/fr/bin"
  check "$sh: resolver: a binary one release too old names the feature and the release it needs" \
    "$([ "$(frline)" = "ok|mtf-facts: v0.11.1, missing flag:affected:module-root (v0.12.0 or later reports it); the steps that need it use their older path" ]; echo $?)"
  frstub 'echo "{\"schema_version\":1,\"version\":\"v0.23.8\",\"features\":[\"flag:affected:module-root\",\"flag:profile-check:profile-dir\"]}"' "$TMP/fr/bin"
  check "$sh: resolver: a binary that takes no scope on a plan claim names the feature and its release" \
    "$([ "$(frline)" = "ok|mtf-facts: v0.23.8, missing claims-eval.plan-scope (v0.24.0 or later reports it); the steps that need it use their older path" ]; echo $?)"
  for st in 'exit 126' 'exit 127' 'kill -9 $$' 'exit 255'; do
    frstub "[ \"\$2\" = --json ] && $st; echo v0.8.0" "$TMP/fr/bin"
    check "$sh: resolver: a version report that ends with $st is refused, not read as old" \
      "$(case "$(frline)" in refused*) echo 0 ;; *) echo 1 ;; esac)"
  done
  frstub '[ "$2" = --json ] && exit 1; echo v0.8.0' "$TMP/fr/bin"
  check "$sh: resolver: a release before the version report that exits 1 is still old" \
    "$(case "$(frline)" in old*) echo 0 ;; *) echo 1 ;; esac)"
  frstub '[ "$2" = --json ] && exit 2; echo v0.8.0' "$TMP/fr/bin"
  check "$sh: resolver: a release before the version report names its version and the one it needs" \
    "$([ "$(frline)" = "old|mtf-facts: v0.8.0, no feature report (v0.24.0 or later reports every feature this skill reads); every step uses its older path" ]; echo $?)"
  # A build from a commit reports a pseudo-version or "(devel)": the line prints it as reported, and
  # the features, never the version, decide what it can do.
  PSEUDO=v0.19.1-0.20261126120000-abcdef123456
  frstub "echo '{\"schema_version\":1,\"version\":\"$PSEUDO\",\"features\":[\"flag:affected:module-root\",\"flag:profile-check:profile-dir\",\"claims-eval.plan-scope\"]}'" "$TMP/fr/bin"
  check "$sh: resolver: a pseudo-version with every feature prints as reported" "$([ "$(frline)" = "ok|mtf-facts: $PSEUDO" ]; echo $?)"
  frstub 'echo "{\"schema_version\":1,\"version\":\"(devel)\",\"features\":[\"flag:profile-check:profile-dir\",\"claims-eval.plan-scope\"]}"' "$TMP/fr/bin"
  check "$sh: resolver: a (devel) build is judged by its features, not assumed new" \
    "$([ "$(frline)" = "ok|mtf-facts: (devel), missing flag:affected:module-root (v0.12.0 or later reports it); the steps that need it use their older path" ]; echo $?)"
  frstub "[ \"\$2\" = --json ] && exit 2; echo $PSEUDO" "$TMP/fr/bin"
  check "$sh: resolver: a pseudo-version before the version report prints as reported" \
    "$([ "$(frline)" = "old|mtf-facts: $PSEUDO, no feature report (v0.24.0 or later reports every feature this skill reads); every step uses its older path" ]; echo $?)"
  frstub 'echo "{\"schema_version\":1,\"version\":\"v0.13.0; rm -rf x\",\"features\":[]}"' "$TMP/fr/bin"
  check "$sh: resolver: a version that is not plain text is not printed" \
    "$(case "$(frline)" in "ok|mtf-facts: version unknown, missing "*) echo 0 ;; *) echo 1 ;; esac)"
  # A release before the version report whose plain version prints several lines gives no version,
  # even when one of the lines looks like one.
  frstub '[ "$2" = --json ] && exit 2; printf "%s\n" "version info" unknown "built from source"' "$TMP/fr/bin"
  check "$sh: resolver: a plain version of several lines is not a version" \
    "$([ "$(frline)" = "old|mtf-facts: version unknown, no feature report (v0.24.0 or later reports every feature this skill reads); every step uses its older path" ]; echo $?)"
  frstub '[ "$2" = --json ] && exit 2; printf "%s\n" v0.8.0 "built from source"' "$TMP/fr/bin"
  check "$sh: resolver: a plain version of two lines, one of them a version, is not a version" \
    "$([ "$(frline)" = "old|mtf-facts: version unknown, no feature report (v0.24.0 or later reports every feature this skill reads); every step uses its older path" ]; echo $?)"
  perl -0pe 's/          \*"\n"\*\) ;;\n//' "$FR" > "$TMP/fr-ml.sh"
  check "$sh: resolver: the mutation that takes a several-line plain version is caught" \
    "$( ! cmp -s "$FR" "$TMP/fr-ml.sh" && [ "$(PATH="$TMP/fr/bin:/usr/bin:/bin" "$sh" -c '. "$1"; facts_resolve; echo "$FACTS_VERSION"' sh "$FR")" = "" ] \
      && [ "$(PATH="$TMP/fr/bin:/usr/bin:/bin" "$sh" -c '. "$1"; facts_resolve; echo "$FACTS_VERSION"' sh "$TMP/fr-ml.sh")" != "" ]; echo $?)"
  # The mutation that reads only vX.Y.Z as a version is caught by the pseudo-version case.
  perl -0pe 's/\^\[A-Za-z0-9\(\]\[A-Za-z0-9\.\+_\(\)-\]\{0,127\}\$/^v[0-9]+[.][0-9]+[.][0-9]+\$/' "$FR" > "$TMP/fr-ver.sh"
  frstub "echo '{\"schema_version\":1,\"version\":\"$PSEUDO\",\"features\":[]}'" "$TMP/fr/bin"
  check "$sh: resolver: the mutation that reads only vX.Y.Z as a version is caught" \
    "$( ! cmp -s "$FR" "$TMP/fr-ver.sh" && [ "$(PATH="$TMP/fr/bin:/usr/bin:/bin" "$sh" -c '. "$1"; facts_resolve; echo "$FACTS_VERSION"' sh "$FR")" = "$PSEUDO" ] \
      && [ "$(PATH="$TMP/fr/bin:/usr/bin:/bin" "$sh" -c '. "$1"; facts_resolve; echo "$FACTS_VERSION"' sh "$TMP/fr-ver.sh")" != "$PSEUDO" ]; echo $?)"
  frstub 'echo "{\"schema_version\":2,\"version\":\"v9.0.0\",\"features\":[]}"' "$TMP/fr/bin"
  check "$sh: resolver: a report of another schema is refused, not read as old" "$(case "$(frline)" in "refused|mtf-facts: version unknown, its version report was refused;"*) echo 0 ;; *) echo 1 ;; esac)"
  frstub 'head -c 70000 /dev/zero | tr "\0" x' "$TMP/fr/bin"
  check "$sh: resolver: a report over 64 KiB is refused" "$(case "$(frline)" in refused*) echo 0 ;; *) echo 1 ;; esac)"
  frstub 'sleep 30' "$TMP/fr/bin"
  t0=$SECONDS
  check "$sh: resolver: a report past 10 seconds times out and leaves no process" \
    "$(case "$(frline)" in timeout*) [ $((SECONDS - t0)) -le 15 ] && ! pgrep -f "$TMP/fr/bin/mtf-facts" > /dev/null; echo $? ;; *) echo 1 ;; esac)"
  frstub 'echo "{\"schema_version\":1,\"version\":\"v0.13.0\",\"features\":[]}"' "$TMP/fr/refused"
  check "$sh: resolver: a binary inside a refused directory is never run" "$([ "$(frline "$TMP/fr/refused")" = "absent|mtf-facts: not installed" ]; echo $?)"
  check "$sh: resolver: facts_has matches a whole feature name only" \
    "$(PATH="$TMP/fr/bin:/usr/bin:/bin" "$sh" -c '. "$1"; FACTS_FEATURES="flag:affected:module-root"; facts_has flag:affected:module-root && ! facts_has flag:affected && ! facts_has module-root' sh "$FR"; echo $?)"
  # An empty name or one with a line break matches nothing, and neither does a name over 128 bytes.
  FHT='. "$1"; L=$(printf "%0129d" 0); NL="
"
    FACTS_FEATURES=""; ! facts_has "" && FACTS_FEATURES="flag:a${NL}flag:b" && ! facts_has "flag:a${NL}flag:b" \
      && facts_has flag:a && facts_has flag:b && FACTS_FEATURES=$L && ! facts_has "$L"'
  check "$sh: resolver: facts_has refuses an empty name, a name with a line break and one over 128 bytes" \
    "$("$sh" -c "$FHT" sh "$FR"; echo $?)"
  perl -0pe 's/  case "\$1" in .*?\n  \[ "\$\{#1\}" -le 128 \] \|\| return 1\n//s' "$FR" > "$TMP/fr-has.sh"
  check "$sh: resolver: the mutation without the facts_has name check is caught" \
    "$( ! cmp -s "$FR" "$TMP/fr-has.sh" && ! "$sh" -c "$FHT" sh "$TMP/fr-has.sh" 2> /dev/null; echo $?)"
  # The negative self-check: a copy that reads any exit of version --json as old, and one with
  # no output cap.
  perl -0pe 's/    12\[5-9\] \| 1\[3-9\]\? \| 2\?\?\) FACTS_STATE=refused ;;\n//' "$FR" > "$TMP/fr-cap.sh"
  frstub 'head -c 70000 /dev/zero | tr "\0" x; exit 0' "$TMP/fr/bin"
  check "$sh: resolver: the mutation that reads an over-cap report as old is caught" \
    "$( ! cmp -s "$FR" "$TMP/fr-cap.sh" && [ "$(PATH="$TMP/fr/bin:/usr/bin:/bin" "$sh" -c '. "$1"; facts_resolve; echo "$FACTS_STATE"' sh "$TMP/fr-cap.sh")" != refused ]; echo $?)"
  perl -0pe 's/\$n \+= \$k; \$stop->\(125\) if \$n > \$cap;/\$n += \$k;/' "$FR" > "$TMP/fr-nocap.sh"
  jq -nc '{schema_version:1, version:"v0.13.0", features:[range(700) | "flag:x:" + ("y" * 100) + tostring]}' > "$TMP/fr/big.json"
  frstub "cat '$TMP/fr/big.json'" "$TMP/fr/bin"
  check "$sh: resolver: the mutation without the output cap is caught" \
    "$( ! cmp -s "$FR" "$TMP/fr-nocap.sh" && [ "$(PATH="$TMP/fr/bin:/usr/bin:/bin" "$sh" -c '. "$1"; facts_resolve; echo "$FACTS_STATE"' sh "$TMP/fr-nocap.sh")" != refused ]; echo $?)"
  command -v "$sh" > /dev/null 2>&1 || { echo "FAIL $sh: not installed"; fails=$((fails + 1)); continue; }
  run() { PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$VP" "$@" 2>&1; }

  R="$(newrun)"; O="$R/verify.json"
  : > "$TMP/tf.log"; : > "$TMP/leak.log"; : > "$TMP/dd.log"
  out="$(AWS_PROFILE=demo AWS_ACCESS_KEY_ID=AKIAFIXTURE GITHUB_TOKEN=x \
    TF_CLI_ARGS_init=-backend=true SSH_AUTH_SOCK=/nonexistent TF_TOKEN_app_terraform_io=fixture \
    TF_CLI_CONFIG_FILE=/nonexistent NETRC=/nonexistent \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0=store run run "$R" --files "$TMP/files.json" --base "$BASE" --out "$O")"
  check "$sh: the pass writes its results" "$([ -z "$out" ] && [ -f "$O" ]; echo $?)"
  check "$sh: bound to the head and the merge base" \
    "$(q "$O" ".head_sha == \"$HEAD\" and .base_sha == \"$BASE\"")"
  check "$sh: the terraform version is recorded" "$(q "$O" '.terraform_version == "1.9.8"')"
  check "$sh: example directories in path order, README and non-directories left out" \
    "$(q "$O" '[.dirs[].dir] == ["examples/brokenbase","examples/bump","examples/bumpmajor","examples/codeok","examples/env","examples/initfail","examples/linked","examples/net","examples/net2","examples/newfail","examples/regress"]')"
  check "$sh: a passing example is a code result with no line" \
    "$(q "$O" "$(d codeok '.head == {init:0, validate:0, record:"code-result", line:null} and .base == null')")"
  check "$sh: a failure new under the change is re-run at the merge base" \
    "$(q "$O" "$(d regress '.head.record == "code-result" and .head.validate == 1 and .head.line == "Error: Missing required argument" and .base == {init:0, validate:0, record:"code-result", line:null}')")"
  check "$sh: a failure already at the base reproduces there" \
    "$(q "$O" "$(d brokenbase '.head.validate == 1 and .base.record == "code-result" and .base.validate == 1')")"
  check "$sh: an example the change adds is absent at the base" \
    "$(q "$O" "$(d newfail '.head.validate == 1 and .base == {init:null, validate:null, record:"absent-at-base", line:null}')")"
  check "$sh: a located init error is init-failed, not re-run" \
    "$(q "$O" "$(d initfail '.head == {init:1, validate:null, record:"init-failed", line:"Error: Unsupported argument"} and .base == null')")"
  check "$sh: an unlocated environment marker is not-run-environment, not re-run" \
    "$(q "$O" "$(d env '.head.record == "not-run-environment" and .head.init == 1 and .base == null')")"
  check "$sh: a network marker on a host the change adds is init-failed" \
    "$(q "$O" "$(d net '.head.record == "init-failed"')")"
  check "$sh: a network marker on any other host is not-run-environment" \
    "$(q "$O" "$(d net2 '.head.record == "not-run-environment"')")"
  check "$sh: a version bump within the major is skipped" \
    "$(q "$O" "$(d bump '. == {dir:"examples/bump", reason:"skipped-version-bump", affected:"all", head:null, base:null, outside:false}')")"
  check "$sh: a version bump across a major is verified" \
    "$(q "$O" "$(d bumpmajor '.reason == "verified" and .head.record == "code-result"')")"
  check "$sh: terraform runs only init -backend=false, validate and version" \
    "$(grep -vE '^[^ ]+ (init -backend=false -input=false -no-color|validate -no-color)$|^[^ ]+ version -json$' "$TMP/tf.log" | grep . > /dev/null; [ $? = 1 ]; echo $?)"
  check "$sh: a skipped example runs nothing" "$(grep -q '^bump ' "$TMP/tf.log"; [ $? = 1 ]; echo $?)"
  check "$sh: no credential or inherited terraform setting reaches terraform, the cache is the run's" \
    "$([ ! -s "$TMP/leak.log" ]; echo $?)"
  check "$sh: the merge base worktree is the pass's own" "$([ -d "$R/verify-base" ] && [ ! -e "$R/base" ]; echo $?)"
  check "$sh: the work directory is removed" "$([ ! -e "$R/verify" ]; echo $?)"
  clean_trees() { # run directory: no untracked or ignored file and no .terraform in the clone or the merge base worktree
    for t in "$1/clone" "$1/verify-base"; do
      [ -z "$(git -C "$t" status --porcelain --untracked-files=all --ignored)" ] || return 1
      [ -z "$(find "$t" -name .terraform -not -path '*/.git/*')" ] || return 1
    done
  }
  check "$sh: the clone and the merge base worktree have no untracked file and no .terraform" "$(clean_trees "$R"; echo $?)"
  check "$sh: a committed lock file is kept at the head and the base" \
    "$([ "$(cat "$R/clone/examples/regress/.terraform.lock.hcl")" = '# committed' ] && [ "$(cat "$R/verify-base/examples/regress/.terraform.lock.hcl")" = '# committed' ]; echo $?)"
  dirs_per_side() { # run directory: init and validate of one directory share a data directory of
    # the run's own, and no two directories share one
    awk -v w="$1/verify/data/" '$2 == "init" || $2 == "validate" {
        if (index($3, w) != 1) bad = 1
        if (($1 in by) && by[$1] != $3) bad = 1
        by[$1] = $3; if (!($3 in seen)) { seen[$3] = 1; nd++ } }
      END { for (p in by) np++; exit (bad || np < 2 || np != nd) }' "$TMP/dd.log"
  }
  check "$sh: each example side has its own data directory in the run, shared by its init and validate" \
    "$(dirs_per_side "$R"; echo $?)"
  # The environment is an allow list: exactly the names verify-pass.md gives reach terraform, the
  # proxy and CA settings for every command but validate, and no secret under any other name.
  OWN="AWS_CONFIG_FILE AWS_EC2_METADATA_DISABLED AWS_SHARED_CREDENTIALS_FILE CHECKPOINT_DISABLE GIT_CONFIG_COUNT GIT_CONFIG_GLOBAL
    GIT_CONFIG_KEY_0 GIT_CONFIG_KEY_1 GIT_CONFIG_NOSYSTEM GIT_CONFIG_VALUE_0 GIT_CONFIG_VALUE_1 GIT_TERMINAL_PROMPT HOME NETRC PATH TF_CLI_CONFIG_FILE
    TF_DATA_DIR TF_INPUT TF_IN_AUTOMATION TF_PLUGIN_CACHE_DIR TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE TMPDIR"
  MGR="TFENV_ROOT TFENV_CONFIG_DIR TFENV_TERRAFORM_VERSION TFENV_AUTO_INSTALL ASDF_DIR ASDF_DATA_DIR ASDF_CONFIG_FILE ASDF_TOOL_VERSIONS_FILENAME
    ASDF_TERRAFORM_VERSION MISE_DATA_DIR MISE_CONFIG_DIR MISE_GLOBAL_CONFIG_FILE MISE_TERRAFORM_VERSION"
  NETV="HTTPS_PROXY HTTP_PROXY ALL_PROXY NO_PROXY https_proxy http_proxy all_proxy no_proxy SSL_CERT_FILE SSL_CERT_DIR NIX_SSL_CERT_FILE
    GIT_SSL_CAINFO GIT_SSL_CAPATH"
  SECRETS="AWS_PROFILE AWS_ACCESS_KEY_ID AWS_BEARER_TOKEN_BEDROCK TF_VAR_password TF_TOKEN_app_terraform_io TF_CLI_ARGS TF_CLI_ARGS_init TF_LOG
    GITHUB_TOKEN GH_TOKEN MISE_GITHUB_TOKEN ACTIONS_ID_TOKEN_REQUEST_TOKEN SSH_AUTH_SOCK GIT_SSH_COMMAND CAP_QUIET_ERR XDG_DATA_HOME MTF_MARKER"
  names() { printf '%s' "$1"; printf '%s\n' $2 | LC_ALL=C sort | while IFS= read -r x; do printf ' %s' "$x"; done; echo; } # bash only: $2 is split
  BOX="AWS_CONFIG_FILE AWS_EC2_METADATA_DISABLED AWS_SHARED_CREDENTIALS_FILE CHECKPOINT_DISABLE GOMEMLIMIT HOME PATH TF_CLI_CONFIG_FILE
    TF_DATA_DIR TF_INPUT TF_IN_AUTOMATION TMPDIR"
  envrun() { # script, more arguments: sets GOT, the names each command saw, one line per distinct command and list
    Re="$(newrun)"; : > "$TMP/env.log"
    # shellcheck disable=SC2046
    env $(for x in $MGR $NETV $SECRETS; do printf '%s=marker ' "$x"; done) PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Re" \
      --files "$TMP/files.json" --base "$BASE" --out "$Re/v.json" --dir examples/regress ${2:-} > /dev/null 2>&1
    GOT="$(LC_ALL=C sort -u "$TMP/env.log")"
  }
  want="$({ names init "$OWN $NETV"; names validate "$BOX"; names version "$OWN $NETV"; names version "$BOX"; } | LC_ALL=C sort)"
  envrun "$VP"
  check "$sh: terraform sees exactly the named variables, and validate no proxy or CA setting" "$([ "$GOT" = "$want" ]; echo $?)"
  # The mutations: the block list this pass had, no filter at all, and validate with the network names.
  perl -pe 's/perl -e "\$KEEP_PL" "\$tk" "\$\{TFENV/env -u AWS_PROFILE -u AWS_ACCESS_KEY_ID -u GITHUB_TOKEN -u GH_TOKEN -u SSH_AUTH_SOCK -u GIT_SSH_COMMAND -u TF_CLI_ARGS -u TF_CLI_ARGS_init -u TF_TOKEN_app_terraform_io -u CAP_QUIET_ERR "\${TFENV/' "$VP" > "$TMP/vp-block.sh"
  perl -pe 's/^%ENV = %k; //' "$VP" > "$TMP/vp-nofilter.sh"
  for m in block nofilter; do
    envrun "$TMP/vp-$m.sh"
    check "$sh: the mutation vp-$m of the environment is caught" \
      "$( ! cmp -s "$VP" "$TMP/vp-$m.sh" && [ "$(q "$Re/v.json" "$(d regress '.head.init == 0')")" = 0 ] && [ "$GOT" != "$want" ]; echo $?)"
  done
  # A listed variable the caller has not set stays unset, never empty.
  unsetrun() { # script: the names init saw with no listed variable set but PATH
    Re="$(newrun)"; : > "$TMP/env.log"
    # shellcheck disable=SC2046
    env $(for x in $NETV; do printf -- '-u %s ' "$x"; done) PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Re" \
      --files "$TMP/files.json" --base "$BASE" --out "$Re/v.json" --dir examples/regress > /dev/null 2>&1
    grep '^init ' "$TMP/env.log" | LC_ALL=C sort -u
  }
  check "$sh: a listed variable the caller has not set stays unset" "$([ "$(unsetrun "$VP")" = "$(names init "$OWN")" ]; echo $?)"
  perl -pe 's/grep \{ defined \$ENV\{\$_\} \} //' "$VP" > "$TMP/vp-undef.sh"
  got="$(unsetrun "$TMP/vp-undef.sh")"
  check "$sh: the mutation that sets an unset listed variable is caught" "$( ! cmp -s "$VP" "$TMP/vp-undef.sh" && [ -n "$got" ] && [ "$got" != "$(names init "$OWN")" ]; echo $?)"
  # validate outside the sandbox, by authorization, gets the caller's list without the network names.
  : > "$TMP/bin/canary.fail"
  envrun "$VP" --unconfined; wantu="$(names validate "$OWN")"
  check "$sh: an unconfined validate gets no proxy or CA setting" "$([ "$(printf '%s\n' "$GOT" | grep '^validate ')" = "$wantu" ]; echo $?)"
  perl -pe 's/ \[ "\$1" != validate \] \|\| tk=\$KEEP$//' "$VP" > "$TMP/vp-valnet.sh"
  envrun "$TMP/vp-valnet.sh" --unconfined
  check "$sh: the mutation that hands an unconfined validate the network names is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-valnet.sh" && [ "$(printf '%s\n' "$GOT" | grep -c '^validate ')" = 1 ] && [ "$(printf '%s\n' "$GOT" | grep '^validate ')" != "$wantu" ]; echo $?)"
  # No proven sandbox: validate never starts, and the record says why; only --unconfined runs it.
  boxrun() { # script, example, more arguments: the record in $Rb/v.json, the validate calls in tf.log
    Rb="$(newrun)"; : > "$TMP/tf.log"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir "examples/$2" ${3:-} > /dev/null 2>&1
  }
  closed() { [ "$(q "$Rb/v.json" "$(d codeok '.head.record == "not-run-environment" and .head.init == 0 and .head.validate == null and .base == null and (.head.line | startswith("sandbox unproven: canary-failed; "))')")" = 0 ] &&
    ! grep ' validate ' "$TMP/tf.log" > /dev/null; }
  boxrun "$VP" codeok; check "$sh: with no proven sandbox validate does not run, and the example is not run: environment" "$(closed; echo $?)"
  check "$sh: a results file with an unproven sandbox passes check" \
    "$([ "$(run check "$Rb" --files "$TMP/files.json" --base "$BASE" --head "$HEAD" --results "$Rb/v.json" | grep -c shape)" = 0 ]; echo $?)"
  boxrun "$VP" codeok --unconfined
  check "$sh: --unconfined, the user's authorization, runs it without the sandbox" \
    "$([ "$(q "$Rb/v.json" "$(d codeok '.head.record == "code-result" and .head.validate == 0')")" = 0 ] && grep ' validate ' "$TMP/tf.log" > /dev/null; echo $?)"
  perl -ne 'print unless /^  \[ -n "\$UNCONFINED" \] \|\| return 1$/' "$VP" > "$TMP/vp-open.sh"
  boxrun "$TMP/vp-open.sh" codeok; check "$sh: the mutation that runs validate as the user when no sandbox is proven is caught" "$( ! cmp -s "$VP" "$TMP/vp-open.sh" && ! closed; echo $?)"
  rm -f "$TMP/bin/canary.fail"
  # In the sandbox, a failure no diagnostic locates can be the sandbox's own: never a code result.
  boxun() { # script
    Rb="$(newrun)"; : > "$Rb/clone/examples/codeok/validate.unlocated"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok > /dev/null 2>&1
    [ "$(q "$Rb/v.json" "$(d codeok '.head.record == "not-run-environment" and .head.validate == 1 and .head.line == "Error: Required plugins are not installed"')")" = 0 ]; }
  check "$sh: a validate failure with no location is not run: environment in the sandbox" "$(boxun "$VP"; echo $?)"
  perl -ne 'print unless /^\$env = 1 if \$boxed/' "$VP" > "$TMP/vp-loc.sh"
  check "$sh: the mutation without that rule is caught" "$( ! cmp -s "$VP" "$TMP/vp-loc.sh" && ! boxun "$TMP/vp-loc.sh"; echo $?)"
  # The errors terraform prints without a location for a defect of the configuration are its own, in the
  # sandbox too: a code result, so the merge base is compared.
  graph() { # script
    for k in "cycle|Error: Cycle: local.a (expand), local.b (expand)" "cycle5|Error: Cycle: local.b (expand), local.a (expand)" "self|Error: Self reference: local.a (expand)"; do
      Rb="$(newrun)"; : > "$Rb/clone/examples/codeok/validate.${k%%|*}"
      PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok > /dev/null 2>&1
      [ "$(q "$Rb/v.json" "$(d codeok ".head.record == \"code-result\" and .head.validate == 1 and .head.line == \"${k#*|}\" and .base.record == \"absent-at-base\"")")" = 0 ] || return 1
    done; }
  check "$sh: a dependency cycle or a self reference, which name no place, is a result of the change" "$(graph "$VP"; echo $?)"
  perl -pe 's/\(\$_->\{lines\}\[0\] =~ \$graph \|\| (grep .*?)\) \} \@diag/$1 } \@diag/' "$VP" > "$TMP/vp-graph.sh"
  check "$sh: the mutation that takes them for the sandbox's own is caught" "$( ! cmp -s "$VP" "$TMP/vp-graph.sh" && ! graph "$TMP/vp-graph.sh"; echo $?)"
  # A sandbox proven for one example and failed for the next: the run remembers both, and a later run
  # --unconfined of the same directory does not start validate as the user.
  stays() { # script
    Rb="$(newrun)"; : > "$TMP/bin/canary.once"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok --dir examples/bumpmajor > /dev/null 2>&1
    rm -f "$TMP/bin/canary.once"; ref="$(sed -n 's/^refused //p' "$Rb/verify-sandbox.txt")"
    [ "$(grep -cx proven "$Rb/verify-sandbox.txt")" = 1 ] && [ -n "$ref" ] &&
      jq -e --arg d "$ref" '[.dirs[] | select(.head.line // "" | contains("after a proven sandbox in this run")) | .dir] == [$d]' "$Rb/v.json" > /dev/null || return 2
    : > "$TMP/tf.log"; : > "$TMP/bin/canary.fail"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/o.json" --unconfined --dir "$ref" > /dev/null 2>&1
    rm -f "$TMP/bin/canary.fail"
    ! grep ' validate ' "$TMP/tf.log" > /dev/null && jq -e '.dirs[0].head | .record == "not-run-environment" and (.line | contains("do not run it outside the sandbox"))' "$Rb/o.json" > /dev/null; }
  stays "$VP"; check "$sh: a sandbox proven earlier in the run is remembered, and --unconfined does not drop it" $?
  perl -ne 'next if /^if \[ -L "\$BOXST" \] \|\| grep/; s/^if \[ -z "\$UNCONFINED" \] \|\| .*; then$/if true; then/; print' "$VP" > "$TMP/vp-forget.sh"
  stays "$TMP/vp-forget.sh"; check "$sh: the mutation that forgets the proof is caught" "$([ $? = 1 ]; echo $?)"
  # validate killed after the canary and the version check passed: the proof was written before it started,
  # so the later run --unconfined, whose own proof is refused, does not start it as the user.
  killed() { # references directory
    Rb="$(newrun)"; : > "$Rb/clone/examples/codeok/validate.kill"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1/verify-pass.sh" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok > /dev/null 2>&1
    [ "$(q "$Rb/v.json" "$(d codeok '.head.record == "not-run-environment" and .head.validate == null and (.head.line | contains("ended with status 137"))')")" = 0 ] || return 2
    : > "$TMP/tf.log"; : > "$TMP/bin/canary.fail"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1/verify-pass.sh" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/o.json" --unconfined --dir examples/codeok > /dev/null 2>&1
    rm -f "$TMP/bin/canary.fail"
    grep -qx proven "$Rb/verify-sandbox.txt" && ! grep ' validate ' "$TMP/tf.log" > /dev/null && [ "$(q "$Rb/o.json" "$(d codeok '.head.record == "not-run-environment"')")" = 0 ]; }
  killed "${VP%/*}"; check "$sh: a validate that is killed keeps the proof, and --unconfined does not run it" $?
  rm -rf "$TMP/refs"; cp -R "${VP%/*}" "$TMP/refs"
  perl -0pi -e 's/(  grep -qx proven "\$PROOF"[^\n]*\n)(.*?)(  cat "\$L\/out\/validate\.txt")/$2  case "\$rc" in 0 | 1) grep -qx proven "\$PROOF" || printf "proven\\n" >> "\$PROOF" ;; esac\n$3/s' "$TMP/refs/ladder-pass.sh"
  killed "$TMP/refs"; check "$sh: the mutation that writes the proof after a result alone is caught" "$([ $? = 1 ] && ! cmp -s "${VP%/*}/ladder-pass.sh" "$TMP/refs/ladder-pass.sh" && bash -n "$TMP/refs/ladder-pass.sh"; echo $?)"
  # terraform's own status 125, with no output, is no output limit.
  own125() { # references directory
    Rb="$(newrun)"; : > "$Rb/clone/examples/codeok/validate.own125"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1/verify-pass.sh" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok > /dev/null 2>&1
    [ "$(q "$Rb/v.json" "$(d codeok '.head.record == "not-run-environment" and .head.validate == 1')")" = 0 ]; }
  own125 "${VP%/*}"; check "$sh: a validate that ends with 125 of its own is no output limit" $?
  sed 's/125) if .* rc=1; fi ;; esac$/125) rc=4 ;; esac/' "${VP%/*}/ladder-pass.sh" > "$TMP/refs/ladder-pass.sh"
  own125 "$TMP/refs"; check "$sh: the mutation that takes it for one is caught" "$([ $? != 0 ] && ! cmp -s "${VP%/*}/ladder-pass.sh" "$TMP/refs/ladder-pass.sh"; echo $?)"
  # A sandboxed command that broke off, before any proof too, is no refused proof: never the user. 125 is
  # a capture that failed, of it or in it, and is recorded as for any other command.
  broke() { # script name in $TMP/refs, the ends of the sandboxed command
    bs=$1; shift; for st in "$@"; do
      printf '#!/bin/bash\n[ "$1" != validate ] || { %s; }\nexit 1\n' "$st" > "$TMP/refs/ladder-pass.sh"; Rb="$(newrun)"; : > "$TMP/tf.log"
      PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$TMP/refs/$bs" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --unconfined --dir examples/codeok > /dev/null 2>&1
      case "$st" in 'exit 125') w='.head.validate == 125 and .head.line == null' ;; *) w='.head.validate == null and (.head.line | startswith("the sandboxed command ended with status"))' ;; esac
      ! grep ' validate ' "$TMP/tf.log" > /dev/null && [ "$(q "$Rb/v.json" "$(d codeok ".head.record == \"not-run-environment\" and $w")")" = 0 ] || return 1
    done; }
  broke verify-pass.sh 'exit 125' 'exit 70' 'exit 2' 'exit 0' 'kill -KILL $$'; check "$sh: a sandboxed command that broke off is not run: environment, and never runs as the user" $?
  grep -v '^  \[ "\$vrc" = 3 \] || return 1$' "$VP" > "$TMP/refs/vp-broke.sh"
  broke vp-broke.sh 'exit 70'; check "$sh: the mutation that takes it for a refused proof is caught" "$([ $? != 0 ] && ! cmp -s "$VP" "$TMP/refs/vp-broke.sh"; echo $?)"
  grep -v '^    125) return 125 ;;' "$VP" > "$TMP/refs/vp-125.sh"
  broke vp-125.sh 'exit 125'; check "$sh: the mutation that takes a failed capture for another end is caught" "$([ $? != 0 ] && ! cmp -s "$VP" "$TMP/refs/vp-125.sh"; echo $?)"
  # The 1 MiB cap at its exact size, in the sandbox and out of it: reached is over.
  sized() { # bytes, record, more arguments
    Rb="$(newrun)"; echo "$1" > "$Rb/clone/examples/codeok/validate.size"; [ -z "${3:-}" ] || : > "$TMP/bin/canary.fail"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$VP" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok ${3:-} > /dev/null 2>&1
    rm -f "$TMP/bin/canary.fail"; [ "$(q "$Rb/v.json" "$(d codeok ".head.record == \"$2\"")")" = 0 ]; }
  sized 1048576 not-run-limit && sized 1048576 not-run-limit --unconfined && sized 1048575 code-result && sized 1048575 code-result --unconfined
  check "$sh: output of exactly 1 MiB is over the cap and one byte less is not, in the sandbox and as the user" $?
  # The proof takes its part of the budget: one that takes all of it leaves none for validate.
  slowbox() { # script
    Rb="$(newrun)"; : > "$TMP/tf.log"; echo 7 > "$TMP/bin/canary.slow"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok --budget 5 > /dev/null 2>&1
    rm -f "$TMP/bin/canary.slow"
    [ "$(q "$Rb/v.json" "$(d codeok '.head.record == "not-run-budget"')")" = 0 ] && ! grep ' validate ' "$TMP/tf.log" > /dev/null; }
  check "$sh: a sandbox whose proof takes the rest of the budget gives not-run-budget" "$(slowbox "$VP"; echo $?)"
  perl -pe 's/ \[ "\$ol" -le "\$bl" \] \|\| ol=\$bl$//; s/ --budget "\$bl"//' "$VP" > "$TMP/vp-slow.sh"
  check "$sh: the mutation that gives the sandbox time past the budget is caught" "$( ! cmp -s "$VP" "$TMP/vp-slow.sh" && ! slowbox "$TMP/vp-slow.sh"; echo $?)"
  # The budget stops a sandboxed validate, and nothing it started stays alive.
  Rb="$(newrun)"; : > "$Rb/clone/examples/codeok/validate.slow"; rm -f "$TMP/survivor"
  run run "$Rb" --files "$TMP/files.json" --base "$BASE" --out "$Rb/v.json" --dir examples/codeok --budget 3 > /dev/null
  sleep 5; check "$sh: a sandboxed validate the budget stops is not-run-budget and leaves no process" \
    "$([ "$(q "$Rb/v.json" "$(d codeok '.head.record == "not-run-budget"')")" = 0 ] && [ ! -e "$TMP/survivor" ]; echo $?)"
  # The terraform binary (tf-resolve.sh). No certain one: nothing starts, the record holds the code
  # alone, and the message with the file's path goes to standard error.
  mkdir -p "$TMP/wrap"; printf '#!/bin/sh\necho started >> "%s"\nexec "%s" "$@"\n' "$TMP/wrap.log" "$TMP/bin/terraform" > "$TMP/wrap/terraform"; chmod +x "$TMP/wrap/terraform"
  tfrun() { # script, example, PATH, more arguments: the results in $Rs/v.json, the messages in tf.msg
    Rs="$(newrun)"; : > "$TMP/tf.log"; rm -f "$TMP/wrap.log"; sx=$1 se=$2 sp=$3; shift 3
    [ ! -f "$TMP/other" ] || : > "$Rs/clone/examples/$se/version.other"
    (cd "${WHERE:-$TMP}" && PATH="$sp" "$sh" "$sx" run "$Rs" --files "$TMP/files.json" --base "$BASE" --out "$Rs/v.json" --dir "examples/$se" "$@") > "$TMP/tf.msg" 2>&1
  }
  uncertain() { # code, text of the message
    [ "$(q "$Rs/v.json" ".terraform_version == null and ($(d codeok ".head.record == \"not-run-environment\" and .head.init == 127 and .head.validate == null and .base == null and (.head.line | startswith(\"no certain terraform binary: $1; MTF_TERRAFORM \"))"))")" = 0 ] &&
      [ ! -s "$TMP/tf.log" ] && [ ! -e "$TMP/wrap.log" ] && grep "^verify-pass.sh: .*$2" "$TMP/tf.msg" > /dev/null && ! grep -F "$TMP" "$Rs/v.json" > /dev/null; }
  (tfrun "$VP" codeok "$TMP/wrap:/usr/bin:/bin"; uncertain unknown-file "$TMP/wrap/terraform is neither")
  check "$sh: a wrapper on PATH is not run: environment, never started, and only the message names it" $?
  Rs="$(ls -td "$TMP"/pr-review.* | head -n 1)"
  check "$sh: results with no terraform binary pass the shape check" \
    "$([ "$(run check "$Rs" --files "$TMP/files.json" --base "$BASE" --head "$HEAD" --results "$Rs/v.json" | grep -c 'rejected: shape')" = 0 ]; echo $?)"
  mkdir -p "$TMP/caller/bin"; cp "$TMP/wrap/terraform" "$TMP/caller/bin/terraform"
  (WHERE="$TMP/caller"; tfrun "$VP" codeok "bin:$TMP/bin:/usr/bin:/bin"; uncertain relative-path "no absolute path: bin")
  check "$sh: a relative PATH entry of the caller's directory that holds terraform is refused" $?
  # A relative entry never reaches a command in the clone, where the head could put a git of its own.
  headgit() { # script
    Rs="$(newrun)"; mkdir "$Rs/clone/examples/codeok/bin"; printf '#!/bin/sh\ntouch "%s"\n' "$TMP/headgit" > "$Rs/clone/examples/codeok/bin/git"
    chmod +x "$Rs/clone/examples/codeok/bin/git"; rm -f "$TMP/headgit"
    (cd "$TMP/none" && PATH="bin2:bin:$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rs" --files "$TMP/files.json" --base "$BASE" --out "$Rs/v.json" --dir examples/codeok > /dev/null 2>&1)
    [ "$(q "$Rs/v.json" "$(d codeok '.head.record == "code-result"')")" = 0 ] && [ ! -e "$TMP/headgit" ]; }
  check "$sh: a relative PATH entry runs no program of the head" "$(headgit "$VP"; echo $?)"
  perl -ne 'print unless /^PATH="\$\(printf .*export PATH$/' "$VP" > "$TMP/vp-relpath.sh"
  check "$sh: the mutation that keeps relative PATH entries is caught" "$( ! cmp -s "$VP" "$TMP/vp-relpath.sh" && ! headgit "$TMP/vp-relpath.sh"; echo $?)"
  # The version recorded is the version that ran: a file that starts another terraform in the example.
  : > "$TMP/other"
  otherv() { [ "$(q "$Rs/v.json" ".terraform_version == \"1.9.8\" and ($(d codeok '.head.record == "not-run-environment" and .head.init == 127 and (.head.line | startswith("terraform printed another version"))'))")" = 0 ] && ! grep -E ' (init|validate) ' "$TMP/tf.log" > /dev/null; }
  tfrun "$VP" codeok "$TMP/bin:/usr/bin:/bin"; check "$sh: another version in the example than the one recorded is no result, and nothing else runs" "$(otherv; echo $?)"
  perl -0pe 's/  # The version recorded is the version that runs here.*?\n  fi\n//s' "$VP" > "$TMP/vp-ver.sh"
  tfrun "$TMP/vp-ver.sh" codeok "$TMP/bin:/usr/bin:/bin"
  check "$sh: the mutation without the version comparison is caught" "$( ! cmp -s "$VP" "$TMP/vp-ver.sh" && ! otherv; echo $?)"
  rm -f "$TMP/other"
  asdf_shim() { # directory, what asdf does: terraform as asdf's shim, in the layout of its bash releases
    mkdir -p "$1/shims" "$1/bin" "$1/lib/commands"; : > "$1/lib/commands/command-exec.bash"
    printf '#!/bin/bash\n%s\n' "$2" > "$1/bin/asdf"
    printf '#!/usr/bin/env bash\n# asdf-plugin: terraform 1.9.8\nexec %s exec "terraform" "$@" # asdf_allow: '"' asdf '"'\n' "$1/bin/asdf" > "$1/shims/terraform"
    chmod +x "$1/bin/asdf" "$1/shims/terraform"
  }
  # A path outside ASCII reaches the run as it is.
  AKE="$TMP/$(printf '\303\205ke')" # a name outside ASCII
  mkdir -p "$AKE"; cp "$TMP/bin/terraform" "$AKE/terraform"
  tfrun "$VP" codeok "$AKE:$TMP/bin:/usr/bin:/bin"
  check "$sh: a terraform under a path outside ASCII gives a result" "$([ "$(q "$Rs/v.json" "$(d codeok '.head.record == "code-result"')")" = 0 ]; echo $?)"
  # A resolution that uses up the budget is not-run-budget: the machine is not what to change.
  spent() { # script: a manager that hangs, under a budget of 3 seconds
    asdf_shim "$TMP/hang" 'sleep 6'
    (export ASDF_DATA_DIR="$TMP/hang"; tfrun "$1" codeok "$TMP/hang/shims:$TMP/bin:/usr/bin:/bin" --budget 3; [ "$(q "$Rs/v.json" "$(d codeok '.head.record == "not-run-budget"')")" = 0 ]); }
  check "$sh: a budget spent on finding terraform is not-run-budget" "$(spent "$VP"; echo $?)"
  # --resolved: the answer of a caller that asked before it cleared the environment.
  printf 'ok\t1.9.8\t%s\n' "$TMP/bin/terraform" > "$TMP/resolved"
  (tfrun "$VP" codeok "$TMP/wrap:$TMP/bin:/usr/bin:/bin" --resolved "$TMP/resolved"; [ "$(q "$Rs/v.json" "$(d codeok '.head.record == "code-result"')")" = 0 ] && [ ! -e "$TMP/wrap.log" ])
  check "$sh: --resolved names the binary, and nothing is resolved again" $?
  # A located error is the configuration's own, whatever network or plugin error stands beside it.
  located() { # script: a located error after an unlocated network error, at init and at validate
    for k in init validate; do
      Rs="$(newrun)"; : > "$Rs/clone/examples/codeok/$k.both"
      PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rs" --files "$TMP/files.json" --base "$BASE" --out "$Rs/v.json" --dir examples/codeok > /dev/null 2>&1
      case "$k" in init) w='.head.record == "init-failed"' ;; *) w='.head.record == "code-result" and .head.validate == 1 and .base.record == "absent-at-base"' ;; esac
      [ "$(q "$Rs/v.json" "$(d codeok "$w and .head.line == \"Error: Unsupported argument\"")")" = 0 ] || return 1
    done; }
  check "$sh: a located error beside a network error is a result of the change, with its own line" "$(located "$VP"; echo $?)"
  perl -pe 's/unless \(\$infiles \|\| \@located\)/unless (\$infiles)/' "$VP" > "$TMP/vp-loc2.sh"
  check "$sh: the mutation that lets the network error win is caught" "$( ! cmp -s "$VP" "$TMP/vp-loc2.sh" && ! located "$TMP/vp-loc2.sh"; echo $?)"
  # A path the caller's own fix changed ends the skip for its example alone; a sibling name, or the
  # copy without the test, does not. After the checks above, which read the logs of the first run.
  printf 'examples/bump/versions.tf\0README.md\0' > "$TMP/fix-paths"; printf 'examples/bump2/versions.tf\0' > "$TMP/fix-paths2"
  fixrun() { # script, paths file: the reason of examples/bump
    Rf="$(newrun)"; PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rf" --files "$TMP/files.json" --base "$BASE" --out "$Rf/v.json" --dir examples/bump --fix-paths "$2" > /dev/null 2>&1
    jq -r '.dirs[] | select(.dir == "examples/bump") | .reason + " " + (.head.record // "none")' "$Rf/v.json"
  }
  check "$sh: a bumped example the fix changed is verified" "$([ "$(fixrun "$VP" "$TMP/fix-paths")" = "verified code-result" ]; echo $?)"
  : > "$TMP/tf.log"
  check "$sh: a fix under another example keeps the skip, and nothing runs there" \
    "$([ "$(fixrun "$VP" "$TMP/fix-paths2")" = "skipped-version-bump none" ] && ! grep -q '^bump ' "$TMP/tf.log"; echo $?)"
  # Markdown and another example cannot break it; the module, a submodule, a wrapper or a file directly in examples/ can.
  fixall() { # script: each fixed path alone gives its reason
    for x in README.md docs/x.md examples/codeok/main.tf; do printf '%s\0' "$x" > "$TMP/fp1"; [ "$(fixrun "$1" "$TMP/fp1")" = "skipped-version-bump none" ] || return 1; done
    for x in main.tf modules/m/main.tf wrappers/main.tf examples/shared.tf; do printf 'README.md\0%s\0' "$x" > "$TMP/fp1"; [ "$(fixrun "$1" "$TMP/fp1")" = "verified code-result" ] || return 1; done
  }
  check "$sh: a fix of the module, a submodule or a wrapper verifies a bumped example, markdown and another example do not" "$(fixall "$VP"; echo $?)"
  perl -0pe 's/ \|\| !\(\/\\\.md\\z\/ \|\| m\{[^\n]*?\}\) \} \@fix;/ } \@fix;/' "$VP" > "$TMP/vp-fixout.sh"
  check "$sh: the mutation that reads only the fixed paths in the example is caught" "$( ! cmp -s "$VP" "$TMP/vp-fixout.sh" && "$sh" -n "$TMP/vp-fixout.sh" && ! fixall "$TMP/vp-fixout.sh"; echo $?)"
  perl -0pe 's/  return 0 if grep \{ index\(\$_, "\$dir\/"\) == 0[^\n]*\@fix;\n//' "$VP" > "$TMP/vp-fix.sh"
  check "$sh: the mutation without the fix paths test is caught" "$( ! cmp -s "$VP" "$TMP/vp-fix.sh" && [ "$(fixrun "$TMP/vp-fix.sh" "$TMP/fix-paths")" != "verified code-result" ]; echo $?)"
  check "$sh: --fix-paths with no readable file, or outside run, is a usage error" "$(Rf="$(newrun)"
    run run "$Rf" --files "$TMP/files.json" --base "$BASE" --out "$Rf/v.json" --fix-paths "$TMP/none" > /dev/null; [ $? = 2 ] && [ ! -e "$Rf/v.json" ] &&
      { run select "$Rf" --files "$TMP/files.json" --fix-paths "$TMP/fix-paths" > /dev/null; [ $? = 2 ]; }; echo $?)"
  # A git that cannot answer: the lock file is kept, a committed one included.
  REALGIT="$(command -v git)"; mkdir -p "$TMP/badgit"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = ls-files ] && exit 128; done\nexec "%s" "$@"\n' "$REALGIT" > "$TMP/badgit/git"
  chmod +x "$TMP/badgit/git"
  Rg="$(newrun)"
  PATH="$TMP/badgit:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" run "$Rg" --files "$TMP/files.json" --base "$BASE" --out "$Rg/v.json" --dir examples/regress > /dev/null 2>&1
  lock_kept() { [ "$(cat "$1/clone/examples/regress/.terraform.lock.hcl" 2> /dev/null)" = '# committed' ] \
    && [ "$(cat "$1/verify-base/examples/regress/.terraform.lock.hcl" 2> /dev/null)" = '# committed' ]; }
  check "$sh: a git that fails keeps the committed lock file at the head and the base" \
    "$([ "$(q "$Rg/v.json" "$(d regress '.base.validate == 0')")" = 0 ] && lock_kept "$Rg"; echo $?)"
  # The negative self-check: no data directory, one data directory for every run, a tracked lock
  # file removed, no removal at all, and removal on any git error. Each: mutation, example, PATH
  # head, and the check it must break.
  perl -pe 's/ TF_DATA_DIR="\$TFD"//' "$VP" > "$TMP/vp-dd.sh"
  perl -pe 's/TFD="\$RRUN\/verify\/data\/\$TFN"/TFD="\$RRUN\/verify\/data\/1"/' "$VP" > "$TMP/vp-one.sh"
  perl -0pe 's/vl="\$\(cd[^\n]*\n\s*&& \[ -z "\$vl" \] && rm/rm/' "$VP" > "$TMP/vp-lock.sh"
  perl -0pe 's/  vl="\$\(cd[^\n]*\n[^\n]*\n//' "$VP" > "$TMP/vp-norm.sh"
  perl -0pe 's/vl="\$\(cd[^\n]*\n\s*&& \[ -z "\$vl" \] && rm/(cd "\$1\/\$3" && git ls-files --error-unmatch .terraform.lock.hcl > \/dev\/null 2>&1) || rm/' "$VP" > "$TMP/vp-err.sh"
  for mc in "dd regress bin clean_trees" "one regress bin dirs_per_side" "lock regress bin clean_trees" \
    "norm brokenbase bin clean_trees" "err regress badgit lock_kept"; do
    set -- $mc
    case "$3" in badgit) mp="$TMP/badgit:$TMP/bin:/usr/bin:/bin" ;; *) mp="$TMP/bin:/usr/bin:/bin" ;; esac
    case "$2" in regress) bv=0 ;; *) bv=1 ;; esac
    Rm="$(newrun)"; : > "$TMP/dd.log"
    PATH="$mp" "$sh" "$TMP/vp-$1.sh" run "$Rm" --files "$TMP/files.json" --base "$BASE" --out "$Rm/v.json" --dir "examples/$2" > /dev/null 2>&1
    check "$sh: the mutation vp-$1 is caught" \
      "$( ! cmp -s "$VP" "$TMP/vp-$1.sh" && [ "$(q "$Rm/v.json" "$(d "$2" ".base.validate == $bv")")" = 0 ] && ! "$4" "$Rm"; echo $?)"
  done
  set --

  # The acquired provider tree (ladder-pass.sh tree): init links each pinned provider from it,
  # never unpacking a second copy, an example with a lock file of its own keeps the download, a
  # version the tree lacks downloads as before, and a tree that differs from its manifest is
  # not used.
  MPL="$(perl -0ne 'print $1 if /\nMANIFEST_PL=\x27(.*?)\n\x27\n/s' "$LP")"
  mktree() { # run directory: the tree, manifest and pins acquisition leaves
    pd="$1/ladder/providers/registry.terraform.io/hashicorp/aws/6.70.0/darwin_arm64"
    mkdir -m 700 "$1/ladder" && mkdir -p "$pd" && printf 'provider\n' > "$pd/terraform-provider-aws_v6.70.0_x5"
    chmod 755 "$pd/terraform-provider-aws_v6.70.0_x5"; printf 'sentinel\n' > "$1/ladder/providers/.ladder-sentinel"
    chmod -R a-w "$1/ladder/providers"
    perl -e "$MPL" "$1/ladder/providers" > "$1/ladder/providers.manifest"
    printf '{"source":"registry.terraform.io/hashicorp/aws","version":"6.70.0","sha256":"%064d"}\n' 0 > "$1/ladder/pins.jsonl"
  }
  treerun() { # verify-pass.sh copy, example, run directory: the pass on one example with a tree
    : > "$TMP/tf.log"; : > "$TMP/leak.log"; : > "$TMP/mirror.log"; rm -f "$TMP/mirror.seen"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$3" --files "$TMP/files.json" --base "$BASE" --out "$3/v.json" --dir "examples/$2" > /dev/null 2>&1
  }
  Rt="$(newrun)"; mktree "$Rt"; treerun "$VP" codeok "$Rt"
  check "$sh: tree: init takes the acquired tree, validate the default configuration" \
    "$([ "$(cat "$TMP/mirror.log")" = "codeok init" ] && [ ! -s "$TMP/leak.log" ] && [ "$(q "$Rt/v.json" "$(d codeok '.head.record == "code-result" and .head.init == 0')")" = 0 ]; echo $?)"
  # The tree beside the registry for every provider: terraform selects the newest version the
  # constraints allow across both, as with no tree, at the head and the merge base alike, and
  # takes it from the tree only when the tree holds it. An exclude would pin the tree's version.
  offers() { # configuration file
    grep -qxF "    path    = \"$Rt/ladder/providers\"" "$1" && grep -qxF '    include = ["registry.terraform.io/hashicorp/aws"]' "$1" \
      && grep -qxF '  direct {}' "$1" && ! grep -q exclude "$1"
  }
  check "$sh: tree: the configuration offers the tree for the pinned provider and the registry for every version" \
    "$(offers "$TMP/mirror.seen"; echo $?)"
  perl -0pe 's/  direct \{\}\\n\}\\n\x27 \\\n    "\$P" "\$inc" >/  direct {\\n    exclude = [%s]\\n  }\\n}\\n\x27 \\\n    "\$P" "\$inc" "\$inc" >/' "$LP" > "$TMP/lp-excl.sh"
  check "$sh: tree: the mutation that takes the pinned provider from the tree alone is caught" \
    "$( ! cmp -s "$LP" "$TMP/lp-excl.sh" && bash "$TMP/lp-excl.sh" tree "$Rt" --out "$TMP/excl.tfrc" > /dev/null && ! offers "$TMP/excl.tfrc"; echo $?)"
  check "$sh: tree: the tree is left as acquisition wrote it" \
    "$(perl -e "$MPL" "$Rt/ladder/providers" | cmp -s - "$Rt/ladder/providers.manifest"; echo $?)"
  Rt="$(newrun)"; mktree "$Rt"; treerun "$VP" regress "$Rt"
  check "$sh: tree: an example with a committed lock file downloads at the head and the base" \
    "$([ ! -s "$TMP/mirror.log" ] && [ "$(q "$Rt/v.json" "$(d regress '.head.validate == 1 and .base.validate == 0')")" = 0 ]; echo $?)"
  Rt="$(newrun)"; mktree "$Rt"; : > "$TMP/mirror.absent"; treerun "$VP" codeok "$Rt"; rm -f "$TMP/mirror.absent"
  check "$sh: tree: an init with the tree that fails runs again with the default configuration" \
    "$([ "$(grep -c '^codeok init' "$TMP/tf.log")" = 2 ] && [ "$(q "$Rt/v.json" "$(d codeok '.head == {init:0, validate:0, record:"code-result", line:null}')")" = 0 ]; echo $?)"
  Rt="$(newrun)"; mktree "$Rt"; echo 'file 00 extra' >> "$Rt/ladder/providers.manifest"; treerun "$VP" codeok "$Rt"
  check "$sh: tree: a tree that differs from its manifest is not used" \
    "$([ ! -s "$TMP/mirror.log" ] && [ "$(q "$Rt/v.json" "$(d codeok '.head.record == "code-result"')")" = 0 ]; echo $?)"
  check "$sh: tree: ladder-pass.sh tree refuses that tree" \
    "$([ "$(bash "$LP" tree "$Rt" --out "$TMP/t.tfrc")" = "tree unusable: the tree differs from its manifest" ]; echo $?)"
  # The negative self-check: no second init, the tree for an example with a lock file, and a tree
  # check without the manifest comparison.
  perl -0pe 's/  if \[ "\$INIT" -ne 0 \] && \[ "\$TFCFG" != \/dev\/null \].*?\n  fi\n//s' "$VP" > "$TMP/vp-noretry.sh"
  perl -pe 's/ \|\| \[ -e "\$1\/\$3\/.terraform.lock.hcl" \] \|\| \[ -L "\$1\/\$3\/.terraform.lock.hcl" \]//' "$VP" > "$TMP/vp-nolock.sh"
  mkdir -p "$TMP/lpm"; cp "$VP" "$TMP/facts-resolve.sh" "$TMP/tf-resolve.sh" "$TMP/module-files.jq" "$TMP/lpm/"
  perl -pe 's/ && \[ "\$m" = "\$\(cat "\$L\/providers\.manifest"\)" \]//' "$LP" > "$TMP/lpm/ladder-pass.sh"
  Rt="$(newrun)"; mktree "$Rt"; : > "$TMP/mirror.absent"; treerun "$TMP/vp-noretry.sh" codeok "$Rt"; rm -f "$TMP/mirror.absent"
  check "$sh: tree: the mutation without the second init is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-noretry.sh" && [ "$(q "$Rt/v.json" "$(d codeok '.head.init == 0')")" != 0 ]; echo $?)"
  Rt="$(newrun)"; mktree "$Rt"; treerun "$TMP/vp-nolock.sh" regress "$Rt"
  check "$sh: tree: the mutation that gives an example with a lock file the tree is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-nolock.sh" && [ -s "$TMP/mirror.log" ]; echo $?)"
  Rt="$(newrun)"; mktree "$Rt"; echo 'file 00 extra' >> "$Rt/ladder/providers.manifest"; treerun "$TMP/lpm/verify-pass.sh" codeok "$Rt"
  check "$sh: tree: the mutation without the manifest comparison is caught" \
    "$( ! cmp -s "$LP" "$TMP/lpm/ladder-pass.sh" && [ -s "$TMP/mirror.log" ]; echo $?)"
  # An init with the tree that a limit stopped, here the output cap, runs no second init.
  perl -pe 's/ && \[ ! -e "\$W\/out\.txt\.cap" \]; then/; then/' "$VP" > "$TMP/vp-capretry.sh"
  for v in "$VP" "$TMP/vp-capretry.sh"; do
    Rt="$(newrun)"; mktree "$Rt"; : > "$Rt/clone/examples/codeok/init.big"; treerun "$v" codeok "$Rt"
    if [ "$v" = "$VP" ]; then
      check "$sh: tree: an init with the tree that the output cap stopped runs no second init" \
        "$([ "$(grep -c '^codeok init' "$TMP/tf.log")" = 1 ] && [ "$(q "$Rt/v.json" "$(d codeok '.head.record == "not-run-limit"')")" = 0 ]; echo $?)"
    else
      check "$sh: tree: the mutation that runs init again after a limit is caught" \
        "$( ! cmp -s "$VP" "$v" && [ "$(grep -c '^codeok init' "$TMP/tf.log")" != 1 ]; echo $?)"
    fi
  done
  # The budget spent when an init with the tree fails: not-run-budget, no second init. verify_side
  # taken from the script, with tf failing and spending the budget.
  vside() { # verify-pass.sh copy: the record and the number of init runs
    fn="$(perl -0ne 'print $1 if /\n(verify_side\(\) \{.*?\n\})\n/s' "$1")"; rm -rf "$TMP/vs"; mkdir "$TMP/vs"
    W="$TMP/vs" MIRROR="$TMP/vs/m.tfrc" FN="$fn" bash -c '
      TFCFG=/dev/null TFV=1.9.8
      left() { if [ -e "$W/spent" ]; then echo 0; else echo 5; fi; }
      tf() { if [ "$3" = version ]; then echo "{\"terraform_version\":\"1.9.8\"}" > "$W/out.txt"; return 0; fi
        : > "$W/spent"; echo "$TFCFG" >> "$W/tf.log"; return 1; }
      side() { printf "%s\n" "$3"; }; classify() { CLASS=code; LINE=; }; limited() { echo limit; }
      eval "$FN"; verify_side /r m ex; printf "%s %s\n" "$SIDEJ" "$(wc -l < "$W/tf.log" | tr -d " ")"'
  }
  perl -pe '$_ = "" if /^    if \[ "\$\(left\)" -le 0 \]; then SIDEJ="\$\(side "" "" not-run-budget ""\)"; return; fi$/' "$VP" > "$TMP/vp-nobudget.sh"
  check "$sh: tree: the budget spent as an init with the tree fails is not-run-budget" "$([ "$(vside "$VP")" = "not-run-budget 1" ]; echo $?)"
  check "$sh: tree: the mutation that records it init-failed is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-nobudget.sh" && [ "$(vside "$TMP/vp-nobudget.sh")" != "not-run-budget 1" ]; echo $?)"
  # The guards of ladder-pass.sh tree, once: each refusal with its answer, and a copy without
  # the guard that answers otherwise.
  if [ "$sh" = bash ]; then
    pv="registry.terraform.io/hashicorp/aws/6.70.0"
    # the manifest a reader that takes a link, or a second name of a file, would write
    MPL_LINK="$(perl -pe 's/if \(-l _\) \{ \$bad = 1 \} elsif/if (-l _) { push \@l, "link - \$r" } elsif/' <<< "$MPL")"
    MPL_NLINK="$(perl -pe 's/\$bad = 1 if \$st\[3\] > 1; //' <<< "$MPL")"
    tguard() { # name, expected answer, mutation (perl -0pe), setup commands on run directory $Rt
      Rt="$(newrun)"; mktree "$Rt"; chmod -R u+w "$Rt/ladder/providers"; eval "$4"
      perl -0pe "$3" "$LP" > "$TMP/lp-guard.sh"
      check "tree guard: $1" "$([ "$(bash "$LP" tree "$Rt" --out "$TMP/g.tfrc" 2>&1)" = "$2" ]; echo $?)"
      check "tree guard: the mutation for $1 is caught" \
        "$( ! cmp -s "$LP" "$TMP/lp-guard.sh" && [ "$(bash "$TMP/lp-guard.sh" tree "$Rt" --out "$TMP/g.tfrc" 2>&1)" != "$2" ]; echo $?)"
    }
    tguard "a link to /etc in the tree beside an empty manifest" "tree unusable: no acquisition" \
      's/ && \[ -s "\$L\/providers.manifest" \]//; s/m="\$\(perl -e "\$MANIFEST_PL" "\$P"\)" && \[ "\$m" = "\$\(cat "\$L\/providers.manifest"\)" \]/perl -e "\$MANIFEST_PL" "\$P" | cmp -s - "\$L\/providers.manifest"/' \
      'ln -s /etc "$Rt/ladder/providers/etc"; : > "$Rt/ladder/providers.manifest"'
    tguard "a link in the tree" "tree unusable: the tree differs from its manifest" \
      's/if \(-l _\) \{ \$bad = 1 \} elsif/if (-l _) { push \@l, "link - \$r" } elsif/' \
      'ln -s /etc "$Rt/ladder/providers/etc"; perl -e "$MPL_LINK" "$Rt/ladder/providers" > "$Rt/ladder/providers.manifest"'
    tguard "a second name of a file in the tree" "tree unusable: the tree differs from its manifest" \
      's/\$bad = 1 if \$st\[3\] > 1; //' \
      'f="$Rt/ladder/providers/$pv/darwin_arm64/terraform-provider-aws_v6.70.0_x5"; ln "$f" "$f.2"; perl -e "$MPL_NLINK" "$Rt/ladder/providers" > "$Rt/ladder/providers.manifest"'
    tguard "an empty manifest" "tree unusable: no acquisition" 's/ && \[ -s "\$L\/providers.manifest" \]//' ': > "$Rt/ladder/providers.manifest"'
    tguard "a pin of no release version" "tree unusable: pins" 's/ \|\| why "pins"/ || :/' \
      'printf "{\"source\":\"registry.terraform.io/hashicorp/aws\",\"version\":\"6.70\"}\n" > "$Rt/ladder/pins.jsonl"'
    tguard "a pin with no version directory" "tree unusable: no directory for registry.terraform.io/hashicorp/aws 6.71.0" 's/ \|\| why "no directory for \$src \$ver"//' \
      'printf "{\"source\":\"registry.terraform.io/hashicorp/aws\",\"version\":\"6.71.0\"}\n" > "$Rt/ladder/pins.jsonl"'
    tguard "a linked run ladder directory" "tree unusable: no acquisition" 's/\[ -d "\$L" \] && \[ ! -L "\$L" \] && \[ -O "\$L" \] \|\| why/[ -d "\$L" ] \&\& [ -O "\$L" ] || why/' \
      'mv "$Rt/ladder" "$Rt/ladder.real"; ln -s "$Rt/ladder.real" "$Rt/ladder"'
    tguard "a linked provider tree" "tree unusable: no acquisition" 's/\[ -d "\$P" \] && \[ ! -L "\$P" \] && \[ -f "\$L\/providers.manifest" \] && \[ ! -L/[ -d "\$P" ] \&\& [ -f "\$L\/providers.manifest" ] \&\& [ ! -L/' \
      'mv "$Rt/ladder/providers" "$Rt/ladder/providers.real"; ln -s "$Rt/ladder/providers.real" "$Rt/ladder/providers"'
  fi

  # A host's results: accepted as produced, rejected on any change of binding or shape.
  chk() { run check "$R" --files "$TMP/files.json" --base "$BASE" --head "${2:-$HEAD}" --results "$1"; }
  out="$(chk "$O")"
  check "$sh: the check accepts the pass's own results" "$([ "$out" = "results accepted" ]; echo $?)"
  out="$(chk "$O" "$BASE")"
  check "$sh: another head SHA is rejected" "$([ "$out" = "results rejected: head_sha" ]; echo $?)"
  jq '.base_sha = "'"$HEAD"'"' "$O" > "$TMP/r1.json"
  check "$sh: another base SHA is rejected" "$([ "$(chk "$TMP/r1.json")" = "results rejected: base_sha" ]; echo $?)"
  jq '.extra = 1' "$O" > "$TMP/r2.json"
  check "$sh: an extra key is rejected" "$([ "$(chk "$TMP/r2.json")" = "results rejected: shape" ]; echo $?)"
  jq '(.dirs[] | select(.dir == "examples/env") | .head.record) = "ok"' "$O" > "$TMP/r3.json"
  check "$sh: an unknown record is rejected" "$([ "$(chk "$TMP/r3.json")" = "results rejected: shape" ]; echo $?)"
  jq '(.dirs[] | select(.dir == "examples/codeok") | .base) = {init:0, validate:0, record:"code-result", line:null}' "$O" > "$TMP/r4.json"
  check "$sh: a base result without a failure is rejected" "$([ "$(chk "$TMP/r4.json")" = "results rejected: shape" ]; echo $?)"
  jq 'del(.dirs[0])' "$O" > "$TMP/r5.json"
  check "$sh: a missing example directory is rejected" \
    "$([ "$(chk "$TMP/r5.json")" = "results rejected: example directories" ]; echo $?)"
  echo 'not json' > "$TMP/r6.json"
  check "$sh: text that is not JSON is rejected" "$([ "$(chk "$TMP/r6.json")" = "results rejected: not JSON" ]; echo $?)"

  # A marker in the tree's own files: the same output is no longer the environment.
  echo 'operation not permitted' > "$R/clone/examples/env/notes.txt"
  O2="$R/only.json"
  out="$(run run "$R" --files "$TMP/files.json" --base "$BASE" --out "$O2" --dir examples/env)"
  check "$sh: --dir limits the pass to the named directory" "$(q "$O2" '[.dirs[].dir] == ["examples/env"]')"
  check "$sh: a marker in the head's own files makes it init-failed" "$(q "$O2" "$(d env '.head.record == "init-failed"')")"
  out="$(run run "$R" --files "$TMP/files.json" --base "$BASE" --out "$O2" --dir examples/other)"
  check "$sh: a --dir outside the change is refused" "$(printf '%s' "$out" | grep 'not an example directory of this change' > /dev/null; echo $?)"

  check "$sh: a symbolic link example directory is recorded, never entered" \
    "$(q "$O" "$(d linked '. == {dir:"examples/linked", reason:"skipped-symlink", affected:"all", head:null, base:null, outside:false}')")"
  check "$sh: nothing ran through the link" "$(grep -q '^linked ' "$TMP/tf.log"; [ $? = 1 ]; echo $?)"
  jq '.dirs[0].outside = true' "$O" > "$TMP/r7.json"
  check "$sh: a host result marked outside is rejected" "$([ "$(chk "$TMP/r7.json")" = "results rejected: shape" ]; echo $?)"

  # The run outside the sandbox, merged: only an entry that ended not-run-environment inside.
  rm -f "$R/clone/examples/env/init.env" "$R/clone/examples/env/notes.txt"
  run run "$R" --files "$TMP/files.json" --base "$BASE" --out "$R/outside.json" --dir examples/env > /dev/null
  out="$(run merge "$R" --results "$O" --outside "$R/outside.json" --out "$R/merged.json")"
  check "$sh: merge replaces the entry and marks it outside" \
    "$(q "$R/merged.json" "$(d env '.outside == true and .head.record == "code-result"')")"
  check "$sh: merge leaves every other entry as it was" \
    "$(jq -e --slurpfile a "$O" '[.dirs[] | select(.dir != "examples/env")] == [$a[0].dirs[] | select(.dir != "examples/env")]' "$R/merged.json" > /dev/null; echo $?)"
  run run "$R" --files "$TMP/files.json" --base "$BASE" --out "$R/other.json" --dir examples/codeok > /dev/null
  out="$(run merge "$R" --results "$O" --outside "$R/other.json" --out "$R/bad.json")"
  check "$sh: merge refuses an entry that did not end not-run-environment inside" \
    "$([ ! -e "$R/bad.json" ] && printf '%s' "$out" | grep 'do not pair' > /dev/null; echo $?)"

  # Provider code of the head writes the clone's .git: the merge base re-run runs none of the
  # programs planted there, with the base commit in the clone and fetched into a shallow one.
  planted() { # script, shallow or full -> 0 when the base re-ran and no planted program ran
    Rh="$(newrun)"
    [ "$2" = full ] || { rm -rf "$Rh/clone"; git clone -q --depth=1 "file://$up" "$Rh/clone"; }
    rm -f "$TMP/planted"/*; printf '%s' "${3:-}" > "$TMP/plant.on"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rh" --files "$TMP/files.json" --base "$BASE" --out "$Rh/v.json" --dir examples/regress > /dev/null 2>&1
    rm -f "$TMP/plant.on"
    [ -z "$(ls "$TMP/planted")" ] && [ "$(q "$Rh/v.json" "$(d regress '.base.record == "code-result" and .base.validate == 0')")" = 0 ]
  }
  for h in full shallow; do
    planted "$VP" "$h"
    check "$sh: a $h clone whose .git provider code wrote: the merge base re-run runs none of it" $?
  done
  rm -rf "$TMP/vph"; cp -R "${VP%/*}" "$TMP/vph"
  perl -0pe 's/  git init -q --template= "\$BTREE" .*?rm -rf -- "\$BTREE"; BASEFAIL=1; return 1; \}\n/  git -C "\$DIR" worktree add -q --detach -- "\$BTREE" "\$BASESHA" || { BASEFAIL=1; return 1; }\n/s' "$VP" > "$TMP/vph/verify-pass.sh"
  planted "$TMP/vph/verify-pass.sh" full
  check "$sh: the mutation that adds the base as a worktree of the clone is caught" \
    "$([ $? != 0 ] && ! cmp -s "$VP" "$TMP/vph/verify-pass.sh" && [ -n "$(ls "$TMP/planted")" ]; echo $?)"
  perl -0pe 's/GIT_ALLOW_PROTOCOL=https:file (.*?)base_git "\$W\/fetch" fetch -q --depth=1 -- "\$url"/$1base_git "\$DIR" fetch -q --depth=1 -- origin/' "$VP" > "$TMP/vph/verify-pass.sh"
  planted "$TMP/vph/verify-pass.sh" shallow
  check "$sh: the mutation that fetches in the clone is caught" \
    "$([ $? != 0 ] && ! cmp -s "$VP" "$TMP/vph/verify-pass.sh" && [ -e "$TMP/planted/transport" ]; echo $?)"
  # The origin URL rewritten to a command, on a machine whose git configuration allows that transport.
  ext_url() { GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.ext.allow GIT_CONFIG_VALUE_0=always planted "$1" shallow url; }
  ext_url "$VP"
  check "$sh: an origin URL provider code rewrote to a command is not run: the base is unavailable" \
    "$([ ! -e "$TMP/planted/transport" ] && [ "$(q "$Rh/v.json" "$(d regress '.base.record == "base-unavailable"')")" = 0 ]; echo $?)"
  perl -0pe 's/GIT_ALLOW_PROTOCOL=https:file //' "$VP" > "$TMP/vph/verify-pass.sh"
  ext_url "$TMP/vph/verify-pass.sh"
  check "$sh: the mutation without the protocol list is caught" \
    "$([ -e "$TMP/planted/transport" ] && ! cmp -s "$VP" "$TMP/vph/verify-pass.sh"; echo $?)"
  # A partial clone's promisor remote and a replace ref, as provider code can write them into the
  # clone's .git, are not used: no lazy fetch, and the merge base is read as itself.
  guard() { # script, lazy|replace -> 0 when the base re-ran as the merge base and nothing ran
    Rh="$(newrun)"; rm -f "$TMP/planted"/*
    if [ "$2" = lazy ]; then
      rm -rf "$Rh/clone"; git clone -q --depth=1 "file://$up" "$Rh/clone"
      git -C "$Rh/clone" config core.repositoryformatversion 1
      git -C "$Rh/clone" config extensions.partialClone lazy
      git -C "$Rh/clone" config remote.lazy.url "ext::sh -c touch% $TMP/planted/lazy"
      git -C "$Rh/clone" config remote.lazy.promisor true
      git -C "$Rh/clone" config protocol.ext.allow always
    else
      empty="$(git -C "$Rh/clone" -c user.name=t -c user.email=t@example.invalid commit-tree -m empty "$(git -C "$Rh/clone" mktree < /dev/null)")"
      git -C "$Rh/clone" replace "$BASE" "$empty"
    fi
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rh" --files "$TMP/files.json" --base "$BASE" --out "$Rh/v.json" --dir examples/regress > /dev/null 2>&1
    [ ! -e "$TMP/planted/lazy" ] && [ "$(q "$Rh/v.json" "$(d regress '.base.record == "code-result" and .base.validate == 0')")" = 0 ]
  }
  for g in "lazy GIT_NO_LAZY_FETCH" "replace GIT_NO_REPLACE_OBJECTS"; do
    k=${g% *} var=${g#* }
    guard "$VP" "$k"
    check "$sh: a $k setting of the clone does not reach the merge base re-run" $?
    perl -0pe "s/^(export [^\n]*?) ?$var=1/\$1/m" "$VP" > "$TMP/vph/verify-pass.sh"
    guard "$TMP/vph/verify-pass.sh" "$k"
    check "$sh: the mutation without $var is caught" "$([ $? != 0 ] && ! cmp -s "$VP" "$TMP/vph/verify-pass.sh"; echo $?)"
  done
  # An ssh origin is never dialled: the fetch would reach a host the clone's config names.
  overssh() { # script -> 0 when the base is unavailable and no ssh ran
    Rh="$(newrun)"; rm -rf "$Rh/clone"; git clone -q --depth=1 "file://$up" "$Rh/clone"
    git -C "$Rh/clone" config remote.origin.url "ssh://git@example.invalid/x.git"
    rm -f "$TMP/planted"/*
    GIT_SSH_COMMAND="touch $TMP/planted/ssh; false" PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rh" --files "$TMP/files.json" --base "$BASE" --out "$Rh/v.json" --dir examples/regress > /dev/null 2>&1
    [ ! -e "$TMP/planted/ssh" ] && [ "$(q "$Rh/v.json" "$(d regress '.base.record == "base-unavailable"')")" = 0 ]
  }
  overssh "$VP"; check "$sh: an ssh origin is refused: the base is unavailable" $?
  perl -0pe 's/GIT_ALLOW_PROTOCOL=https:file /GIT_ALLOW_PROTOCOL=https:ssh:file /' "$VP" > "$TMP/vph/verify-pass.sh"
  overssh "$TMP/vph/verify-pass.sh"
  check "$sh: the mutation that allows ssh is caught" "$([ -e "$TMP/planted/ssh" ] && ! cmp -s "$VP" "$TMP/vph/verify-pass.sh"; echo $?)"
  # An exported CDPATH makes cd print the directory it takes: the objects path stays one line.
  cdp() { # script -> 0 when a shallow clone fetched the base with CDPATH exported
    Rh="$(newrun)"; rm -rf "$Rh/clone"; git clone -q --depth=1 "file://$up" "$Rh/clone"
    CDPATH=. PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rh" --files "$TMP/files.json" --base "$BASE" --out "$Rh/v.json" --dir examples/regress > /dev/null 2>&1
    [ "$(q "$Rh/v.json" "$(d regress '.base.record == "code-result"')")" = 0 ]
  }
  cdp "$VP"; check "$sh: an exported CDPATH does not reach the objects path" $?
  if [ "$sh" = bash ]; then # zsh tries the current directory first and prints nothing
    perl -0pe 's/CDPATH= cd "\$\(/cd "\$(/' "$VP" > "$TMP/vph/verify-pass.sh"
    cdp "$TMP/vph/verify-pass.sh"
    check "$sh: the mutation that lets CDPATH reach it is caught" "$([ $? != 0 ] && ! cmp -s "$VP" "$TMP/vph/verify-pass.sh"; echo $?)"
  fi
  # A relative origin URL is relative to the clone, not to the directory the fetch runs in.
  relative() { # script -> 0 when a shallow clone with a relative origin fetched the base
    Rh="$(newrun)"; rm -rf "$Rh/clone"; git clone -q --depth=1 "file://$up" "$Rh/clone"
    git -C "$Rh/clone" config remote.origin.url "../../${up##*/}"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rh" --files "$TMP/files.json" --base "$BASE" --out "$Rh/v.json" --dir examples/regress > /dev/null 2>&1
    [ "$(q "$Rh/v.json" "$(d regress '.base.record == "code-result"')")" = 0 ]
  }
  relative "$VP"; check "$sh: a relative origin URL fetches the merge base" $?
  perl -0pe 's/\n    case "\$url" in [^\n]*//' "$VP" > "$TMP/vph/verify-pass.sh"
  relative "$TMP/vph/verify-pass.sh"
  check "$sh: the mutation that resolves it in the fetch directory is caught" "$([ $? != 0 ] && ! cmp -s "$VP" "$TMP/vph/verify-pass.sh"; echo $?)"
  rm -rf "$TMP/vph"

  # A merge base the clone cannot fetch.
  R2="$(newrun)"; X="$(printf 'f%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)"
  run run "$R2" --files "$TMP/files.json" --base "$X" --out "$R2/v.json" --dir examples/regress > /dev/null
  check "$sh: a merge base that cannot be fetched is base-unavailable" \
    "$(q "$R2/v.json" "$(d regress '.base == {init:null, validate:null, record:"base-unavailable", line:null}')")"

  # No terraform at all.
  R3="$(newrun)"
  PATH="$TMP/none:/usr/bin:/bin" "$sh" "$VP" run "$R3" --files "$TMP/files.json" --base "$BASE" --out "$R3/v.json" > /dev/null 2>&1
  check "$sh: without terraform the version is null" "$(q "$R3/v.json" '.terraform_version == null')"
  check "$sh: without terraform every verified example is terraform-absent" \
    "$(q "$R3/v.json" 'all(.dirs[] | select(.reason == "verified"); .head == {init:null, validate:null, record:"terraform-absent", line:null} and .base == null)')"
  check "$sh: without terraform the version bump skip still holds" "$(q "$R3/v.json" "$(d bump '.reason == "skipped-version-bump"')")"

  # Refused inputs write nothing.
  out="$(run run "$TMP/notarun" --files "$TMP/files.json" --base "$BASE" --out "$TMP/x.json")"
  check "$sh: a path that is not a run directory is refused" "$(printf '%s' "$out" | grep 'not a run directory' > /dev/null; echo $?)"
  out="$(run run "$R3" --files "$TMP/files.json" --base main --out "$R3/x.json")"
  out="$(run run "$R3" --files "$TMP/files.json" --base "$BASE
$BASE" --out "$R3/x.json")"
  check "$sh: a base of two lines is refused" "$([ ! -e "$R3/x.json" ] && printf '%s' "$out" | grep 'full commit SHA' > /dev/null; echo $?)"
  check "$sh: a base that is not a full SHA is refused" "$([ ! -e "$R3/x.json" ] && printf '%s' "$out" | grep 'full commit SHA' > /dev/null; echo $?)"
  echo '{"filename":"x"}' > "$TMP/bad.json"
  out="$(run run "$R3" --files "$TMP/bad.json" --base "$BASE" --out "$R3/x.json")"
  check "$sh: a files list that is not an array of file objects is refused" "$([ ! -e "$R3/x.json" ]; echo $?)"

  # Example selection: mtf-facts affected, resolved outside the workspace, or every example.
  R4="$(newrun)"
  sel() { PATH="${2:-$TMP/facts}:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" select "$R4" --files "$TMP/files.json" > "$TMP/sel.json" 2>&1; q "$TMP/sel.json" "$1"; }
  ALLSEL='[.dirs[].dir] == ["examples/brokenbase","examples/bump","examples/bumpmajor","examples/codeok","examples/env","examples/initfail","examples/linked","examples/net","examples/net2","examples/newfail","examples/regress"] and all(.dirs[]; .affected == "all")'
  check "$sh: without mtf-facts every example is selected, reason all" \
    "$(sel ".selection == {tool:\"absent\", fallback:null, inert:false} and $ALLSEL" "$TMP/none")"
  facts '{schema_version:1, inert:false, fallback:null, changed:["main.tf"],
    examples:([{dir:"examples/regress", reason:"touched"}, {dir:"examples/codeok", reason:"caller"}]
      + [$r[] | select(. != "regress" and . != "codeok") | {dir:"examples/\(.)", reason:"all"}])}'
  : > "$TMP/facts.log"
  check "$sh: mtf-facts orders the selection: touched, caller, then the rest" \
    "$(sel '.selection == {tool:"mtf-facts", fallback:null, inert:false}
      and [.dirs[] | "\(.affected) \(.dir)"][:3] == ["touched examples/regress","caller examples/codeok","all examples/brokenbase"]
      and (.dirs | length) == 11 and .dirs[-1].dir == "examples/linked"')"
  check "$sh: mtf-facts runs on the module root with the changed files list" \
    "$(grep -qE "^affected $R4/clone --diff $R4/verify-select/affected-files.json --json\$" "$TMP/facts.log"; echo $?)"
  facts '{schema_version:1, inert:true, fallback:null, changed:["README.md"], examples:[$r[] | {dir:"examples/\(.)", reason:"all"}]}'
  check "$sh: an inert change keeps every example in the tool's order, recorded" \
    "$(sel '.selection == {tool:"mtf-facts", fallback:null, inert:true} and (.dirs | length) == 11 and .dirs[0].dir == "examples/brokenbase"')"
  facts '{schema_version:1, inert:false, fallback:"unparsed", changed:["main.tf"], examples:[$r[] | {dir:"examples/\(.)", reason:"all"}]}'
  check "$sh: the tool's own fallback is recorded, every example selected" \
    "$(sel '.selection == {tool:"mtf-facts", fallback:"unparsed", inert:false} and (.dirs | length) == 11')"
  facts '{}' fail
  check "$sh: a failing mtf-facts selects every example, recorded" \
    "$(sel ".selection == {tool:\"failed\", fallback:null, inert:false} and $ALLSEL")"
  facts '{}' garbage
  check "$sh: output that is not JSON is a failure" "$(sel '.selection.tool == "failed"')"
  facts '{schema_version:1, inert:false, fallback:null, changed:[], examples:[$r[1:][] | {dir:"examples/\(.)", reason:"all"}]}'
  check "$sh: a document missing an example is invalid, every example selected" \
    "$(sel ".selection == {tool:\"invalid\", fallback:null, inert:false} and $ALLSEL")"
  facts '{schema_version:1, inert:false, fallback:null, changed:[], examples:([$r[] | {dir:"examples/\(.)", reason:"all"}] + [{dir:"examples/../x", reason:"all"}])}'
  check "$sh: a path outside the pattern is invalid" "$(sel '.selection.tool == "invalid"')"
  facts '{schema_version:1, inert:true, fallback:"unparsed", changed:[], examples:[$r[] | {dir:"examples/\(.)", reason:"all"}]}'
  check "$sh: inert with a fallback is invalid" "$(sel '.selection.tool == "invalid" and (.dirs | length) == 11')"
  mkdir -p "$R4/clone/bin" && cp "$TMP/facts/mtf-facts" "$R4/clone/bin/" && facts '{schema_version:1, inert:true, fallback:null, changed:[], examples:[]}'
  check "$sh: an mtf-facts inside the workspace is never run" \
    "$(sel '.selection.tool == "absent"' "$R4/clone/bin")"
  rm -rf "$R4/clone/bin"

  # A module under a prefix: mtf-facts gets the module root and the files list cut to it.
  R6="$(mktemp -d "$TMP/pr-review.XXXXXX")"; mkdir -p "$R6/clone/mod/examples/a" "$R6/clone/mod/examples/b"
  echo 'module "m" { source = "../../" }' > "$R6/clone/mod/examples/a/main.tf"; cp "$R6/clone/mod/examples/a/main.tf" "$R6/clone/mod/examples/b/main.tf"
  { f mod/main.tf modified; f other/x.tf modified; f mod/examples/b/main.tf added; } | jq -s . > "$TMP/files6.json"
  jq -n '{schema_version:1, inert:false, fallback:null, changed:["main.tf"], examples:[{dir:"examples/b", reason:"touched"}, {dir:"examples/a", reason:"caller"}]}' > "$TMP/facts.out"; : > "$TMP/facts.mode"
  PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" select "$R6" --files "$TMP/files6.json" --prefix mod > "$TMP/sel6.json" 2>&1
  check "$sh: under a prefix, the selection is repository-relative in the tool's order" \
    "$(q "$TMP/sel6.json" '[.dirs[] | "\(.affected) \(.dir)"] == ["touched mod/examples/b", "caller mod/examples/a"]')"
  check "$sh: under a prefix, mtf-facts reads the files list cut to the module root" \
    "$(jq -e '[.[].filename] == ["main.tf", "examples/b/main.tf"]' "$TMP/facts-diff.json" > /dev/null 2>&1; echo $?)"
  # A rename out of the module root reaches mtf-facts as a removed file at its old path, through the
  # shared module-files.jq, with a copy that keeps the old prefix cut caught.
  jq -n '[{filename: "mod/main.tf", status: "modified"}, {filename: "other/vars.tf", previous_filename: "mod/vars.tf", status: "renamed", additions: 0, deletions: 0}]' > "$TMP/files6r.json"
  sel6r() { rm -f "$TMP/facts-diff.json"; PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$1" select "$R6" --files "$TMP/files6r.json" --prefix mod > /dev/null 2>&1
    jq -e '. == [{filename: "main.tf", status: "modified"}, {filename: "vars.tf", status: "removed"}]' "$TMP/facts-diff.json" > /dev/null 2>&1; }
  check "$sh: under a prefix, a rename out of the module root reaches mtf-facts as a removed file" "$(sel6r "$VP"; echo $?)"
  perl -0pe 's/include "module-files"; module_files\(\$p\)/[.[] | select((.filename | startswith(\$p)) or ((.previous_filename \/\/ "") | startswith(\$p))) | .filename |= ltrimstr(\$p) | if .previous_filename then .previous_filename |= ltrimstr(\$p) else . end]/' "$VP" > "$TMP/vp-mf.sh"
  check "$sh: self-check: the old prefix cut is caught" "$( ! cmp -s "$VP" "$TMP/vp-mf.sh" && ! sel6r "$TMP/vp-mf.sh"; echo $?)"

  # A submodule whose examples sit at the repository root: those whose local source resolves to
  # it are selected after its own, touched before caller; the rest, a source that climbs out of
  # the repository, a link and a module root reached through a link are not.
  R9="$(mktemp -d "$TMP/pr-review.XXXXXX")"; C9="$R9/clone"
  mkdir -p "$C9/modules/a/examples/own" "$C9/modules/b" "$C9/examples/calls" "$C9/examples/touched" \
    "$C9/examples/other" "$C9/examples/escape" "$C9/examples/vialink" "$C9/outside"
  echo 'variable "v" {}' > "$C9/modules/a/main.tf"; cp "$C9/modules/a/main.tf" "$C9/modules/b/main.tf"
  echo 'module "a" { source = "../../" }' > "$C9/modules/a/examples/own/main.tf"
  printf 'module "a" {\n  source  = "../../modules/a"\n}\n' > "$C9/examples/calls/main.tf"
  echo 'module "a" { source = "./../../modules/a/" }' > "$C9/examples/touched/main.tf"
  echo 'module "b" { source = "../../modules/b" }' > "$C9/examples/other/main.tf"
  echo 'module "a" { source = "../../../clone/modules/a" }' > "$C9/examples/escape/main.tf"
  ln -s modules/a "$C9/alink"; echo 'module "a" { source = "../../alink" }' > "$C9/examples/vialink/main.tf"
  ln -s calls "$C9/examples/linked"
  # A source that is no module call: commented out, in a block comment, in a heredoc, a file source.
  mkdir -p "$C9/examples/commented" "$C9/examples/blockcomment" "$C9/examples/heredoc" "$C9/examples/filesource"
  printf 'module "b" { source = "../../modules/b" }\n# module "a" { source = "../../modules/a" }\n' > "$C9/examples/commented/main.tf"
  printf '/* module "a" {\n  source = "../../modules/a"\n} */\n' > "$C9/examples/blockcomment/main.tf"
  printf 'locals {\n  x = <<-EOT\n    module "a" {\n      source = "../../modules/a"\n    }\n    EOT\n}\n' > "$C9/examples/heredoc/main.tf"
  printf 'resource "aws_s3_object" "o" {\n  source = "../../modules/a/main.tf"\n}\nresource "aws_s3_object" "p" {\n  source = "../../modules/a"\n}\n' > "$C9/examples/filesource/main.tf"
  ln -s ../examples/calls/main.tf "$C9/outside/x.tf"; mkdir "$C9/examples/tflink"; ln -s ../../outside/x.tf "$C9/examples/tflink/main.tf"
  git -C "$C9" init -q && git -C "$C9" add -A && git -C "$C9" -c user.name=t -c user.email=t@example.invalid commit -qm head
  { f modules/a/main.tf modified; f examples/touched/main.tf modified; } | jq -s . > "$TMP/files9.json"
  sel9() { PATH="${2:-$TMP/none}:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" select "$R9" --files "$TMP/files9.json" --prefix "$1" 2>&1; }
  sel9 modules/a > "$TMP/sel9.json"
  check "$sh: a submodule change selects the repository root examples that call it, touched first, after its own" \
    "$(q "$TMP/sel9.json" '[.dirs[] | "\(.affected) \(.dir)"] == ["all modules/a/examples/own", "touched examples/touched", "caller examples/calls"]')"
  check "$sh: a root example calling another submodule, a source out of the repository, a link or a .tf link is not selected" \
    "$(q "$TMP/sel9.json" '[.dirs[].dir] | all(.[]; IN("examples/other", "examples/escape", "examples/vialink", "examples/linked", "examples/tflink") | not)')"
  check "$sh: a source in a comment, a block comment, a heredoc or a resource is no module call" \
    "$(q "$TMP/sel9.json" '[.dirs[].dir] | all(.[]; IN("examples/commented", "examples/blockcomment", "examples/heredoc", "examples/filesource") | not)')"
  check "$sh: the other submodule is called from beside a commented-out call" \
    "$(q <(sel9 modules/b) '[.dirs[].dir] == ["examples/commented", "examples/other"]')"
  jq -n '{schema_version:1, inert:false, fallback:null, changed:["main.tf"], examples:[{dir:"examples/own", reason:"touched"}]}' > "$TMP/facts.out"; : > "$TMP/facts.mode"
  check "$sh: with mtf-facts, the root examples follow the tool's own list" \
    "$(q <(sel9 modules/a "$TMP/facts") '.selection.tool == "mtf-facts" and [.dirs[] | "\(.affected) \(.dir)"] == ["touched modules/a/examples/own", "touched examples/touched", "caller examples/calls"]')"
  # An mtf-facts whose version report lists affected --module-root: one run on the repository
  # root gives the module root's examples and the root examples that call it; the selection is
  # the one the scan gives. A report that does not fit falls back to the scan.
  feat() { jq -n --argjson f "$1" '{schema_version:1, name:"mtf-facts", version:"v0.13.0", reports:{affected:1}, features:$f}' > "$TMP/facts.version"; }
  feat '["cmd:affected","flag:affected:module-root"]'
  rootrep() { fresh; jq -n "$1" > "$TMP/facts.out"; : > "$TMP/facts.mode"; }
  rootrep '{schema_version:1, module_root:"modules/a", inert:false, fallback:null, changed:["modules/a/main.tf","examples/touched/main.tf"],
    examples:[{dir:"examples/touched", reason:"touched"}, {dir:"modules/a/examples/own", reason:"touched"}, {dir:"examples/calls", reason:"caller"}]}'
  : > "$TMP/facts.log"
  check "$sh: with affected --module-root, the selection is the scan's order, own examples first" \
    "$(q <(sel9 modules/a "$TMP/facts") '.selection == {tool:"mtf-facts", fallback:null, inert:false} and [.dirs[] | "\(.affected) \(.dir)"] == ["touched modules/a/examples/own", "touched examples/touched", "caller examples/calls"]')"
  check "$sh: affected --module-root runs once, on the repository root with the whole files list as an absolute copy" \
    "$([ "$(cat "$TMP/facts.log")" = "affected $C9 --module-root modules/a --diff $R9/verify-select/affected-files.json --json" ] && cmp -s "$TMP/files9.json" "$TMP/facts-diff.json"; echo $?)"
  rootrep '{schema_version:1, module_root:"modules/a", inert:false, fallback:null, changed:["modules/a/main.tf"],
    examples:[{dir:"modules/a/examples/own", reason:"caller"}, {dir:"examples/zz", reason:"all", unresolved:true}, {dir:"examples/touched", reason:"all"}, {dir:"examples/calls", reason:"caller"}]}'
  check "$sh: a root example that calls the module root is a caller, one the tool could not resolve comes last with reason all" \
    "$(q <(sel9 modules/a "$TMP/facts") '[.dirs[] | "\(.affected) \(.dir)"] == ["caller modules/a/examples/own", "caller examples/calls", "caller examples/touched"]')"
  for bad in '.module_root = "modules/b"' '.examples += [{dir:"examples/a b", reason:"all"}]' '.examples |= map(select(.dir != "modules/a/examples/own"))' \
      '.examples += [{dir:"modules/a/examples/nope", reason:"all"}]' '.examples[0].unresolved = true' \
      '.examples += [{dir:"examples/calls", reason:"caller"}]' '.examples += [{dir:"modules/a/examples/own", reason:"all"}]'; do
    fresh; jq "$bad" "$TMP/facts.out" > "$TMP/facts.bad" && cp "$TMP/facts.out" "$TMP/facts.good" && cp "$TMP/facts.bad" "$TMP/facts.out"
    check "$sh: a module root report that does not fit ($bad) is invalid, the scan selects" \
      "$(q <(sel9 modules/a "$TMP/facts") '.selection.tool == "invalid" and [.dirs[] | "\(.affected) \(.dir)"] == ["all modules/a/examples/own", "touched examples/touched", "caller examples/calls"]')"
    cp "$TMP/facts.good" "$TMP/facts.out"
  done
  feat '["cmd:affected"]'; : > "$TMP/facts.log"
  check "$sh: a version report without the feature keeps the run on the module root and the scan" \
    "$([ "$(q <(sel9 modules/a "$TMP/facts") '[.dirs[1:][] | "\(.affected) \(.dir)"] == ["touched examples/touched", "caller examples/calls"]')" = 0 ] && grep -q "^affected $C9/modules/a --diff" "$TMP/facts.log"; echo $?)"
  # The negative self-check: a copy that takes the module root path with no feature check, and
  # one that does not check the report's module root.
  feat '["cmd:affected","flag:affected:module-root"]'
  rootrep '{schema_version:1, module_root:"modules/b", inert:false, fallback:null, changed:[], examples:[{dir:"modules/a/examples/own", reason:"all"}]}'
  perl -0pe 's/ and \.module_root == \(\$pre \| rtrimstr\("\/"\)\)//' "$VP" > "$TMP/vp-mr.sh"
  check "$sh: the mutation without the module root check is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-mr.sh" && PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$TMP/vp-mr.sh" select "$R9" --files "$TMP/files9.json" --prefix modules/a 2>&1 | jq -e '.selection.tool == "mtf-facts"' > /dev/null; echo $?)"
  rm -f "$TMP/facts.version"; : > "$TMP/facts.log"
  perl -0pe 's/\[ -n "\$PREFIX" \] && facts_has flag:affected:module-root/[ -n "\$PREFIX" ]/' "$VP" > "$TMP/vp-gate.sh"
  PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$TMP/vp-gate.sh" select "$R9" --files "$TMP/files9.json" --prefix modules/a > /dev/null 2>&1
  check "$sh: the mutation without the feature check is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-gate.sh" && grep -q -- '--module-root' "$TMP/facts.log"; echo $?)"
  # mutsel: 0 when the script's select output is JSON that does not satisfy the jq test.
  mutsel() { # script, files, prefix, jq test
    PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$1" select "$R9" --files "$2" --prefix "$3" > "$TMP/mut.json" 2>&1
    jq -e . "$TMP/mut.json" > /dev/null 2>&1 && ! jq -e "$4" "$TMP/mut.json" > /dev/null 2>&1
  }
  feat '["cmd:affected","flag:affected:module-root"]'
  # A directory listed twice in a module root report makes it invalid; the scan selects.
  rootrep '{schema_version:1, module_root:"modules/a", inert:false, fallback:null, changed:["modules/a/main.tf"],
    examples:[{dir:"modules/a/examples/own", reason:"caller"}, {dir:"examples/calls", reason:"caller"}, {dir:"examples/calls", reason:"caller"}]}'
  DUPOK='.selection.tool == "invalid"'
  check "$sh: a module root report that lists a directory twice is invalid" \
    "$(q <(sel9 modules/a "$TMP/facts") "$DUPOK")"
  perl -0pe 's/(AFFECTED_ROOT_JQ=.*?)\n  and \(\[\.examples\[\]\.dir\] \| length == \(unique \| length\)\)/$1/s' "$VP" > "$TMP/vp-dup.sh"
  check "$sh: the mutation without the no-duplicate check of the module root report is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-dup.sh" && mutsel "$TMP/vp-dup.sh" "$TMP/files9.json" modules/a "$DUPOK"; echo $?)"
  # Under a fallback every root example stays reason all; only a report with none says caller.
  rootrep '{schema_version:1, module_root:"modules/a", inert:false, fallback:"dynamic-source", changed:["modules/a/main.tf"],
    examples:[{dir:"modules/a/examples/own", reason:"all"}, {dir:"examples/calls", reason:"all"}, {dir:"examples/touched", reason:"all"}]}'
  FBOK='.selection.fallback == "dynamic-source" and [.dirs[] | "\(.affected) \(.dir)"] == ["all modules/a/examples/own", "all examples/calls", "all examples/touched"]'
  check "$sh: under a fallback the root examples keep reason all, none is a caller" \
    "$(q <(sel9 modules/a "$TMP/facts") "$FBOK")"
  perl -0pe 's/\\\(\$cl\)/caller/' "$VP" > "$TMP/vp-fb.sh"
  check "$sh: the mutation that labels every root example a caller under a fallback is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-fb.sh" && mutsel "$TMP/vp-fb.sh" "$TMP/files9.json" modules/a "$FBOK"; echo $?)"
  # A relative --files reaches an engine that runs from /: it gets an absolute copy.
  rootrep '{schema_version:1, module_root:"modules/a", inert:false, fallback:null, changed:["modules/a/main.tf"],
    examples:[{dir:"modules/a/examples/own", reason:"caller"}]}'
  : > "$TMP/facts.log"; rm -f "$TMP/facts-diff.json"
  (cd "$TMP" && PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" select "$R9" --files files9.json --prefix modules/a > "$TMP/selrel.json" 2>&1)
  check "$sh: a relative --files reaches the module root run as an absolute copy" \
    "$([ "$(cat "$TMP/facts.log")" = "affected $C9 --module-root modules/a --diff $R9/verify-select/affected-files.json --json" ] && cmp -s "$TMP/files9.json" "$TMP/facts-diff.json" && [ "$(q "$TMP/selrel.json" '.selection.tool == "mtf-facts"')" = 0 ]; echo $?)"
  perl -0pe 's/(--module-root "\$\{PREFIX%\/\}" \\\n\s+--diff )"\$W\/affected-files\.json"/$1"\$FILES"/' "$VP" > "$TMP/vp-rel.sh"
  : > "$TMP/facts.log"; fresh
  (cd "$TMP" && PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$TMP/vp-rel.sh" select "$R9" --files files9.json --prefix modules/a > /dev/null 2>&1)
  check "$sh: the mutation that passes --files as given to the module root run is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-rel.sh" && grep -q -- '--diff files9.json ' "$TMP/facts.log"; echo $?)"
  # One `affected` report per module root for the commands that select before any provider code
  # runs: select writes and reads it in the run directory, run reads it once and removes it, check
  # and coverage never read it. The key is a hash of the inputs; a file with another key, one that
  # is no report, one over the cap, a link, one open to others or one holding two documents is not
  # used, and the run is made again.
  rootrep '{schema_version:1, module_root:"modules/a", inert:false, fallback:null, changed:["modules/a/main.tf"],
    examples:[{dir:"modules/a/examples/own", reason:"caller"}]}'
  selx() { # script, module root prefix (and files list): one select; the selection tool on standard output
    PATH="${FACTSDIR:-$TMP/facts}:$TMP/bin:/usr/bin:/bin" "$sh" "$1" select "${RX:-$R9}" --files "${3:-$TMP/files9.json}" --prefix "$2" 2> /dev/null | jq -r '.selection.tool'
  }
  nrun() { grep -c '^affected ' "$TMP/facts.log"; }
  cachef() { printf '%s\n' "${RX:-$R9}"/affected-cache/*.json; }
  covx() { # script: one coverage run of modules/a; the cov file on standard output
    PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$1" coverage "$R9" --files "$TMP/files9.json" --out "$TMP/cov-x.json" --prefix modules/a --no-plan > /dev/null 2>&1
    cat "$TMP/cov-x.json" 2> /dev/null; rm -f "$TMP/cov-x.json"
  }
  # t_once: three selects, then a coverage run, which makes its own, then a second module root twice.
  t_once() { # script
    fresh; : > "$TMP/facts.log"
    selx "$1" modules/a > /dev/null; selx "$1" modules/a > /dev/null; selx "$1" modules/a > /dev/null
    [ "$(nrun)" = 1 ] || return 1
    covx "$1" > /dev/null; [ "$(nrun)" = 2 ] || return 1
    selx "$1" modules/b > /dev/null; selx "$1" modules/b > /dev/null
    [ "$(nrun)" = 3 ] && [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 3 ]
  }
  check "$sh: a traced review starts one affected process per module root for select, and coverage makes its own" "$(t_once "$VP"; echo $?)"
  # The same with no feature of the module root: the plain run is shared too.
  feat '["cmd:affected"]'; fresh; : > "$TMP/facts.log"
  jq -n '{schema_version:1, inert:false, fallback:null, changed:["main.tf"], examples:[{dir:"examples/own", reason:"touched"}]}' > "$TMP/facts.out"
  selx "$VP" modules/a > /dev/null; selx "$VP" modules/a > /dev/null
  check "$sh: the plain run of a binary with no module root feature is made once" "$([ "$(nrun)" = 1 ]; echo $?)"
  feat '["cmd:affected","flag:affected:module-root"]'
  rootrep '{schema_version:1, module_root:"modules/a", inert:false, fallback:null, changed:["modules/a/main.tf"],
    examples:[{dir:"modules/a/examples/own", reason:"caller"}]}'
  # Providers of the head run between select and coverage: a report forged in the cache after the
  # select reaches select (before any provider) but neither coverage nor check.
  t_forged() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1
    jq -c '.report.inert = true | .report.examples = []' "$f" > "$f.x" && mv "$f.x" "$f"; chmod 600 "$f"
    [ "$(covx "$1" | jq -r '.inert // false')" = false ] && [ "$(nrun)" = 2 ]
  }
  check "$sh: coverage does not read a report forged in the cache, it makes its own" "$(t_forged "$VP"; echo $?)"
  # run reads the report for its selection and removes the directory before any provider runs.
  t_rundel() { # script
    fresh; Rr="$(newrun)"; mkdir -m 700 "$Rr/affected-cache"; : > "$Rr/affected-cache/x.json"
    PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$1" run "$Rr" --files "$TMP/files.json" --base "$BASE" --dir examples/codeok --out "$Rr/o.json" > /dev/null 2>&1
    [ -f "$Rr/o.json" ] && [ ! -e "$Rr/affected-cache" ]
  }
  check "$sh: run removes the cache directory once it has selected" "$(t_rundel "$VP"; echo $?)"
  # A cache file that holds another key than its name is not used.
  t_key() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1
    jq -c '.key = "0000" | .report.module_root = "modules/zzz"' "$f" > "$f.x" && mv "$f.x" "$f"; chmod 600 "$f"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ] && jq -e --arg k "$(basename "$f" .json)" '.key == $k' "$f" > /dev/null
  }
  check "$sh: a cache file whose key does not match is recomputed and written again" "$(t_key "$VP"; echo $?)"
  # A file that is no JSON, one with no report, one holding two documents and one over the cap are
  # recomputed too, and the file is written again with one document.
  t_corrupt() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1; cp "$f" "$TMP/cache.good"
    printf 'not json {' > "$f"; chmod 600 "$f"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ] || return 1
    jq -c '.report = null' "$f" > "$f.x" && mv "$f.x" "$f"; chmod 600 "$f"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 3 ]
  }
  check "$sh: a corrupt cache file is recomputed" "$(t_corrupt "$VP"; echo $?)"
  t_two() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1
    { cat "$f"; jq -c '.report.module_root = "modules/zzz"' "$f"; } > "$f.x" && mv "$f.x" "$f"; chmod 600 "$f"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ] && [ "$(jq -s length "$f")" = 1 ]
  }
  check "$sh: a cache file with two documents is recomputed and written again with one" "$(t_two "$VP"; echo $?)"
  t_big() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1
    head -c 1100000 /dev/zero | tr '\0' ' ' >> "$f"; chmod 600 "$f"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ] && [ "$(wc -c < "$f")" -lt 1048576 ]
  }
  check "$sh: a cache file over 1 MiB is recomputed" "$(t_big "$VP"; echo $?)"
  # A cache directory or file open to group or others is not used; a link is not used either.
  t_mode() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1
    chmod 666 "$f"; [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ] || return 1
    chmod 666 "$f"; selx "$1" modules/a > /dev/null; [ "$(nrun)" = 3 ]
  }
  check "$sh: a cache file writable by others is not used" "$(t_mode "$VP"; echo $?)"
  t_dirmode() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    chmod 777 "${RX:-$R9}/affected-cache"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ] && [ "$(perl -e "printf q(%o), (stat shift)[2] & 07777" "${RX:-$R9}/affected-cache")" = 700 ]
  }
  check "$sh: a cache directory writable by others is not used and is replaced by a private one" "$(t_dirmode "$VP"; echo $?)"
  t_link() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    mv "$R9/affected-cache" "$R9/affected-real"; ln -s "$R9/affected-real" "$R9/affected-cache"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ]; rc=$?
    rm -rf "$R9/affected-cache" "$R9/affected-real"; return $rc
  }
  check "$sh: a cache directory that is a link is not used" "$(t_link "$VP"; echo $?)"
  t_flink() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1
    mv "$f" "$TMP/cache.real"; chmod 600 "$TMP/cache.real"; ln -s "$TMP/cache.real" "$f"
    [ "$(selx "$1" modules/a)" = mtf-facts ] && [ "$(nrun)" = 2 ]
  }
  check "$sh: a cache file that is a link is not used" "$(t_flink "$VP"; echo $?)"
  # The report is written through a fresh temporary file, never a fixed name a planted link could use.
  t_tmplink() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    f="$(cachef)"; [ -f "$f" ] || return 1
    rm -f "$f"; echo victim > "$TMP/victim"; ln -s "$TMP/victim" "${f%.json}.tmp"
    selx "$1" modules/a > /dev/null
    [ "$(cat "$TMP/victim")" = victim ] && [ -f "$f" ]
  }
  check "$sh: a link planted at the old temporary name is not written through" "$(t_tmplink "$VP"; echo $?)"
  # Another input gives another key: the files list, the head, the clone, the module root, the
  # version report, the binary's path, the binary's content.
  t_files() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    jq '. + [{filename:"modules/a/extra.tf", status:"added", additions:1, deletions:0}]' "$TMP/files9.json" > "$TMP/files9b.json"
    selx "$1" modules/a "$TMP/files9b.json" > /dev/null; [ "$(nrun)" = 2 ]
  }
  check "$sh: a changed files list gives another key, the run is made again" "$(t_files "$VP"; echo $?)"
  t_report() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    feat '["cmd:affected","flag:affected:module-root","cmd:other"]'
    selx "$1" modules/a > /dev/null; rc=$?; feat '["cmd:affected","flag:affected:module-root"]'
    [ "$(nrun)" = 2 ] && [ "$rc" = 0 ]
  }
  check "$sh: a changed version report gives another key, the run is made again" "$(t_report "$VP"; echo $?)"
  t_path() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    mkdir -p "$TMP/facts2"; cp "$TMP/facts/mtf-facts" "$TMP/facts2/mtf-facts"
    FACTSDIR="$TMP/facts2" selx "$1" modules/a > /dev/null; [ "$(nrun)" = 2 ]
  }
  check "$sh: the same binary at another path gives another key" "$(t_path "$VP"; echo $?)"
  t_binsha() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    cp "$TMP/facts/mtf-facts" "$TMP/mtf-facts.bak"; printf '# changed\n' >> "$TMP/facts/mtf-facts"
    selx "$1" modules/a > /dev/null; rc=$?; cp "$TMP/mtf-facts.bak" "$TMP/facts/mtf-facts"; chmod +x "$TMP/facts/mtf-facts"
    [ "$(nrun)" = 2 ] && [ "$rc" = 0 ]
  }
  check "$sh: a binary with other content at the same path gives another key" "$(t_binsha "$VP"; echo $?)"
  t_prefix() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null; selx "$1" modules/b > /dev/null; [ "$(nrun)" = 2 ]
  }
  check "$sh: another module root gives another key" "$(t_prefix "$VP"; echo $?)"
  t_head() { # script
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    git -C "$C9" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m next
    selx "$1" modules/a > /dev/null; [ "$(nrun)" = 2 ]
  }
  check "$sh: a new head commit gives another key" "$(t_head "$VP"; echo $?)"
  t_clone() { # script: the same files in a second run directory at the same head; the cache copied there
    fresh; : > "$TMP/facts.log"; selx "$1" modules/a > /dev/null
    R9b="$(mktemp -d "$TMP/pr-review.XXXXXX")"; cp -R "$R9/." "$R9b/"
    RX="$R9b" selx "$1" modules/a > /dev/null; rc=$?; rm -rf "$R9b"
    [ "$(nrun)" = 2 ] && [ "$rc" = 0 ]
  }
  check "$sh: the same inputs under another clone path give another key" "$(t_clone "$VP"; echo $?)"
  mutcache() { # name, perl substitution, case function
    perl -0pe "$2" "$VP" > "$TMP/vp-cache.sh"
    if cmp -s "$VP" "$TMP/vp-cache.sh"; then check "$sh: $1 (the mutation changed nothing)" 1; return; fi
    check "$sh: the mutation $1 is caught" "$( ! "$3" "$TMP/vp-cache.sh" > /dev/null 2>&1; echo $?)"
  }
  mutcache "that never reads the cache" 's/  if \[ -n "\$ar_key" \] && affected_cached "\$ar_key"; then return 0; fi\n//' t_once
  mutcache "that never stores the report" 's/ && \[ "\$CMD" = select \] && affected_store "\$ar_key"/ \&\& false/' t_once
  mutcache "that lets coverage and check read the cache" 's/case "\$CMD" in select \| run\) AFFCACHE=1 ;; esac/AFFCACHE=1/' t_forged
  mutcache "that keeps the cache after run selected" 's/\nrm -rf -- "\$RUN\/affected-cache"\n/\n/' t_rundel
  mutcache "that does not compare the key" 's/ and \.key == \$k//' t_key
  mutcache "that takes a file with no report" 's/ and \(\.report \| type == "object"\)//' t_corrupt
  mutcache "that takes a file of two documents" 's/length == 1 and \(\.\[0\] \| type == "object"/true and (.[0] | type == "object"/' t_two
  mutcache "with no size cap" 's/  \[ "\$\(wc -c < "\$ac_f"\)" -le 1048576 \] \|\| return 1\n//' t_big
  mutcache "that takes a file open to others" 's/  owned_private "\$ac_f" \|\| return 1\n//' t_mode
  mutcache "that takes a directory open to others" 's/  owned_private "\$ac_d" \|\| return 1\n//' t_dirmode
  mutcache "that writes into a directory open to others" 's/ \|\| \{ \[ -e "\$as_d" \] && ! \{ \[ -d "\$as_d" \] && owned_private "\$as_d"; \}; \}//' t_dirmode
  mutcache "that follows a linked cache directory" 's/\[ -d "\$ac_d" \] && \[ ! -L "\$ac_d" \] && //' t_link
  mutcache "that follows a linked cache file" 's/ && \[ ! -L "\$ac_f" \]//' t_flink
  mutcache "that writes through a fixed temporary name" 's/as_t="\$\(mktemp "\$as_d\/\.tmp\.XXXXXX" 2> \/dev\/null\)" \|\| return 0/as_t="\$as_d\/\$1.tmp"/' t_tmplink
  mutcache "with the files list out of the key" 's/"\$\{ak_files%% \*\}" //' t_files
  mutcache "with the version report out of the key" 's/ "\$\{ak_rep%% \*\}" \\\n/ \\\n/' t_report
  mutcache "with the binary path out of the key" 's/ "\$FACTS_BIN" "\$\{ak_bin%% \*\}"/ "\${ak_bin%% *}"/' t_path
  mutcache "with the binary content out of the key" 's/ "\$\{ak_bin%% \*\}"//' t_binsha
  mutcache "with the module root out of the key" 's/"\$CROOT" "\$PREFIX" /"\$CROOT" /' t_prefix
  mutcache "with the head out of the key" 's/"\$\{ak_files%% \*\}" "\$ak_head" /"\${ak_files%% *}" /' t_head
  mutcache "with the clone path out of the key" 's/printf .%s\\0. "\$CROOT" /printf "%s\\0" /' t_clone
  fresh; : > "$TMP/facts.log"
  # Started by a bare relative name, the script still finds facts-resolve.sh beside it.
  cp "$VP" "$TMP/vp-bare.sh"
  sed 's|^HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"$|HERE="${0%/*}"|' "$VP" > "$TMP/vp-bare-mut.sh"
  bare() { (cd "$TMP" && PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$1" select "$R9" --files files9.json --prefix modules/a 2> /dev/null | jq -e '.selection.tool == "mtf-facts"' > /dev/null 2>&1); }
  check "$sh: started by a bare relative name the script reads facts-resolve.sh from its own directory" "$(bare vp-bare.sh; echo $?)"
  check "$sh: the mutation that reads the resolver through the script name is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-bare-mut.sh" && ! bare vp-bare-mut.sh; echo $?)"
  # An exported CDPATH naming a directory with a subdirectory of the script's own directory name
  # must not redirect the lookup (cd would use that subdirectory and print its path).
  mkdir -p "$TMP/vpd" "$TMP/decoy/vpd"
  cp "$VP" "$TMP/vpd/verify-pass.sh"; cp "$TMP/facts-resolve.sh" "$TMP/module-files.jq" "$TMP/vpd/"
  sed 's|^HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"$|HERE="$(cd "$(dirname "$0")" \&\& pwd -P)"|' "$VP" > "$TMP/vpd/vp-cdpath-mut.sh"
  cdp() { (cd "$TMP" && CDPATH="$TMP/decoy" PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "vpd/$1" select "$R9" --files files9.json --prefix modules/a 2> /dev/null | jq -e '.selection.tool == "mtf-facts"' > /dev/null 2>&1); }
  check "$sh: with CDPATH set to a directory holding a same-named subdirectory the script reads facts-resolve.sh from its own directory" \
    "$(cdp verify-pass.sh; echo $?)"
  # zsh tries the current directory before cdpath, so only bash is misled by the unguarded cd.
  if [ "$sh" = bash ]; then
    check "$sh: the mutation that lets CDPATH redirect the directory lookup is caught" \
      "$( ! cmp -s "$VP" "$TMP/vpd/vp-cdpath-mut.sh" && ! cdp vp-cdpath-mut.sh; echo $?)"
  fi
  rm -f "$TMP/facts.version"; : > "$TMP/facts.log"
  # Live, with MTF_FACTS_BIN naming an mtf-facts that has the feature: the module root path and
  # the scan, the same binary with its version report hidden, give the same selection.
  if [ -n "${MTF_FACTS_BIN:-}" ] && [ -x "$MTF_FACTS_BIN" ] && "$MTF_FACTS_BIN" version --json 2> /dev/null | jq -e '.features | index("flag:affected:module-root")' > /dev/null; then
    mkdir -p "$TMP/live" "$TMP/liveold"; ln -sf "$MTF_FACTS_BIN" "$TMP/live/mtf-facts"
    printf '#!/bin/sh\n[ "$1 ${2:-}" = "version --json" ] && exit 2\nexec %s "$@"\n' "$MTF_FACTS_BIN" > "$TMP/liveold/mtf-facts"; chmod +x "$TMP/liveold/mtf-facts"
    # The engine also lists, with reason all, a root example it cannot resolve, such as one
    # whose .tf file is a link, which the scan leaves out: the one difference.
    for p in modules/a modules/b; do
      sel9 "$p" "$TMP/live" > "$TMP/live-new.json"; sel9 "$p" "$TMP/liveold" > "$TMP/live-old.json"
      check "$sh: live, $p: the module root path and the scan select the same examples, the unresolved one added" \
        "$(cmp -s <(jq -c '[.dirs[] | select(. != {dir:"examples/tflink", reason:"verified", affected:"all"})]' "$TMP/live-new.json") \
          <(jq -c .dirs "$TMP/live-old.json") && [ "$(q "$TMP/live-new.json" '.dirs[-1] == {dir:"examples/tflink", reason:"verified", affected:"all"}')" = 0 ]; echo $?)"
    done
  else
    if [ -z "${MTF_FACTS_BIN:-}" ]; then why="MTF_FACTS_BIN is not set"
    elif [ ! -x "$MTF_FACTS_BIN" ]; then why="MTF_FACTS_BIN is not an executable file"
    else why="MTF_FACTS_BIN has no version --json listing flag:affected:module-root"; fi
    if [ "${MTF_FACTS_REQUIRED:-}" = 1 ]; then
      check "$sh: live module root comparison ($why, and MTF_FACTS_REQUIRED=1)" 1
    else
      echo "skip $sh: live module root comparison ($why)"
    fi
  fi
  run run "$R9" --files "$TMP/files9.json" --base "$BASE" --out "$R9/v.json" --prefix modules/b > /dev/null
  check "$sh: the pass verifies a root example that calls the submodule" \
    "$(q "$R9/v.json" '[.dirs[] | {dir, reason}] == [{dir:"examples/commented", reason:"verified"}, {dir:"examples/other", reason:"verified"}] and .dirs[1].head.record == "code-result"')"
  mv "$C9/modules/a" "$C9/outside/a"; ln -s ../outside/a "$C9/modules/a"
  check "$sh: a module root reached through a link selects no root example" \
    "$(q <(sel9 modules/a) 'all(.dirs[]; .dir | startswith("modules/a/"))')"
  check "$sh: with no module root prefix the root examples are the module's own, as before" \
    "$(q <(sel9 "") '[.dirs[].dir] == ["examples/blockcomment", "examples/calls", "examples/commented", "examples/escape", "examples/filesource", "examples/heredoc", "examples/linked", "examples/other", "examples/tflink", "examples/touched", "examples/vialink"]')"
  run coverage "$R9" --files "$TMP/files9.json" --out "$TMP/cov9.json" --prefix modules/b --no-plan > /dev/null
  check "$sh: coverage lists a root example that calls the submodule" \
    "$(q "$TMP/cov9.json" '[.examples[].dir] == ["examples/commented", "examples/other"] and .unplanned[-1] == {dir:"examples/other", reason:"no AWS profile named"}')"

  # The source scan is linear: a .tf file just under 1 MiB, plain blocks, a run of "<" or one
  # long line of strings, is read within a few seconds. Past 1000 .tf files or 8 MiB read, every
  # root example is selected with reason all.
  R10="$(mktemp -d "$TMP/pr-review.XXXXXX")"; C10="$R10/clone"
  mkdir -p "$C10/modules/a" "$C10/examples/big" "$C10/examples/lt" "$C10/examples/strs"
  echo 'variable "v" {}' > "$C10/modules/a/main.tf"
  perl -e 'my $s = ""; $s .= "variable \"v" . length($s) . "\" {\n  type = string\n}\n" while length $s < 1040000; print $s' > "$C10/examples/big/main.tf"
  printf 'module "a" {\n  source = "../../modules/a"\n}\n' >> "$C10/examples/big/main.tf"
  perl -e 'print "<" x 1048000' > "$C10/examples/lt/main.tf"
  perl -e 'print "x = ", "\"a\" " x 250000, "\n"' > "$C10/examples/strs/main.tf"
  git -C "$C10" init -q && git -C "$C10" add -A && git -C "$C10" -c user.name=t -c user.email=t@example.invalid commit -qm head
  f modules/a/main.tf modified | jq -s . > "$TMP/files10.json"
  sel10() { PATH="$TMP/none:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" select "$R10" --files "$TMP/files10.json" --prefix modules/a 2>&1; }
  t0=$SECONDS; sel10 > "$TMP/sel10.json"; t1=$SECONDS
  check "$sh: three .tf files of about 1 MiB each are scanned within 20 seconds (the quadratic scan took about 9 s each), the call found" \
    "$([ $((t1 - t0)) -le 20 ] && [ "$(q "$TMP/sel10.json" '[.dirs[] | "\(.affected) \(.dir)"] == ["caller examples/big"]')" = 0 ]; echo $?)"
  mkdir "$C10/examples/many"; for i in $(seq 1001); do : > "$C10/examples/many/f$i.tf"; done
  check "$sh: past 1000 .tf files read, every root example is selected with reason all" \
    "$(q <(sel10) '[.dirs[] | "\(.affected) \(.dir)"] == ["all examples/big", "all examples/lt", "all examples/many", "all examples/strs"]')"
  rm -r "$C10/examples/many"
  for i in 1 2 3 4 5 6; do mkdir "$C10/examples/copy$i"; cp "$C10/examples/big/main.tf" "$C10/examples/copy$i/"; done
  check "$sh: past 8 MiB read, every root example is selected with reason all" \
    "$(q <(sel10) '[.dirs[].affected] | length == 9 and all(. == "all")')"
  # A .tf file of 1.5 MiB, under the facts engine's 2 MiB file size cap, is read and its call found;
  # one over 2 MiB is not read. A copy that keeps the 1 MiB cap misses the 1.5 MiB call.
  R11="$(mktemp -d "$TMP/pr-review.XXXXXX")"; C11="$R11/clone"
  mkdir -p "$C11/modules/a" "$C11/examples/mid" "$C11/examples/over"
  echo 'variable "v" {}' > "$C11/modules/a/main.tf"
  for e in mid:1572864 over:2100000; do
    { head -c "${e#*:}" /dev/zero | tr '\0' '\n'; printf 'module "a" {\n  source = "../../modules/a"\n}\n'; } > "$C11/examples/${e%%:*}/main.tf"
  done
  git -C "$C11" init -q && git -C "$C11" add -A && git -C "$C11" -c user.name=t -c user.email=t@example.invalid commit -qm head
  sel11() { PATH="$TMP/none:$TMP/bin:/usr/bin:/bin" "$sh" "${1:-$VP}" select "$R11" --files "$TMP/files10.json" --prefix modules/a 2>&1; }
  check "$sh: a .tf file of 1.5 MiB is read and its call found, one over 2 MiB is not read" \
    "$(q <(sel11) '[.dirs[] | "\(.affected) \(.dir)"] == ["caller examples/mid"]')"
  perl -pe 's/\$sz > 2097152;/\$sz > 1048576;/' "$VP" > "$TMP/vp-1mib.sh"
  check "$sh: the mutation that keeps the 1 MiB cap is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-1mib.sh" && [ "$(q <(sel11 "$TMP/vp-1mib.sh") '[.dirs[] | "\(.affected) \(.dir)"] == ["caller examples/mid"]')" != 0 ]; echo $?)"

  # The selection reaches the results and the check binds it.
  facts '{schema_version:1, inert:false, fallback:null, changed:["main.tf"],
    examples:([{dir:"examples/regress", reason:"touched"}] + [$r[] | select(. != "regress") | {dir:"examples/\(.)", reason:"all"}])}'
  PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" run "$R4" --files "$TMP/files.json" --base "$BASE" --out "$R4/v.json" > /dev/null 2>&1
  check "$sh: the results carry the selection and each example's reason" \
    "$(q "$R4/v.json" '.selection.tool == "mtf-facts" and .dirs[0].dir == "examples/regress" and .dirs[0].affected == "touched"')"
  out="$(PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" check "$R4" --files "$TMP/files.json" --base "$BASE" --head "$HEAD" --results "$R4/v.json" 2>&1)"
  check "$sh: the check accepts results with the same selection" "$([ "$out" = "results accepted" ]; echo $?)"
  out="$(PATH="$TMP/none:/usr/bin:/bin" "$sh" "$VP" check "$R4" --files "$TMP/files.json" --base "$BASE" --head "$HEAD" --results "$R4/v.json" 2>&1)"
  check "$sh: a check that selects otherwise rejects them" "$([ "$out" = "results rejected: example directories" ]; echo $?)"

  # The budget, the command limits and the process groups.
  R5="$(newrun)"; rm -f "$TMP/survivor"
  : > "$R5/clone/examples/brokenbase/init.slow"
  run run "$R5" --files "$TMP/files.json" --base "$BASE" --out "$R5/v.json" --budget 2 > /dev/null
  check "$sh: a command the budget stops is not-run-budget" \
    "$(q "$R5/v.json" "$(d brokenbase '.head.record == "not-run-budget" and .head.validate == null and .base == null')")"
  check "$sh: an example the budget does not reach is not-run-budget, nothing run" \
    "$(q "$R5/v.json" "$(d codeok '.head == {init:null, validate:null, record:"not-run-budget", line:null}')")"
  check "$sh: the check accepts not-run-budget" "$([ "$(run check "$R5" --files "$TMP/files.json" --base "$BASE" --head "$HEAD" --results "$R5/v.json")" = "results accepted" ]; echo $?)"
  sleep 3
  check "$sh: the stopped command's process group is gone" "$([ ! -e "$TMP/survivor" ]; echo $?)"
  rm -f "$R5/clone/examples/brokenbase/init.slow"; : > "$R5/clone/examples/codeok/init.big"
  run run "$R5" --files "$TMP/files.json" --base "$BASE" --out "$R5/c.json" --dir examples/codeok > /dev/null
  check "$sh: a command over the 1 MiB output cap is not-run-limit" \
    "$(q "$R5/c.json" "$(d codeok '.head == {init:124, validate:null, record:"not-run-limit", line:null}')")"
  out="$(run run "$R5" --files "$TMP/files.json" --base "$BASE" --out "$R5/x.json" --budget 0)"
  check "$sh: a budget that is not a number of seconds is refused" "$([ ! -e "$R5/x.json" ]; echo $?)"

  # A long caller TMPDIR: terraform gets a short directory of the run under /tmp, removed at
  # the end and on an interrupt.
  LONGT="$TMP/$(printf 't%.0s' $(seq 1 $((119 - ${#TMP}))))"; mkdir -p "$LONGT"
  R6="$(newrun)"; : > "$TMP/tmpdir.log"
  TMPDIR="$LONGT" run run "$R6" --files "$TMP/files.json" --base "$BASE" --out "$R6/v.json" --dir examples/codeok > /dev/null
  check "$sh: a caller TMPDIR of ${#LONGT} characters still validates" \
    "$(q "$R6/v.json" "$(d codeok '.head == {init:0, validate:0, record:"code-result", line:null}')")"
  # One for the pass and one of its own for the sandboxed validate, on Linux the sandbox's own tmpfs
  sed -e 's|^/private/tmp/|/tmp/|' -e '/^\/ladder-tmp$/d' "$TMP/tmpdir.log" | sort -u > "$TMP/tmpdirs"
  check "$sh: terraform saw only TMPDIRs of at most 86 characters under /tmp" \
    "$([ -s "$TMP/tmpdirs" ] && [ "$(wc -l < "$TMP/tmpdirs")" -le 2 ] && ! grep -Evx '/tmp/vp\.[A-Za-z0-9]{6}' "$TMP/tmpdirs" > /dev/null; echo $?)"
  check "$sh: every short TMPDIR is gone after the run" "$(while read -r t; do [ ! -e "$t" ] || exit 1; done < "$TMP/tmpdirs"; echo $?)"
  : > "$TMP/tmpdir.log"; : > "$R6/clone/examples/codeok/init.slow"
  # perl restores the default INT disposition a background job would otherwise ignore
  TMPDIR="$LONGT" PATH="$TMP/bin:/usr/bin:/bin" perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' \
    "$sh" "$VP" run "$R6" --files "$TMP/files.json" --base "$BASE" --out "$R6/i.json" --dir examples/codeok --budget 3 > /dev/null 2>&1 &
  ipid=$!; n=0
  while [ ! -s "$TMP/tmpdir.log" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
  t="$(head -n 1 "$TMP/tmpdir.log")"
  kill -INT "$ipid" 2> /dev/null; wait "$ipid"; ist=$?
  check "$sh: an interrupt ends the pass with 130 and removes the short TMPDIR" \
    "$([ "$ist" = 130 ] && case "$t" in /tmp/vp.??????) [ ! -e "$t" ] ;; *) false ;; esac; echo $?)"
  rm -f "$R6/clone/examples/codeok/init.slow"
  # The negative self-check: a copy that leaves terraform the caller's TMPDIR.
  # macOS only: under bwrap the sandboxed validate has a TMPDIR of the sandbox's own
  if [ "$(uname -s)" = Darwin ]; then
  perl -0pe 's/ --tmp "\$VBT"/ --tmp "\$TMPDIR"/' "$VP" > "$TMP/vp-tmp.sh"
  TMPDIR="$LONGT" PATH="$TMP/bin:/usr/bin:/bin" "$sh" "$TMP/vp-tmp.sh" run "$R6" --files "$TMP/files.json" --base "$BASE" --out "$R6/m.json" --dir examples/codeok > /dev/null 2>&1
  check "$sh: the mutation that hands terraform the caller TMPDIR is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-tmp.sh" && [ "$(q "$R6/m.json" "$(d codeok '.head.record == "not-run-environment"')")" = 0 ]; echo $?)"
  fi

  # Plan coverage of the selection.
  cov() { run coverage "$R4" --files "$TMP/files.json" --out "$TMP/cov.json" "$@" > /dev/null; }
  cov --no-plan
  check "$sh: no plan: coverage none, every example unplanned for want of a profile" \
    "$(q "$TMP/cov.json" '.class == "none" and .inert == false and (.unplanned | length) == 11
      and all(.unplanned[]; .reason == "no AWS profile named") and all(.examples[]; .head == "not run" and .base == null)')"
  printf '%s\n' 'plan pass mode: laptop' 'example: examples/codeok' 'plan: planned | Plan: 1 to add, 0 to change, 0 to destroy.' \
    'example: examples/regress' 'plan: code-error | Error: x | y' 'base: reproduces at base' \
    'example: examples/env' 'plan: plan gate G3 examples/env/main.tf:1 (1 hits)' \
    'example: examples/newfail' 'plan: code-error' 'base: not available' 'example: examples/net' 'plan: forged class' \
    'plan summary: 5 examples, 1 planned, 0 exceptions, 4 other' > "$TMP/rec.txt"
  mkdir -p "$TMP/addr"
  echo '{"addresses":["module.b.aws_s3_bucket.this","aws_x.y[\"secret\"]",7,"module.b.data.aws_iam_policy_document.p","data.aws_bad","module.b.data.x","module.b"],"attributes":{"module.b.aws_s3_bucket.this":["bucket","Bad",1],"other":["x"]},"sensitive":{"module.b.aws_s3_bucket.this":["bucket"]},"head_sha":"0123456789abcdef0123456789abcdef01234567","module_calls":{"b":"../../","out":"../../../x","reg":"terraform-aws-modules/x/aws"}}' > "$TMP/addr/addresses-1.json"
  echo '{"addresses":["aws_y.z"]}' > "$TMP/addr/addresses-2.json"
  cov --plan "$TMP/rec.txt" --addresses "$TMP/addr"
  check "$sh: a laptop record: partial coverage" "$(q "$TMP/cov.json" '.class == "partial"')"
  check "$sh: a planned example carries its cleaned addresses (a data source kept, a malformed data address dropped), attributes and local module calls resolved inside the repository" \
    "$(q "$TMP/cov.json" '.examples[] | select(.dir == "examples/codeok") | .head == "planned" and .addresses == ["module.b.aws_s3_bucket.this","module.b.data.aws_iam_policy_document.p"] and .attributes == {"module.b.aws_s3_bucket.this":["bucket"]}
      and .module_calls == {"b":"."}')"
  # The ladder record takes these examples as they are, and its schema has no sensitive key
  check "$sh: the sensitive names and head commit of an addresses file stay out of coverage; a file without them is read alike" \
    "$(q "$TMP/cov.json" 'all(.examples[]; keys == ["addresses","attributes","base","dir","head","module_calls"])')"
  check "$sh: a code error classified at the base is covered, with no addresses" \
    "$(q "$TMP/cov.json" '(.examples[] | select(.dir == "examples/regress") | .head == "code-error" and .base == "reproduces at base" and .addresses == [])
      and ([.unplanned[].dir] | index("examples/regress") == null)')"
  check "$sh: unplanned examples carry fixed reasons" \
    "$(q "$TMP/cov.json" '[.unplanned[] | select(.dir | IN("examples/env","examples/newfail","examples/net","examples/bump"))] ==
      [{dir:"examples/bump", reason:"not reached by the plan pass"}, {dir:"examples/env", reason:"plan gate G3"},
       {dir:"examples/net", reason:"output unrecognised"}, {dir:"examples/newfail", reason:"code-error, merge base not planned"}]')"
  printf '%s\n' 'plan pass mode: runner' 'host example 1: examples/codeok' 'example: examples/regress' 'plan: planned' \
    'host example 2: examples/net' 'plan pass mode: laptop' 'example: examples/env' 'plan: planned' 'plan summary: 2 examples' > "$TMP/rec.txt"
  cov --plan "$TMP/rec.txt" --addresses "$TMP/addr"
  check "$sh: a runner record is keyed by the host's lines, a forged example line claims nothing" \
    "$(q "$TMP/cov.json" '(.examples[] | select(.dir == "examples/codeok") | .head == "planned" and .addresses == ["module.b.aws_s3_bucket.this","module.b.data.aws_iam_policy_document.p"])
      and (.examples[] | select(.dir == "examples/regress") | .head == "not run")
      and (.examples[] | select(.dir == "examples/net") | .head == "planned" and .addresses == ["aws_y.z"])
      and (.examples[] | select(.dir == "examples/env") | .head == "not run")')"
  printf '%s\n' 'plan pass mode: laptop' 'example: examples/env' 'plan: environment (access-denied)' \
    'example: examples/net' 'plan: environment' 'example: examples/net2' 'plan: environment (dial tcp 10.0.0.1)' \
    'example: examples/linked' 'plan: environment (refused-host)' > "$TMP/rec.txt"
  cov --plan "$TMP/rec.txt"
  check "$sh: an environment class keeps its reason token, refused-host too; a bare or free-text one is output unrecognised" \
    "$(q "$TMP/cov.json" '[.unplanned[] | select(.dir | IN("examples/env","examples/net","examples/net2","examples/linked")) | .reason] ==
      ["environment (access-denied)", "environment (refused-host)", "output unrecognised", "output unrecognised"]')"
  { echo 'plan pass mode: laptop'; for e in brokenbase bump bumpmajor codeok env initfail linked net net2 newfail regress; do
      printf 'example: examples/%s\nplan: planned-no-changes\n' "$e"; done; } > "$TMP/rec.txt"
  cov --plan "$TMP/rec.txt"
  check "$sh: every example planned: coverage complete, nothing unplanned" "$(q "$TMP/cov.json" '.class == "complete" and .unplanned == []')"
  jq -n '{schema_version:2, head:"x", merge_base:"y", refused_hosts:0, examples:[
    {path:"examples/codeok", head:{class:"planned", plan:{add:1, change:0, destroy:0}}, base:null, addresses:["aws_a.b"], attributes:{"aws_a.b":["name"]}},
    {path:"examples/regress", head:{class:"code-error", plan:null}, base:{class:"new under this change", plan:null}},
    {path:"examples/env", head:{class:"plan gate G1", plan:null}, base:null}]}' > "$TMP/hosted.json"
  cov --hosted "$TMP/hosted.json"
  check "$sh: a hosted plan record gives classes and addresses" \
    "$(q "$TMP/cov.json" '.class == "partial" and (.examples[] | select(.dir == "examples/codeok") | .addresses == ["aws_a.b"] and .attributes == {"aws_a.b":["name"]})
      and (.unplanned[] | select(.dir == "examples/env") | .reason == "plan gate G1")
      and ([.unplanned[].dir] | index("examples/regress") == null)')"
  jq '.schema_version = 1' "$TMP/hosted.json" > "$TMP/hosted-v1.json"
  hostedv1() { # script -> 0 when it refuses hosted-v1.json and writes no coverage
    rm -f "$TMP/cov-v1.json"
    PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$1" coverage "$R4" --files "$TMP/files.json" --out "$TMP/cov-v1.json" --hosted "$TMP/hosted-v1.json" > "$TMP/hosted-v1.log" 2>&1
    grep -q -- '--hosted is not a plan record' "$TMP/hosted-v1.log" && [ ! -e "$TMP/cov-v1.json" ]
  }
  check "$sh: a version 1 hosted record is refused" "$(hostedv1 "$VP"; echo $?)"
  perl -0pe 's/ and \.schema_version == 2 and \(\.examples/ and (.examples/' "$VP" > "$TMP/vp-hv.sh"
  check "$sh: the mutation that takes any hosted version is caught" "$( ! cmp -s "$VP" "$TMP/vp-hv.sh" && ! hostedv1 "$TMP/vp-hv.sh"; echo $?)"
  cat "$TMP/hosted.json" "$TMP/hosted.json" > "$TMP/hosted-v1.json"
  check "$sh: a hosted record of two JSON documents is refused" "$(hostedv1 "$VP"; echo $?)"
  perl -0pe 's/if length == 1 and \(/if length > 0 and (/' "$VP" > "$TMP/vp-h2.sh"
  check "$sh: the mutation that takes two hosted documents is caught" "$( ! cmp -s "$VP" "$TMP/vp-h2.sh" && ! hostedv1 "$TMP/vp-h2.sh"; echo $?)"
  # The plan diff of each planned example (plan-pass.md, Plan diff), kept beside the examples:
  # an equal one with its addresses file, the others with none, an unknown with its reason token,
  # a line outside the grammar (a bare unknown or one with another token among them) or a second
  # line unknown with no reason, an equal one with no addresses file not-run show, and nothing for an
  # example whose head did not plan.
  printf '%s\n' 'plan pass mode: laptop' 'example: examples/codeok' 'plan: planned' 'plan-diff: equal' \
    'example: examples/env' 'plan: planned-no-changes' 'plan-diff: differs aws_a.b' \
    'example: examples/net' 'plan: planned' 'plan-diff: same' \
    'example: examples/net2' 'plan: planned' 'plan-diff: equal' \
    'example: examples/linked' 'plan: planned' 'plan-diff: not-run budget' 'plan-diff: equal' \
    'example: examples/regress' 'plan: code-error' 'plan-diff: equal' \
    'example: examples/bump' 'plan: planned' 'plan-diff: unknown schema' \
    'example: examples/initfail' 'plan: planned' 'plan-diff: unknown versions' \
    'example: examples/bumpmajor' 'plan: planned' 'plan-diff: unknown' \
    'example: examples/brokenbase' 'plan: planned' 'plan-diff: unknown other' > "$TMP/rec.txt"
  rm -rf "$TMP/addrpd"; mkdir -p "$TMP/addrpd"
  echo '{"addresses":["module.b.aws_s3_bucket.this","x y"],"module_calls":{"b":"../../","out":"../../../x","reg":"terraform-aws-modules/x/aws"}}' > "$TMP/addrpd/plan-diff-1.json"
  cov --plan "$TMP/rec.txt" --addresses "$TMP/addrpd"
  check "$sh: coverage carries each plan diff, fail closed, outside the examples" \
    "$(q "$TMP/cov.json" '.plan_diff == [
      {dir: "examples/brokenbase", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/bump", result: "unknown", reason: "schema", addresses: [], module_calls: {}},
      {dir: "examples/bumpmajor", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/codeok", result: "equal", reason: null, addresses: ["module.b.aws_s3_bucket.this"], module_calls: {b: "."}},
      {dir: "examples/env", result: "differs", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/initfail", result: "unknown", reason: "versions", addresses: [], module_calls: {}},
      {dir: "examples/linked", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/net", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/net2", result: "not-run", reason: "show", addresses: [], module_calls: {}}]
      and all(.examples[]; has("plan_diff") | not)')"
  # The files are told apart by their base name: a directory whose path holds plan-diff- routes
  # nothing wrong, and a copy that routes by the whole path is caught.
  rm -rf "$TMP/plan-diff-x"; mkdir -p "$TMP/plan-diff-x/a"; cp "$TMP/addr/addresses-1.json" "$TMP/addrpd/plan-diff-1.json" "$TMP/plan-diff-x/a/"
  pdroute() { # script -> 0 when the head addresses and the plan diff addresses each reach their place
    PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$1" coverage "$R4" --files "$TMP/files.json" --out "$TMP/cov-r.json" --plan "$TMP/rec.txt" --addresses "$TMP/plan-diff-x/a" > /dev/null 2>&1
    jq -e '(.examples[] | select(.dir == "examples/codeok") | .addresses | length > 1) and (.plan_diff[] | select(.dir == "examples/codeok") | .addresses == ["module.b.aws_s3_bucket.this"])' "$TMP/cov-r.json" > /dev/null 2>&1
  }
  check "$sh: addresses files are routed by their base name" "$(pdroute "$VP"; echo $?)"
  perl -0pe 's/case "\$\{af##\*\/\}" in plan-diff-\*\)/case "\$af" in *\/plan-diff-*)/' "$VP" > "$TMP/vp-route.sh"
  check "$sh: the mutation that routes by the whole path is caught" "$( ! cmp -s "$VP" "$TMP/vp-route.sh" && ! pdroute "$TMP/vp-route.sh"; echo $?)"
  jq -n '{schema_version:2, head:"x", merge_base:"y", refused_hosts:0, examples:[
    {path:"examples/codeok", head:{class:"planned", plan:null}, base:null, addresses:["aws_a.b"], attributes:{},
     plan_diff:{result:"equal", reason:null, addresses:["aws_a.b"], module_calls:{m:"../../"}}}]}' > "$TMP/hosted.json"
  cov --hosted "$TMP/hosted.json"
  check "$sh: a hosted plan record gives its plan diffs" \
    "$(q "$TMP/cov.json" '.plan_diff == [{dir: "examples/codeok", result: "equal", reason: null, addresses: ["aws_a.b"], module_calls: {m: "."}}]')"
  # Negative self-check: a copy that reads the head's calls for the plan diff, and one that keeps
  # an equal line with no addresses, are caught.
  for m in 's/\(\$pc\.module_calls \| with_entries/(\$ad.module_calls | with_entries/' 's/elif \(\$pa \| type\) != "object" or \(\$pa\.addresses \| type\) != "array" then/elif false then/' \
    's/elif test\("\^unknown \(versions[^"]*\$"\)/elif test("^unknown .")/'; do
    perl -0pe "$m" "$VP" > "$TMP/vp-pd.sh"
    PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$TMP/vp-pd.sh" coverage "$R4" --files "$TMP/files.json" --out "$TMP/cov-m.json" --plan "$TMP/rec.txt" --addresses "$TMP/addrpd" > /dev/null 2>&1
    check "$sh: plan diff mutation is caught ($m)" "$( ! cmp -s "$VP" "$TMP/vp-pd.sh" && ! jq -e '.plan_diff == [
      {dir: "examples/brokenbase", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/bump", result: "unknown", reason: "schema", addresses: [], module_calls: {}},
      {dir: "examples/bumpmajor", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/codeok", result: "equal", reason: null, addresses: ["module.b.aws_s3_bucket.this"], module_calls: {b: "."}},
      {dir: "examples/env", result: "differs", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/initfail", result: "unknown", reason: "versions", addresses: [], module_calls: {}},
      {dir: "examples/linked", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/net", result: "unknown", reason: null, addresses: [], module_calls: {}},
      {dir: "examples/net2", result: "not-run", reason: "show", addresses: [], module_calls: {}}]' "$TMP/cov-m.json" > /dev/null 2>&1; echo $?)"
  done
  facts '{schema_version:1, inert:true, fallback:null, changed:["README.md"], examples:[$r[] | {dir:"examples/\(.)", reason:"all"}]}'
  PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" coverage "$R4" --files "$TMP/files.json" --out "$TMP/cov.json" --no-plan > /dev/null 2>&1
  check "$sh: an inert change still lists its unplanned examples, recorded as inert" \
    "$(q "$TMP/cov.json" '.inert == true and .class == "none" and (.examples | length) == 11 and (.unplanned | length) == 11')"
  # No example directory at all: coverage none with a fixed reason, unless the change is inert.
  R7="$(mktemp -d "$TMP/pr-review.XXXXXX")"; mkdir -p "$R7/clone"
  run coverage "$R7" --files "$TMP/files.json" --out "$TMP/cov7.json" --no-plan > /dev/null
  check "$sh: no example directory: coverage none, one fixed line" \
    "$(q "$TMP/cov7.json" '.class == "none" and .examples == [] and .unplanned == [{dir:"examples", reason:"no example directory"}]')"
  facts '{schema_version:1, inert:true, fallback:null, changed:["README.md"], examples:[]}'
  PATH="$TMP/facts:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" coverage "$R7" --files "$TMP/files.json" --out "$TMP/cov7.json" --no-plan > /dev/null 2>&1
  check "$sh: no example directory and an inert change: complete" "$(q "$TMP/cov7.json" '.class == "complete" and .unplanned == []')"

  # The merge base fetch runs under the budget: a fetch that hangs is base-unavailable.
  mkdir -p "$TMP/slowgit"
  printf '#!/bin/sh\ncase " $* " in *" fetch "*) sleep 30 ;; esac\nexec %s "$@"\n' "$(command -v git)" > "$TMP/slowgit/git"; chmod +x "$TMP/slowgit/git"
  R8="$(newrun)"; t8=$SECONDS
  PATH="$TMP/slowgit:$TMP/bin:/usr/bin:/bin" "$sh" "$VP" run "$R8" --files "$TMP/files.json" --base "$X" --out "$R8/v.json" --dir examples/regress --budget 3 > /dev/null 2>&1
  check "$sh: a merge base fetch over the budget is base-unavailable, the pass ends in time" \
    "$([ $((SECONDS - t8)) -lt 15 ] && [ "$(q "$R8/v.json" "$(d regress '.base.record == "base-unavailable"')")" = 0 ]; echo $?)"
  out="$(run coverage "$R4" --files "$TMP/files.json" --out "$TMP/cov2.json" --no-plan --plan "$TMP/rec.txt")"
  check "$sh: coverage takes exactly one plan source" "$([ ! -e "$TMP/cov2.json" ]; echo $?)"
done

# The capture: a write or a read that fails leaves no capture and status 125, and a short write
# is written out. The faults are injected into the program taken from the script.
FAULT_PL='BEGIN { my ($w, $r) = (0, 0);
  *CORE::GLOBAL::syswrite = sub (*$;$$) { my ($fh, undef, $len, $off) = @_; $off //= 0; $len //= length($_[1]) - $off;
    if (++$w == 1) { return undef if $ENV{FAULT} eq "full"; $len = int($len / 2) if $ENV{FAULT} eq "short" }
    return undef if $w == 2 && $ENV{FAULT} eq "later"; CORE::syswrite($fh, $_[1], $len, $off) };
  *CORE::GLOBAL::sysread = sub (*\$$;$) { return undef if ++$r == 2 && $ENV{FAULT} eq "read"; CORE::sysread($_[0], ${$_[1]}, $_[2]) } }'
CHUNKS='printf "[1111111111"; sleep 1; printf ",2]"'
vcap() { # shell, script, fault -> "<status> <content>"
  { sed -n "/^CAP_PL='\$/,/^'\$/p" "$2"; sed -n '/^run_capped() {/,/^}$/p' "$2"
    printf 'CAP_PL=%q"$CAP_PL"\n' "$FAULT_PL
"
    printf 'PGIDS=; run_capped 20 "$1" / sh -c %q\n' "$CHUNKS"; } > "$TMP/vcap.sh"
  rm -f "$TMP/vcap.out"; FAULT=$3 "$1" "$TMP/vcap.sh" "$TMP/vcap.out" 2> /dev/null
  echo "$? $(cat "$TMP/vcap.out")"
}
for sh in bash zsh; do
  check "$sh: capture: with no fault the whole output" "$([ "$(vcap "$sh" "$VP" none)" = '0 [1111111111,2]' ]; echo $?)"
  check "$sh: capture: a short write is written out, never a shorter value" "$([ "$(vcap "$sh" "$VP" short)" = '0 [1111111111,2]' ]; echo $?)"
  check "$sh: capture: a failed write is status 125 and no capture" "$([ "$(vcap "$sh" "$VP" full)" = '125 ' ]; echo $?)"
  check "$sh: capture: a failed read is status 125 and no capture" "$([ "$(vcap "$sh" "$VP" read)" = '125 ' ]; echo $?)"
  check "$sh: capture: a later failed write leaves no capture either" "$([ "$(vcap "$sh" "$VP" later)" = '125 ' ]; echo $?)"
done
vcapm() { # name, perl substitution, fault, what the real capture gives
  perl -0pe "$2" "$VP" > "$TMP/vp-cap.sh"
  sed -n "/^CAP_PL='\$/,/^'\$/p" "$TMP/vp-cap.sh" | sed '1d;$d' > "$TMP/cap.pl"
  check "capture: the mutation $1 parses and is caught" \
    "$( [ "$(vcap bash "$VP" "$3")" = "$4" ] && ! cmp -s "$VP" "$TMP/vp-cap.sh" && perl -c "$TMP/cap.pl" > /dev/null 2>&1 && [ "$(vcap bash "$TMP/vp-cap.sh" "$3")" != "$4" ]; echo $?)"
}
vcapm "that takes a short write as whole" 's/if \(\$w\) \{ \$at \+= \$w \}/if (\$w) { \$at = \$len }/' short '0 [1111111111,2]'
vcapm "that keeps a capture after a failed write" 's/truncate\(\$out, 0\); //' later '125 '
vcapm "that reads a failed read as the end" 's/\$fail->\(\) \}\n  last unless/last }\n  last unless/' read '125 '
# A failed write ends the command at once: no later time limit or output cap turns it into a
# partial capture, and nothing it started stays.
STAY='echo $$ > "$0"; sleep 30 & echo $! >> "$0"; printf "[1111111111"; sleep 30'
vstay() { # script -> "<status> <content>|<processes left>"
  { sed -n "/^CAP_PL='\$/,/^'\$/p" "$1"; sed -n '/^run_capped() {/,/^}$/p' "$1"
    printf 'CAP_PL=%q"$CAP_PL"\n' "$FAULT_PL
"
    printf 'PGIDS=; run_capped 3 "$1" / sh -c %q "$2"\n' "$STAY"; } > "$TMP/vstay.sh"
  rm -f "$TMP/vcap.out" "$TMP/vstay.pids"; FAULT=full bash "$TMP/vstay.sh" "$TMP/vcap.out" "$TMP/vstay.pids" 2> /dev/null
  local s=$? n=0 p; sleep 1
  while read -r p; do ! kill -0 "$p" 2> /dev/null || { n=$((n + 1)); kill -KILL "$p" 2> /dev/null; }; done < "$TMP/vstay.pids"
  echo "$s $(cat "$TMP/vcap.out")|$n"
}
check "capture: a failed write ends the command at once, 125, no capture and no process left" "$([ "$(vstay "$VP")" = '125 |0' ]; echo $?)"
vstaym() { # name, perl substitution
  perl -0pe "$2" "$VP" > "$TMP/vp-cap.sh"
  sed -n "/^CAP_PL='\$/,/^'\$/p" "$TMP/vp-cap.sh" | sed '1d;$d' > "$TMP/cap.pl"
  check "capture: the mutation $1 parses and is caught" \
    "$( ! cmp -s "$VP" "$TMP/vp-cap.sh" && perl -c "$TMP/cap.pl" > /dev/null 2>&1 && [ "$(vstay "$TMP/vp-cap.sh")" != '125 |0' ]; echo $?)"
}
# A time-out as the reader rejoins the caller's group signals nothing there. The signal is sent
# at that moment, and a kill of the caller's group is logged and not sent. The harness has a group
# of its own, so a real one would end only the harness.
VSIG='BEGIN { my $caller = getpgrp();
  *CORE::GLOBAL::setpgrp = sub (;$$) { my ($p, $g) = @_; my $r = CORE::setpgrp($p // 0, $g // 0);
    if (($g // 0) == $caller) { CORE::kill("ALRM", $$); select(undef, undef, undef, 0.05) } $r };
  *CORE::GLOBAL::kill = sub { my ($s, @t) = @_; if (grep { $_ == -$caller } @t) { open(my $l, ">>", $ENV{SIGLOG}); print $l "caller\n"; close $l }
    @t = grep { $_ != -$caller } @t; @t ? CORE::kill($s, @t) : 1 } }'
vsig() { # script -> "<status> <content>|<signals at the caller>"
  { sed -n "/^CAP_PL='\$/,/^'\$/p" "$1"; sed -n '/^run_capped() {/,/^}$/p' "$1"
    printf 'CAP_PL=%q"$CAP_PL"\n' "$FAULT_PL
$VSIG
"
    printf 'PGIDS=; run_capped 20 "$1" / sh -c %q\n' "$CHUNKS"; } > "$TMP/vsig.sh"
  rm -f "$TMP/vcap.out"; : > "$TMP/vsig.log"
  FAULT=full SIGLOG="$TMP/vsig.log" perl -e 'setpgrp(0, 0); exec @ARGV' bash "$TMP/vsig.sh" "$TMP/vcap.out" 2> /dev/null
  echo "$? $(cat "$TMP/vcap.out")|$(grep -c . "$TMP/vsig.log")"
}
check "capture: a time-out as a failed capture ends signals nothing of the caller" "$([ "$(vsig "$VP")" = '125 |0' ]; echo $?)"
perl -0pe 's/alarm 0; \$SIG\{ALRM\} = "IGNORE"; //' "$VP" > "$TMP/vp-cap.sh"
sed -n "/^CAP_PL='\$/,/^'\$/p" "$TMP/vp-cap.sh" | sed '1d;$d' > "$TMP/cap.pl"
check "capture: the mutation that leaves the time limit armed parses and is caught" \
  "$( ! cmp -s "$VP" "$TMP/vp-cap.sh" && perl -c "$TMP/cap.pl" > /dev/null 2>&1 && [ "$(vsig "$TMP/vp-cap.sh")" = '124 |1' ]; echo $?)"
vstaym "that reads on after a failed write" 's/\{ \$fail->\(\) \} \} \};/{ return } } };/'
vstaym "that kills the reader with its command" 's/if \(\$was != \$g && setpgrp\(0, \$was\)\)/if (1)/'
vstaym "that leaves what the command started" 's/if \(\$was != \$g && setpgrp\(0, \$was\)\)/if (0)/'
# A capture that failed says nothing about the code: not-run-environment, from init or validate.
v125() { # script, the step whose tf ends with 125 -> the record
  fn="$(perl -0ne 'print $1 if /\n(verify_side\(\) \{.*?\n\})\n/s' "$1")"
  W="$TMP" FN="$fn" STEP="$2" bash -c '
    MIRROR=; TFCFG=/dev/null; TFV=1.9.8; : > "$W/out.txt"; rm -f "$W/out.txt.cap" "$W/v125.log"
    left() { echo 100; }
    # each step is logged, so a case shows that its step was reached; version answers as the recorded one
    tf() { echo "$3" >> "$W/v125.log"; [ "$3" != "$STEP" ] || return 125; [ "$3" != version ] || echo "{\"terraform_version\":\"$TFV\"}" > "$W/out.txt"; }
    validate() { BOXED=1; UNPROVEN=; tf 180 "$1/$2" validate; }
    side() { echo "$3${4:+ $4}"; }; limited() { echo not-run-limit; }; classify() { CLASS=other; LINE=; }
    eval "$FN"; verify_side /r m ex; echo "$SIDEJ"'
}
for s in version init validate; do
  check "capture: a failed capture of $s is not-run-environment" "$([ "$(v125 "$VP" "$s")" = not-run-environment ] && [ "$(tail -n 1 "$TMP/v125.log")" = "$s" ]; echo $?)"
done
perl -pe '$_ = "" if /^  if \[ \$\? -eq 125 \]/' "$VP" > "$TMP/vp-125.sh"
check "capture: the mutation that reads a failed version capture as another version is caught" "$( ! cmp -s "$VP" "$TMP/vp-125.sh" && case "$(v125 "$TMP/vp-125.sh" version)" in "not-run-environment terraform printed another version"*) ;; *) false ;; esac; echo $?)"
perl -pe '$_ = "" if /^  if \[ "\$INIT" -eq 125 \]/' "$VP" > "$TMP/vp-125.sh"
check "capture: the mutation that grades a failed init capture is caught" "$( ! cmp -s "$VP" "$TMP/vp-125.sh" && [ "$(v125 "$TMP/vp-125.sh" init)" = init-failed ]; echo $?)"
perl -pe '$_ = "" if /^  if \[ "\$VALID" -eq 125 \]/' "$VP" > "$TMP/vp-125.sh"
check "capture: the mutation that grades a failed validate capture is caught" "$( ! cmp -s "$VP" "$TMP/vp-125.sh" && [ "$(v125 "$TMP/vp-125.sh" validate)" = code-result ]; echo $?)"
# The shared capture of facts-resolve.sh, the one depth.sh and ladder-pass.sh read mtf-facts
# through: status 126 when its output cannot be read or written.
FRS="${VP%/*}/facts-resolve.sh"
fcap() { # shell, resolver, fault -> "<status> <content>"
  { sed -n "/^FACTS_RUN_PL='\$/,/^'\$/p" "$2"; sed -n '/^facts_run() {/,/^}$/p' "$2"
    printf 'FACTS_RUN_PL=%q"$FACTS_RUN_PL"\n' "$FAULT_PL
"
    printf 'facts_run 20 4096 sh -c %q > "$1"\n' "$CHUNKS"; } > "$TMP/fcap.sh"
  rm -f "$TMP/fcap.out"; FAULT=$3 "$1" "$TMP/fcap.sh" "$TMP/fcap.out" 2> /dev/null
  echo "$? $(cat "$TMP/fcap.out")"
}
for sh in bash zsh; do
  check "$sh: facts capture: with no fault the whole output" "$([ "$(fcap "$sh" "$FRS" none)" = '0 [1111111111,2]' ]; echo $?)"
  check "$sh: facts capture: a short write is written out" "$([ "$(fcap "$sh" "$FRS" short)" = '0 [1111111111,2]' ]; echo $?)"
  for f in full read; do
    check "$sh: facts capture: a failed $f is status 126" "$([ "$(fcap "$sh" "$FRS" "$f" | cut -d' ' -f1)" = 126 ]; echo $?)"
  done
done
fcapm() { # name, perl substitution, fault, the status the real capture gives
  perl -0pe "$2" "$FRS" > "$TMP/fr-cap.sh"
  sed -n "/^FACTS_RUN_PL='\$/,/^'\$/p" "$TMP/fr-cap.sh" | sed '1d;$d' > "$TMP/fr.pl"
  check "facts capture: the mutation $1 parses and is caught" \
    "$( [ "$(fcap bash "$FRS" "$3")" = "$4" ] && ! cmp -s "$FRS" "$TMP/fr-cap.sh" && perl -c "$TMP/fr.pl" > /dev/null 2>&1 && [ "$(fcap bash "$TMP/fr-cap.sh" "$3")" != "$4" ]; echo $?)"
}
fcapm "that takes a short write as whole" 's/if \(\$w\) \{ \$at \+= \$w \}/if (\$w) { \$at = \$k }/' short '0 [1111111111,2]'
fcapm "that ignores a failed write" 's/elsif \(defined \$w \|\| !\$!\{EINTR\}\) \{ \$stop->\(126\) \}/else { \$at = \$k }/' full '126 '
fcapm "that reads a failed read as the end" 's/\$stop->\(126\) \}\n  last unless/last }\n  last unless/' read '126 [1111111111'

[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
