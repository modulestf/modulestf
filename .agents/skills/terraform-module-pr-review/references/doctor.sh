#!/bin/bash
# doctor.sh: checks that this machine has what a pull request review needs, and prints the exact
# step that fixes each gap. It changes nothing unless a flag asks for it, and the only such flag
# is --install-mtf-facts. Rules and the list of checks: doctor.md.
#
#   bash doctor.sh [--plan --profile <name> --role-arn <arn>] [--install-mtf-facts <dir>]
#   bash review-run.sh doctor ...   the same, through the run script
#
# One line per check: "ok", "FAIL" for a check a review needs, "note" for an optional one, each
# FAIL and note followed by a "  fix:" line. Exit 0 when no check failed, 1 when one did, 2 a
# usage error.
set -uo pipefail
export LC_ALL=C
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
die() { echo "doctor: $1" >&2; exit 2; }

plan=false profile="" role="" install="" given="" # given: the flags passed, as a check of a flag passed empty
while [ "$#" -gt 0 ]; do
  case "$1" in
    --plan) plan=true; shift ;;
    --profile) profile="${2-}"; given="$given profile"; shift 2 || die "--profile needs a name" ;;
    --role-arn) role="${2-}"; given="$given role"; shift 2 || die "--role-arn needs an ARN" ;;
    --install-mtf-facts) install="${2-}"; shift 2 && [ -n "$install" ] || die "--install-mtf-facts needs a directory" ;;
    *) die "usage: doctor.sh [--plan --profile <name> --role-arn <arn>] [--install-mtf-facts <dir>]" ;;
  esac
done
if [ "$plan" = true ]; then
  # The profile and role ARN patterns of plan-session.sh, the stricter ones; the length caps of review-run.sh prepare.
  [[ "$profile" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]{0,63}$ ]] || die "--plan needs --profile with a profile name"
  [[ "$role" =~ ^arn:aws(-[a-z]+)*:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$ ]] && [ "${#role}" -le 600 ] &&
    rname="${role#*:role/}" && [ "${#rname}" -le 512 ] || die "--plan needs --role-arn with a role ARN"
else
  [ -z "$given" ] || die "--profile and --role-arn go with --plan"
