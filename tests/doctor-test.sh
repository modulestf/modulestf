#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for references/doctor.sh of terraform-module-pr-review, the prerequisite check of a
# new machine, on a copy of the skill's references with the tools stubbed and PATH built here:
# every check with its ok line and its FAIL or note line and fix step (bash, git, jq and its
# minimum, perl, curl, terraform, gh missing, logged out or a bot, the CI variables, mtf-facts
# absent, at the pin, at another release with every feature or an old one, the sandbox tool
# missing, unproven or proven on macOS and on Linux, docker, and with --plan the AWS CLI version
# and the review role session), the exit status, the usage errors, that a run writes nothing in
# HOME or TMPDIR and never runs the installer unless --install-mtf-facts asks, and the dispatch
# through review-run.sh; then a negative self-check on mutated copies, one per check. No network.
# Run: tests/doctor-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
REF="$SRC/.agents/skills/terraform-module-pr-review/references"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/doctor-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'chmod -R u+w "$TMP" 2> /dev/null; rm -rf "$TMP"' EXIT
fails=0
check() { if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
for t in jq perl git; do command -v "$t" > /dev/null || { echo "FAIL needs $t"; exit 1; }; done

# The base tools every run has, as links, and one directory per tool a case may hide.
mkdir -p "$TMP/base" "$TMP/t" "$TMP/home" "$TMP/tmpd"
for t in bash sh sed awk grep head tail cut tr mktemp rm chmod cat dirname ls env wc sort sleep touch; do
  ln -s "$(command -v "$t")" "$TMP/base/$t"
done
tool() { mkdir -p "$TMP/t/$1"; cat > "$TMP/t/$1/$1"; chmod 755 "$TMP/t/$1/$1"; } # name < script
REALJQ="$(command -v jq)" REALPERL="$(command -v perl)" REALGIT="$(command -v git)"
ln -s "$REALPERL" "$TMP/base/perl-real"
tool perl << EOF
#!/bin/sh
exec "$REALPERL" "\$@"
EOF
tool git << EOF
#!/bin/sh
exec "$REALGIT" "\$@"
EOF
tool jq << EOF
#!/bin/sh
[ "\$1" = --version ] && [ -n "\${JQV-}\${JQ_RC-}" ] && { echo "jq-\${JQV:-1.7.1}"; exit "\${JQ_RC:-0}"; }
exec "$REALJQ" "\$@"
EOF
tool curl << 'EOF'
#!/bin/sh
echo "curl 8.7.1 (stub)"
EOF
tool uname << 'EOF'
#!/bin/sh
case "$1" in -s) echo "${STUB_OS:-Darwin}" ;; -m) echo arm64 ;; esac
EOF
tool brew << 'EOF'
#!/bin/sh
[ "$1 $2 $3" != "list --formula gh" ] || exit "${BREW_GH:-0}"
exit 0
EOF
tool id << 'EOF'
#!/bin/sh
[ "$1" = -u ] && echo "${STUB_UID:-501}"
EOF
tool apt-get << 'EOF'
#!/bin/sh
exit 0
EOF
tool terraform << 'EOF'
#!/bin/sh
[ "${CHECKPOINT_DISABLE-}" = 1 ] || exit 9 # the doctor makes no checkpoint call
[ "$1 $2" = "version -json" ] || exit 0
if [ -n "${TF_EMPTY-}" ]; then echo '{}'; else echo '{"terraform_version":"1.16.4"}'; fi
EOF
tool bash << EOF
#!/bin/sh
[ "\$1" = -c ] && [ -n "\${BASHV-}" ] && { echo "\$BASHV"; exit 0; }
exec "$TMP/base/bash" "\$@"
EOF
tool gh << 'EOF'
#!/bin/sh
case "$1" in
  auth) [ "$*" = "auth status --hostname github.com" ] || exit 9
    [ -z "${GH_HANG-}" ] || { echo "$$" > "$STUB_LOG.child"; exec sleep 300 > /dev/null 2>&1; }
    exit "${GH_AUTH:-0}" ;;
  api)
    if [ "${2-}" = --help ]; then
      echo "Usage: gh api <endpoint> [flags]"
      [ -n "${GH_NO_SLURP-}" ] || echo "      --slurp   Use with --paginate to return an array of pages"
      exit 0
    fi
    [ "$2 $3 $4" = "--hostname github.com user" ] || exit 9
    [ "${GH_API-}" = fail ] && exit 1; echo "${GH_LOGIN:-maint} ${GH_TYPE:-User}"; [ -z "${GH_EXTRA-}" ] || echo "$GH_EXTRA" ;;
esac
EOF
tool mtf-facts << 'EOF'
#!/bin/sh
if [ "$1 ${2-}" = "version --json" ]; then
  [ "${FACTS_OLD-}" = 1 ] && exit 1
  f='"flag:affected:module-root","flag:profile-check:profile-dir","claims-eval.plan-scope"'
  [ -z "${FACTS_FEAT-}" ] || f="\"$FACTS_FEAT\""
  printf '{"schema_version":1,"version":"%s","features":[%s]}\n' "${FACTS_V:-$PINV}" "$f"
elif [ "$1" = version ]; then echo "${FACTS_V:-$PINV}"; fi
EOF
tool sandbox-exec << 'EOF'
#!/bin/sh
exit 0
EOF
tool bwrap << 'EOF'
#!/bin/sh
exit 0
EOF
tool docker << 'EOF'
#!/bin/sh
exit "${DOCKER_RC:-0}"
EOF
tool aws << 'EOF'
#!/bin/sh
echo "aws-cli/${AWS_V:-2.15.0} Python/3 (stub)"
EOF
PINV="$(jq -r .version "$REF/mtf-facts-pin.json")"

# A copy of the references the doctor reads, with the ladder probe, the session and the
# installer stubbed; each logs its arguments to $TMP/log.
mkskill() { # dir, doctor.sh to copy
  mkdir -p "$1/plan-runner"
  cp "$2" "$1/doctor.sh"; cp "$REF/facts-resolve.sh" "$REF/mtf-facts-pin.json" "$1/"
  cp "$REF/plan-runner/Dockerfile.runner" "$1/plan-runner/"
  cat > "$1/ladder-pass.sh" << 'EOF'
echo "probe $*" >> "$STUB_LOG"
case "$2" in */pr-review.??????) [ -d "$2" ] || exit 2 ;; *) echo "ladder-pass.sh: not a run directory"; exit 2 ;; esac
touch "$2/probe-was-here"
if [ "${PROBE:-ok}" = ok ]; then echo "canary: denied"; echo "sandbox proven ${SBX_NAME:-sandbox-exec}"; exit 0; fi
[ "${PROBE-}" = empty ] && exit 1
[ "${PROBE-}" = status ] && { echo "sandbox proven sandbox-exec"; exit 1; }
if [ "${PROBE-}" = tidy ]; then # what the probe made outside its run directory goes with its own TERM trap, which takes a moment
  : > "$STUB_LOG.sock"; trap 'sleep 0.5; rm -f "$STUB_LOG.sock"; exit 143' TERM; echo $$ > "$STUB_LOG.child"; sleep 300 > /dev/null 2>&1; exit 1
fi
if [ "${PROBE-}" = hang ]; then # a child in the probe's process group, then a wait that holds no output
  sleep 300 > /dev/null 2>&1 &
  echo "$! $$" > "$STUB_LOG.child"; exec sleep 300 > /dev/null 2>&1
fi
if [ "${PROBE-}" = orphan ]; then # a child in a process group of its own that holds the probe's stdout open
  perl -e 'setpgrp(0, 0); sleep 300' &
  echo "$! $$" > "$STUB_LOG.child"; exec sleep 300 > /dev/null 2>&1
fi
if [ "${PROBE-}" = deaf ]; then # TERM ignored, so the time limit has to end it with KILL
  trap '' TERM; echo "$$" > "$STUB_LOG.child"; exec sleep 300 > /dev/null 2>&1
