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
# One example per volume type. Fail only the first removal, so a retry
# succeeds and is visible in the trace.
volume_op() {
  local name=$2
  case "$fault:$1:$name" in
    retained:rm:plan-work-*|retained:rm:*-1-base-show|retained:rm:*-2-head-show)
      echo "retained $name" >> "$trace"; return 1 ;;
  esac
  if [ "$fault" = "$1" ] && [ ! -e "$trace.$name" ]; then
    case "$name" in
      *-2-plan|*-3-base-plan|*-4-diff-plan|*-5-mixed-plan|*-6-base-show|*-7-head-show)
        : > "$trace.$name"
        echo "failed $name" >> "$trace"
        return 1 ;;
    esac
  fi
  [ "$1" = chmod ] || echo "$1 $name" >> "$trace"
}
docker() {
  local ex="${!#}" arg phase= mounts= net= last= i
  case "$1 $2" in
    # In a Bash 5.2 EXIT trap, a bare return can report the pre-trap
    # status instead of the simulated Docker failure.
    # Every removal is forced: a volume that is gone is no failure to report or retry.
    "volume rm") [ "$3" = -f ] || { echo "unforced $ex" >> "$trace"; return 1; }; volume_op rm "$ex"; return "$?" ;;
    "volume create") volume_op create "$ex"; return "$?" ;;
    "rm -f")
      if [ -f "$trace.$3.pending" ]; then
        mv "$trace.$3.pending" "$trace.$3.taken"
        return 1
      fi
      [ ! -f "$trace.$3.taken" ] || rm "$trace.$3.taken"
      return 0 ;;
    "run --name") [ ! -f "$trace.$3.taken" ] || return 125 ;;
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
  if [ "$ex" = /saved ]; then
    mounts=${mounts# }
    volume_op chmod "${mounts%:/saved}"
    return "$?"
  fi
  case "$*" in *" --index "*) ;; *) return 0 ;; esac
  phase="$(printf '%s\n' "$*" | tr -d "'" | sed -n 's/.* --phase \([a-z-]*\) --index .*/\1/p')"
  i=${ex##*/}
  # A failed post-run removal reserves this name until the next removal.
  if [ "$i" = 1 ] && [ "$phase" = "$fault" ]; then : > "$trace.$3.pending"; fi
  printf '%s %s %s%s\n' "$i" "$phase" "$net" "$mounts" >> "$trace"
  if [ -n "$fault" ]; then
    case "$phase" in
      plan) echo "example: $ex"
        if [ "$i" = 3 ]; then printf 'plan: code-error\nbase: deferred\n'; else echo 'plan: planned'; fi ;;
      base-plan) echo 'base: planned' ;;
      diff-init) echo mixed ;;
      diff-plan|mixed-plan) echo planned ;;
      show|diff) ;; # same valid evidence as below
    esac
    case "$phase" in show|diff) ;; *) return 0 ;; esac
  fi
  case "$phase" in
    plan) printf 'example: %s\nplan: planned\nplan-diff: equal\n' "$ex"; [ "$i" != 6 ] || return 137 ;;
    show) echo 'addresses-json: {"addresses":[],"module_calls":{"m":"../../"}}'; [ -n "$fault" ] || [ "$i" != 7 ] || return 1 ;;
    diff-init) if [ "$i" = 1 ] || [ "$i" = 4 ]; then echo mixed; else echo unchanged; fi
      [ "$i" != 8 ] || return 1 ;;
    diff-plan|mixed-plan) echo planned; [ "$i-$phase" != 3-diff-plan ] && [ "$i-$phase" != 4-mixed-plan ] || return 137 ;;
    base-show|head-show) [ "$i-$phase" != 5-head-show ] || return 1 ;;
    diff) printf 'plan-diff: equal\nplan-diff-json: {"addresses":[],"module_calls":{}}\n' ;;
  esac
  return 0
}
case "$fault" in
  plan) set -- --jobs 1 examples/{1..2} ;;
  diff-plan|retained) set -- --jobs 2 examples/{1..2} ;;
  *) set -- --jobs 2 examples/{1..8} ;;
esac
source "$script" --clone "$dir/clone" --record "$rec" --credentials-env-file "$dir/session" \
  --base 0000000000000000000000000000000000000000 --diff-dir . "$@"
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
  fault="${2:-}" dir="$tmp" rec="$rec" trace="$trace" script="$tmp/$1.sh" bash -c 'source "$dir/docker.sh"' "$runner" > /dev/null 2> "$trace.err"
}
sed 's/job_poll=1$/job_poll=0.02/' "$runner" > "$tmp/good.sh"
probe good
verify || { cat "$tmp/log" "$rec/plan-pass.txt"; exit 1; }
echo 'PASS isolated plan, show and comparison mounts and writer status'