fi
if [ -n "$install" ]; then
  case "$install" in /*) ;; *) die "--install-mtf-facts needs an absolute directory" ;; esac
  case "$install" in *:*) die "--install-mtf-facts takes no colon" ;; esac
  ! [[ "$install" =~ [[:cntrl:]] ]] || die "--install-mtf-facts takes no control character"
  while [ "${install%/}" != "$install" ]; do install="${install%/}"; done
  [ -n "$install" ] || die "--install-mtf-facts needs a directory other than /"
  case "$install/" in *//* | */./* | */../*) die "--install-mtf-facts takes no empty, . or .. segment" ;; esac
fi
want="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$HERE/mtf-facts-pin.json" 2> /dev/null | head -n 1)" # read with no jq
[[ "$want" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no release version in mtf-facts-pin.json"
tmp_root="$(CDPATH= cd -- "${TMPDIR:-/tmp}" 2> /dev/null && pwd -P)" && [ -n "$tmp_root" ] && [ "$tmp_root" != / ] &&
  [ -w "$tmp_root" ] || die "TMPDIR is not a writable directory"
d="" # the probe's run directory while it exists
cleanup() { [ -z "$d" ] || { chmod -R u+w "$d" 2> /dev/null; rm -rf -- "$d"; }; d=""; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fails=0
ok() { echo "ok   $1: $2"; }
bad() { echo "FAIL $1: $2"; echo "  fix: $3"; fails=$((fails + 1)); }
note() { echo "note $1: $2"; echo "  fix: $3"; }
# seconds, command...: the command in its own process group, the whole group ended at the time
# limit, which then exits 124. timeout or gtimeout when it is GNU coreutils, else perl: another
# timeout, such as BSD's or BusyBox's, may not end the group or take -k.
lim_tool=""
for t in timeout gtimeout; do
  command -v "$t" > /dev/null 2>&1 && "$t" --version 2> /dev/null < /dev/null | grep -q 'GNU coreutils' && { lim_tool="$t"; break; }
done
limit() {
  local s="$1" t0="$SECONDS" rc; shift
  if [ -n "$lim_tool" ]; then
    "$lim_tool" -k 2 "$s" "$@"; rc=$?
    # 137 once the limit has passed: the command ignored TERM and timeout ended it with KILL.
    if [ "$rc" = 137 ] && [ $((SECONDS - t0)) -ge "$s" ]; then rc=124; fi
    return "$rc"
  else
    perl -e 'use POSIX qw(setpgid); my $s = shift; my $pid = fork; defined $pid or exit 125;
      if (!$pid) { setpgid(0, 0); exec @ARGV or POSIX::_exit(127) }
      setpgid($pid, $pid);
      $SIG{ALRM} = sub { kill "KILL", -$pid; waitpid($pid, 0); exit 124 };
      # INT and TERM reach this parent, not the group it made: it ends that group before itself.
      $SIG{INT} = sub { kill "KILL", -$pid; waitpid($pid, 0); exit 130 };
      $SIG{TERM} = sub { kill "KILL", -$pid; waitpid($pid, 0); exit 143 };
      alarm $s; waitpid($pid, 0); alarm 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$s" "$@"
  fi
}
lim_needs=perl # what limit needs on this machine
[ -z "$lim_tool" ] || lim_needs=""
needs() { # check, tool...: 0 when each tool is installed, else the check's fixed FAIL line
  local c="$1" t; shift
  for t in "$@"; do
    command -v "$t" > /dev/null 2>&1 || { bad "$c" "not checked, needs $t" "$(pkg "$t" "$t" "$t")"; return 1; }
  done
}
ver_ge() { # version, minimum: exit 0 when the first numeric version is at least the second
  awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, ".")
    for (i = 1; i <= 3; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 } exit 0 }'
}
ver_of() { grep -Eo '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1; } # the first version in the input
OS="$(uname -s)"
pkg() { # tool, Homebrew name, apt name: how to install it on this machine
  if [ "$OS" = Darwin ] && command -v brew > /dev/null 2>&1; then echo "brew install $2"
  elif [ "$OS" = Darwin ]; then echo "install Homebrew from https://brew.sh, then brew install $2"
  elif command -v apt-get > /dev/null 2>&1; then echo "sudo apt-get install -y $3"
  else echo "install $1 with the system's package manager"; fi
}

# bash on PATH, the one review-run.sh and each pass run under: they keep to 3.2, the version macOS ships.
v="$(bash -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"' 2> /dev/null | ver_of)" || v=""
if [ -n "$v" ] && ver_ge "$v" 3.2; then ok bash "$v"; else bad bash "${v:-not installed}, the scripts need 3.2 or later" "$(pkg bash bash bash)"; fi

# git, jq, perl and curl: every step reads with them.
if v="$(git --version 2> /dev/null | ver_of)" && [ -n "$v" ]; then ok git "$v"; else bad git "not installed" "$(pkg git git git)"; fi
if ! command -v jq > /dev/null 2>&1; then bad jq "not installed" "$(pkg jq jq jq)"
elif ! v="$(jq --version 2> /dev/null | ver_of)" || [ -z "$v" ]; then bad jq "jq --version failed" "$(pkg jq jq jq)"
elif ver_ge "$v" 1.6; then ok jq "$v"
else bad jq "$v, the scripts need 1.6 or later" "$(pkg jq jq jq)"; fi
if v="$(perl -e 'print $^V' 2> /dev/null)" && [ -n "$v" ]; then ok perl "$v"; else bad perl "not installed" "$(pkg perl perl perl)"; fi
if v="$(curl --version 2> /dev/null | ver_of)" && [ -n "$v" ]; then ok curl "$v"; else bad curl "not installed" "$(pkg curl curl curl)"; fi

# terraform: the default pass runs init and validate in each example.
tf_fix="install terraform from https://developer.hashicorp.com/terraform/install"
[ "$OS" != Darwin ] || tf_fix="$(pkg terraform hashicorp/tap/terraform terraform | sed 's/brew install/brew tap hashicorp\/tap \&\& brew install/')"
pin="$(sed -n 's/^ARG TERRAFORM_VERSION=//p' "$HERE/plan-runner/Dockerfile.runner" 2> /dev/null)"
if ! needs terraform $lim_needs jq; then :
elif ! command -v terraform > /dev/null 2>&1; then bad terraform "not installed" "$tf_fix"
elif v="$(limit 30 env CHECKPOINT_DISABLE=1 terraform version -json 2> /dev/null < /dev/null |
  jq -r '.terraform_version | strings' 2> /dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9.+-]*$' | head -n 1)" &&
  [ -n "$v" ]; then
  ok terraform "$v${pin:+ (the plan runner pins $pin)}"
else bad terraform "terraform version -json gave no version" "$tf_fix"; fi

# gh: logged in as a person; a bot or a CI environment turns posting off for every run.
gh_fix="$(pkg gh gh gh), then gh auth login"
if ! needs gh $lim_needs; then :
elif ! command -v gh > /dev/null 2>&1; then bad gh "not installed" "$gh_fix"
elif ! limit 30 gh auth status --hostname github.com > /dev/null 2>&1; then bad gh "not logged in" "gh auth login"
else
  id="$(limit 30 gh api --hostname github.com user --jq '.login + " " + .type' 2> /dev/null)" || id=""
  login="" type="" rest=""
  case "$id" in *$'\n'*) id="" ;; esac # one line, or no answer: read takes only the first
  read -r login type rest <<< "$id"
  if ! [[ "$login" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}(\[bot\])?$ ]] || ! [[ "$type" =~ ^[A-Za-z]{1,32}$ ]] || [ -n "$rest" ]; then
    bad gh "gh api user gave no valid answer" "gh auth status --hostname github.com, then gh auth login if the token is no longer valid"
  elif [ "$type" != User ] || [[ "$login" == *"[bot]" ]]; then
    note gh "logged in, but not as a person ($login, $type); reviews render and are never posted" "gh auth login as yourself"
  else ok gh "logged in as $login"; fi
fi
# The test of review-run.sh prepare: a value that is set and not empty.
if [ -z "${CI-}${GITHUB_ACTIONS-}${GITHUB_RUN_ID-}" ]; then ok ci "CI, GITHUB_ACTIONS and GITHUB_RUN_ID empty or unset"
else note ci "CI, GITHUB_ACTIONS or GITHUB_RUN_ID is set; reviews render and are never posted" "unset CI GITHUB_ACTIONS GITHUB_RUN_ID"; fi

# mtf-facts at the pinned release. --install-mtf-facts installs it with the checked installer first.
inst_fix="mkdir -p ~/.local/bin && bash $HERE/mtf-facts-install.sh ~/.local/bin, with ~/.local/bin on PATH"
if [ -n "$install" ]; then
  iout="$(bash "$HERE/mtf-facts-install.sh" "$install" 2>&1)"; irc=$?
  [ -z "$iout" ] || printf '%s\n' "$iout" | sed 's/^/     /'
  if [ "$irc" != 0 ]; then
    bad install "mtf-facts-install.sh ended with status $irc" "check the directory and the network, then run the doctor again with --install-mtf-facts"
  else
    ok install "mtf-facts $want in $install"
    case ":$PATH:" in *":$install:"*) ;; *) note path "$install is not on PATH" "add $install to PATH in your shell profile"; PATH="$install:$PATH" ;; esac
  fi
fi
if needs mtf-facts perl jq; then
  # shellcheck source=facts-resolve.sh
  . "$HERE/facts-resolve.sh"
  facts_resolve
  if [ -z "$FACTS_BIN" ]; then bad mtf-facts "not installed, the pin is $want" "$inst_fix"
  elif [ "$FACTS_STATE" != ok ] || [ -z "$FACTS_VERSION" ] || [ "$(facts_line)" != "mtf-facts: $FACTS_VERSION" ]; then
    bad mtf-facts "$(facts_line | sed 's/^mtf-facts: //'), the pin is $want" "$inst_fix" # not every feature reported
  elif [ "$FACTS_VERSION" = "$want" ]; then ok mtf-facts "$want"
  else note mtf-facts "$FACTS_VERSION, every feature this skill reads, but not the pin $want" "$inst_fix"; fi
fi

# The sandbox the ladder pass proves before any fixture runs: sandbox-exec on macOS, bwrap on Linux.
case "$OS" in
  Darwin) sbx=sandbox-exec sbx_fix="restore /usr/bin/sandbox-exec, which macOS ships" ;;
  Linux) sbx=bwrap sbx_fix="$(pkg bwrap bubblewrap bubblewrap), with unprivileged user namespaces enabled" ;;
  *) sbx="" sbx_fix="" ;;
esac
if [ -z "$sbx" ]; then bad sandbox "no sandbox for $OS" "review on macOS or Linux"
elif ! needs sandbox perl; then :
elif ! command -v "$sbx" > /dev/null 2>&1; then bad sandbox "$sbx not installed" "$sbx_fix"
elif ! command -v terraform > /dev/null 2>&1; then bad sandbox "$sbx installed, not proven without terraform" "$tf_fix"
else
  # A run directory of the shape the ladder pass takes, removed after the probe.
  d="$(mktemp -d "$tmp_root/pr-review.XXXXXX")" || die "no temporary directory"
  # The output goes to a file: the runner's anchor process, in a group of its own the limit does
  # not end, may keep it open, and a pipe it held would keep the doctor waiting. The file is
  # opened inside the limit, so the shell's own note of a killed job stays out of it. 240
  # seconds hold the probe's sandboxed steps of 60 seconds each.
  limit 240 bash -c 'exec bash "$1" probe "$2" > "$2/probe.out" 2>&1 < /dev/null' bash "$HERE/ladder-pass.sh" "$d" > /dev/null 2>&1 < /dev/null; rc=$?
  proven="$(grep '^sandbox proven' "$d/probe.out" 2> /dev/null | head -n 1 | cut -c1-200)"
  why="$(grep -v '^canary' "$d/probe.out" 2> /dev/null | grep . | tail -n 1 | cut -c1-200)"
  if [ "$rc" = 0 ] && [ -n "$proven" ]; then ok sandbox "$proven"
  elif [ "$rc" = 124 ]; then bad sandbox "probe timed out" "$sbx_fix"
  elif [ -n "$proven" ]; then bad sandbox "probe ended with status $rc" "$sbx_fix"
  else bad sandbox "${why:-probe gave no output}" "$sbx_fix"; fi
  cleanup
fi

# docker: the isolated runner of the plan pass and the test pass. Optional: without it the plan
# pass runs in laptop mode and the test pass does not run.
docker_why="the plan pass runs in laptop mode and the test pass does not run"
if ! needs docker $lim_needs; then :
elif ! command -v docker > /dev/null 2>&1; then
  note docker "not installed; $docker_why" "install Docker from https://docs.docker.com/get-docker/ and start it"
elif ! limit 30 docker info > /dev/null 2>&1; then
  note docker "docker info gave no answer; $docker_why" "start Docker"
else ok docker "runner mode available"; fi

# The plan pass, only when asked: AWS CLI version 2 and one session on the review role.
if [ "$plan" = true ]; then
  aws_fix="install AWS CLI version 2 from https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
  av="$(aws --version 2>&1 | head -n 1)" || av=""
  if ! [[ "$av" =~ ^aws-cli/2\.[0-9]+ ]]; then bad aws "AWS CLI version 2 not installed" "$aws_fix"
  else ok aws "${av%% *}"; fi
  if ! [[ "$av" =~ ^aws-cli/2\.[0-9]+ ]]; then bad plan "not checked, needs AWS CLI version 2" "$aws_fix"
  elif ! needs plan perl jq; then :
  elif err="$(bash "$HERE/plan-session.sh" "$profile" "$role" modulestf-doctor 2>&1 > /dev/null)"; then
    ok plan "a session on $role issued with profile $profile"
  else
    why="$(printf '%s\n' "$err" | sed 's/^plan-session: //' | grep . | head -n 1 | cut -c1-200)"
    bad plan "${why:-session failed}" \
      "aws sso login --profile $profile, or let the profile assume $role (plan-pass.md, Credentials)"
  fi
fi

echo "note mcp: the Terraform MCP server is an agent setting this script cannot see"
echo "  fix: add it under the name terraform (README, Quick start)"
if [ "$fails" = 0 ]; then echo "doctor: ready"; exit 0; fi
echo "doctor: $fails check(s) failed"; exit 1