fi
[ "${PROBE-}" = killed ] && { echo "probe killed"; kill -KILL $$; }
[ "${PROBE-}" = perm ] && { echo "sandbox unproven: the canary exited 1: bwrap: setting up uid map: Permission denied"; exit 1; }
[ "${PROBE-}" = proc ] && { echo "sandbox unproven: the canary exited 1: bwrap: Can't mount proc on /proc: Operation not permitted"; exit 1; }
[ "${PROBE-}" = userns ] && { echo "sandbox unproven: the canary exited 1: bwrap: No permissions to create a new namespace, likely because the kernel does not allow non-privileged user namespaces. On e.g. debian this can be enabled with 'sysctl kernel.unprivileged_userns_clone=1'."; exit 1; }
[ "${PROBE-}" = setuid ] && { echo "sandbox unproven: the canary exited 1: bwrap: Creating new namespace failed, likely because the kernel does not support user namespaces. bwrap must be installed setuid on such systems."; exit 1; }
[ "${PROBE-}" = loopback ] && { echo "sandbox unproven: the canary exited 1: bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted"; exit 1; }
[ "${PROBE-}" = otherperm ] && { echo "mktemp: cannot create: Permission denied"; exit 1; }
[ "${PROBE-}" = ctrl ] && { printf 'sandbox unproven: the canary exited 1: \033[31mbwrap:\007 bad\tline\r %s\033[0m\n' "$(printf 'a%.0s' $(seq 1 300))"; exit 1; }
echo "canary: open"; echo "sandbox unproven: leak or fault: open ipv6"; exit 1
EOF
  cat > "$1/plan-session.sh" << 'EOF'
echo "session $*" >> "$STUB_LOG"
[ "${SESSION:-ok}" = ok ] && { echo '{"AccessKeyId":"x"}'; exit 0; }
[ "$SESSION" = silent ] && exit 1
echo "plan-session: assume-role failed or timed out" >&2; exit 1
EOF
  cat > "$1/mtf-facts-install.sh" << 'EOF'
echo "install $*" >> "$STUB_LOG"
[ "${INSTALL-}" = fail ] && { echo "mtf-facts-install: download failed"; exit 1; }
echo "mtf-facts stub installed to $1/mtf-facts"
EOF
}
mkskill "$TMP/skill" "$REF/doctor.sh"
DOC="$TMP/skill/doctor.sh" # the copy under test; the self-check swaps in mutated copies

ALL="bash perl git jq curl uname id brew apt-get terraform gh mtf-facts sandbox-exec bwrap docker aws"
go() { # [hide=<tools>] [VAR=value...] -- [doctor args]: one run, output in $TMP/out, status in RC
  local hide="" with="" bg="" p="$TMP/base" t vars=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
    case "$1" in hide=*) hide="${1#hide=}" ;; with=*) with="${1#with=}" ;; bg=1) bg=1 ;; *) vars+=("$1") ;; esac; shift
  done
  [ "${1-}" = -- ] && shift
  for t in $ALL $with; do case " $hide " in *" $t "*) ;; *) p="$TMP/t/$t:$p" ;; esac; done
  rm -rf "$TMP/home" "$TMP/tmpd"; mkdir "$TMP/home" "$TMP/tmpd"; : > "$TMP/log"
  if [ -n "$bg" ]; then # in the background in a process group of its own, INT not ignored, its pid in BGPID
    "$REALPERL" -e '$SIG{INT} = $SIG{QUIT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV or exit 127' env -i HOME="$TMP/home" TMPDIR="$TMP/tmpd" PATH="$p" STUB_LOG="$TMP/log" PINV="$PINV" \
      ${vars[@]+"${vars[@]}"} "$TMP/base/bash" "$DOC" "$@" > "$TMP/out" 2>&1 &
    BGPID=$!; return 0
  fi
  env -i HOME="$TMP/home" TMPDIR="$TMP/tmpd" PATH="$p" STUB_LOG="$TMP/log" PINV="$PINV" \
    ${vars[@]+"${vars[@]}"} "$TMP/base/bash" "$DOC" "$@" > "$TMP/out" 2>&1
  RC=$?
  sed -n 's/^  fix: //p' "$TMP/out" >> "$TMP/fixlines" # every fix line any case prints, checked after the cases
}
# A fix line that starts like a command runs when pasted: bash parses it and no words hang off it.
runnable() {
  case "$1" in brew\ * | sudo\ * | apt-get\ * | gh\ * | mkdir\ * | unset\ * | aws\ *) ;; *) return 0 ;; esac
  bash -n -c "$1" 2> /dev/null &&
    ! printf '%s\n' "$1" | sed "s/\\\\'//g; s/'[^']*'//g; s/\"[^\"]*\"//g" | grep -qE '[,;(]| (then|as|or|if|which|with) '
}
has() { grep -qxF -- "$1" "$TMP/out"; } # an exact line of the output
hasre() { grep -qE -- "$1" "$TMP/out"; }
alive() { local p; for p in "$@"; do kill -0 "$p" 2> /dev/null && return 0; done; return 1; } # any pid left
clean() { [ -z "$(ls -A "$TMP/home")" ] && [ -z "$(ls -A "$TMP/tmpd")" ]; } # nothing left behind
fixafter() { grep -A1 -F -- "$1" "$TMP/out" | tail -n 1 | grep -qxF -- "  fix: $2"; } # line start, its fix
proseafter() { grep -A2 -F -- "$1" "$TMP/out" | tail -n 1 | grep -qxF -- "  $2"; } # line start, the words under its fix

