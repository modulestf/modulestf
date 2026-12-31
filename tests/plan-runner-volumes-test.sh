#!/usr/bin/env bash
# Run the host script with Docker stubbed. Check actual mount arguments and
# teardown order, including two slots, a mixed tree and a failed writer.
set -euo pipefail
cd "$(dirname "$0")/.."
runner=.agents/skills/terraform-module-pr-review/references/plan-runner/run-pass.sh
tmp="$(mktemp -d "${TMPDIR:-/tmp}/plan-volumes.XXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
mkdir "$tmp/clone" "$tmp/clone/.git"
echo AWS_SESSION_TOKEN=fixture-token > "$tmp/session"
cat > "$tmp/docker.sh" <<'STUB'
docker() {
  local ex="${!#}" arg phase= mounts= net= last= i
  case "$1 $2" in
    "volume create"|"volume rm") echo "$2 $3" >> "$trace"; return 0 ;;
    "network inspect")
      case "$4" in
        *EnableIPv6*) shift 4; printf 'false\n%.0s' "$@" ;;
        *) echo 192.0.2.1 ;;
      esac
      return 0 ;;
  esac
  case "$1" in logs) return 1 ;; run) ;; *) return 0 ;; esac
  case "$*" in *egress-probe*) echo 'end network check'; return 0 ;; esac
  for arg; do
    case "$last" in
      --network) net=$arg ;;
      -v) case "$arg" in plan-saved-*) mounts="$mounts $arg" ;; */creds.env:ro) mounts="$mounts credentials" ;; esac ;;
    esac
    last=$arg
  done
  case "$*" in *" --index "*) ;; *) return 0 ;; esac
  phase="$(printf '%s\n' "$*" | tr -d "'" | sed -n 's/.* --phase \([a-z-]*\) --index .*/\1/p')"
  i=${ex##*/}
  printf '%s %s %s%s\n' "$i" "$phase" "$net" "$mounts" >> "$trace"
  case "$phase" in
    plan) printf 'example: %s\nplan: planned\nplan-diff: equal\n' "$ex"; [ "$i" != 6 ] || return 137 ;;
    show) echo 'addresses-json: {"addresses":[],"module_calls":{"m":"../../"}}'; [ "$i" != 7 ] || return 1 ;;
    diff-init) if [ "$i" = 1 ] || [ "$i" = 4 ]; then echo mixed; else echo unchanged; fi
      [ "$i" != 8 ] || return 1 ;;
    diff-plan|mixed-plan) echo planned; [ "$i-$phase" != 3-diff-plan ] && [ "$i-$phase" != 4-mixed-plan ] || return 137 ;;
    base-show|head-show) [ "$i-$phase" != 5-head-show ] || return 1 ;;
    diff) printf 'plan-diff: equal\nplan-diff-json: {"addresses":[],"module_calls":{}}\n' ;;
  esac
  return 0
}
source "$script" --clone "$dir/clone" --record "$rec" --credentials-env-file "$dir/session" \
  --jobs 2 --base 0000000000000000000000000000000000000000 --diff-dir . examples/{1..8}
STUB