verify_volume_ops() {
  local id="$1" op="$2"
  [ "$(sed -n "s/^failed plan-saved-$id-//p" "$trace" | sort | paste -sd, -)" = \
    '2-plan,3-base-plan,4-diff-plan,5-mixed-plan,6-base-show,7-head-show' ] || return 1
  # No later writer or reader can use a failed volume, even while the
  # registration waits for the exit trap. Every failed removal gets retried.
  awk -v op="$op" '
    $1 == "failed" { failed[$2]=1; next }
    $1 == "rm" { removed[$2]=1; next }
    { for (v in failed) if (index($0, v ":")) exit 1 }
    END { if (op=="rm") for (v in failed) if (!removed[v]) exit 1 }
  ' "$trace" || return 1
}
verify_faults() {
  local id expected
  id="$(cat "$rec/run-id.txt")"
  case "$1" in
    plan) expected='1:output unrecognised,2:equal' ;;
    diff-plan) expected='1:not-run base-plan,2:equal' ;;
    retained)
      expected='1:equal,2:equal'
      [ "$(sort "$trace.err")" = "$(printf 'docker volume rm %s\n' \
        "plan-saved-$id-1-base-show" "plan-saved-$id-2-head-show" "plan-work-$id")" ] || return 1 ;;
    *)
      verify_volume_ops "$id" "$1" || return 1
      if [ "$1" = rm ]; then
        [ ! -s "$trace.err" ] || return 1
        expected='1:equal,2:equal,3:planned,4:equal,5:equal,6:equal,7:equal,8:equal'
      else
        expected='1:equal,2:output unrecognised,3:not available,4:not-run base-plan,5:not-run head-module-plan,6:not-run show,7:not-run show,8:equal'
      fi ;;
  esac
  [ "$(awk '/^host example / { n=$3 }
     /^plan: output unrecognised$|^base: |^plan-diff: / { sub(/^[^:]+: /,""); print n $0 }
  ' "$rec/plan-pass.txt" | paste -sd, -)" = "$expected" ]
}
for op in plan diff-plan retained create chmod rm; do
  cp "$tmp/good.sh" "$tmp/$op.sh"
  probe "$op" "$op"
  verify_faults "$op" || { cat "$trace" "$trace.err" "$rec/plan-pass.txt"; exit 1; }
  echo "PASS runner failure case $op"
done
mutate() {
  sed "$2" "$tmp/good.sh" > "$tmp/$1.sh"
  ! cmp -s "$tmp/good.sh" "$tmp/$1.sh" || exit 1
  bash -n "$tmp/$1.sh"
  probe "$1" "${3:-}"
  if [ -n "${3:-}" ]; then
    if verify_faults "$3"; then echo "FAIL mutation $1"; exit 1; fi
  elif verify; then echo "FAIL mutation $1"; exit 1; fi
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
mutate ignored-create '/docker volume create "$name"/s/ || return 1$//' create
mutate ignored-chmod 's|1777 /saved$|1777 /saved \|\| true|' chmod
mutate unforced 's/docker volume rm -f "$name"/docker volume rm "$name"/'
mutate lost-mark '/docker volume rm -f "$name"/s/ || return 0$/ || true/' rm
mutate reused-volume 's/"$saved-$n-head-show":/"$saved-7-head-show":/' rm
mutate missing-plan '/if ! new_saved "$next" plan/,/^      fi/s/output unrecognised/planned/' create
mutate missing-base '/if ! new_saved "$n" base-plan/s/not available/planned/' chmod
mutate missing-diff '/new_saved "$1" "$4"/s/not-run $failure/equal/' create
mutate missing-show '/new_saved "$1" "$3-show"/s/not-run show/equal/' chmod
for phase in plan diff-plan; do
  mutate "no-retry-$phase" '/^in_runner() {/,/^}/ { /docker rm -f .* || true$/d; }' "$phase"
done
mutate silent-cleanup '/^      printf .docker volume rm /s/.*/      true/' retained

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
  grep -qx 'rm -f plan-runner-planrunnerabc123-2 plan-proxy-plan-planrunnerabc123-2' "$tmp/cleanup" &&
    [ "$(sed -n '/^volume rm plan-work-/p' "$tmp/cleanup")" = 'volume rm plan-work-planrunnerabc123' ] &&
    [ "$(sed -n 's/^volume rm plan-saved-//p' "$tmp/cleanup" | sort | paste -sd, -)" = 'planrunnerabc123-1-head-show,planrunnerabc123-1-plan' ] &&
    [ ! -e "$run" ]
}
review="${runner%/plan-runner/*}/review-run.sh"
cleanup_probe "$review"
cp "${review%/*}/facts-resolve.sh" "$tmp/"
for rule in 's/ = "$rid" ] || continue/ != never ] || continue/' 's/\[\[ "$name" =~ .* \]\] \&\&/true \&\&/' \
  's/"plan-work-$rid"/"plan-work-$rid" "plan-saved-$rid"/'; do
  sed "$rule" "$review" > "$tmp/cleanup.sh"
  bash -n "$tmp/cleanup.sh"
  if cleanup_probe "$tmp/cleanup.sh"; then echo 'FAIL cleanup mutation'; exit 1; fi
done
echo 'PASS interrupted run cleanup and mutations'