# --- the cases, each a function that returns 0 when it holds, so the self-check can rerun it
c_ready() {
  go; [ "$RC" = 0 ] && has "doctor: ready" && hasre '^ok   bash: [0-9]+\.[0-9]+$' && has "ok   git: $("$REALGIT" --version | grep -Eo '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)" &&
    hasre '^ok   jq: [0-9.]+$' && hasre '^ok   perl: v[0-9.]+$' && has "ok   curl: 8.7.1" &&
    has "ok   terraform: 1.16.4 (the plan runner pins 1.16.4)" && has "ok   gh: logged in as maint" &&
    has "ok   mtf-facts: $PINV" && has "ok   sandbox: sandbox proven sandbox-exec" && has "ok   docker: runner mode available" &&
    has "ok   ci: CI, GITHUB_ACTIONS and GITHUB_RUN_ID empty or unset" &&
    ! grep -q '^FAIL' "$TMP/out" && ! grep -q '^ok   plan' "$TMP/out" && clean && ! grep -q '^install' "$TMP/log"
}
c_git() { go hide=git; [ "$RC" = 1 ] && fixafter "FAIL git: not installed" "brew install git" && has "doctor: 1 check(s) failed"; }
c_jq_missing() { go hide=jq; [ "$RC" = 1 ] && fixafter "FAIL jq: not installed" "brew install jq"; }
c_jq_broken() { go JQ_RC=3; [ "$RC" = 1 ] && fixafter "FAIL jq: jq --version failed" "brew install jq"; }
c_needs_jq() { # the checks that read with jq say so, not a cause of their own
  go hide=jq -- --plan --profile dev --role-arn "$ARN"; [ "$RC" = 1 ] &&
    fixafter "FAIL terraform: not checked, needs jq" "brew install jq" && fixafter "FAIL mtf-facts: not checked, needs jq" "brew install jq" &&
    fixafter "FAIL plan: not checked, needs jq" "brew install jq" && ! grep -q '^session' "$TMP/log" && has "ok   gh: logged in as maint"
}
c_needs_perl() { # the checks run under limit or read with perl say so, not a cause of their own
  go hide=perl; [ "$RC" = 1 ] && fixafter "FAIL perl: not installed" "brew install perl" &&
    fixafter "FAIL terraform: not checked, needs perl" "brew install perl" && fixafter "FAIL gh: not checked, needs perl" "brew install perl" &&
    fixafter "FAIL mtf-facts: not checked, needs perl" "brew install perl" && fixafter "FAIL sandbox: not checked, needs perl" "brew install perl" &&
    fixafter "FAIL docker: not checked, needs perl" "brew install perl" && ! grep -q '^probe' "$TMP/log"
}
c_jq_old() { go JQV=1.5; [ "$RC" = 1 ] && fixafter "FAIL jq: 1.5, the scripts need 1.6 or later" "brew install jq"; }
c_jq_min() { go JQV=1.6; [ "$RC" = 0 ] && has "ok   jq: 1.6"; }
c_perl() { go hide=perl; [ "$RC" = 1 ] && fixafter "FAIL perl: not installed" "brew install perl"; }
c_curl() { go hide=curl; [ "$RC" = 1 ] && fixafter "FAIL curl: not installed" "brew install curl"; }
c_nobrew() {
  go hide="brew git"; fixafter "FAIL git: not installed" "install Homebrew from https://brew.sh" &&
    proseafter "FAIL git: not installed" "then run: brew install git"
}
c_apt() { go hide=git STUB_OS=Linux SBX_NAME=bwrap; fixafter "FAIL git: not installed" "sudo apt-get update && sudo apt-get install -y git" && has "ok   sandbox: sandbox proven bwrap"; }
c_apt_root() { go hide=git STUB_OS=Linux SBX_NAME=bwrap STUB_UID=0; fixafter "FAIL git: not installed" "apt-get update && apt-get install -y git"; }
c_noapt() { go hide="git apt-get" STUB_OS=Linux SBX_NAME=bwrap; fixafter "FAIL git: not installed" "install git with the system's package manager"; }
c_terraform() {
  go hide=terraform; [ "$RC" = 1 ] && fixafter "FAIL terraform: not installed" "brew tap hashicorp/tap && brew install hashicorp/tap/terraform" &&
    has "FAIL sandbox: sandbox-exec installed, not proven without terraform" && ! grep -q '^probe' "$TMP/log"
}
c_tf_empty() {
  go TF_EMPTY=1; [ "$RC" = 1 ] && fixafter "FAIL terraform: terraform version -json gave no version" "brew tap hashicorp/tap && brew install hashicorp/tap/terraform"
}
c_terraform_linux() { go hide=terraform STUB_OS=Linux; fixafter "FAIL terraform: not installed" "install terraform from https://developer.hashicorp.com/terraform/install"; }
c_gh_missing() { go hide=gh; [ "$RC" = 1 ] && fixafter "FAIL gh: not installed" "brew install gh && gh auth login"; }
c_gh_nobrew() {
  go hide="brew gh"; fixafter "FAIL gh: not installed" "install Homebrew from https://brew.sh" &&
    proseafter "FAIL gh: not installed" "then run: brew install gh && gh auth login"
}
GH_GUIDE_LINUX="https://github.com/cli/cli/blob/trunk/docs/install_linux.md"
c_gh_linux() {
  go hide=gh STUB_OS=Linux SBX_NAME=bwrap; [ "$RC" = 1 ] && fixafter "FAIL gh: not installed" "install gh from $GH_GUIDE_LINUX" &&
    proseafter "FAIL gh: not installed" "then run: gh auth login"
}
NO_SLURP="note gh-slurp: gh api lacks --slurp; commit reviews, pr-fix and pr-merge need a newer gh"
c_gh_no_slurp() {
  go GH_NO_SLURP=1; [ "$RC" = 0 ] && has "ok   gh: logged in as maint" && fixafter "$NO_SLURP" "brew upgrade gh" &&
    proseafter "$NO_SLURP" "install guide: https://github.com/cli/cli/blob/trunk/docs/install_macos.md"
}
c_gh_no_slurp_linux() {
  go GH_NO_SLURP=1 STUB_OS=Linux SBX_NAME=bwrap; [ "$RC" = 0 ] && has "ok   gh: logged in as maint" &&
    fixafter "$NO_SLURP" "install a newer gh from $GH_GUIDE_LINUX"
}
c_gh_no_slurp_other() { # a gh Homebrew did not install
  go GH_NO_SLURP=1 BREW_GH=1; [ "$RC" = 0 ] &&
    fixafter "$NO_SLURP" "install a newer gh from https://github.com/cli/cli/blob/trunk/docs/install_macos.md" &&
    ! grep -q 'brew upgrade' "$TMP/out"
}
c_gh_slurp_ok() { go; [ "$RC" = 0 ] && ! grep -q '^note gh-slurp:' "$TMP/out"; }
GH_NOANSWER_FIX="gh auth status --hostname github.com"
c_gh_noanswer() { go GH_API=fail; [ "$RC" = 1 ] && fixafter "FAIL gh: gh api user gave no valid answer" "$GH_NOANSWER_FIX"; }
c_gh_badtype() { go GH_TYPE=Us3r; [ "$RC" = 1 ] && fixafter "FAIL gh: gh api user gave no valid answer" "$GH_NOANSWER_FIX"; }
c_gh_botlogin() {
  go "GH_LOGIN=app[bot]"; [ "$RC" = 0 ] &&
    fixafter "note gh: logged in, but not as a person (app[bot], User); reviews render and are never posted" "gh auth login"
}
c_gh_multiline() { go "GH_EXTRA=other User"; [ "$RC" = 1 ] && fixafter "FAIL gh: gh api user gave no valid answer" "$GH_NOANSWER_FIX"; }
c_gh_logout() { go GH_AUTH=1; [ "$RC" = 1 ] && fixafter "FAIL gh: not logged in" "gh auth login"; }
c_gh_bot() {
  go GH_TYPE=Bot; [ "$RC" = 0 ] &&
    fixafter "note gh: logged in, but not as a person (maint, Bot); reviews render and are never posted" "gh auth login"
}
c_ci_actions() { go GITHUB_ACTIONS=true; [ "$RC" = 0 ] && hasre '^note ci: '; }
c_ci_runid() { go GITHUB_RUN_ID=1; [ "$RC" = 0 ] && hasre '^note ci: '; }
c_ci() { go CI=true; [ "$RC" = 0 ] && fixafter "note ci: CI, GITHUB_ACTIONS or GITHUB_RUN_ID is set; reviews render and are never posted" "unset CI GITHUB_ACTIONS GITHUB_RUN_ID"; }
c_facts_absent() {
  local fix
  go hide=mtf-facts; [ "$RC" = 1 ] && has "FAIL mtf-facts: not installed, the pin is $PINV; terraform-module-pr-fix does not start without it" &&
    fix="$(grep -A1 '^FAIL mtf-facts' "$TMP/out" | tail -n 1 | sed 's/^  fix: //')" &&
    printf '%s\n' "$fix" | grep -qF "bash '$TMP/skill/mtf-facts-install.sh' ~/.local/bin" &&
    bash -n <<< "$fix" && ! grep -q '^install' "$TMP/log"
}
c_inst_fix_space() { # a skill path with a space still yields a bash -n-valid quoted fix line
  local keep="$DOC" sp="$TMP/with space" fix
  mkskill "$sp" "$DOC"; DOC="$sp/doctor.sh"; go hide=mtf-facts; DOC="$keep"
  fix="$(grep -A1 '^FAIL mtf-facts' "$TMP/out" | tail -n 1 | sed 's/^  fix: //')"
  [ "$RC" = 1 ] && printf '%s\n' "$fix" | grep -qF "bash '$sp/mtf-facts-install.sh' ~/.local/bin" && bash -n <<< "$fix"
}
c_inst_fix_apos() { # an apostrophe in the skill path, under the shell macOS ships when it is bash 3.2
  local keep="$DOC" sp="$TMP/it's here" fix want
  mkskill "$sp" "$DOC"; DOC="$sp/doctor.sh"
  if [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}')" = 3 ]; then rm -f "$TMP/base/bash"; ln -s /bin/bash "$TMP/base/bash"; fi
  go hide=mtf-facts; DOC="$keep"; rm -f "$TMP/base/bash"; ln -s "$(command -v bash)" "$TMP/base/bash"
  fix="$(grep -A1 '^FAIL mtf-facts' "$TMP/out" | tail -n 1 | sed 's/^  fix: //')"
  want="bash '$TMP/it'\\''s here/mtf-facts-install.sh' ~/.local/bin"
  # The source line too: written inline, the replacement goes wrong under bash 3.2 alone, which Linux lacks.
  grep -qxF "qhere=\"\${HERE//\\'/\$q}\"" "$sp/doctor.sh" &&
    [ "$RC" = 1 ] && printf '%s\n' "$fix" | grep -qF -- "$want" && bash -n <<< "$fix" && { [ ! -x /bin/bash ] || /bin/bash -n <<< "$fix"; }
}
c_facts_other() { go FACTS_V=v99.0.0; [ "$RC" = 0 ] && has "note mtf-facts: v99.0.0, every feature this skill reads, but not the pin $PINV"; }
c_facts_old() { go FACTS_OLD=1 FACTS_V=v0.8.0; [ "$RC" = 1 ] && hasre "^FAIL mtf-facts: v0\.8\.0, no feature report .*, the pin is $PINV$"; }
c_facts_pin_nofeat() { go FACTS_FEAT=flag:affected:module-root; [ "$RC" = 1 ] && hasre "^FAIL mtf-facts: $PINV, missing flag:profile-check:profile-dir, claims-eval\.plan-scope .*, the pin is $PINV$"; }
c_pin_empty() { # a pin the doctor cannot read is a usage error, never an ok on an empty version
  local keep="$DOC"; mkskill "$TMP/pe" "$DOC"; perl -pi -e 's/"version": *"[^"]*"/"version": ""/' "$TMP/pe/mtf-facts-pin.json"
  DOC="$TMP/pe/doctor.sh"; go; DOC="$keep"; [ "$RC" = 2 ] && has "doctor: no release version in mtf-facts-pin.json"
}
c_facts_nofeat() { go FACTS_FEAT=flag:affected:module-root FACTS_V=v99.0.0; [ "$RC" = 1 ] && hasre "^FAIL mtf-facts: v99\.0\.0, missing flag:profile-check:profile-dir, claims-eval\.plan-scope .*, the pin is $PINV$"; }
c_no_sbx_os() { go STUB_OS=FreeBSD; [ "$RC" = 1 ] && fixafter "FAIL sandbox: no sandbox for FreeBSD" "review on macOS or Linux" && ! grep -q '^probe' "$TMP/log"; }
c_probe_empty() { go PROBE=empty; [ "$RC" = 1 ] && fixafter "FAIL sandbox: probe gave no output" "restore /usr/bin/sandbox-exec, which macOS ships" && clean; }
c_probe_status() { go PROBE=status; [ "$RC" = 1 ] && fixafter "FAIL sandbox: probe ended with status 1" "restore /usr/bin/sandbox-exec, which macOS ships"; }
# seconds: waits that long for the background doctor, its status in RC; one still there is ended with its
# supervisor and its probe, whose group is the last pid of log.child, and RC is hung.
ended() {
  local t="$((SECONDS + $1))" child; child="$(cat "$TMP/log.child" 2> /dev/null)"
  while alive "$BGPID" && [ "$SECONDS" -lt "$t" ]; do sleep 0.1; done
  if ! alive "$BGPID"; then wait "$BGPID"; RC=$?; return 0; fi
  kill -KILL -- "-$BGPID" ${child:+"-${child##* }"} 2> /dev/null; wait "$BGPID" 2> /dev/null; RC=hung; return 1
}
# In the two signal cases the limit is 60 seconds and the doctor has 10 to end, so only the signal can end it.
c_probe_tidy() { # INT, TERM and the time limit let the probe remove what it made elsewhere
  local cp="$TMP/ty.sh" keep="$DOC" s=0 sig lim
  for sig in INT TERM limit; do
    lim=60; [ "$sig" != limit ] || lim=4
    LIM="$lim" perl -pe 's/ 360 bash -c/ $ENV{LIM} bash -c/' "$DOC" > "$cp"; cmp -s "$cp" "$DOC" && return 1
    mkskill "$TMP/ty" "$cp"; DOC="$TMP/ty/doctor.sh"; rm -f "$TMP/log.child" "$TMP/log.sock"
    go bg=1 PROBE=tidy; DOC="$keep"
    for _ in $(seq 100); do [ -s "$TMP/log.child" ] && break; sleep 0.1; done
    [ -e "$TMP/log.sock" ] || return 1
    case "$sig" in INT) kill -INT -- "-$BGPID" ;; TERM) kill -TERM "$BGPID" ;; esac
    ended 10 && [ ! -e "$TMP/log.sock" ] && ! alive "$(cat "$TMP/log.child")" || s=1
    case "$sig" in INT) [ "$RC" = 130 ] ;; TERM) [ "$RC" = 143 ] ;; *) [ "$RC" = 1 ] ;; esac || s=1
  done
  rm -f "$TMP/log.sock"; return "$s"
}
c_probe_term() { # TERM to the doctor's own process during the probe ends the probe, its child and the run directory at once
  local cp="$TMP/tt.sh" keep="$DOC" s=1 child
  perl -pe 's/ 360 bash -c/ 60 bash -c/' "$DOC" > "$cp"; cmp -s "$cp" "$DOC" && return 1
  mkskill "$TMP/tt" "$cp"; DOC="$TMP/tt/doctor.sh"; rm -f "$TMP/log.child"
  go bg=1 PROBE=hang; DOC="$keep"
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TMP/log.child" ] && break; sleep 0.2; done
  child="$(cat "$TMP/log.child" 2> /dev/null)"
  kill -TERM "$BGPID"; ended 10
  [ "$RC" = 143 ] && [ -n "$child" ] && ! alive $child && [ -z "$(ls -A "$TMP/tmpd")" ] && s=0
  [ -z "$child" ] || kill $child 2> /dev/null
  return "$s"
}
c_probe_int() { # Ctrl-C: INT to the doctor's group ends the probe's group and the doctor at once, not at the limit
  local cp="$TMP/ti.sh" keep="$DOC" s=1 child t0
  perl -pe 's/ 360 bash -c/ 60 bash -c/' "$DOC" > "$cp"; cmp -s "$cp" "$DOC" && return 1
  mkskill "$TMP/ti" "$cp"; DOC="$TMP/ti/doctor.sh"; rm -f "$TMP/log.child"
  go bg=1 PROBE=hang ${INT_WITH-}; DOC="$keep"
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TMP/log.child" ] && break; sleep 0.2; done
  child="$(cat "$TMP/log.child" 2> /dev/null)"
  t0=$SECONDS; kill -INT -- "-$BGPID"; wait "$BGPID"; RC=$?
  [ "$RC" = 130 ] && [ $((SECONDS - t0)) -lt 5 ] && sleep 1 && [ -n "$child" ] && ! alive $child && [ -z "$(ls -A "$TMP/tmpd")" ] && s=0
  [ -z "$child" ] || kill $child 2> /dev/null
  return "$s"
}
c_limit_int() { # Ctrl-C during a check that runs in the foreground: its command goes too, at once and not at the limit of 30 seconds
  local child s=1; rm -f "$TMP/log.child"
  go bg=1 GH_HANG=1 ${INT_WITH-}
  for _ in $(seq 100); do [ -s "$TMP/log.child" ] && break; sleep 0.1; done
  child="$(cat "$TMP/log.child" 2> /dev/null)"
  kill -INT -- "-$BGPID"; ended 10
  [ "$RC" = 130 ] && [ -n "$child" ] && ! alive "$child" && s=0
  [ -z "$child" ] || kill "$child" 2> /dev/null
  return "$s"
}
GNU_TIMEOUT="" # GNU coreutils timeout under either name, where installed, for the case below
for t in timeout gtimeout; do
  p="$(command -v "$t")" && "$p" --version 2>&1 < /dev/null | grep -q 'GNU coreutils' && { GNU_TIMEOUT="$p"; break; }
