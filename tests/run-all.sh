#!/bin/bash
# Runs the suites tests/*.sh in parallel, each in its own TMPDIR, and prints one line per job with
# its exit status and seconds. pr-fix-test.sh runs as PR_FIX_SHARDS jobs, one per mutation shard
# (PR_FIX_TEST_SHARD=i/N). Logs stay in the output directory. Exits 1 when any job fails.
# Usage: bash tests/run-all.sh [-j JOBS] [-o DIR] [SUITE.sh ...]
#        bash tests/run-all.sh --list    the jobs as a JSON array, the CI matrix
# JOBS defaults to the CPU count; DIR to a new directory under TMPDIR. Works under bash 3.2.
set -uo pipefail
SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")" || exit 2
CWD="$(pwd -P)"
cd "$(dirname "$SELF")/.." || exit 2
PR_FIX_SHARDS=4 # the CI matrix takes the same number from --list

RENDER_SHARDS=3

jobs_of() { # the job lines, "suite shard", for the named suites or every tests/*.sh
  local s i count
  if [ "$#" = 0 ]; then set -- tests/*.sh; fi
  for s in "$@"; do
    s="${s##*/}"
    [ "$s" = run-all.sh ] && continue
    [ -f "tests/$s" ] || { echo "run-all: no suite tests/$s" >&2; return 1; }
    case "$s" in
      pr-fix-test.sh) count="$PR_FIX_SHARDS" ;;
      render-comment-test.sh) count="$RENDER_SHARDS" ;;
      *) echo "$s -"; continue ;;
    esac
    for ((i = 0; i < count; i++)); do echo "$s $i/$count"; done
  done
}

if [ "${1-}" = --one ]; then # one job: suite, shard ("-" for none), output directory
  s="$2"; shard="${3#-}"; out="$4"; tag="${s%.sh}${shard:+-${shard%/*}}"
  export RENDER_TEST_SHARD="$shard"
  d="$(mktemp -d "$out/$tag.tmp.XXXXXX")" || exit 2
  t0="$(date +%s)"
  PR_FIX_TEST_SHARD="$shard" TMPDIR="$d" bash "tests/$s" > "$out/$tag.log" 2>&1; rc=$?
  chmod -R u+w "$d" 2> /dev/null; rm -rf "$d"
  printf '%-34s exit %3d %6ss\n' "$tag" "$rc" "$(($(date +%s) - t0))" | tee "$out/$tag.rc"
  exit 0
fi

if [ "${1-}" = --list ]; then
  jobs_of | jq -Rnc '[inputs | split(" ") | {suite: .[0], shard: (if .[1] == "-" then "" else .[1] end)}]'
  exit
fi

J="$(getconf _NPROCESSORS_ONLN 2> /dev/null || echo 4)"; OUT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -j) J="${2-}"; shift 2 || exit 2 ;;
    -o) OUT="${2-}"; shift 2 || exit 2 ;;
    -*) echo "run-all: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
case "$J" in '' | *[!0-9]* | 0) echo "run-all: -j needs a positive number" >&2; exit 2 ;; esac
if [ -z "$OUT" ]; then OUT="$(mktemp -d "${TMPDIR:-/tmp}/run-all.XXXXXX")" || exit 2; fi
case "$OUT" in /*) ;; *) OUT="$CWD/$OUT" ;; esac
mkdir -p "$OUT" && OUT="$(cd "$OUT" && pwd -P)" || exit 2
rm -f "$OUT"/*.rc # a reused directory's old results never count
list="$(jobs_of "$@")" || exit 2
echo "run-all: $(printf '%s\n' "$list" | wc -l | tr -d ' ') jobs, $J at a time, logs in $OUT"
t0="$(date +%s)"
# pr-fix-test first: its shards are the longest jobs.
{ printf '%s\n' "$list" | grep '^pr-fix-test\.sh '; printf '%s\n' "$list" | grep -v '^pr-fix-test\.sh '; } |
  while read -r s shard; do printf '%s\0%s\0%s\0' "$s" "$shard" "$OUT"; done |
  xargs -0 -n 3 -P "$J" bash "$SELF" --one
bad=0; n=0
while read -r s shard; do # each started job's own result; a missing one fails
  shard="${shard#-}"; tag="${s%.sh}${shard:+-${shard%/*}}"; n=$((n + 1))
  if [ ! -f "$OUT/$tag.rc" ]; then echo "run-all: $tag did not report"; bad=$((bad + 1))
  elif ! grep -q ' exit   0 ' "$OUT/$tag.rc"; then
    bad=$((bad + 1)); echo "run-all: $tag failed, from $OUT/$tag.log:"
    { grep '^FAIL' "$OUT/$tag.log" || tail -n 20 "$OUT/$tag.log"; } | head -n 20 | sed 's/^/  /'
  fi
done <<< "$list"
echo "run-all: $((n - bad)) of $n jobs passed in $(($(date +%s) - t0))s; logs in $OUT"
[ "$bad" = 0 ]