# Match the run's exact names and reject an extra mount, even a read-only one.
verify() {
  local id run log="$tmp/log"
  id="$(cat "$rec/run-id.txt")"; run="/work/pr-review.${id: -6}/plan"
  sed "s|plan-saved-$id-||g; s|$run/||g; s|plan-int-${id}[-2]*|proxy|g" "$trace" > "$log"
  awk '
    $1 == "create" { if (seen[$2]++) exit 1; live[$2]=1; next }
    $1 == "rm" { if (!live[$2]) exit 1; delete live[$2]; next }
    $2 == "plan" { if ($0 != $1 " plan proxy credentials " $1 "-plan:saved" &&
                       $0 != $1 " plan proxy " $1 "-plan:saved credentials") exit 1; plans++; next }
    $2 == "show" { if ($0 != $1 " show none " $1 "-plan:saved:ro") exit 1; shows++; next }
    $2 == "diff-init" { if (NF != 3) exit 1; next }
    $2 == "diff-plan" || $2 == "mixed-plan" {
      if ($0 != $1 " " $2 " proxy " $1 "-" $2 ":saved credentials") exit 1
      if ($1 == 2 && (live["1-base-show"] || live["1-head-show"])) exit 1
      next
    }
    $2 == "base-show" || $2 == "head-show" {
      raw=($2=="base-show" ? "diff-plan" : ($1==1 ? "mixed-plan" : "plan"))
      if ($0 != $1 " " $2 " none " $1 "-" raw ":saved:ro " $1 "-" $2 ":out") exit 1
      next
    }
    $2 == "diff" {
      if ($0 != $1 " diff none " $1 "-base-show:saved:ro " $1 "-head-show:out:ro") exit 1
      if (live[$1 "-diff-plan"] || live[$1 "-mixed-plan"] || live[$1 "-plan"]) exit 1
      compared=compared $1; next
    }
    { exit 1 }
    END { for (v in live) if (live[v]) exit 1; if (plans!=8 || shows!=7 || compared!="12") exit 1 }
  ' "$log" || return 1
  [ "$(sed -n 's/^plan-diff: //p' "$rec/plan-pass.txt" | paste -sd, -)" = \
    'equal,equal,not-run base-plan,not-run head-module-plan,not-run show,not-run head-module-plan' ] || return 1
  [ -f "$rec/plan-diff-1.json" ] && [ -f "$rec/plan-diff-2.json" ] && [ ! -e "$rec/addresses-6.json" ] && [ ! -e "$rec/addresses-7.json" ]
}
probe() {
  rec="$tmp/$1"; trace="$tmp/$1.trace"
  dir="$tmp" rec="$rec" trace="$trace" script="$tmp/$1.sh" bash -c 'source "$dir/docker.sh"' "$runner" > /dev/null
}
sed 's/job_poll=1$/job_poll=0.02/' "$runner" > "$tmp/good.sh"
probe good
verify || { cat "$tmp/log" "$rec/plan-pass.txt"; exit 1; }
echo 'PASS isolated plan, show and comparison mounts and writer status'
mutate() {
  sed "$2" "$tmp/good.sh" > "$tmp/$1.sh"
  ! cmp -s "$tmp/good.sh" "$tmp/$1.sh" || exit 1
  bash -n "$tmp/$1.sh"
  probe "$1"
  if verify; then echo "FAIL mutation $1"; exit 1; fi
  echo "PASS mutation $1"
}
mutate shared 's/"$saved-$3-$2":/"$saved":/'
mutate writable-plan 's/"$saved-$1-$4":"$RUN\/plan\/saved":ro/"$saved-$1-$4":"$RUN\/plan\/saved"/'
mutate writable-show 's/"$saved-$n-base-show":"$RUN\/plan\/saved":ro/"$saved-$n-base-show":"$RUN\/plan\/saved"/'
mutate self 's/"$saved-$n-base-show":/"$saved-$n-head-show":/'
mutate late 's/^  for phase in plan .*$/  :/'
mutate failed-plan 's/if \[ "$runner_status" -ne 0 \] || \[ -s "$stalled" \]/if [ -s "$stalled" ]/'
mutate failed-show 's/^  if \[ "$runner_status" -ne 0 \]; then line=.*/  :/'
mutate failed-head 's/if \[ "$runner_status" -eq 0 \]; then untrusted/if true; then untrusted/'
mutate failed-addresses '/^  \[ "$runner_status" -eq 0 \] || { drop_saved/d'
mutate failed-init '/^    \[ "$runner_status" -eq 0 \] || : > "$TMPRUN\/decision/d'

# A killed host leaves the private registration files for review-run.sh cleanup.
# Only this run's slots and registered plan and show names may be removed.
cleanup_probe() {
  local root run
  root="$(cd "$tmp" && pwd -P)"
  run="$root/pr-review.abc123"
  mkdir -p "$run/state" "$run/plan-record" "$run/plan-runner.abc123" "$run/plan-runner.other1"
  : > "$run/state/args.json"
  echo planrunnerabc123 > "$run/plan-record/run-id.txt"
  touch "$run"/plan-runner.abc123/volume.plan-saved-planrunnerabc123-1-{plan,head-show,other} \
    "$run/plan-runner.abc123/volume.plan-saved-other-1-plan" "$run/plan-runner.other1/volume.plan-saved-planrunnerabc123-2-plan"
  printf '#!/bin/sh\necho "$*" >> "$trace"\n' > "$tmp/docker"
  chmod +x "$tmp/docker"
  : > "$tmp/cleanup"
  PATH="$tmp:$PATH" trace="$tmp/cleanup" bash "$1" cleanup "$run" > /dev/null || exit 1
  rg -qx 'rm -f plan-runner-planrunnerabc123-2 plan-proxy-plan-planrunnerabc123-2' "$tmp/cleanup" &&
    [ "$(sed -n 's/^volume rm plan-saved-//p' "$tmp/cleanup" | sort | paste -sd, -)" = 'planrunnerabc123-1-head-show,planrunnerabc123-1-plan' ] &&
    [ ! -e "$run" ]
}
review="${runner%/plan-runner/*}/review-run.sh"
cleanup_probe "$review"
cp "${review%/*}/facts-resolve.sh" "$tmp/"
for rule in 's/ = "$rid" ] || continue/ != never ] || continue/' 's/\[\[ "$name" =~ .* \]\] \&\&/true \&\&/'; do
  sed "$rule" "$review" > "$tmp/cleanup.sh"
  bash -n "$tmp/cleanup.sh"
  if cleanup_probe "$tmp/cleanup.sh"; then echo 'FAIL cleanup mutation'; exit 1; fi
done
echo 'PASS interrupted run cleanup and mutations'