done
[ -z "$GNU_TIMEOUT" ] || { mkdir -p "$TMP/t/timeout"; ln -s "$GNU_TIMEOUT" "$TMP/t/timeout/timeout"; }
c_probe_int_timeout() { # the same with GNU timeout first on PATH, which limit must not take
  [ -n "$GNU_TIMEOUT" ] || { echo "note no GNU timeout installed, c_probe_int_timeout skipped"; return 0; }
  INT_WITH=with=timeout c_probe_int && INT_WITH=with=timeout c_limit_int
}
c_tmpdir() { go TMPDIR=/nonexistent/tmp; [ "$RC" = 2 ] && has "doctor: TMPDIR is not a writable directory" && ! grep -q '^probe' "$TMP/log"; }
c_tmpdir_ro() { # refused at the start, before any check line
  [ "$(id -u)" != 0 ] || { echo "note running as root, c_tmpdir_ro skipped"; return 0; }
  mkdir -p "$TMP/ro"; chmod 555 "$TMP/ro"
  go TMPDIR="$TMP/ro"; [ "$RC" = 2 ] && has "doctor: TMPDIR is not a writable directory" && ! grep -q '^ok ' "$TMP/out"
}
c_probe_timeout() { # the time limit lowered in a copy: the probe's whole process group ends with it
  local cp="$TMP/to.sh" keep="$DOC" t0=$SECONDS s=1 child
  perl -pe 's/ 360 bash -c/ 2 bash -c/' "$DOC" > "$cp"; cmp -s "$cp" "$DOC" && return 1
  mkskill "$TMP/to" "$cp"; DOC="$TMP/to/doctor.sh"; rm -f "$TMP/log.child"
  go PROBE=hang; DOC="$keep"; child="$(cat "$TMP/log.child" 2> /dev/null)"
  [ "$RC" = 1 ] && fixafter "FAIL sandbox: probe timed out" "restore /usr/bin/sandbox-exec, which macOS ships" &&
    [ $((SECONDS - t0)) -lt 30 ] && [ -n "$child" ] && sleep 1 && ! alive $child && s=0
  [ -z "$child" ] || kill $child 2> /dev/null
  return "$s"
}
# A timeout on PATH, even GNU coreutils', is never used: it would leave the terminal's foreground
# group, and Ctrl-C would not reach it.
mkdir -p "$TMP/t/gnutimeout"
cat > "$TMP/t/gnutimeout/timeout" << 'EOS'
#!/bin/sh
[ "$1" = --version ] && { echo "timeout (GNU coreutils) 9.5"; exit 0; }
echo "timeout used" >> "$STUB_LOG"; exit 99
EOS
chmod 755 "$TMP/t/gnutimeout/timeout"
c_timeout_unused() { go with=gnutimeout; [ "$RC" = 0 ] && has "doctor: ready" && ! grep -q '^timeout used' "$TMP/log"; }
c_probe_orphan() { # a probe child in a process group of its own holds stdout open: the doctor still ends at the limit
  local cp="$TMP/po.sh" keep="$DOC" s=1 child
  perl -pe 's/ 360 bash -c/ 2 bash -c/' "$DOC" > "$cp"; cmp -s "$cp" "$DOC" && return 1
  mkskill "$TMP/po" "$cp"; DOC="$TMP/po/doctor.sh"; rm -f "$TMP/log.child"
  go bg=1 PROBE=orphan; DOC="$keep"
  for _ in $(seq 100); do grep -q '^doctor: ' "$TMP/out" && break; sleep 0.2; done
  if grep -q '^doctor: ' "$TMP/out"; then wait "$BGPID"; RC=$?
  else kill -KILL -- "-$BGPID" 2> /dev/null; wait "$BGPID"; RC=hung; fi
  child="$(cat "$TMP/log.child" 2> /dev/null)"; [ -z "$child" ] || kill $child 2> /dev/null
  [ "$RC" = 1 ] && fixafter "FAIL sandbox: probe timed out" "restore /usr/bin/sandbox-exec, which macOS ships" && [ -z "$(ls -A "$TMP/tmpd")" ] && s=0
  return "$s"
}
c_probe_deaf() { # TERM ignored: the limit ends the probe all the same
  local cp="$TMP/pd.sh" keep="$DOC" t0=$SECONDS s=1 child
  perl -pe 's/ 360 bash -c/ 2 bash -c/' "$DOC" > "$cp"; cmp -s "$cp" "$DOC" && return 1
  mkskill "$TMP/pd" "$cp"; DOC="$TMP/pd/doctor.sh"; rm -f "$TMP/log.child"
  go PROBE=deaf; DOC="$keep"; child="$(cat "$TMP/log.child" 2> /dev/null)"
  [ "$RC" = 1 ] && fixafter "FAIL sandbox: probe timed out" "restore /usr/bin/sandbox-exec, which macOS ships" &&
    [ $((SECONDS - t0)) -lt 30 ] && [ -n "$child" ] && ! alive $child && s=0
  [ -z "$child" ] || kill -KILL $child 2> /dev/null
  return "$s"
}
c_probe_killed() { # a probe ended by KILL before the limit is no time out
  go PROBE=killed; [ "$RC" = 1 ] && fixafter "FAIL sandbox: probe killed" "restore /usr/bin/sandbox-exec, which macOS ships"
}
c_sbx_missing() { go hide=sandbox-exec; [ "$RC" = 1 ] && fixafter "FAIL sandbox: sandbox-exec not installed" "restore /usr/bin/sandbox-exec, which macOS ships"; }
c_bwrap_missing() { go hide=bwrap STUB_OS=Linux; [ "$RC" = 1 ] && fixafter "FAIL sandbox: bwrap not installed" "sudo apt-get update && sudo apt-get install -y bubblewrap" && ! grep -qi apparmor "$TMP/out"; }
APPARMOR_FIX="allow unprivileged user namespaces for bwrap alone, with an AppArmor profile; on Ubuntu: https://ubuntu.com/blog/ubuntu-23-10-restricted-unprivileged-user-namespaces"
c_bwrap_unproven() {
  go PROBE=leak STUB_OS=Linux; [ "$RC" = 1 ] &&
    fixafter "FAIL sandbox: sandbox unproven: leak or fault: open ipv6" "check the sandbox error above (ladder-pass.md, Sandbox)" &&
    ! grep -qiE 'apparmor|sysctl|apparmor_restrict' "$TMP/out" && clean
}
c_bwrap_perm() {
  go PROBE=perm STUB_OS=Linux; [ "$RC" = 1 ] &&
    fixafter "FAIL sandbox: sandbox unproven: the canary exited 1: bwrap: setting up uid map: Permission denied" "$APPARMOR_FIX" &&
    ! grep -qiE 'sysctl|apparmor_restrict' "$TMP/out" && clean
}
c_loopback() {
  go PROBE=loopback STUB_OS=Linux; [ "$RC" = 1 ] &&
    fixafter "FAIL sandbox: sandbox unproven: the canary exited 1: bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted" \
      "a possible cause is a limit on unprivileged user namespaces: if so, allow them ${APPARMOR_FIX#allow unprivileged user namespaces }" &&
    ! grep -qiE 'sysctl|apparmor_restrict' "$TMP/out" && clean
}
c_other_perm() { # a permission failure bwrap did not report gets no namespace advice
  go PROBE=otherperm STUB_OS=Linux; [ "$RC" = 1 ] &&
    fixafter "FAIL sandbox: mktemp: cannot create: Permission denied" "check the sandbox error above (ladder-pass.md, Sandbox)" &&
    ! grep -qi apparmor "$TMP/out"
}
generic() { # probe mode, the reason on the FAIL line: the generic fix, no namespace or system-wide advice
  go PROBE="$1" STUB_OS=Linux; [ "$RC" = 1 ] &&
    fixafter "FAIL sandbox: sandbox unproven: the canary exited 1: $2" "check the sandbox error above (ladder-pass.md, Sandbox)" &&
    ! grep -qiE 'apparmor|sysctl|setuid' "$TMP/out"
}
c_proc_masked() { generic proc "bwrap: Can't mount proc on /proc: Operation not permitted"; }
c_no_userns() { generic userns "bwrap: No permissions to create a new namespace, likely because the kernel does not allow non-privileged user namespaces."; }
c_setuid_hint() { generic setuid "bwrap: Creating new namespace failed, likely because the kernel does not support user namespaces."; }
c_probe_ctrl() { # ANSI escapes and control characters are stripped and output is bounded
  local line msg
  go PROBE=ctrl; [ "$RC" = 1 ] || return 1
  line="$(grep '^FAIL sandbox:' "$TMP/out")"
  msg="${line#FAIL sandbox: }"
  [ "${#msg}" -le 240 ] && printf '%s' "$line" | "$REALPERL" -ne 'exit 1 if /[\x00-\x1f\x7f]|\[31m|\[0m/' &&
    printf '%s\n' "$line" | grep -qF "bwrap: bad line "
}
c_sbx_unproven() {
  go PROBE=leak; [ "$RC" = 1 ] && fixafter "FAIL sandbox: sandbox unproven: leak or fault: open ipv6" "restore /usr/bin/sandbox-exec, which macOS ships" && clean
}
c_probe_dir() { go; grep -qE "^probe probe $TMP/tmpd/pr-review\.[A-Za-z0-9]{6}$" "$TMP/log" && clean; }
c_docker() {
  go DOCKER_RC=1; [ "$RC" = 0 ] &&
    fixafter "note docker: docker info gave no answer; the plan pass runs in laptop mode and the test pass does not run" "start Docker"
}
c_docker_absent() {
  go hide=docker; [ "$RC" = 0 ] &&
    fixafter "note docker: not installed; the plan pass runs in laptop mode and the test pass does not run" "install Docker from https://docs.docker.com/get-docker/ and start it"
}
ARN=arn:aws:iam::123456789012:role/review
c_plan_ok() {
  go -- --plan --profile dev --role-arn "$ARN"; [ "$RC" = 0 ] && has "ok   plan: a session on $ARN issued with profile dev" && has "ok   aws: aws-cli/2.15.0" &&
    grep -qxF "session dev $ARN modulestf-doctor" "$TMP/log" && ! grep -q AccessKeyId "$TMP/out" && clean
}
c_plan_fail() {
  go SESSION=fail -- --plan --profile dev --role-arn "$ARN"; [ "$RC" = 1 ] &&
    fixafter "FAIL plan: assume-role failed or timed out" "aws sso login --profile dev"
}
AWS_FIX="install AWS CLI version 2 from https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
c_aws_v1() {
  go AWS_V=1.29.0 -- --plan --profile dev --role-arn "$ARN"; [ "$RC" = 1 ] && fixafter "FAIL aws: AWS CLI version 2 not installed" "$AWS_FIX" &&
    fixafter "FAIL plan: not checked, needs AWS CLI version 2" "$AWS_FIX" && ! grep -q '^session' "$TMP/log"
}
c_plan_silent() {
  go SESSION=silent -- --plan --profile dev --role-arn "$ARN"; [ "$RC" = 1 ] &&
    fixafter "FAIL plan: session failed" "aws sso login --profile dev"
}
c_no_plan() { go; ! grep -q '^session' "$TMP/log" && ! grep -q '^FAIL aws' "$TMP/out"; }
c_install() { # a trailing slash taken off
  go -- --install-mtf-facts /opt/x//; grep -qxF "install /opt/x" "$TMP/log" && has "     mtf-facts stub installed to /opt/x/mtf-facts" &&
    has "ok   install: mtf-facts $PINV in /opt/x" &&
    fixafter "note path: /opt/x is not on PATH" "add /opt/x to PATH in your shell profile"
}
c_install_fail() {
  go INSTALL=fail -- --install-mtf-facts /opt/x; [ "$RC" = 1 ] && has "     mtf-facts-install: download failed" &&
    fixafter "FAIL install: mtf-facts-install.sh ended with status 1" "check the directory and the network, then run the doctor again with --install-mtf-facts" &&
    ! grep -q '^note path' "$TMP/out"
}
c_usage() {
  local s=0
  go -- --plan --profile my.profile --role-arn "$ARN"; [ "$RC" = 2 ] || s=1 # the pattern plan-session.sh takes
  go -- --plan; [ "$RC" = 2 ] || s=1
  go -- --plan --profile dev; [ "$RC" = 2 ] || s=1
  go -- --plan --profile dev --role-arn arn:aws:iam::1:role/x; [ "$RC" = 2 ] || s=1
  go -- --profile dev --role-arn "$ARN"; [ "$RC" = 2 ] || s=1
  go -- --profile ""; [ "$RC" = 2 ] || s=1 # a flag passed empty is still passed
  go -- --role-arn ""; [ "$RC" = 2 ] || s=1
  go -- --plan --profile dev --role-arn arn:awsfoo:iam::123456789012:role/x; [ "$RC" = 2 ] || s=1 # the partition of plan-session.sh
  go -- --plan --profile dev --role-arn arn:aws-:iam::123456789012:role/x; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts /tmp/..; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts /a//b; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts /a/.; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts rel/dir; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts ""; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts /; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts /a:b; [ "$RC" = 2 ] || s=1
  go -- --install-mtf-facts "$(printf '/a\tb')"; [ "$RC" = 2 ] || s=1
  go -- --plan --profile dev --role-arn "arn:aws:iam::123456789012:role/$(printf 'r%.0s' $(seq 513))"; [ "$RC" = 2 ] || s=1
  go -- --bogus; [ "$RC" = 2 ] || s=1
  return "$s"
}
c_mcp() { go; fixafter "note mcp: the Terraform MCP server is an agent setting this script cannot see" "add it under the name terraform (README, Quick start)"; }
c_bash_old() { # the bash on PATH, not the shell that runs the doctor
  go BASHV=3.1; [ "$RC" = 1 ] && fixafter "FAIL bash: 3.1, the scripts need 3.2 or later" "brew install bash"
}
c_bash32() { # the script parses and runs its version checks under the shell macOS ships, when there is one
  [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}')" = 3 ] || return 0
  rm -f "$TMP/base/bash"; ln -s /bin/bash "$TMP/base/bash"; go; local s=$RC
  rm -f "$TMP/base/bash"; ln -s "$(command -v bash)" "$TMP/base/bash"
  [ "$s" = 0 ] && has "ok   bash: 3.2"
}

CASES="c_ready c_bash_old c_git c_jq_missing c_jq_broken c_needs_jq c_needs_perl c_tf_empty c_jq_old c_jq_min c_perl c_curl c_nobrew c_apt c_apt_root c_noapt c_terraform c_terraform_linux
c_gh_missing c_gh_nobrew c_gh_linux c_gh_no_slurp c_gh_no_slurp_linux c_gh_no_slurp_other c_gh_slurp_ok c_gh_noanswer c_gh_badtype c_gh_botlogin c_gh_multiline c_gh_logout c_gh_bot c_ci c_ci_actions c_ci_runid c_facts_absent c_inst_fix_space c_inst_fix_apos c_facts_pin_nofeat c_pin_empty c_facts_other c_facts_old c_facts_nofeat c_no_sbx_os c_sbx_missing c_bwrap_missing c_bwrap_unproven c_bwrap_perm c_loopback c_other_perm c_proc_masked c_no_userns c_setuid_hint c_probe_ctrl
c_sbx_unproven c_probe_empty c_probe_status c_probe_tidy c_probe_term c_probe_int c_limit_int c_tmpdir c_tmpdir_ro c_probe_int_timeout c_probe_timeout c_timeout_unused c_probe_orphan c_probe_deaf c_probe_killed c_probe_dir c_docker c_docker_absent c_plan_ok c_plan_fail c_plan_silent c_aws_v1 c_no_plan c_install c_install_fail c_usage c_mcp c_bash32"
for c in $CASES; do "$c"; r=$?; [ "$r" = 0 ] || { echo "--- $c"; cat "$TMP/out"; }; check "$c" "$r"; done

r=0; n=0
while IFS= read -r l; do n=$((n + 1)); runnable "$l" || { echo "--- not runnable: $l"; r=1; }; done < <(sort -u "$TMP/fixlines")
check "every command-shaped fix line runs as pasted ($n distinct fix lines)" "$([ "$r" = 0 ] && [ "$n" -gt 20 ]; echo $?)"
r=0
for l in "brew install gh, then gh auth login" "sudo apt-get install -y bubblewrap, with a profile (ladder-pass.md)" \
  "gh auth login as yourself" "mkdir -p x && bash /a b/(x).sh"; do ! runnable "$l" || r=1; done
check "self-check: a fix line with words or a broken path is refused" "$r"

# The plugin lines of README.md and doctor.md, taken from the files and run as pasted from a
# directory that holds a review-run.sh at the same relative path, as a clone of a stranger's pull
# request can. An empty match must never run it. nullglob gives bash the empty match zsh gives.
RUNREL=.agents/skills/terraform-module-pr-review/references/review-run.sh
plug() { # root, version...: a HOME under root with those plugin versions of both agents
  local r="$1" a v; shift; mkdir -p "$r/home"
  for a in .claude .codex; do for v in "$@"; do
    mkdir -p "$r/home/$a/plugins/cache/antonbabenko/modulestf/$v/${RUNREL%/*}"
    echo "echo ran $v \"\$1\"" > "$r/home/$a/plugins/cache/antonbabenko/modulestf/$v/$RUNREL"
  done; done
}
plugin_lines() { # file holding the lines: 0 when every line holds in every shell
  local line sh r="$TMP/plug" out rc n=0
  rm -rf "$r"; mkdir -p "$r/cwd/${RUNREL%/*}"
  echo 'echo planted >> ../planted.log' > "$r/cwd/$RUNREL"
  plug "$r/none"; plug "$r/one" 0.9.0; plug "$r/two" 0.22.9 0.22.10; plug "$r/a space" local
  while IFS= read -r line; do
    n=$((n + 1))
    for sh in "bash" "bash -O nullglob" "/bin/bash" "zsh -f"; do
      command -v "${sh%% *}" > /dev/null 2>&1 || continue
      run() { out="$(cd "$r/cwd" && env -i HOME="$r/$1/home" PATH="$PATH" $sh -c "$line" 2> /dev/null)"; rc=$?; }
      run none; [ "$rc" != 0 ] && [ ! -e "$r/planted.log" ] || { echo "--- $sh, empty cache: $line"; return 1; }
      run one; [ "$rc" = 0 ] && [ "$out" = "ran 0.9.0 doctor" ] || { echo "--- $sh, one version: $line"; return 1; }
      run two; [ "$rc" = 0 ] && [ "$out" = "ran 0.22.10 doctor" ] || { echo "--- $sh, two versions: $line"; return 1; }
      run "a space"; [ "$rc" = 0 ] && [ "$out" = "ran local doctor" ] || { echo "--- $sh, a HOME with a space: $line"; return 1; }
    done
  done < <(sed -n '/plugins\/cache\/antonbabenko\/modulestf/s/^ *//p' "$1")
  [ "$n" = 2 ] || { echo "--- $n plugin lines in $1, want 2"; return 1; }
}
for f in "$SRC/README.md" "$REF/doctor.md"; do
  plugin_lines "$f"; check "the plugin lines of ${f##*/} run the installed doctor, or nothing" $?
  sed 's/{d:?no modulestf plugin in the cache}/{d}/' "$f" > "$TMP/unguarded"
  plugin_lines "$TMP/unguarded" > /dev/null; st=$?
  check "self-check: the plugin lines of ${f##*/} without the empty-result guard are caught" "$(! cmp -s "$f" "$TMP/unguarded" && [ "$st" != 0 ]; echo $?)"
done

# The clone line is relative, so it runs a file of the current directory: it has a code block of
# its own, which a paste of the other lines cannot take along.
alone() { # file: 0 when the one relative doctor line is all its code block holds
  awk '/^ *```/ { if (inb && rel && n != 1) bad = 1; inb = !inb; n = rel = 0; next }
    inb && NF { n++; if ($0 ~ /^ *bash \.agents\//) { rel = 1; found++ } }
    END { exit !(found == 1 && !bad) }' "$1"
}
for f in "$SRC/README.md" "$REF/doctor.md"; do
  alone "$f"; check "the clone line of ${f##*/} stands alone in its code block" $?
  perl -0pe 's/^( *)(bash \.agents\/)/$1echo first\n$1$2/m' "$f" > "$TMP/shared"
  alone "$TMP/shared"; st=$?
  check "self-check: the clone line of ${f##*/} sharing a code block is caught" "$(! cmp -s "$f" "$TMP/shared" && [ "$st" != 0 ]; echo $?)"
done

# review-run.sh doctor runs doctor.sh beside it with the same arguments.
bash "$REF/review-run.sh" doctor --bogus > "$TMP/rr.out" 2>&1; rc=$?
check "review-run.sh doctor passes its arguments to doctor.sh" "$([ "$rc" = 2 ] && grep -q '^doctor: usage' "$TMP/rr.out"; echo $?)"

# Negative self-check: each weakened copy must fail the case it names.
mutate() { # name, perl substitution, case function
  local d="$TMP/mut"; rm -rf "$d"; cp "$REF/doctor.sh" "$TMP/m.sh"; perl -0pi -e "$2" "$TMP/m.sh"
  if cmp -s "$TMP/m.sh" "$REF/doctor.sh"; then check "self-check: $1 (the mutation changed nothing)" 1; return; fi
  mkskill "$d" "$TMP/m.sh"; local keep="$DOC"; DOC="$d/doctor.sh"
  "$3" > /dev/null 2>&1; local s=$?; DOC="$keep"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
mutate "the bash line dropped" 's/^if \[ -n "\$v" \] && ver_ge "\$v" 3\.2.*\n//m' c_ready
mutate "the git check dropped" 's/^if v="\$\(git --version.*\n//m' c_git
mutate "the jq minimum dropped" 's/elif ver_ge "\$v" 1\.6; then/elif true; then/' c_jq_old
mutate "the jq minimum off by one" 's/ver_ge "\$v" 1\.6/ver_ge "\$v" 1.7/' c_jq_min
mutate "the perl check dropped" 's/^if v="\$\(perl -e.*\n//m' c_perl
mutate "the curl check dropped" 's/^if v="\$\(curl --version.*\n//m' c_curl
mutate "the Homebrew presence test dropped" 's/if \[ "\$OS" = Darwin \] && command -v brew > \/dev\/null 2>&1; then echo/if [ "\$OS" = Darwin ]; then echo/' c_nobrew
mutate "sudo kept for root" 's/ \|\| sudo=""$//m' c_apt_root
mutate "brew upgrade for any gh" 's/! limit 30 brew list --formula gh > \/dev\/null 2>&1/false/' c_gh_no_slurp_other
mutate "the apostrophe replacement written inline" "s/qhere=[^\\n]*/qhere=\\\"\\\${HERE\/\/\\\\\x27\/\\\\\x27\\\\\\\\\\\\\x27\\\\\x27}\\\"/" c_inst_fix_apos
mutate "bwrap's sysctl and setuid hints kept" 's/ s\/\\s\*\(\?:\\bSee <[^;]*;//' c_no_userns
mutate "the next command of a Homebrew fix dropped" 's/echo "brew install \$2\$next"/echo "brew install \$2"/' c_gh_missing
mutate "the apt-get fix dropped" 's/echo "\$\{sudo\}apt-get update && \$\{sudo\}apt-get install -y \$3\$next"/echo "install \$1 with the system.s package manager"/' c_apt
mutate "terraform asked to make its checkpoint call" 's/env CHECKPOINT_DISABLE=1 //' c_ready
mutate "a version of null taken from terraform" 's/jq -r .\.terraform_version \| strings. 2> \/dev\/null \| grep -E .[^\n]*. \| head -n 1/jq -r .terraform_version/' c_tf_empty
mutate "the terraform check dropped" 's/^elif ! command -v terraform > \/dev\/null 2>&1; then bad terraform "not installed" "\$tf_fix"\n//m' c_terraform
mutate "gh auth status not read" 's/if ! limit 30 gh auth status/if false \&\& gh auth status/' c_gh_logout
mutate "the gh --slurp probe dropped" 's/\*--slurp\*\) ;;/*) ;;/' c_gh_no_slurp
mutate "the gh Linux install page dropped" 's/if \[ "\$OS" = Darwin \]; then\n  gh_guide=/if true; then\n  gh_guide=/' c_gh_linux
mutate "the mtf-facts fix path left unquoted" "s/'\\\$qhere\/mtf-facts-install\.sh'/\\\$HERE\/mtf-facts-install.sh/" c_inst_fix_space
mutate "namespace advice for any probe failure" 's/\*.bwrap: setting up uid map: Permission denied.\*\)/*)/' c_bwrap_unproven
mutate "the loopback advice dropped" 's/\*.bwrap: loopback[^\n]*.\*\)\n/*"no such line"*)\n/' c_loopback
mutate "namespace advice for any permission failure" 's/\*.bwrap: setting up uid map: Permission denied.\*\)/*"ermission denied"*|*"peration not permitted"*)/' c_proc_masked
mutate "the Linux permission probe fix dropped" 's/pfix="allow unprivileged[^\n]*?;;/;;/' c_bwrap_perm
mutate "probe control-char stripping dropped" 's/s\/\[\\x00-\\x1f\\x7f\]\/ \/g; //' c_probe_ctrl
mutate "the gh account type not read" 's/elif \[ "\$type" != User \] \|\|/elif false ||/' c_gh_bot
mutate "the CI variables not read" 's/if \[ -z "\$\{CI-\}\$\{GITHUB_ACTIONS-\}\$\{GITHUB_RUN_ID-\}" \]; then/if true; then/' c_ci
mutate "mtf-facts not held to the pin" 's/\[ "\$FACTS_VERSION" = "\$want" \]/true/' c_facts_other
mutate "a binary missing a feature taken as current" 's/ \|\| \[ "\$\(facts_line\)" != "mtf-facts: \$FACTS_VERSION" \]//' c_facts_nofeat
mutate "the pin version taken before the feature report" 's/  elif \[ "\$FACTS_STATE" != ok \]/  elif [ "\$FACTS_VERSION" = "\$want" ]; then ok mtf-facts "\$want"\n  elif [ "\$FACTS_STATE" != ok ]/' c_facts_pin_nofeat
mutate "an unreadable pin taken" 's/\|\| die "no release version in mtf-facts-pin.json"/|| true/' c_pin_empty
mutate "a missing mtf-facts not failed" 's/if \[ -z "\$FACTS_BIN" \]; then bad mtf-facts/if [ -z "\$FACTS_BIN" ]; then note mtf-facts/' c_facts_absent
mutate "the sandbox tool presence dropped" 's/elif ! command -v "\$sbx" > \/dev\/null 2>&1; then bad sandbox[^\n]*\n//' c_sbx_missing
mutate "the bwrap name on Linux" 's/Linux\) sbx=bwrap/Linux) sbx=sandbox-exec/' c_bwrap_missing
mutate "the probe result not read" 's/if \[ "\$rc" = 0 \] && \[ -n "\$proven" \]; then/if true; then/' c_sbx_unproven
mutate "the probe status not read" 's/if \[ "\$rc" = 0 \] && \[ -n "\$proven" \]; then/if [ -n "\$proven" ]; then/' c_probe_status
mutate "no EXIT trap" 's/^trap cleanup EXIT\n//m' c_probe_term
mutate "an unresolved TMPDIR taken" 's/\|\| die "TMPDIR is not a writable directory"/|| true/' c_tmpdir
# A case that skips passes; its mutation runs only where the case runs.
[ "$(id -u)" = 0 ] || mutate "a TMPDIR that is not writable taken" 's/ &&\n  \[ -w "\$tmp_root" \] \|\|/ ||/' c_tmpdir_ro
mutate "a probe killed before it can clean up" 's/kill "TERM", -\$pid;/kill "KILL", -\$pid;/' c_probe_tidy
mutate "the probe's supervisor in the foreground" 's/(probe "\$2" > [^\n]*) &\n  wait "\$!"; rc=/$1; rc=/' c_probe_tidy
mutate "a signal to the doctor not passed on to the supervisor" 's/kill -TERM "\$!"; //' c_probe_term
mutate "the supervisor not waited for after the signal" 's/(kill -TERM "\$!";) wait "\$!";/$1/' c_probe_tidy
mutate "no INT handler in limit" 's/^    \$SIG\{INT\} = sub[^\n]*\n//m' c_limit_int
mutate "no TERM handler in limit" 's/^    \$SIG\{TERM\} = sub[^\n]*\n//m' c_probe_term
mutate "the probe given a run directory of another shape" 's/\/pr-review\.XXXXXX/\/doctor.XXXXXX/' c_probe_dir
mutate "the probe directory kept" 's/rm -rf -- "\$d"; \}; d=""; \}/:; }; d=""; }/' c_probe_dir
mutate "docker info not run" 's/limit 30 docker info > \/dev\/null 2>&1/true/' c_docker
mutate "a failed session taken" 's/elif err="\$\(bash "\$HERE\/plan-session.sh"[^\n]*/elif true; then/' c_plan_fail
mutate "the AWS CLI version not checked" 's/if ! \[\[ "\$av" =~ \^aws-cli\/2\\\.\[0-9\]\+ \]\]; then bad aws/if false; then bad aws/' c_aws_v1
mutate "an empty session reason" 's/\$\{why:-session failed\}/\$why/' c_plan_silent
mutate "the session asked for without --plan" 's/^if \[ "\$plan" = true \]; then\n  aws_fix/if true; then\n  aws_fix/m' c_no_plan
mutate "the installer run with no flag" 's/^if \[ -n "\$install" \]; then/if true; then/m' c_ready
mutate "the PATH note dropped" 's/note path "\$install is not on PATH"[^;]*;/:;/' c_install
mutate "the role ARN not checked" 's/:iam::\[0-9\]\{12\}:role/:iam::[0-9]{1,12}:role/' c_usage
mutate "the role ARN partition of prepare" 's/\^arn:aws\(-\[a-z\]\+\)\*:/^arn:aws[a-z-]*:/' c_usage
mutate "an empty --profile or --role-arn taken without --plan" 's/\[ -z "\$given" \]/[ -z "\$profile\$role" ]/' c_usage
mutate "an empty, . or .. install segment taken" 's/^  case "\$install\/" in[^\n]*\n//m' c_usage
mutate "a multi-line gh api user answer taken" 's/^    case "\$id" in[^\n]*\n//m' c_gh_multiline
mutate "a timeout on PATH taken" 's/^limit\(\) \{ /limit() { if command -v timeout > \/dev\/null 2>&1; then timeout -k 2 "\$@"; return; fi; /m' c_timeout_unused
[ -z "$GNU_TIMEOUT" ] || mutate "GNU timeout taken, out of the foreground group" 's/^limit\(\) \{ /limit() { if command -v timeout > \/dev\/null 2>&1; then timeout -k 2 "\$@"; return; fi; /m' c_probe_int_timeout
mutate "the probe output read through a pipe" 's/^  "\$\{LIMIT\[@\]\}" 360 bash -c [^\n]*\n  wait "\$!"; rc=\$\?;/  out="\$(limit 360 bash "\$HERE\/ladder-pass.sh" probe "\$d" 2>&1)"; rc=\$?; printf "%s\\n" "\$out" > "\$d\/probe.out";/m' c_probe_orphan
mutate "the exit status ignores failures" 's/^echo "doctor: \$fails check\(s\) failed"; exit 1$/echo "doctor: \$fails check(s) failed"; exit 0/m' c_git
mutate "a bash below the minimum taken" 's/else bad bash "\$\{v:-not installed\}/else note bash "\${v:-not installed}/' c_bash_old
mutate "the jq presence dropped" 's/^if ! command -v jq > \/dev\/null 2>&1; then bad jq "not installed" "\$\(pkg jq jq jq\)"\nelif/if/m' c_jq_missing
mutate "the jq exit status dropped" 's/v="\$\(jq --version 2> \/dev\/null \| ver_of\)"/v="\$({ jq --version 2> \/dev\/null; true; } | ver_of)"/' c_jq_broken
mutate "the interpreter's own version read" 's/v="\$\(bash -c .echo "\$\{BASH_VERSINFO\[0\]\}\.\$\{BASH_VERSINFO\[1\]\}". 2> \/dev\/null \| ver_of\)" \|\| v=""/v="\${BASH_VERSINFO[0]}.\${BASH_VERSINFO[1]}"/' c_bash_old
mutate "the perl need of the gh check dropped" 's/! needs gh perl/false/' c_needs_perl
mutate "the jq need of the terraform check dropped" 's/! needs terraform perl jq/false/' c_needs_jq
mutate "the perl need of the docker check dropped" 's/! needs docker perl/false/' c_needs_perl
mutate "the gh presence dropped" 's/^elif ! command -v gh > \/dev\/null 2>&1; then bad gh "not installed" "\$gh_fix"\n//m' c_gh_missing
mutate "a gh api user with no answer taken" 's/bad gh "gh api user gave no valid answer"/note gh "gh api user gave no valid answer"/' c_gh_noanswer
mutate "gh asked about another host" 's/gh auth status --hostname github\.com/gh auth status/' c_ready
mutate "gh api asked about another host" 's/gh api --hostname github\.com user/gh api user/' c_ready
mutate "a gh account type outside its shape taken" 's/ \|\| ! \[\[ "\$type" =~ \^\[A-Za-z\]\{1,32\}\$ \]\]//' c_gh_badtype
mutate "a bot login taken as a person" 's/ \|\| \[\[ "\$login" == \*"\[bot\]" \]\]//' c_gh_botlogin
mutate "a failed install taken" 's/if \[ "\$irc" != 0 \]; then/if false; then/' c_install_fail
mutate "a trailing slash kept" 's/^  while \[ "\$\{install%\/\}" != "\$install" \]; do install="\$\{install%\/\}"; done\n//m' c_install
mutate "a colon in the install directory taken" 's/^  case "\$install" in \*:\*\) die[^\n]*\n//m' c_usage
mutate "the role name cap dropped" 's/ && \[ "\$\{#rname\}" -le 512 \]//' c_usage
mutate "an empty install directory taken" 's/ && \[ -n "\$install" \] \|\|/ ||/' c_usage
mutate "GITHUB_ACTIONS not read" 's/\$\{GITHUB_ACTIONS-\}//' c_ci_actions
mutate "GITHUB_RUN_ID not read" 's/\$\{GITHUB_RUN_ID-\}//' c_ci_runid
mutate "the profile pattern of prepare" 's/\^\[A-Za-z0-9_\]\[A-Za-z0-9_-\]\{0,63\}\$/^[A-Za-z0-9][A-Za-z0-9_.+=,@-]{0,63}\$/' c_usage
mutate "an OS with no sandbox not failed" 's/^if \[ -z "\$sbx" \]; then bad sandbox "no sandbox for \$OS" "review on macOS or Linux"\nelif/if/m' c_no_sbx_os
mutate "the probe killed without its process group" 's/kill "(TERM|KILL)", -\$pid/kill "$1", \$pid/g' c_probe_timeout
mutate "the timeout reason dropped" 's/elif \[ "\$rc" = 124 \]; then/elif false; then/' c_probe_timeout
mutate "the empty probe reason dropped" 's/\$\{why:-probe gave no output\}/\$why/' c_probe_empty
mutate "the docker presence dropped" 's/^elif ! command -v docker > \/dev\/null 2>&1; then\n[^\n]*\n//m' c_docker_absent
mutate "the MCP note dropped" 's/^echo "note mcp:[^\n]*\n//m' c_mcp

if [ "$fails" = 0 ]; then echo "all doctor checks passed"; else echo "$fails doctor check(s) FAILED"; exit 1; fi
