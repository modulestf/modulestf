#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for the pull request review skill's references/review-run.sh, the run script on
# top of host-pass.sh and the pass scripts. No network: gh, terraform and mtf-facts are stubbed,
# the clone comes from a local bare repository through a test-only git url rewrite, and the
# depth, schema, ladder and behaviour scripts are stubbed in a copy of the skill (each has its
# own test). It checks:
#   - acceptance: from the synthetic fixture in tests/review-run-fixture (archived inputs of a
#     real run with every name replaced), handover reproduces the hand-assembled task and
#     record, and render reproduces the current renderer's comment byte for byte;
#   - prepare, verify, plan, ladder, handover and render end to end on a light change, with a
#     title holding $(touch x), a branch name holding a newline and files named a;b and $(touch x);
#   - each subcommand prints at most 30 lines, index.json holds no host prose;
#   - the baseline defects: the Write short line, mergeability not-applicable on a merged
#     pull request, the posting login's own review left out of a render-only run, several
#     module roots resolved by the prefix rule or refused with a fixed reason;
#   - the closing issues' text: kind=issue items by origin, the 8000 byte cut and its entry, one issue
#     named twice read once, and a cross-repository reference, a third issue or a failed read adding nothing;
#   - a failed validate at light escalates, a schema escalation at focused escalates;
#   - a large change: a files list over 1 MiB is reviewed, the files over the review budget named
#     in skipped.json, the index, the task and section 5, never an approval, the untrusted block
#     untouched by the cut, a change under 1 MiB reviewed whole, with negative self-checks;
#   - the wrapper evidence: ladder runs behaviour-pass.sh wrappers before eval and passes its file,
#     and handover states its grammar lines before the block, with a negative self-check;
#   - a locked pull request: prepare's lock line, the lock in host.json and index.json, and a body
#     byte for byte the unlocked one, with a negative self-check on the lock line;
#   - the README evidence: handover runs readme-regions.sh outside a triage run and states its
#     grammar lines before the block, with a negative self-check;
#   - fix-plan.md, the preview render writes from plan.json alone: byte for byte on the fixture,
#     a triage render with no record line, none without a plan, hostile text kept in fences and
#     code spans, with a negative self-check;
#   - the owner decisions: prepare takes the file only from --owner-decisions, refuses one for
#     another pull request, head or user by name while the run goes on, the reviewer's task is the
#     same with and without it, and the owner's words reach the comment only under
#     render --owner-wording, with negative self-checks;
#   - the pr-review SKILL.md workflow move: the sentence multiset of SKILL.md and
#     references/workflow.md and references/inputs.md is the pinned one, navigation excluded,
#     and SKILL.md and the run guide stay within their size targets.
# Run: tests/review-run-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$SRC/tests/helpers/mutations.sh" || { echo "FAIL cannot load the mutation helper"; exit 1; }
SKILL="$SRC/.agents/skills/terraform-module-pr-review"
FX="$SRC/tests/review-run-fixture"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/review-run-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'chmod -R u+w "$TMP" 2> /dev/null; rm -rf "$TMP"' EXIT
fails=0
check() { # name, status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
q() { jq -e "$2" "$1" > /dev/null 2>&1; echo $?; }
lines_ok() { [ "$(wc -l < "$1" | tr -d ' ')" -le 30 ]; echo $?; }

# A copy of the skill with the scripts other parts own, or that need the network, stubbed.
SK="$TMP/skill/references"
mkdir -p "$TMP/skill"
cp -R "$SKILL/references" "$SK"
cp -R "$SRC/.agents/skills/terraform-module-reviewer" "$TMP/terraform-module-reviewer" # the bundle's sections
cat > "$SK/schema-pass.sh" <<'EOF'
#!/bin/bash
echo "schema $SCHEMA_DEPTH $*" >> "${STUB_LOG:?}"
echo "schema-env $SCHEMA_HEAD $SCHEMA_MERGE_BASE $(tr "\n" " " <<< "$SCHEMA_INPUTS")" >> "$STUB_LOG"
echo "schema-root $SCHEMA_ROOT" >> "$STUB_LOG"
echo "schema-cache ${SCHEMA_CACHE-unset}" >> "$STUB_LOG"
src="schema pass: source modulestf/terraform-schema-mirror hashicorp_aws-v6.1.0 $(printf 'ab%.0s' $(seq 32))"
case "${SCHEMA_STUB:-overflow}" in
  ok) mkdir -p "$1"; echo "$src"; [ -z "${3-}" ] || { mkdir -p "$3"; echo '{}' | gzip -n > "$3/schema-handoff.json.gz"
      echo "schema pass: handoff written, 1 directories, 1 provider schemas"; }
    echo "schema pass: focused, mirror stub, 1 sheets, 10 bytes"; exit 0 ;;
  deeppartial) mkdir -p "$1"; echo '{"format": 1, "reasons": ["page"], "missing": []}' > "$1/missing.json"; echo "$src"
    echo "schema pass: deep partial page, 1 sheets, 10 bytes, 1 types without a sheet"
    echo "schema pass reason: http_error 5"; echo "schema pass reason: not_in_mirror 2"; exit 0 ;;
  lag) mkdir -p "$1"; echo "$src"; echo "schema pass: latest_not_mirrored hashicorp/aws 6.74.0"
    echo "schema pass: latest_not_mirrored x/y 1.0.0 \$(touch x)"; echo "schema pass: focused, mirror stub, 1 sheets, 10 bytes"; exit 0 ;;
  badsource) mkdir -p "$1"; echo "$src"; echo "schema pass: source modulestf/m x \$(touch x)"; echo "schema pass: focused"; exit 0 ;;
  floorsmany) mkdir -p "$1"; jq -n '{format: 1, directories: ([range(0; 257) | {key: "modules/m\(.)", value: {"hashicorp/aws": {minimum: "6.44.0", old_floor: "6.42.0"}}}] | from_entries)}' > "$1/versions.json"
    echo "$src"; echo "schema pass: deep, mirror stub, 0 sheets, 0 bytes"; exit 0 ;;
  floors) mkdir -p "$1/hashicorp/aws/6.42.0" "$1/hashicorp/aws/6.44.0" "$1/hashicorp/random/3.6.0" "$1/hashicorp/null/3.1.0" "$1/hashicorp/null/3.2.0" "$1/hashicorp/random/3.5.0"
    for v in aws/6.42.0 aws/6.44.0 random/3.6.0 random/3.5.0 null/3.1.0 null/3.2.0; do echo '{}' > "$1/hashicorp/$v/index.json"; done
    echo '{"format": 1, "directories": {".": {"hashicorp/aws": {"latest": "6.70.0", "minimum": "6.44.0", "old_floor": "6.42.0"},
      "hashicorp/random": {"latest": "3.7.0", "minimum": "3.6.0", "old_floor": "3.1.0"}, "hashicorp/time": {"latest": "0.13.0", "minimum": "0.9.0"},
      "!aws": {"unresolved": "registry_host"}}, "modules/x": {"hashicorp/null": {"latest": "3.2.4", "minimum": "3.2.0", "old_floor": "3.1.0"}},
      "modules/y": {"hashicorp/aws": {"latest": "6.70.0", "minimum": "6.44.0", "old_floor_unresolved": "constraint_unparsable"},
        "hashicorp/random": {"latest": "3.7.0", "minimum": "3.6.0", "old_floor": "3.5.0"}, "hashicorp/tls": {"unresolved": "network"},
        "hashicorp/time": {"latest": "0.13.0", "old_floor": "0.9.0"}},
      "modules/w": {"hashicorp/aws": {"latest": "6.70.0", "minimum": "6.44.0", "old_floor": "6.42.0"},
        "hashicorp/time": {"latest": "0.13.0", "minimum": "0.9.0", "old_floor_none": "no_entry"}},
      "modules/z": {"hashicorp/aws": {"latest": "6.70.0", "minimum": "6.44.0", "old_floor": "6.42.0"},
        "hashicorp/random": {"latest": "3.7.0", "minimum": "3.5.0", "old_floor_none": "no_lower_bound"}}}}' > "$1/versions.json"
    echo '{"format": 1, "reasons": ["page"], "missing": [{"provider": "hashicorp/null", "type": "resource:null_resource", "versions": ["3.1.0"]}]}' > "$1/missing.json"
    echo "$src"; echo "schema pass: deep partial page, 4 sheets, 10 bytes, 1 types without a sheet"; exit 0 ;;
esac
[ -z "${3-}" ] || { mkdir -p "$3"; echo '{}' | gzip -n > "$3/schema-handoff.json.gz"; }
echo "schema pass: escalate overflow"; exit 3
EOF
cat > "$SK/plan-pass.sh" <<'EOF'
#!/bin/bash
# stub: g0 passes; plan prints the file PLAN_STUB_REC as its record when set, and otherwise
# leaves no record and exits PLAN_STUB_RC
echo "plan-pass $*" >> "${STUB_LOG:?}"
[ "$1" = g0 ] && exit 0
[ -z "${PLAN_STUB_REC:-}" ] || { cat "$PLAN_STUB_REC"; exit 0; }
exit "${PLAN_STUB_RC:-1}"
EOF
cat > "$SK/ladder-pass.sh" <<'EOF'
#!/bin/bash
# validate, for verify-pass.sh: the terraform stub, confined by nothing
if [ "$1" = validate ]; then
  while [ $# -gt 0 ]; do case "$1" in --example) x=$2 ;; --terraform) t=$2 ;; --proof) p=$2 ;; --out) o=$2 ;; esac; shift; done
  echo proven >> "$p"; cd "$x" && "$t" validate > "$o" 2>&1; exit $?
fi
echo "ladder $*" >> "${STUB_LOG:?}"
# BASE_SWAP=1: the merge base worktree's modules/ becomes a link to a copy, before classify reads it.
[ "$1" != acquire ] || [ -z "${BASE_SWAP-}" ] || { mv "$2/base/modules" "$2/base/real-modules" && ln -s real-modules "$2/base/modules"; }
[ "$1" = acquire ] && { echo "acquisition failed: stub"; exit 1; }
[ "$1" != run ] || [ -z "${EV_MARK:-}" ] || touch "$EV_MARK"
exit 0
EOF
cat > "$SK/behaviour-pass.sh" <<'EOF'
#!/bin/bash
echo "behaviour $*" >> "${STUB_LOG:?}"
sub="$1"
while [ $# -gt 0 ]; do [ "$1" = --out ] && out="$2"; shift; done
# wrappers: the lines a case names, when it names any.
if [ "$sub" = wrappers ]; then [ -z "${WRAP_STUB:-}" ] || printf '%s\n' "$WRAP_STUB" > "$out/wrappers.txt"; exit 0; fi
# diff-dirs: the directories a case names, one per line.
if [ "$sub" = diff-dirs ]; then [ -z "${DIFF_STUB:-}" ] || printf '%s\n' "$DIFF_STUB"; exit 0; fi
if [ -f "$out/behaviour.json" ] || [ -n "${EVAL:-}" ]; then
  echo '{"status": "ran", "reason": null, "triggers": [], "claims": [], "capped": 0}' > "$out/run-behaviour.json"
  echo 'behaviour: ran, 0 triggers, 0 over the cap' > "$out/record.txt"
else
  echo '{"schema_version": 1, "triggers": [], "capped": 0}' > "$out/behaviour.json"
fi
EOF

# readme-regions.sh: the lines a case names, when it names any.
cat > "$SK/readme-regions.sh" <<'EOF'
#!/bin/bash
echo "regions $*" >> "${STUB_LOG:?}"
while [ $# -gt 0 ]; do [ "$1" = --out ] && out="$2"; shift; done
[ -z "${REGIONS_STUB:-}" ] || printf '%s\n' "$REGIONS_STUB" > "$out/regions.txt"
EOF

# The fake host: gh answers from files, terraform validates unless a marker says otherwise.
mkdir -p "$TMP/bin" "$TMP/gh"
export STUB_LOG="$TMP/stub.log" GHD="$TMP/gh"
: > "$STUB_LOG"
cat > "$TMP/bin/gh" <<'EOF'
#!/bin/bash
# gh api stub: [-i] [--paginate] <endpoint|graphql> [-f/-F k=v]... [--jq expr]
shift # api
inc=false jqx="" ep="" query=""
while [ $# -gt 0 ]; do
  case "$1" in
    -i) inc=true ;; --paginate | --slurp) ;;
    --jq) jqx="$2"; shift ;;
    -f | -F) case "$2" in query=*) query="$2" ;; esac; shift ;;
    *) [ -n "$ep" ] || ep="$1" ;;
  esac
  shift
done
ep="${ep%%\?*}"
case "$ep" in
  user) f=user ;;
  graphql) case "$query" in *reviewThreads*) f=threads ;; *closingIssuesReferences*) f=closing ;; *) f=comments ;; esac ;;
  repos/*/pulls/*/files) f=files ;;
  repos/*/pulls/*/reviews) f=reviews ;;
  repos/*/pulls/*/reviews/*) f="review-${ep##*/}" ;;
  repos/*/pulls/*/comments) f=empty ;;
  repos/*/pulls/*/commits) f=prcommits ;;
  repos/*/pulls/*) f=meta ;;
  repos/*/compare/*) f=compare ;;
  repos/*/git/trees/*) f="tree-${ep##*/}" ;;
  repos/*/issues/*/timeline) f=empty ;;
  repos/*/issues/*) f="issue-${ep##*/}" ;;
  repos/*/commits/*/check-runs) f=runs ;;
  repos/*/commits/*/status) f=status ;;
  repos/*/actions/runs) f=wfruns; [ ! -f "$GHD/meta-next" ] || mv "$GHD/meta-next" "$GHD/meta" ;; # meta-next: the pulls read after the checks reads
  *) exit 1 ;;
esac
[ -f "$GHD/$f" ] || exit 1
$inc && printf 'HTTP/2.0 200 OK\n\n'
if [ -n "$jqx" ]; then jq -r "$jqx" "$GHD/$f"; else cat "$GHD/$f"; fi
EOF
cat > "$TMP/bin/terraform" <<'EOF'
#!/bin/sh
case "$1" in
  version) echo '{"terraform_version":"1.9.8","platform":"darwin_arm64"}' ;;
  init) exit 0 ;;
  validate)
    # ev-mark.path beside this stub, since terraform gets no variable of the caller's: wait up to 5
    # tenths of a second for the ladder stub's marker, and record seeing it
    EV_MARK="$(cat "${0%/*}/ev-mark.path" 2> /dev/null)"
    if [ -n "$EV_MARK" ]; then
      touch "$EV_MARK.waited"; i=0; while [ ! -e "$EV_MARK" ] && [ "$i" -lt 5 ]; do sleep 0.1; i=$((i + 1)); done
      [ ! -e "$EV_MARK" ] || touch "$EV_MARK.seen"
    fi
    [ ! -f validate.fail ] || { printf 'Error: stub failure\n\n  on main.tf line 1:\n'; exit 1; } ;;
esac
EOF
unset MTF_TERRAFORM # tests/tf-resolve-test.sh has the setting and the version managers
bash "$(cd "$(dirname "$0")" && pwd -P)/native-stub/make.sh" "$TMP/bin/terraform" "$TMP/bin/terraform" || exit 1
# mtf-facts: `depth` prints the depth DEPTH_STUB names for the real depth.sh, `affected` a document
# depth.sh accepts (verify-pass.sh finds it invalid and selects every example), anything else fails.
cat > "$TMP/bin/mtf-facts" <<'EOF'
#!/bin/bash
# With FACTS_LOG set each call is logged; with FACTS_VERSION_JSON set version --json prints that
# file, else it fails as a release before the version report does.
[ -z "${FACTS_LOG-}" ] || echo "$*" >> "$FACTS_LOG"
case "$1" in
  version) [ -n "${FACTS_VERSION_JSON-}" ] && [ "${2-}" = --json ] && { cat "$FACTS_VERSION_JSON"; exit 0; }
    [ "${2-}" = --json ] && exit 2; echo v0.8.0 ;;
  depth) jq -n --arg d "${DEPTH_STUB:-light}" '{format: 1, depth: $d,
      reasons: (if $d == "light" then ["light-docs-only"] elif $d == "focused" then ["focused-within-limits"] else ["deep-limits"] end),
      checks_out_of_scope: ({"light": ["A", "B", "D", "G-ladder"], "focused": ["B"], "deep": []}[$d]),
      examples_selected: ["examples/one"], examples_out_of_scope: (if $d == "focused" then ["examples/two"] else [] end),
      touched_types: (if $d == "focused" then ["aws_s3_bucket"] else [] end), walk: {complete: true, unwalked: 0},
      limits: {tf_files: (if $d == "light" then 0 else 1 end), changed_lines: 3, changed_blocks: 0, selected_examples: 1},
      schema_providers: [], schema_types: [], schema_locks: []}' ;;
  affected) m="" b="" sf=""; for a in "$@"; do [ "$p" != --module-root ] || m="$a"; [ "$p" != --stats-file ] || sf="$a"; [ "$a" != --base ] || b=1; p="$a"; done
    # With --stats-file, a stats record of 1.5 seconds; STATS_BAD=1 makes it one the totals refuse.
    [ -z "$sf" ] || if [ -n "${STATS_BAD-}" ]; then echo '{"schema_version": 2, "command": "affected", "outcome": "completed", "wall_ns": 1, "max_rss_bytes": 1}' > "$sf"
      else echo '{"schema_version": 1, "command": "affected", "outcome": "completed", "wall_ns": 1500000000, "max_rss_bytes": 1000}' > "$sf"; fi
    # AFFECTED_BASE=fail: a run given the merge base tree fails.
    [ -z "$b" ] || [ "${AFFECTED_BASE-}" != fail ] || exit 2
    # AFFECTED_MR=refuse: the engine refuses a module root prefix; =other: its report names another one.
    [ -z "$m" ] || [ "${AFFECTED_MR-}" != refuse ] || { echo 'mtf-facts: module root refused' >&2; exit 2; }
    [ -z "$m" ] || [ "${AFFECTED_MR-}" != other ] || m=elsewhere
    # A run with --base lists the files list's paths under the directory it was given, both of a
    # rename, as the real tree comparison does; AFFECTED_BASE=short lists none, as for a gitlink.
    r=""; [ -n "$m" ] || case "$2" in */clone/*) r="${2##*/clone/}/" ;; esac
    # AFFECTED_BASE=noprev leaves out the old path of a rename.
    ch='[]'; [ -z "$b" ] || [ "${AFFECTED_BASE-}" = short ] || ch="$(jq -c --arg r "$r" --arg np "${AFFECTED_BASE-}" '[.[]
      | .filename, (if $np == "noprev" then empty else .previous_filename // empty end)
      | select(startswith($r)) | .[($r | length):]] | unique' "$GHD/files")"
    jq -nc --arg m "$m" --argjson ch "$ch" '{schema_version: 1, inert: false, fallback: null, changed: $ch, examples: []} + (if $m == "" then {} else {module_root: $m} end)' ;;
  # With PROFILE_STUB set: a snapshot copy and a valid, relaxing profile-check.
  profile-snapshot) [ -n "${PROFILE_STUB-}" ] || exit 1
    d="$(mktemp -d "${TMPDIR:-/tmp}/snap.XXXXXX")"; cp -R "$3/." "$d/"
    jq -n --arg d "$d" '{dir: $d, tree_sha256: "'"$(printf 'stub' | shasum -a 256 | cut -c1-64)"'", profile_sha256: null}' ;;
  profile-check) [ -n "${PROFILE_STUB-}" ] || exit 1
    [ "$2" != --help ] || { echo 'Usage: mtf-facts profile-check --profile-dir <dir> [flags]'; exit 0; }
    if grep -qx 'release: none' "$3/PROFILE.md"; then
      echo '{"valid": true, "problems": [], "relaxing": true, "gated_rules": ["examples.versions-missing", "profile.template-drift"]}'
    else echo '{"valid": true, "problems": [], "relaxing": false, "gated_rules": []}'; fi ;;
  *) exit 1 ;;
esac
EOF
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/docker"
chmod +x "$TMP/bin/"*

# The remote: a bare repository the clone reaches through a url rewrite set in the environment.
mkrepo() { # name [, directory copied into the base] -> bare repo with base and head commits; sets HEADC BASEC
  local w="$TMP/work-$1" b="$TMP/remote/example-org/$1.git"
  rm -rf "$w" "$b"; mkdir -p "$w"; git init -q "$w"
  (cd "$w" && mkdir -p examples/one examples/two && printf 'resource "x" "y" {}\n' > main.tf &&
    printf 'module "m" { source = "../.." }\n' > examples/two/main.tf &&
    : > variables.tf && printf 'terraform {}\n' > versions.tf && printf 'module "m" { source = "../.." }\n' > examples/one/main.tf &&
    printf '# w\n' > README.md && { [ -z "${2-}" ] || cp -R "$2/." .; } && git add -A && git -c user.name=t -c user.email=t@t commit -q -m base)
  BASEC="$(git -C "$w" rev-parse HEAD)"
  (cd "$w" && printf '# w\nmore\n' > README.md && mkdir -p docs && printf 'x\n' > 'docs/a;b.md' && printf 'y\n' > '$(touch x).md' &&
    git add -A && git -c user.name=t -c user.email=t@t commit -q -m head)
  HEADC="$(git -C "$w" rev-parse HEAD)"
  git clone -q --bare "$w" "$b"; git -C "$b" update-ref refs/pull/7/head "$HEADC"
  git -C "$b" config uploadpack.allowAnySHA1InWant true
  tree() { git -C "$w" ls-tree -r -l "$1" | awk -v OFS='\t' '{print $1, $2, $3, $4, substr($0, index($0, "\t") + 1)}' |
    jq -R -s '{truncated: false, tree: [split("\n")[] | select(. != "") | split("\t") | {mode: .[0], type: .[1], sha: .[2], size: (.[3] | tonumber), path: .[4]}]}'; }
  tree "$HEADC" > "$GHD/tree-$HEADC"; tree "$BASEC" > "$GHD/tree-$BASEC"
}
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$TMP/remote/.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/"
ghfiles() { # state, merged, own review state
  jq -n --arg h "$HEADC" --arg b "$BASEC" --arg st "$1" --argjson mg "$2" --arg hr "${HEADREF-$(printf 'feat\n$(touch b)')}" '{number: 7, title: "$(touch x) title `x`",
    body: "body $(touch y)", user: {login: "author1", id: 11, type: "User"}, state: $st, merged: $mg, draft: false,
    mergeable: (if $st == "open" then true else null end), changed_files: 3,
    head: {sha: $h, ref: $hr, repo: {full_name: "example-org/widget", owner: {login: "example-org"}}},
    base: {ref: "main", sha: $b, repo: {full_name: "example-org/widget", default_branch: "main"}}}' > "$GHD/meta"
  jq -n --arg b "$BASEC" '{merge_base_commit: {sha: $b}}' > "$GHD/compare"
  jq -n '[{filename: "README.md", status: "modified", additions: 1, deletions: 0, patch: "@@ -1 +1,2 @@\n # w\n+more"},
    {filename: "docs/a;b.md", status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+x"},
    {filename: "$(touch x).md", status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+y"}]' > "$GHD/files"
  jq -n --arg b "$BASEC" --arg s "$3" '[{id: 41, user: {login: "octo-reviewer", id: 5}, state: $s, commit_id: $b, body: "Earlier."},
    {id: 42, user: {login: "other", id: 6}, state: "COMMENTED", commit_id: $b, body: ""}]' > "$GHD/reviews"
  echo '{"login": "octo-reviewer", "type": "User", "id": 5}' > "$GHD/user"
  echo '{"data": {"repository": {"pullRequest": {"reviewThreads": {"pageInfo": {"hasNextPage": false}, "nodes": []}}}}}' > "$GHD/threads"
  echo '{"data": {"repository": {"pullRequest": {"comments": {"pageInfo": {"hasNextPage": false}, "nodes": []}}}}}' > "$GHD/comments"
  echo '{"data": {"repository": {"pullRequest": {"closingIssuesReferences": {"pageInfo": {"hasNextPage": false}, "nodes": []}}}}}' > "$GHD/closing"
  echo '[]' > "$GHD/empty"
  echo '{"check_runs": [{"id": 1, "check_suite": {"id": 2}, "name": "ci", "app": {"id": 3, "slug": "github-actions"}, "status": "completed", "conclusion": "success"}]}' > "$GHD/runs"
  echo '{"workflow_runs": []}' > "$GHD/wfruns"
  echo '{"total_count": 1, "state": "success"}' > "$GHD/status"
}

RR="$SK/review-run.sh"
export PATH="$TMP/bin:$PATH" TMPDIR="$TMP/root" HOST_PASS_WAIT=0 XDG_CACHE_HOME="$TMP/cache" XDG_STATE_HOME="$TMP/state"
mkdir -p "$TMPDIR"
unset CI GITHUB_ACTIONS GITHUB_RUN_ID
SH=bash; [ ! -x /bin/bash ] || SH=/bin/bash # the system bash: 3.2 on macOS, whose regex refuses a bound over 255
run_rr() { (cd "$TMP/cwd" && "$SH" "$RR" "$@"); } # every run from a scratch cwd, to catch a stray file
mkdir -p "$TMP/cwd"
no_stray() { [ -z "$(find "$TMP/cwd" "$TMP/root" -maxdepth 4 \( -name x -o -name y -o -name b \) -print 2> /dev/null | grep -v '/clone/\|/base/')" ]; echo $?; }

# --- 1. Acceptance from the synthetic fixture ---------------------------------------------------
ROOTD="$(cd "$TMPDIR" && pwd -P)"
FR="$(mktemp -d "$ROOTD/pr-review.XXXXXX")"
cp -R "$FX/." "$FR/"; rm -rf "$FR/expected" "$FR/reviewer"; mkdir "$FR/clone"
run_rr handover "$FR" > "$TMP/h.out"
sed -e "s#$FR/#RUN/#g" "$FR/handover/task.md" > "$TMP/task.norm"
check "acceptance: handover reproduces the hand-assembled task byte for byte" "$(cmp -s "$TMP/task.norm" "$FX/expected/task.md"; echo $?)"
check "handover: the base repository line is host.json's repo, before the untrusted block" \
  "$(awk '/^Base repository: example-org\/terraform-aws-widget$/{w=NR} /^UNTRUSTED-[0-9a-f]{12} BEGIN$/{b=NR} END{exit !(w && w < b)}' "$FR/handover/task.md"; echo $?)"
for dots in . .. ...; do
  FB="$(mktemp -d "$ROOTD/pr-review.XXXXXX")"
  cp -R "$FX/." "$FB/"; rm -rf "$FB/expected" "$FB/reviewer"; mkdir "$FB/clone"
  jq --arg r "example-org/$dots" '.repo = $r' "$FX/host/host.json" > "$FB/host/host.json"
  run_rr handover "$FB" > /dev/null 2>&1
  check "handover: the repository name $dots gives no base repository line" "$(! grep -q '^Base repository:' "$FB/handover/task.md" 2> /dev/null; echo $?)"
done
# The mtf-facts line prepare wrote reaches the task after the base repository line, and the task is
# otherwise the same; a line outside its grammar is left out.
FM="$(mktemp -d "$ROOTD/pr-review.XXXXXX")"
cp -R "$FX/." "$FM/"; rm -rf "$FM/expected" "$FM/reviewer"; mkdir "$FM/clone"
echo 'mtf-facts: v0.11.1, missing flag:affected:module-root (v0.12.0 or later reports it); the steps that need it use their older path' > "$FM/state/facts"
run_rr handover "$FM" > /dev/null 2>&1
check "handover: the mtf-facts line follows the base repository line, the task otherwise unchanged" \
  "$(grep -A1 '^Base repository: ' "$FM/handover/task.md" | tail -n 1 | grep -qx "$(cat "$FM/state/facts")" &&
     grep -v '^mtf-facts: ' "$FM/handover/task.md" | sed -e "s#$FM/#RUN/#g" | cmp -s - "$FX/expected/task.md"; echo $?)"
printf 'mtf-facts: \001bad\n' > "$FM/state/facts"; run_rr handover "$FM" > /dev/null 2>&1
check "handover: an mtf-facts line outside its grammar is left out" "$(! grep -q '^mtf-facts:' "$FM/handover/task.md"; echo $?)"
# The binary prepare resolved reaches the task as its own line after the mtf-facts line, so the
# reviewer runs that binary; a path that is gone, relative, climbs, is a link or not executable
# gives no line.
echo 'mtf-facts: v0.21.4' > "$FM/state/facts"
mkdir -p "$TMP/fbin"; printf '#!/bin/sh\nexit 0\n' > "$TMP/fbin/mtf-facts"; chmod 755 "$TMP/fbin/mtf-facts"
printf 'x\n' > "$TMP/fbin/noexec"; ln -sf "$TMP/fbin/mtf-facts" "$TMP/fbin/link"
fbin_task() { printf '%s\n' "$1" > "$FM/state/facts-bin"; run_rr handover "$FM" > /dev/null 2>&1; }
fbin_task "$TMP/fbin/mtf-facts"
check "handover: the resolved mtf-facts binary is a line right after the mtf-facts line" \
  "$(grep -A1 '^mtf-facts: v0.21.4$' "$FM/handover/task.md" | tail -n 1 | grep -qxF "mtf-facts binary: $TMP/fbin/mtf-facts"; echo $?)"
check "handover: the binary line is outside the untrusted block" \
  "$(awk '/^mtf-facts binary: /{w=NR} /^UNTRUSTED-[0-9a-f]{12} BEGIN$/{b=NR} END{exit !(w && w < b)}' "$FM/handover/task.md"; echo $?)"
for bad in "$TMP/fbin/gone" fbin/mtf-facts "$TMP/fbin/../fbin/mtf-facts" "$TMP/fbin/link" "$TMP/fbin/noexec" "$TMP/fbin/a b"; do
  fbin_task "$bad"
  check "handover: no binary line for $(basename -- "$bad")" "$(! grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
done
# A binary inside the run directory is the run's own data, never the engine.
mkdir -p "$FM/state/bin"; cp "$TMP/fbin/mtf-facts" "$FM/state/bin/mtf-facts"
fbin_task "$(cd "$FM" && pwd -P)/state/bin/mtf-facts"
check "handover: no binary line for a binary inside the run directory" "$(! grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
ln -s "$FM" "$TMP/runlink"; ln -s "$TMP/fbin" "$TMP/fbinlink"
fbin_task "$TMP/runlink/state/bin/mtf-facts"
check "handover: no binary line for a binary inside the run directory named through a link" "$(! grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
fbin_task "$TMP/fbinlink/mtf-facts"
check "handover: no binary line for a path that is not canonical, through a linked parent" "$(! grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$RR" "$TMP/rr-fbin-keep"; perl -0pi -e 's/  case "\$c\/" in "\$r"\/\*\) return 0 ;; esac\n//' "$RR"
fbin_task "$(cd "$FM" && pwd -P)/state/bin/mtf-facts"
check "self-check: a handover that names a binary inside the run directory is caught" \
  "$(! cmp -s "$RR" "$TMP/rr-fbin-keep" && grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$TMP/rr-fbin-keep" "$RR"
perl -0pi -e 's/realpath\(\$ARGV\[0\]\); print \$p if defined \$p\x27 "\$b" 2> \/dev\/null/\$ARGV[0]; print \$p if defined \$p\x27 "\$b" 2> \/dev\/null/' "$RR"
fbin_task "$TMP/runlink/state/bin/mtf-facts"
check "self-check: a handover that does not canonicalize the binary path is caught" \
  "$(! cmp -s "$RR" "$TMP/rr-fbin-keep" && grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$TMP/rr-fbin-keep" "$RR"
perl -0pi -e 's/ && \[ "\$c" = "\$b" \]//' "$RR"
fbin_task "$TMP/fbinlink/mtf-facts"
check "self-check: a handover that takes a path that is not canonical is caught" \
  "$(! cmp -s "$RR" "$TMP/rr-fbin-keep" && grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$TMP/rr-fbin-keep" "$RR"; rm -rf "$FM/state/bin"; rm -f "$TMP/runlink" "$TMP/fbinlink"
# A path holding a newline, with no newline at its end: one line to wc, and each of its lines
# passes the grammar. A directory name with a newline makes it a real file.
NLD="$TMP/nl/a"$'\n'"/b"; mkdir -p "$NLD"; cp "$TMP/fbin/mtf-facts" "$NLD/mtf-facts"
NLB="$(cd "$NLD" && pwd -P)/mtf-facts"
nl_task() { printf '%s' "$NLB" > "$FM/state/facts-bin"; run_rr handover "$FM" > /dev/null 2>&1; }
nl_task
check "handover: no binary line for a path holding a newline" "$(! grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$RR" "$TMP/rr-fbin-keep"; perl -0pi -e 's/  case "\$b" in \*\$\x27\\n\x27\*\) return 0 ;; esac\n//' "$RR"
nl_task
check "self-check: a handover that takes a path holding a newline is caught" \
  "$(! cmp -s "$RR" "$TMP/rr-fbin-keep" && grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$TMP/rr-fbin-keep" "$RR"; rm -rf "$TMP/nl"
rm -f "$FM/state/facts-bin"; run_rr handover "$FM" > /dev/null 2>&1
check "handover: no facts-bin file, no binary line" "$(! grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$RR" "$TMP/rr-fbin-keep"; perl -0pi -e 's/  \[ -f "\$b" \] && \[ -x "\$b" \] && \[ ! -L "\$b" \] \|\| return 0\n//' "$RR"
fbin_task "$TMP/fbin/gone"
check "self-check: a handover that names a binary that is gone is caught" \
  "$(! cmp -s "$RR" "$TMP/rr-fbin-keep" && grep -q '^mtf-facts binary:' "$FM/handover/task.md"; echo $?)"
cp "$TMP/rr-fbin-keep" "$RR"; rm -f "$FM/state/facts-bin"
check "acceptance: handover reproduces the hand-assembled verification record" "$(cmp -s "$FR/handover/record.txt" "$FX/expected/record.txt"; echo $?)"
check "acceptance: handover prints at most 30 lines" "$(lines_ok "$TMP/h.out")"
B="$FR/handover/reviewer-references.md"
blist() { sed -n '2,/^BUNDLE-SECTION /p' "$1" | grep -v '^BUNDLE-SECTION ' | tr '\n' ' '; }
check "bundle: a .tf change at deep carries every run summary, run/facts.md and Check A's Read First" \
  "$(l="$(blist "$B")"; for e in run/check-a.md run/check-b.md run/check-d.md run/check-g.md run/facts.md check-a-compatibility.md#reads-fails-when-and-severity; do
     case "$l" in (*"references/$e "*) ;; (*) exit 1 ;; esac; done; echo 0)"
check "bundle: the cap holds, and a section is section.sh's bytes" \
  "$([ "$(sed -n '/^BUNDLE-SECTION /,$p' "$B" | wc -c)" -le 100000 ] &&
     awk '/^BUNDLE-SECTION references\/inputs.md#inputs$/{p=1; next} /^BUNDLE-SECTION /{p=0} p' "$B" |
     cmp -s - <(bash "$SRC/.agents/skills/terraform-module-reviewer/references/section.sh" references/inputs.md inputs); echo $?)"
check "bundle: handover names the bundle and what the cap left out" "$(grep -q '^references: .* sections left out)$' "$TMP/h.out"; echo $?)"
check "acceptance: the Diff file is the task's diff, module-root-relative" \
  "$(awk '/^```diff$/{p=1; next} p && /^```$/{exit} p' "$FX/expected/task.md" | cmp -s - "$FR/handover/change.diff"; echo $?)"
# The render-time read of the pull request (plan.json's pin check) answers from the fixture's own pin.
jq '{number, title: "t", state: "open", head: {sha: .head_sha, ref: .head_ref, repo: {full_name: .head_repo}},
  base: {ref: .base_ref, sha: .base_sha, repo: {full_name: .base_repo}}}' "$FR/state/pin.json" > "$GHD/meta"
run_rr render "$FR" --findings "$FX/reviewer/findings.json" --assessment "$FX/reviewer/assessment.txt" \
  --summary "$FX/reviewer/summary.txt" --out "$TMP/render1" > "$TMP/r.out"
check "acceptance: render reproduces the current renderer's comment byte for byte" "$(cmp -s "$TMP/render1/comment.md" "$FX/expected/comment.md"; echo $?)"
check "acceptance: render prints the render line" "$(grep -q '^rendered approve with nits (ladder rule 7), proposed event COMMENT, tier COMPACT$' "$TMP/r.out"; echo $?)"
PJ="$TMP/render1/plan.json"
sok() { jq -e -L "$SKILL/references" 'include "stage-contract"; stage_ok("review-plan")' "$1" > /dev/null 2>&1; echo $?; }
check "plan.json: render writes it beside result.json, no temporary left, and it passes stage_ok(review-plan)" \
  "$([ -f "$PJ" ] && [ -f "$TMP/render1/result.json" ] && [ ! -e "$PJ.tmp" ] && [ "$(sok "$PJ")" = 0 ]; echo $?)"
check "plan.json: the pin is the run's pin, its findings are findings.json's, and the rest is the run's" \
  "$(jq -e --slurpfile f "$TMP/render1/findings.json" --slurpfile r "$TMP/render1/result.json" --slurpfile p "$FR/state/pin.json" '
     .pin == $p[0] and .pin.head_sha == "'"$(jq -r .head_sha "$FR/state/pin.json")"'" and .findings == $f[0]
     and .verdict == $r[0].verdict and .proposed_event == $r[0].proposed_event
     and .read_at == "2026-01-02T03:04:05Z" and .reviewer_id == 5 and .module_prefix == "" and .module_profile == null' "$PJ" > /dev/null; echo $?)"
check "plan.json: handover_block is task.md's untrusted block verbatim, RECORD line included" \
  "$(jq -e '.handover_block | test("^UNTRUSTED-[0-9a-f]{12} BEGIN\n") and test(" END$") and test("\nRECORD-[0-9a-f]{12}\n")' "$PJ" > /dev/null &&
     [ "$(jq -r .handover_block "$PJ")" = "$(sed -n '/^UNTRUSTED-[0-9a-f]\{12\} BEGIN$/,/^UNTRUSTED-[0-9a-f]\{12\} END$/p' "$FR/handover/task.md")" ]; echo $?)"
cp "$GHD/meta" "$TMP/meta-fx"
jq '.head.sha = "'"$(printf 'c3%.0s' $(seq 20))"'"' "$TMP/meta-fx" > "$GHD/meta"
run_rr render "$FR" --findings "$FX/reviewer/findings.json" --assessment "$FX/reviewer/assessment.txt" \
  --summary "$FX/reviewer/summary.txt" --out "$TMP/render-moved" > "$TMP/r-moved.out" 2>&1
check "plan.json: a head that moved at the render-time read exits 0, result.json stays, no plan.json, fix-plan.md or temporary" \
  "$([ $? = 0 ] && [ -f "$TMP/render-moved/result.json" ] && [ ! -e "$TMP/render-moved/plan.json" ] && [ ! -e "$TMP/render-moved/plan.json.tmp" ] &&
     [ ! -e "$TMP/render-moved/fix-plan.md" ] && [ ! -e "$TMP/render-moved/fix-plan.md.tmp" ] && ! grep -q '^fix-plan:' "$TMP/r-moved.out" &&
     grep -qx 'plan: not written, the pull request moved during the review: head_sha' "$TMP/r-moved.out"; echo $?)"
cp "$TMP/meta-fx" "$GHD/meta"
check "plan.json: a commit target writes none (render-output.md says so; review-run.sh takes no commit)" \
  "$(awk '/^## plan.json$/{p=1; next} /^## /{p=0} p' "$SKILL/references/render-output.md" | grep -q 'commit target' &&
     ! grep -q -- '--commit' "$SKILL/references/review-run.sh"; echo $?)"

# fix-plan.md (render-output.md): the preview render writes from plan.json alone, beside it.
FP="$TMP/render1/fix-plan.md"
fixplan() { jq -j -L "${2:-$SKILL/references}" 'include "fix-plan"; fix_plan' "$1"; }
check "fix-plan.md: render writes it beside plan.json, byte for byte the fixture's, and names it" \
  "$(cmp -s "$FP" "$FX/expected/fix-plan.md" && [ ! -e "$FP.tmp" ] && grep -qx "fix-plan: $FP" "$TMP/r.out"; echo $?)"
check "fix-plan.md: it is built from plan.json alone: a copy elsewhere gives the same bytes" \
  "$(mkdir "$TMP/fp-alone" && cp "$PJ" "$TMP/fp-alone/" && fixplan "$TMP/fp-alone/plan.json" | cmp -s - "$FP"; echo $?)"
mkdir "$TMP/render-held" && : > "$TMP/render-held/fix-plan.md"
run_rr render "$FR" --findings "$FX/reviewer/findings.json" --assessment "$FX/reviewer/assessment.txt" \
  --summary "$FX/reviewer/summary.txt" --out "$TMP/render-held" > "$TMP/r-held.out" 2>&1
check "fix-plan.md: an output directory that holds fix-plan.md is refused before any file is written" \
  "$([ $? = 1 ] && [ ! -e "$TMP/render-held/comment.md" ] && grep -q 'already holds fix-plan.md$' "$TMP/r-held.out"; echo $?)"
# A plan with hostile text from the pull request and the reviewer, each case of the preview.
S12=0123456789ab
long="$(printf 'b%.0s' $(seq 400))"
jq --arg s "$S12" --arg long "$long" '
  .findings = [
    {id: "F-1", rule_id: "compat.x", severity: "MEDIUM", file: "a.tf\n# owned-4", line: 3,
     summary: "s1\n```\n# owned-1", suggested_fix: "Move it.\n``````\n## owned-5\nGenerated content made stale: the terraform-docs region of README.md, wrappers/main.tf."},
    {id: "F`2", rule_id: "docs.y", severity: "LOW", file: ".", line: null, summary: "s2", suggested_fix: "no code change: say so in the description."},
    {id: "F-3", rule_id: "compat.z", severity: "HIGH", file: "b.tf", line: 9, summary: "s3", suggested_fix: "needs decision: (a) keep it; (b) drop it."}]
  | .handover_block = ("UNTRUSTED-\($s) BEGIN\nITEM-\($s) kind=title origin=change-author\n# owned-2\n"
      + "ITEM-\($s) kind=body origin=change-author\n````\n## owned-3\n````\n\($long)\n[truncated-\($s): 77 bytes omitted]\n"
      + "ITEM-\($s) kind=thread origin=other\n<!-- owned-6 -->\nITEM-\($s) kind=conversation origin=other\n"
      + "RECORD-\($s)\nverify: ok\nUNTRUSTED-\($s) END")' "$PJ" > "$TMP/hostile-plan.json"
# The lines outside fenced blocks, closing a fence as CommonMark does: a line of at least as many backticks.
outside() { perl -ne 'if (!defined $f) { if (/^(`{3,})text$/) { $f = length $1; next } print }
  elsif (/^ {0,3}(`+) *$/ && length($1) >= $f) { undef $f }' "$1"; }
# The markers outside fences, but for the one a code span holds on its line.
leaks() { outside "$1" | grep 'owned' | grep -vxF -- '- Location: `a.tf # owned-4` line 3'; }
fixplan "$TMP/hostile-plan.json" > "$TMP/hostile.md"
H="$TMP/hostile.md"
check "fix-plan.md: hostile text stays in fences or code spans: no marker outside, every heading fixed" \
  "$(! leaks "$H" > /dev/null && [ "$(grep -c 'owned-[12356]' "$H")" = 5 ] &&
     ! outside "$H" | grep '^#' | grep -vqxE '# Fix plan preview|## Finding [0-9]+ of [0-9]+|## Feedback items|### Item [0-9]+ of [0-9]+|## No proposed code change|## Apply' &&
     grep -qxF -- '- Location: `a.tf # owned-4` line 3' "$H" && grep -qxF -- '- ID: `` F`2 ``' "$H"; echo $?)"
check "fix-plan.md: the label near the top, then the pin: target, full head SHA, base ref and base SHA" \
  "$([ "$(sed -n 3p "$H")" = '**Proposed fixes - not applied and not verified.**' ] &&
     jq -r '.pin | "- Target: `\(.target)`", "- Head SHA: `\(.head_sha)`", "- Base ref: `\(.base_ref)`", "- Base SHA: `\(.base_sha)`"' "$PJ" |
     cmp -s - <(grep -E '^- (Target|Head SHA|Base ref|Base SHA): ' "$H") && grep -qE '^- Head SHA: `[0-9a-f]{40}`$' "$H"; echo $?)"
check "fix-plan.md: each suggested_fix verbatim, the needs decision and no code change ones flagged, the stale sentence repeated" \
  "$(perl -0ne 'exit !(index($_, "Suggested fix, verbatim:\n\n```````text\nMove it.\n``````\n## owned-5\nGenerated content made stale: the terraform-docs region of README.md, wrappers/main.tf.\n```````\n") >= 0)' "$H" &&
     grep -qxF 'Generated content made stale, repeated from the fix:' "$H" &&
     [ "$(grep -cxF 'Generated content made stale: the terraform-docs region of README.md, wrappers/main.tf.' "$H")" = 2 ] &&
     [ "$(grep -E '^- Fix: ' "$H")" = "$(printf '%s\n' '- Fix: a proposed code change' '- Fix: not directly applicable, it opens with `no code change:`' '- Fix: not directly applicable, it opens with `needs decision:`')" ]; echo $?)"
check "fix-plan.md: the scope per severity and the linked items line per finding" \
  "$([ "$(grep -c '^- In scope for pr-fix: a reviewer finding, applied by default; MEDIUM or higher' "$H")" = 2 ] &&
     [ "$(grep -c '^- In scope for pr-fix: a reviewer finding, applied by default; below MEDIUM' "$H")" = 1 ] &&
     [ "$(grep -cxF -- '- Linked feedback items: none, plan.json links no finding to an item' "$H")" = 3 ] &&
     grep -q 'against its own token user' "$H"; echo $?)"
check "fix-plan.md: the items with kind, origin, the excerpt cut to 300 bytes at a line end and the handover's cut; the record left out" \
  "$([ "$(grep -E '^- (Kind|Origin|Excerpt): ' "$H" | tr '\n' '|')" = '- Kind: title|- Origin: change-author|- Excerpt: the whole text, 9 bytes|- Kind: body|- Origin: change-author|- Excerpt: the first 20 of 421 bytes; the handover had already cut 77 bytes|- Kind: thread|- Origin: other|- Excerpt: the whole text, 16 bytes|- Kind: conversation|- Origin: other|- Excerpt: none, the item has no text|' ] &&
     ! grep -q 'verify: ok' "$H"; echo $?)"
check "fix-plan.md: the list of findings and items with no proposed code change, and the apply line" \
  "$([ "$(sed -n '/^## No proposed code change$/,/^## Apply$/p' "$H" | grep '^- ')" = "$(printf '%s\n' '- Finding 2, `` F`2 ``: its fix opens with `no code change:`' '- Finding 3, `F-3`: its fix opens with `needs decision:`' '- Item 1, title: a feedback item, for which plan.json carries no fix' '- Item 2, body: a feedback item, for which plan.json carries no fix' '- Item 3, thread: a feedback item, for which plan.json carries no fix' '- Item 4, conversation: a feedback item, for which plan.json carries no fix')" ] &&
     [ "$(tail -n 1 "$H")" = 'Nothing was applied. pr-fix would apply this plan with `fix-run.sh prepare --repo example-org/terraform-aws-widget --pr 12`, then `fix-run.sh clone <run>`, then `fix-run.sh items <run> --plan <dir>`, `<dir>` being this directory.' ]; echo $?)"
check "fix-plan.md: a fix of two options repeats each stale sentence to its own end, never option (b)" \
  "$(jq '.findings[0].suggested_fix = "needs decision: (a) drop it; Generated content made stale: the terraform-docs region of README.md. (b) keep it and say so; Generated content made stale: none."' "$PJ" > "$TMP/two-plan.json" &&
     fixplan "$TMP/two-plan.json" > "$TMP/two.md" &&
     [ "$(awk '/^Generated content made stale, repeated from the fix:$/{getline; getline; getline; print}' "$TMP/two.md")" = "$(printf '%s\n' 'Generated content made stale: the terraform-docs region of README.md.' 'Generated content made stale: none.')" ]; echo $?)"
check "fix-plan.md: the schema caps hold in the preview: a 500 and 600 character finding builds, one more character builds none" \
  "$(a="$(printf 'a%.0s' $(seq 500))"; f="$(printf 'f%.0s' $(seq 600))"
     jq --arg a "$a" --arg f "$f" '.findings[0].summary = $a | .findings[0].suggested_fix = $f' "$PJ" > "$TMP/cap-plan.json" &&
     fixplan "$TMP/cap-plan.json" > /dev/null &&
     jq '.findings[0].suggested_fix += "f"' "$TMP/cap-plan.json" > "$TMP/cap-fix.json" && ! fixplan "$TMP/cap-fix.json" > /dev/null 2>&1 &&
     jq '.findings[0].summary += "a"' "$TMP/cap-plan.json" > "$TMP/cap-sum.json" && ! fixplan "$TMP/cap-sum.json" > /dev/null 2>&1; echo $?)"
check "fix-plan.md: a handover block not in the block form builds no preview" \
  "$(jq '.handover_block = "no block"' "$PJ" > "$TMP/bad-plan.json"; ! fixplan "$TMP/bad-plan.json" > /dev/null 2>&1; echo $?)"
check "fix-plan.md: a block with no RECORD line, as triage writes it, gives the same items; one with neither RECORD nor END, or two RECORD lines, gives none" \
  "$(jq --arg s "$S12" '.handover_block |= sub("RECORD-\($s)\nverify: ok\n"; "")' "$TMP/hostile-plan.json" > "$TMP/norec-plan.json" &&
     fixplan "$TMP/norec-plan.json" | cmp -s - "$H" &&
     jq --arg s "$S12" '.handover_block |= sub("\nUNTRUSTED-\($s) END$"; "")' "$TMP/norec-plan.json" > "$TMP/noend-plan.json" &&
     ! fixplan "$TMP/noend-plan.json" > /dev/null 2>&1 &&
     jq --arg s "$S12" '.handover_block |= sub("RECORD-\($s)\n"; "RECORD-\($s)\nRECORD-\($s)\n")' "$TMP/hostile-plan.json" > "$TMP/tworec-plan.json" &&
     ! fixplan "$TMP/tworec-plan.json" > /dev/null 2>&1; echo $?)"
# Negative self-check: each weakened copy of fix-plan.jq lets hostile text out.
fp_mut() { # name, perl expression
  local d="$TMP/fp-mut-$1"; mkdir "$d"; cp "$SKILL/references/fix-plan.jq" "$SKILL/references/host-records.jq" "$d/"
  perl -0pi -e "$2" "$d/fix-plan.jq"
  if cmp -s "$d/fix-plan.jq" "$SKILL/references/fix-plan.jq"; then check "self-check: fix-plan mutation $1 changes the file" 1; return; fi
  fixplan "$TMP/hostile-plan.json" "$d" > "$d/out.md" 2> /dev/null
  check "self-check: fix-plan mutation $1 is caught" "$(leaks "$d/out.md" > /dev/null; echo $?)"
}
fp_mut fixed-fence 's/\("`" \* \(\[3, longest_ticks \+ 1\] \| max\)\)/"```"/'
fp_mut no-control 's/map\(if \. < 32 or \. == 127 then 32 else \. end\)/map(.)/'
check "acceptance: the run file carries the counts of the summary line" \
  "$(q "$FR/render/run-file.json" '.counts == {"instruction-like-text-from-others": 0, "conversation-claims-unread": 0, "review.quoted-claim-unverifiable": 1} and (has("depth") | not)')"
printf '%s\n' '- F-001 ...' 'summary: critical:0 high:0 medium:0 low:3 mode:full checks:A,C,D,E,F,G instruction-like-text-from-others:2 conversation-claims-unread:0 review.quoted-claim-unverifiable:1' 'Facts comparison: ...' > "$TMP/summary2.txt"
run_rr render "$FR" --findings "$FX/reviewer/findings.json" --assessment "$FX/reviewer/assessment.txt" \
  --summary "$TMP/summary2.txt" --out "$TMP/render1b" > /dev/null 2>&1
check "render reads the counts from the reviewer's summary: line, wherever it stands" \
  "$(q "$FR/render/run-file.json" '.counts == {"instruction-like-text-from-others": 2, "conversation-claims-unread": 0, "review.quoted-claim-unverifiable": 1}')"
check "acceptance: render refuses an output directory inside the run" \
  "$(run_rr render "$FR" --findings "$FX/reviewer/findings.json" --assessment "$FX/reviewer/assessment.txt" --out "$FR/o" > /dev/null 2>&1; [ $? != 0 ]; echo $?)"
echo 'not json' > "$TMP/bad.json"
check "acceptance: render refuses findings that are not a list" \
  "$(run_rr render "$FR" --findings "$TMP/bad.json" --assessment "$FX/reviewer/assessment.txt" --out "$TMP/render2" > /dev/null 2>&1; [ $? = 1 ]; echo $?)"

# A version-floor change verifies one example and skips the rest as a version bump only, while the
# plan pass still plans them: the run file counts every selected example, so render succeeds.
FV="$(mktemp -d "$ROOTD/pr-review.XXXXXX")"
cp -R "$FR/." "$FV/"; rm -rf "$FV/render"
jq '.dirs |= map(if .dir == "examples/alpha" then . else .reason = "skipped-version-bump" | .head = null | .base = null end)' \
  "$FR/verify.json" > "$FV/verify.json"
run_rr render "$FV" --findings "$FX/reviewer/findings.json" --assessment "$FX/reviewer/assessment.txt" \
  --summary "$FX/reviewer/summary.txt" --out "$TMP/render-vbump" > "$TMP/r-vbump.out" 2>&1
check "render: 8 of 9 examples skipped as a version bump only and 3 not planned render, each count stated once" \
  "$([ $? = 0 ] && [ "$(q "$FV/render/run-file.json" '.examples == {count: 9, skipped: 8, validated: 1} and .verify_gaps == []')" = 0 ] &&
     grep -qF '`validate` passed in 1 of 9 examples and 8 were skipped as a version bump only; 6 were planned.' "$TMP/render-vbump/comment.md"; echo $?)"

# --- 2. prepare to render on a light change with hostile names, through the real depth.sh ---------
mkrepo widget; ghfiles open false CHANGES_REQUESTED
prep() { # extra env as words before; sets RUN
  run_rr prepare --repo example-org/widget --pr 7 "$@" > "$TMP/p.out" 2> "$TMP/p.err"
  RUN="$(sed -n 's/^RUN=//p' "$TMP/p.out")"
}
full() { run_rr verify "$RUN" > "$TMP/v.out"; run_rr plan "$RUN" > "$TMP/pl.out"; run_rr ladder "$RUN" > "$TMP/l.out"; }
with_tf() { # command...: run with a .tf file in the run's files list, then the list put back; schema skips a change with none
  local f="$RUN/host/files.json" rc
  cp "$f" "$TMP/files-keep.json"
  jq '. + [{filename: "main.tf", status: "modified", additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-a\n+b"}]' "$TMP/files-keep.json" > "$f"
  "$@"; rc=$?
  cp "$TMP/files-keep.json" "$f"; return "$rc"
}
echo '[]' > "$TMP/f0.json"; echo 'Docs only.' > "$TMP/a0.txt"
render_to() { run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$1" > "$TMP/re.out" 2>&1; }
prep --render-only
check "prepare: prints the run directory and exits 0" "$([ -d "$RUN" ] && grep -q '^next: ' "$TMP/p.out"; echo $?)"
check "prepare: prints at most 30 lines" "$(lines_ok "$TMP/p.out")"
check "prepare: a render-only run never reads as posting enabled" "$(grep -qx 'identity: [^,]*, render-only' "$TMP/p.out"; echo $?)"
check "prepare: the clone holds the head and the base worktree the merge base" \
  "$([ "$(git -C "$RUN/clone" rev-parse HEAD)" = "$HEADC" ] && [ "$(git -C "$RUN/base" rev-parse HEAD)" = "$BASEC" ]; echo $?)"
check "prepare: git merge-base --all of the base and the head is the merge base alone" \
  "$([ "$(git -C "$RUN/clone" merge-base --all "$BASEC" HEAD)" = "$BASEC" ]; echo $?)"
check "prepare: the real depth.sh bound depth.json to the head, the base and the merge base" \
  "$(jq -e --arg h "$HEADC" --arg b "$BASEC" '.depth == "light"
    and .binding.head_sha == $h and .binding.base_sha == $b and .binding.merge_base == $b' "$RUN/depth.json" > /dev/null; echo $?)"
check "prepare: the depth pin is recorded" "$([ "$(cat "$RUN/state/depth.sha256")" = "$(shasum -a 256 < "$RUN/depth.json" | cut -d' ' -f1)" ]; echo $?)"
check "prepare: index.json holds the enumerated fields" \
  "$(jq -e --arg h "$HEADC" '.status == "ok" and .head == $h and .depth == "light"
    and .reasons == ["light-docs-only"] and .checks_out_of_scope == ["A", "B", "D", "G-ladder"]
    and .signals.checks == "accepted" and .counts.files == 3 and .counts.changed_files == 3 and .plan == "no-profile"' "$RUN/index.json" > /dev/null; echo $?)"
check "prepare: index.json carries no title, body or branch text" "$(! grep -q 'touch\|author1\|feat' "$RUN/index.json"; echo $?)"
check "prepare: nothing in a title, branch or file name ran" "$(no_stray)"
check "defect: task.md carries the Write short line word for word" \
  "$(grep -qxF 'Write short: a `summary` of at most 200 characters and a `suggested_fix` of at most 250, or at most 600 for a `needs decision:` fix, one clause per option. The hard caps stay 500 and 600. A finding over the short targets is valid; the comment then renders in STANDARD.' "$RUN/host/task.md"; echo $?)"
check "defect: the posting login's own CHANGES_REQUESTED is left out of a render-only run" \
  "$(q "$RUN/host/host.json" '.signals.review_decision == "none" and .own_review.state == "CHANGES_REQUESTED"')"
# The review decision counts only reviewers with write access, as GitHub's own does: the replay of
# a pull request whose one approval came from an author with association NONE, before and after
# the maintainer, who is the posting login, requested changes.
dec() { jq -r -L "$SKILL/references" --arg l "$1" 'include "host-records"; decision($l; false) | .review_decision' <<< "$2"; }
r() { printf '{"user": {"login": "%s", "id": %s}, "author_association": "%s", "state": "%s", "commit_id": "c"}' "$@"; }
check "defect: an approval by an author without write access is no approval" \
  "$([ "$(dec me "[$(r drive-by 9 NONE APPROVED)]")" = none ]; echo $?)"
check "defect: the posting login's change request leaves a drive-by approval deciding nothing" \
  "$([ "$(dec me "[$(r drive-by 9 NONE APPROVED), $(r me 1 MEMBER CHANGES_REQUESTED)]")" = none ]; echo $?)"
check "review decision: a member's or collaborator's approval passes" \
  "$([ "$(dec me "[$(r m 2 MEMBER APPROVED)]")" = pass ] && [ "$(dec me "[$(r c 3 COLLABORATOR APPROVED)]")" = pass ]; echo $?)"
check "review decision: a contributor's change request fails nothing, an owner's fails" \
  "$([ "$(dec me "[$(r m 2 MEMBER APPROVED), $(r x 4 CONTRIBUTOR CHANGES_REQUESTED)]")" = pass ] &&
    [ "$(dec me "[$(r m 2 MEMBER APPROVED), $(r o 5 OWNER CHANGES_REQUESTED)]")" = fail ]; echo $?)"
check "records files.json keeps additions and deletions" "$(q "$RUN/host/files.json" 'all(.[]; .additions == 1 and .deletions == 0)')"
run_rr handover "$RUN" > /dev/null 2>&1
check "handover: refused before verify" "$([ $? = 1 ] && [ ! -e "$RUN/handover" ]; echo $?)"
full
check "verify: a light run with every example passing stays light" "$([ "$(jq -r .depth "$RUN/depth.json")" = light ]; echo $?)"
check "plan: at light every example is unplanned as skipped at light depth" \
  "$(q "$RUN/coverage.json" '.class == "none" and (.unplanned | map(.reason) | unique) == ["plan pass skipped at light depth"]')"
check "ladder: the claims evaluation ran" "$([ -f "$RUN/behaviour/run-behaviour.json" ]; echo $?)"
# The claims evaluation gets the run's module root prefix, so the plan coverage reaches it in the
# module root frame (behaviour-pass.md); a copy that does not pass it is caught.
eval_prefix() { # review-run.sh copy: ladder again with the run's prefix set to modules/x; 0 when eval got it
  local h="$RUN/host/host.json" n
  cp "$h" "$TMP/host-keep.json"; jq '.prefix = "modules/x"' "$TMP/host-keep.json" > "$h"
  n="$(wc -l < "$STUB_LOG")"; (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN") > /dev/null 2>&1
  cp "$TMP/host-keep.json" "$h"
  tail -n +"$((n + 1))" "$STUB_LOG" | grep -qE '^behaviour eval .* --prefix modules/x( |$)'
}
check "ladder: the claims evaluation gets the run's module root prefix" "$(eval_prefix "$RR"; echo $?)"
sed 's/ --prefix "\$PREFIX" / /' "$RR" > "$SK/review-run-noprefix.sh"
check "self-check: the mutant passes no --prefix to eval" "$(cmp -s "$RR" "$SK/review-run-noprefix.sh"; [ $? = 1 ]; echo $?)"
check "self-check: without --prefix the eval prefix check fails" "$(eval_prefix "$SK/review-run-noprefix.sh"; [ $? = 1 ]; echo $?)"
rm -f "$SK/review-run-noprefix.sh"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render0" > /dev/null 2>&1
check "render: refused before handover" "$([ $? = 1 ] && [ ! -e "$TMP/render0/comment.md" ]; echo $?)"
run_rr handover "$RUN" > "$TMP/ho.out"
T="$RUN/handover/task.md"
check "handover: Workspace first, Depth line before the block, record inside it" \
  "$([ "$(head -n 1 "$T")" = "Workspace: $RUN/clone" ] && grep -qx "Depth: $RUN/depth.json" "$T" &&
     awk '/^Depth: /{d=NR} /^UNTRUSTED-[0-9a-f]{12} BEGIN$/{b=NR} /^RECORD-[0-9a-f]{12}$/{r=NR} END{exit !(d < b && b < r)}' "$T"; echo $?)"
check "handover: the merge base line names the bound merge base, the output line the review directory" \
  "$(grep -qx "Merge base: $(jq -r .binding.merge_base "$RUN/depth.json")" "$T" &&
     grep -qx "Output: write the findings list as JSON to $RUN/review/findings.json, the summary line and the profile lines to $RUN/review/summary.txt, the facts comparison note to $RUN/review/facts-comparison.txt and the notes of what was seen and not filed (findings-schema.md, Seen, Not Filed) as JSON to $RUN/review/notes.json, and nothing else. An in-scope confirmed defect is a finding under its rule, else review.check-not-run, never a note; so is a required check that could not run." "$T" &&
     [ -d "$RUN/review" ]; echo $?)"
check "handover: the base tree line names the merge base worktree after the merge base line" \
  "$(grep -qx "Base tree: $RUN/base" "$T" && awk '/^Merge base: /{m=NR} /^Base tree: /{t=NR} END{exit !(m && m + 1 == t)}' "$T"; echo $?)"
check "bundle: a docs-only change at light carries C, E, F and G's summaries and C, E, F's Read First only" \
  "$(grep -qx "References: $RUN/handover/reviewer-references.md" "$T" &&
     [ "$(blist "$RUN/handover/reviewer-references.md")" = "$(printf 'references/%s ' inputs.md#inputs workflow.md#step-1-establish-scope \
       git-safety.md#the-form large-changes.md#classify-every-changed-path large-changes.md#review-order run/output.md \
       workflow.md#final-step-assemble-the-findings run/check-c.md run/check-e.md run/check-f.md run/check-g.md \
       check-c-structure.md#reads-fails-when-and-severity check-e-profile.md#reads-fails-when-and-severity \
       check-f-scope.md#reads-fails-when-and-severity check-f-scope.md#the-base-revision)" ]; echo $?)"
check "handover: the title's text stays inside the block" \
  "$(awk '/^UNTRUSTED-[0-9a-f]{12} BEGIN$/{exit} /title|body/{f=1} END{exit f}' "$T"; echo $?)"
render_to "$TMP/render-light"
check "render light: the real render-comment.sh states the depth, its reasons and what is out of scope" \
  "$(grep -qF 'Review depth: light. Reasons: `light-docs-only`.' "$TMP/render-light/comment.md" &&
     grep -qF 'Out of scope at this depth, so not unknowns: Check A, Check B, Check D, Check G beyond its claim reading, the plan pass' "$TMP/render-light/comment.md"; echo $?)"
check "render light: the run file carries depth, no gaps and the example counts" \
  "$(q "$RUN/render/run-file.json" '.depth.depth == "light" and .counts == null and .verify_gaps == [] and .examples == {count: 2, skipped: 0, validated: 2}')"
check "render: prints at most 30 lines" "$(lines_ok "$TMP/re.out")"
# The module profile (github-io.md, Handover): the snapshot's tree and gate list go into the task,
# and the reviewer's profile line must match them or nothing is rendered.
STREE="$(printf 'stub' | shasum -a 256 | cut -c1-64)"
cp -R "$SRC/.agents/skills/terraform-module-maintainer" "$TMP/terraform-module-maintainer"
printf '{"id": "in-repo-modules", "dir": ""}\n' > "$RUN/state/module-profile-args.json"
PROFILE_STUB=1 run_rr handover "$RUN" > /dev/null 2>&1
check "handover: a selected profile travels with its tree and gate list" \
  "$(grep -qx 'profile: in-repo-modules' "$T" && grep -qx "Profile tree: $STREE" "$T" &&
     grep -qx 'Gated rules: examples.versions-missing profile.template-drift' "$T" &&
     [ "$(q "$RUN/state/profile.json" '.label == "shipped:in-repo-modules" and .tree == "'"$STREE"'"')" = 0 ]; echo $?)"
printf 'summary: critical:0 high:0 medium:0 low:0\nprofile: shipped:terraform-aws-modules profile_tree_sha256:none\n' > "$TMP/sum-bad.txt"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-bad.txt" --out "$TMP/render-pbad" > "$TMP/rp.out" 2>&1
check "render: a profile line that differs from the handover is refused" \
  "$([ $? = 1 ] && grep -qF 'does not match the handover' "$TMP/rp.out" && [ ! -e "$TMP/render-pbad/comment.md" ]; echo $?)"
printf 'summary: critical:0 high:0 medium:0 low:0\n' > "$TMP/sum-none.txt"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-none.txt" --out "$TMP/render-pnone" > "$TMP/rp.out" 2>&1
check "render: no profile line for a selected profile is refused" "$([ $? = 1 ] && [ ! -e "$TMP/render-pnone/comment.md" ]; echo $?)"
printf 'summary: critical:0 high:0 medium:0 low:0\nprofile: shipped:in-repo-modules profile_tree_sha256:%s\n' "$STREE" > "$TMP/sum-ok.txt"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-ok.txt" --out "$TMP/render-pok" > "$TMP/rp.out" 2>&1
check "render: the matching profile line renders, and the run file carries it" \
  "$([ $? = 0 ] && grep -qF "Profile: \`shipped:in-repo-modules\`, profile_tree_sha256 \`$STREE\`." "$TMP/render-pok/comment.md" &&
     [ "$(q "$RUN/render/run-file.json" '.profile == {label: "shipped:in-repo-modules", tree: "'"$STREE"'"}')" = 0 ]; echo $?)"
# The reviewer's notes are named to the maintainer and reach no output.
printf '[{"rule_id": "Check C", "file": "main.tf", "line": 1, "reason": "note-canary one"}, {"rule_id": "Check A", "file": ".", "line": null, "reason": "note-canary two"}]' > "$RUN/review/notes.json"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-ok.txt" --out "$TMP/render-notes" > "$TMP/rn.out" 2>&1
check "render: the notes of what was not filed are counted and named, and reach no output" \
  "$(grep -qxF "seen, not filed: 2, read $RUN/review/notes.json" "$TMP/rn.out" && [ -f "$TMP/render-notes/comment.md" ] &&
     ! grep -r 'note-canary' "$TMP/render-notes" > /dev/null; echo $?)"
rm -f "$RUN/review/notes.json"
# seen_notes <script>: the function taken from the script, over one notes file of each kind.
seen_notes_case() {
  local d="$TMP/seen" f; rm -rf "$d"; mkdir -p "$d/review"; f="$d/review/notes.json"
  sn() { RUN="$d" bash -c "$(awk '/^seen_notes\(\) \{/ { on = 1 } on { print } on && /^}$/ { exit }' "$1"); seen_notes"; }
  local bad="seen, not filed: $f is not a list of at most 10 notes"
  [ -z "$(sn "$1")" ] || return 1
  echo '[]' > "$f"; [ -z "$(sn "$1")" ] || return 1
  jq -n '[range(10) | {}]' > "$f"; [ "$(sn "$1")" = "seen, not filed: 10, read $f" ] || return 1
  jq -n '[range(11) | {}]' > "$f"; [ "$(sn "$1")" = "$bad" ] || return 1
  echo '{"a": 1}' > "$f"; [ "$(sn "$1")" = "$bad" ] || return 1
  echo '[] []' > "$f"; [ "$(sn "$1")" = "$bad" ] || return 1
  jq -n '[{reason: ("a" * 70000)}]' > "$f"; [ "$(sn "$1")" = "seen, not filed: 1, read $f" ] || return 1
  { printf '[]'; head -c 70000 /dev/zero | tr '\0' ' '; printf '[]'; } > "$f"; [ "$(sn "$1")" = "$bad" ] || return 1
  { printf '[]'; head -c 1048576 /dev/zero | tr '\0' ' '; } > "$f"; [ "$(sn "$1")" = "seen, not filed: $f is over the 1 MiB size cap" ] || return 1
  # A user who can read a file of mode 000 has no unreadable file to show.
  echo '[]' > "$f"; chmod 000 "$f"; [ -r "$f" ] || [ "$(sn "$1")" = "$bad" ] || return 1
  chmod 600 "$f"
  echo '[{}]' > "$d/other.json"; rm -f "$f"; ln -s "$d/other.json" "$f"; [ "$(sn "$1")" = "$bad" ]
}
seen_notes_case "$RR"; check "render: a notes file is counted, an empty or absent one says nothing, and any other shape is named" $?
# seen_render <script>: a render by it names the notes of the run.
seen_render() {
  local o="$TMP/render-seen" out; rm -rf "$o"
  printf '[{}]' > "$RUN/review/notes.json"
  out="$(cd "$TMP/cwd" && "$SH" "$1" render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-ok.txt" --out "$o" 2>&1)"
  rm -f "$RUN/review/notes.json"
  printf '%s\n' "$out" | grep -xF "seen, not filed: 1, read $RUN/review/notes.json" > /dev/null
}
sn_mut() { # name, Perl substitution, case taking the script path
  local d="$TMP/mutate-seen" copy="$SK/review-run-seen-mut.sh" s
  mutation_control "$1" "$3" "$RR" || return 1
  mkdir -p "$d"; cp "$RR" "$d/"
  mutate_files "$1" "$2" "$SK" "$d" review-run.sh || { check "self-check: $1 (invalid mutation)" 1; return 1; }
  cp "$d/review-run.sh" "$copy"
  "$3" "$copy" > /dev/null 2>&1; s=$?
  rm -f "$copy"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
sn_mut "a render that says nothing of the notes" 's/^  seen_notes$/  :/m' seen_render
sn_mut "eleven notes counted" 's/type == "array" and length <= 10\)/type == "array")/' seen_notes_case
sn_mut "two documents of notes counted" 's/if length == 1 and \(\.\[0\] \| type == "array"/if length >= 1 and (.[0] | type == "array"/' seen_notes_case
sn_mut "a linked notes file read" 's/\[ -f "\$f" \] && \[ ! -L "\$f" \] && \[ -r "\$f" \]/[ -f "\$f" ] && [ -r "\$f" ]/' seen_notes_case
sn_mut "an unreadable notes file opened" 's/ && \[ -r "\$f" \]//' seen_notes_case
sn_mut "a notes file over the size cap read" 's/-le 1048576 \] \|\| \{ echo "seen/-le 99999999 ] || { echo "seen/' seen_notes_case
sn_mut "an empty list of notes reported" 's/\[ "\$n" = 0 \] \|\| echo "seen/echo "seen/' seen_notes_case
printf '{"id": "no-such-profile", "dir": ""}\n' > "$RUN/state/module-profile-args.json"
PROFILE_STUB=1 run_rr handover "$RUN" > "$TMP/rp.out" 2>&1
check "handover: an unknown profile id is refused, path-free" "$([ $? = 1 ] && grep -qx 'review-run.sh: profile refused: unknown profile id' "$TMP/rp.out"; echo $?)"
printf '{"id": "in-repo-modules", "dir": ""}\n' > "$RUN/state/module-profile-args.json"
run_rr handover "$RUN" > "$TMP/rp.out" 2>&1
check "handover: a non-default profile with no snapshot is refused" "$([ $? = 1 ] && grep -qF 'profile refused:' "$TMP/rp.out"; echo $?)"
# The default, snapshotted: no profile line, its tree, and the reviewer's line is required.
printf '{"id": "", "dir": ""}\n' > "$RUN/state/module-profile-args.json"
PROFILE_STUB=1 run_rr handover "$RUN" > /dev/null 2>&1
check "handover: the default profile is snapshotted, with no profile line and no gate list" \
  "$(! grep -q '^profile' "$T" && grep -qx "Profile tree: $STREE" "$T" && ! grep -q '^Gated rules:' "$T" &&
     [ "$(q "$RUN/state/profile.json" '.id == "" and .label == "shipped:terraform-aws-modules" and .gated == []')" = 0 ]; echo $?)"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-none.txt" --out "$TMP/render-dnone" > "$TMP/rp.out" 2>&1
check "render: a snapshotted default with no reviewer profile line is refused" "$([ $? = 1 ] && [ ! -e "$TMP/render-dnone/comment.md" ]; echo $?)"
printf 'summary: critical:0 high:0 medium:0 low:0\nprofile: shipped:terraform-aws-modules profile_tree_sha256:%s\n' "$STREE" > "$TMP/sum-dok.txt"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-dok.txt" --out "$TMP/render-dok" > "$TMP/rp.out" 2>&1
check "render: a snapshotted default renders its profile line" \
  "$([ $? = 0 ] && grep -qF "Profile: \`shipped:terraform-aws-modules\`, profile_tree_sha256 \`$STREE\`." "$TMP/render-dok/comment.md"; echo $?)"
printf 'summary: critical:0 high:0 medium:1 low:0\nprofile: refused\n' > "$TMP/sum-ref.txt"
printf '[{"id": "F-001", "rule_id": "review.check-not-run", "severity": "MEDIUM", "file": ".", "line": null, "summary": "profile refused: profile tree changed", "suggested_fix": "Run the review again."}]\n' > "$TMP/f-ref.json"
run_rr render "$RUN" --findings "$TMP/f-ref.json" --assessment "$TMP/a0.txt" --summary "$TMP/sum-ref.txt" --out "$TMP/render-ref" > "$TMP/rp.out" 2>&1
check "render: a reviewer that refused the profile shows the refusal, not a mismatch" \
  "$([ $? = 1 ] && grep -qF 'the reviewer refused the profile (profile refused: profile tree changed)' "$TMP/rp.out" && [ ! -e "$TMP/render-ref/comment.md" ]; echo $?)"
# --module-profile-dir: a custom profile outside every checkout, and each refusal.
RT="$(cd "$TMP" && pwd -P)"
mkdir -p "$RT/custom" && cp -R "$SRC/.agents/skills/terraform-module-maintainer/profiles/in-repo-modules/." "$RT/custom/"
pdir() { jq -n --arg d "$1" '{id: "", dir: $d}' > "$RUN/state/module-profile-args.json"; PROFILE_STUB=1 run_rr handover "$RUN" > "$TMP/rp.out" 2>&1; }
pdir "$RT/custom"
check "handover: a custom profile is labelled custom, with its profile-dir line and tree" \
  "$(grep -qx "profile-dir: $RT/custom" "$T" && grep -qx "Profile tree: $STREE" "$T" &&
     [ "$(q "$RUN/state/profile.json" '.label == "custom" and .tree == "'"$STREE"'"')" = 0 ]; echo $?)"
mkdir -p "$RUN/inside"; cp -R "$RT/custom/." "$RUN/inside/"
pdir "$RUN/inside"
check "handover: a profile-dir inside the run is refused" "$([ $? = 1 ] && grep -qF 'profile-dir lies inside the workspace or a checkout' "$TMP/rp.out"; echo $?)"
mkdir -p "$RT/co/.git" "$RT/co/prof"; cp -R "$RT/custom/." "$RT/co/prof/"
pdir "$RT/co/prof"
check "handover: a profile-dir under a git checkout is refused" "$([ $? = 1 ] && grep -qF 'profile-dir lies inside the workspace or a checkout' "$TMP/rp.out"; echo $?)"
mkdir -p "$RT/locked"; chmod 000 "$RT/locked"
pdir "$RT/locked/prof"
check "handover: a profile-dir that cannot be entered is refused" "$([ $? = 1 ] && grep -qx 'review-run.sh: profile refused: profile snapshot failed' "$TMP/rp.out"; echo $?)"
chmod 700 "$RT/locked"
ln -s "$RT/custom" "$RT/linked"
pdir "$RT/linked"
check "handover: a profile-dir that is a symbolic link is refused" "$([ $? = 1 ] && grep -qx 'review-run.sh: profile refused: profile snapshot failed' "$TMP/rp.out"; echo $?)"
check "handover: no refusal names a path" "$(! grep -qF "$RT" "$TMP/rp.out"; echo $?)"
printf '{"id": "in-repo-modules", "dir": ""}\n' > "$RUN/state/module-profile-args.json"
run_rr handover "$RUN" > "$TMP/rp.out" 2>&1
check "handover: a relaxing profile with no snapshot gets the relaxing refusal" \
  "$([ $? = 1 ] && grep -qx 'review-run.sh: profile refused: profile relaxes, and mtf-facts has no profile-check or in_repo_downgrade' "$TMP/rp.out"; echo $?)"
check "prepare: a profile-dir with a newline is a usage error" \
  "$(run_rr prepare --repo a/b --pr 1 --module-profile-dir "$(printf '/a\nb')" > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
printf '{"id": "", "dir": ""}\n' > "$RUN/state/module-profile-args.json"
rm -rf "$TMP/terraform-module-maintainer"
run_rr handover "$RUN" > "$TMP/ho.out"
# Any edit of depth.json after prepare, raising it included, stops the run.
jq '.depth = "deep"' "$RUN/depth.json" > "$TMP/d.json"; cp "$RUN/depth.json" "$TMP/depth-keep.json"
cp "$TMP/d.json" "$RUN/depth.json"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render5" > "$TMP/re5.out" 2>&1
check "depth.json edited after prepare is refused and stops the run" \
  "$([ $? = 1 ] && [ ! -e "$TMP/render5/comment.md" ] && grep -q 'differs from the depth this run computed' "$RUN/state/stop"; echo $?)"
cp "$TMP/depth-keep.json" "$RUN/depth.json"
check "a stopped run stays stopped, even with depth.json put back" "$(run_rr handover "$RUN" > /dev/null 2>&1; [ $? = 1 ]; echo $?)"
check "after every subcommand nothing in a host string ran" "$(no_stray)"
run_rr cleanup "$RUN" > /dev/null
check "cleanup: the run directory is gone, a stopped run included" "$([ ! -e "$RUN" ]; echo $?)"

# The wrapper evidence: ladder runs behaviour-pass.sh wrappers on the clone at the head before
# eval and hands eval its file; the handover states each line in the grammar as a host fact line
# before the untrusted block; a file with a line outside the grammar crosses no line, as eval
# reads it as no evidence.
t_wrap_rr() {
  prep
  WRAP_STUB="$(printf 'wrappers/versions.tf derived\nwrappers/x/versions.tf maybe $(touch x)')" full
  run_rr handover "$RUN" > /dev/null 2>&1 || return 1
  ! grep -q '^Wrapper versions: \|maybe' "$RUN/handover/task.md" || { echo "a file outside the grammar crossed"; return 1; }
  run_rr cleanup "$RUN" > /dev/null
  prep; : > "$STUB_LOG"
  WRAP_STUB="$(printf 'wrappers/sub/versions.tf unknown no pin\nwrappers/versions.tf derived')" full
  run_rr handover "$RUN" > /dev/null 2>&1 || return 1
  local T="$RUN/handover/task.md" w e
  w="$(grep -n -m1 -xF "behaviour wrappers --clone $RUN/clone --head $HEADC --diff $RUN/host/files.json --prefix  --out $RUN/behaviour" "$STUB_LOG" | cut -d: -f1)"
  e="$(grep -n -m1 -F "behaviour eval " "$STUB_LOG" | cut -d: -f1)"
  [ -n "$w" ] && [ -n "$e" ] && [ "$w" -lt "$e" ] || { echo "the wrappers step before eval"; return 1; }
  sed -n "${e}p" "$STUB_LOG" | grep -qF -- "--wrappers $RUN/behaviour/wrappers.txt" || { echo "eval without --wrappers"; return 1; }
  [ "$(grep '^Wrapper versions: ' "$T")" = "$(printf 'Wrapper versions: wrappers/sub/versions.tf unknown no pin\nWrapper versions: wrappers/versions.tf derived')" ] &&
    awk '/^Wrapper versions: /{w=NR} /^UNTRUSTED-[0-9a-f]{12} BEGIN$/{b=NR} END{exit !(w && w < b)}' "$T" || { echo "task lines"; return 1; }
  run_rr cleanup "$RUN" > /dev/null
}
t_wrap_rr; check "wrappers: ladder runs the wrappers step before eval and passes its file; handover states its grammar lines before the block" $?
check "wrappers: nothing in the stub's lines ran" "$(no_stray)"
wrap_mut() { # name, perl substitution: a weakened copy of review-run.sh must fail t_wrap_rr
  local keep="$RR" s; perl -0pe "$2" "$RR" > "$SK/review-run-wmut.sh"
  if cmp -s "$RR" "$SK/review-run-wmut.sh"; then check "self-check: wrappers mutation $1 changes the script" 1; return; fi
  RR="$SK/review-run-wmut.sh"; t_wrap_rr > /dev/null 2>&1; s=$?; RR="$keep"
  [ -z "${RUN:-}" ] || [ ! -d "$RUN" ] || run_rr cleanup "$RUN" > /dev/null 2>&1
  check "self-check: wrappers mutation $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
wrap_mut "the grammar check dropped" 's/ &&\n        ! grep -qvE "\$WRAP_LINE_RE" "\$RUN\/behaviour\/wrappers\.txt"; then/; then/'
wrap_mut "the file not passed to eval" 's/\$\{wr\[\@\]\+"\$\{wr\[\@\]\}"\} > \/dev\/null 2> "\$RUN\/state\/eval\.err"/> \/dev\/null 2> "\$RUN\/state\/eval.err"/'
wrap_mut "the wrappers step not run" 's/  bash "\$HERE\/behaviour-pass\.sh" wrappers [^\n]*\n[^\n]*\n/  :\n/'

# Lowering the depth: a deep run whose depth.json is edited to light is refused.
DEPTH_STUB=deep prep
jq '.depth = "light" | .reasons = ["light-docs-only"]' "$RUN/depth.json" > "$TMP/d.json" && cp "$TMP/d.json" "$RUN/depth.json"
run_rr verify "$RUN" > "$TMP/v.out" 2>&1
check "depth.json lowered to light is refused before any step" "$([ $? = 1 ] && [ ! -e "$RUN/verify.json" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

# The README evidence: handover runs readme-regions.sh on the clone at the head and states each
# line in its grammar as a host fact line before the untrusted block; a file with a line outside
# the grammar crosses no line, and a triage run neither runs the step nor states a line.
t_regions_rr() {
  prep; full
  REGIONS_STUB="$(printf 'README.md generated\nmodules/x/README.md maybe $(touch x)')" run_rr handover "$RUN" > /dev/null 2>&1 || return 1
  ! grep -q '^README regions: \|maybe' "$RUN/handover/task.md" || { echo "a file outside the grammar crossed"; return 1; }
  : > "$STUB_LOG"
  REGIONS_STUB="$(printf 'README.md generated\nmodules/x/README.md unknown version mismatch')" run_rr handover "$RUN" > /dev/null 2>&1 || return 1
  local T="$RUN/handover/task.md"
  grep -qxF "regions --clone $RUN/clone --head $HEADC --diff $RUN/host/files.json --prefix  --out $RUN/readme" "$STUB_LOG" ||
    { echo "the step's arguments"; return 1; }
  [ "$(grep '^README regions: ' "$T")" = "$(printf 'README regions: README.md generated\nREADME regions: modules/x/README.md unknown version mismatch')" ] &&
    awk '/^README regions: /{w=NR} /^UNTRUSTED-[0-9a-f]{12} BEGIN$/{b=NR} END{exit !(w && w < b)}' "$T" || { echo "task lines"; return 1; }
  run_rr cleanup "$RUN" > /dev/null
  prep --triage; : > "$STUB_LOG"
  REGIONS_STUB='README.md generated' run_rr handover "$RUN" > /dev/null 2>&1 || { echo "triage handover"; return 1; }
  ! grep -q '^regions ' "$STUB_LOG" && ! grep -q '^README regions: ' "$RUN/handover/task.md" || { echo "triage"; return 1; }
  run_rr cleanup "$RUN" > /dev/null
}
t_regions_rr; check "readme regions: handover runs the step and states its grammar lines before the block, none in triage" $?
check "readme regions: nothing in the stub's lines ran" "$(no_stray)"
regions_mut() { # name, perl substitution: a weakened copy of review-run.sh must fail t_regions_rr
  local keep="$RR" s; perl -0pe "$2" "$RR" > "$SK/review-run-rmut.sh"
  if cmp -s "$RR" "$SK/review-run-rmut.sh"; then check "self-check: readme regions mutation $1 changes the script" 1; return; fi
  RR="$SK/review-run-rmut.sh"; t_regions_rr > /dev/null 2>&1; s=$?; RR="$keep"
  [ -z "${RUN:-}" ] || [ ! -d "$RUN" ] || run_rr cleanup "$RUN" > /dev/null 2>&1
  check "self-check: readme regions mutation $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
regions_mut "the grammar check dropped" 's/ &&\n        ! grep -qvE "\$REGION_LINE_RE" "\$RUN\/readme\/regions\.txt"; then/; then/'
regions_mut "the step not run" 's/  \[ "\$TRIAGE" = true \] \|\| readme_regions\n//'
regions_mut "the step run in triage" 's/  \[ "\$TRIAGE" = true \] \|\| readme_regions\n/  readme_regions\n/'

# A failed validate at light escalates; a failed escalation stops the run.
prep
touch "$RUN/clone/examples/one/validate.fail"
run_rr verify "$RUN" > "$TMP/v.out"
check "verify: a failed validate at light escalates to deep and re-pins depth.json" \
  "$(grep -q '^depth: escalated to deep (deep-validate-failed)$' "$TMP/v.out" && [ "$(jq -r .depth "$RUN/depth.json")" = deep ] &&
     [ "$(cat "$RUN/state/depth.sha256")" = "$(shasum -a 256 < "$RUN/depth.json" | cut -d' ' -f1)" ]; echo $?)"
check "verify: prints at most 30 lines" "$(lines_ok "$TMP/v.out")"
run_rr plan "$RUN" > /dev/null; run_rr ladder "$RUN" > /dev/null
run_rr handover "$RUN" > "$TMP/ho.out" 2>&1
check "handover at deep without schema is refused" "$([ $? = 1 ] && grep -q 'at deep needs schema first' "$TMP/ho.out"; echo $?)"
with_tf run_rr schema "$RUN" > "$TMP/s.out"
check "schema at deep: a failure leaves no sheets and no escalation" \
  "$(grep -q '^schema: no fact sheets at depth deep (reason overflow)' "$TMP/s.out" && ! grep -q escalated "$TMP/s.out"; echo $?)"
run_rr handover "$RUN" > /dev/null
check "handover at deep with no sheets names none" "$(! grep -q '^Provider fact sheets:' "$RUN/handover/task.md"; echo $?)"
check "handover: the failed validate crosses with its decisive line" \
  "$(grep -q '^examples/one (all): terraform init -backend=false exit 0, terraform validate exit 1: Error: stub failure; at the merge base: new under this change$' "$RUN/handover/record.txt"; echo $?)"
render_to "$TMP/render3"
check "render: an escalated run renders depth deep with its reason" \
  "$(grep -qF 'Review depth: deep. Reasons: `deep-validate-failed`.' "$TMP/render3/comment.md"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
prep
touch "$RUN/clone/examples/one/validate.fail" "$RUN/depth.json.tmp"
run_rr verify "$RUN" > "$TMP/v.out" 2>&1
check "a failed escalation stops the run" "$([ $? = 1 ] && grep -q 'depth.sh escalate failed' "$RUN/state/stop"; echo $?)"
rm -f "$RUN/depth.json.tmp"
check "a stopped run refuses plan, handover and render" \
  "$(run_rr plan "$RUN" > /dev/null 2>&1; a=$?; run_rr handover "$RUN" > /dev/null 2>&1; b=$?; render_to "$TMP/render6"; c=$?
     [ "$a$b$c" = 111 ] && [ ! -e "$TMP/render6/comment.md" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

# --- 3. focused: schema first, out-of-scope validate failures, the handover's depth.sh verify --------
DEPTH_STUB=focused prep
full
run_rr handover "$RUN" > "$TMP/ho.out" 2>&1
check "handover at focused without schema is refused" "$([ $? = 1 ] && grep -q 'needs schema first' "$TMP/ho.out" && [ ! -e "$RUN/handover" ]; echo $?)"
check "render at focused without schema is refused" "$(render_to "$TMP/render7"; [ $? = 1 ] && [ ! -e "$TMP/render7/comment.md" ]; echo $?)"
SCHEMA_STUB=ok with_tf run_rr schema "$RUN" > "$TMP/s.out"
run_rr handover "$RUN" > /dev/null
check "handover at focused after schema names the fact sheets" "$(grep -qx "Provider fact sheets: $RUN/facts" "$RUN/handover/task.md"; echo $?)"
check "handover at focused after schema names the schema handoff" \
  "$(grep -qx "Schema handoff: $RUN/schema-handoff/schema-handoff.json.gz" "$RUN/handover/task.md" && grep -qE '^schema: handoff written, 1 directories, 1 provider schemas \([0-9]+s\)$' "$TMP/s.out"; echo $?)"
check "schema: the handoff gets the head, the bound merge base and one token per .tf blob of each" \
  "$(mb="$(jq -r .binding.merge_base "$RUN/depth.json")"; l="$(grep '^schema-env ' "$STUB_LOG" | tail -n 1)"
     n=0; for c in "$(git -C "$RUN/clone" rev-parse HEAD)" "$mb"; do n=$((n + $(git -C "$RUN/clone" ls-tree -r --name-only "$c" | grep -c '\.tf$'))); done
     set -- $l; [ "$2" = "$(git -C "$RUN/clone" rev-parse HEAD)" ] && [ "$3" = "$mb" ] && [ $(($# - 3)) = "$n" ] && [ "$n" -gt 0 ] &&
     t="$4" && f="${t#*:*:}" && [ "${t%%:*}" = "$2" ] &&
     [ "$(cut -d: -f2 <<< "$t")" = "$(git -C "$RUN/clone" cat-file blob "$2:$f" | shasum -a 256 | cut -d' ' -f1)" ]; echo $?)"
check "schema: the pass gets the mirror cache under the user's cache directory" \
  "$([ "$(grep '^schema-cache ' "$STUB_LOG" | tail -n 1)" = "schema-cache $XDG_CACHE_HOME/modulestf/schema-mirror" ]; echo $?)"
check "schema: its source lines cross in the verification record, checked against their grammar" \
  "$(grep -qx "schema pass: source modulestf/terraform-schema-mirror hashicorp_aws-v6.1.0 $(printf 'ab%.0s' $(seq 32))" "$RUN/handover/record.txt" &&
     [ "$(grep -c '^schema pass: source ' "$RUN/handover/record.txt")" = 1 ]; echo $?)"
render_to "$TMP/render-focused"
check "render focused: the real render-comment.sh states the depth and the out-of-scope checks and example" \
  "$(grep -qF 'Review depth: focused. Reasons: `focused-within-limits`.' "$TMP/render-focused/comment.md" &&
     grep -qF 'Out of scope at this depth, so not unknowns: Check B, ' "$TMP/render-focused/comment.md" &&
     grep -q 'examples/two' "$TMP/render-focused/comment.md"; echo $?)"
rm -rf "$RUN/facts"
SCHEMA_STUB=overflow with_tf run_rr schema "$RUN" > "$TMP/s.out" 2>&1
check "an escalation after the handover is refused and stops the run" \
  "$([ $? = 1 ] && grep -q 'escalation after the handover' "$RUN/state/stop" && [ "$(jq -r .depth "$RUN/depth.json")" = focused ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=focused prep
with_tf run_rr schema "$RUN" > "$TMP/s.out"
check "schema: an escalation at focused sets depth deep with its reason" \
  "$(grep -q '^depth: escalated to deep (deep-schema-overflow)$' "$TMP/s.out" && grep -qE '^schema: escalated to deep \(reason overflow\) \([0-9]+s\)$' "$TMP/s.out" && grep -q "^schema $RUN/depth.json $RUN/facts $RUN/schema-work $RUN/schema-handoff\$" "$STUB_LOG"; echo $?)"
check "schema: an escalation removes the handoff with the fact sheets" "$([ ! -e "$RUN/schema-handoff" ] && [ ! -e "$RUN/facts" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=focused prep
SCHEMA_STUB=ok with_tf run_rr schema "$RUN" > /dev/null
touch "$RUN/clone/examples/two/validate.fail"
run_rr verify "$RUN" > "$TMP/v.out"
check "verify: a new validate failure in an out-of-scope example escalates a focused run" \
  "$(grep -q '^depth: escalated to deep (deep-validate-failed)$' "$TMP/v.out" && [ "$(q "$RUN/depth.json" '.examples_out_of_scope == []')" = 0 ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=deep prep
SCHEMA_STUB=deeppartial with_tf run_rr schema "$RUN" > "$TMP/s.out"
check "schema at deep: a deep partial line is a success, its source lines recorded" \
  "$(grep -q '^schema: schema pass: deep partial page' "$TMP/s.out" && [ "$(cat "$RUN/state/schema")" = ok ] && [ -f "$RUN/facts/missing.json" ] &&
     [ "$(grep -c . "$RUN/state/schema-sources.txt")" = 1 ]; echo $?)"
check "schema at deep: every reason is printed with its count, so none hides another" \
  "$([ "$(grep -cE '^schema: reason (http_error 5|not_in_mirror 2)( \([0-9]+s\))?$' "$TMP/s.out")" = 2 ]; echo $?)"
full; run_rr handover "$RUN" > /dev/null
check "schema at deep: partial sheets are named in the handover" "$(grep -qx "Provider fact sheets: $RUN/facts" "$RUN/handover/task.md"; echo $?)"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=focused prep
SCHEMA_STUB=lag with_tf run_rr schema "$RUN" > "$TMP/s.out"
check "schema: a latest the mirror lacked is recorded in its grammar alone, a line outside it is not" \
  "$(grep -qE '^schema: latest_not_mirrored hashicorp/aws 6[.]74[.]0( \([0-9]+s\))?$' "$TMP/s.out" && [ "$(grep -c 'latest_not_mirrored' "$TMP/s.out")" = 1 ] &&
     [ "$(cat "$RUN/state/schema")" = ok ] && [ "$(cat "$RUN/state/schema-lnm.txt")" = 'schema pass: latest_not_mirrored hashicorp/aws 6.74.0' ]; echo $?)"
full; run_rr handover "$RUN" > /dev/null
check "schema: the latest not mirrored is a fact line of the task, before the untrusted block, and a line of the record" \
  "$(grep -qx 'Latest not mirrored: hashicorp/aws 6.74.0' "$RUN/handover/task.md" && [ "$(grep -c '^Latest not mirrored: ' "$RUN/handover/task.md")" = 1 ] &&
     [ "$(grep -n '^Latest not mirrored: ' "$RUN/handover/task.md" | head -n 1 | cut -d: -f1)" -lt "$(grep -nE '^UNTRUSTED-[0-9a-f]{12} BEGIN$' "$RUN/handover/task.md" | head -n 1 | cut -d: -f1)" ] &&
     grep -qx 'schema pass: latest_not_mirrored hashicorp/aws 6.74.0' "$RUN/handover/record.txt"; echo $?)"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=focused prep
SCHEMA_STUB=badsource with_tf run_rr schema "$RUN" > "$TMP/s.out"
check "schema: a source line outside its grammar escalates and nothing of it is recorded" \
  "$(grep -q '^depth: escalated to deep (deep-schema-source-line)$' "$TMP/s.out" && [ ! -e "$RUN/state/schema-sources.txt" ] && [ ! -e "$RUN/facts" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

# The provider floors of the run file (verdict.md, Provider floor changes): each directory and
# provider whose floor moved, read when both versions were published and none is missing, bound
# to the head and the merge base the depth was bound to; a provider not resolved, its old floor
# or its source, gives an entry never read, so a read one beside it clears nothing.
DEPTH_STUB=deep prep
SCHEMA_STUB=floors with_tf run_rr schema "$RUN" > /dev/null
full; run_rr handover "$RUN" > /dev/null; render_to "$TMP/render-fl"
check "render: the run file's floors from versions.json and missing.json" "$(jq -e --arg h "$(git -C "$RUN/clone" rev-parse HEAD)" --arg b "$(jq -r .binding.merge_base "$RUN/depth.json")" '
  .floors == {head_sha: $h, base_sha: $b, dirs: [
    {dir: ".", provider: null, old_floor: null, floor: null, read: false},
    {dir: ".", provider: "hashicorp/aws", old_floor: "6.42.0", floor: "6.44.0", read: true},
    {dir: ".", provider: "hashicorp/random", old_floor: "3.1.0", floor: "3.6.0", read: false},
    {dir: "modules/w", provider: "hashicorp/aws", old_floor: "6.42.0", floor: "6.44.0", read: true},
    {dir: "modules/w", provider: "hashicorp/time", old_floor: null, floor: "0.9.0", old_floor_none: "no_entry", read: false},
    {dir: "modules/x", provider: "hashicorp/null", old_floor: "3.1.0", floor: "3.2.0", read: false},
    {dir: "modules/y", provider: "hashicorp/aws", old_floor: null, floor: null, read: false},
    {dir: "modules/y", provider: "hashicorp/random", old_floor: "3.5.0", floor: "3.6.0", read: true},
    {dir: "modules/y", provider: "hashicorp/time", old_floor: null, floor: null, read: false},
    {dir: "modules/y", provider: "hashicorp/tls", old_floor: null, floor: null, read: false},
    {dir: "modules/z", provider: "hashicorp/aws", old_floor: "6.42.0", floor: "6.44.0", read: true},
    {dir: "modules/z", provider: "hashicorp/random", old_floor: null, floor: "3.5.0", old_floor_none: "no_lower_bound", read: true}]}' "$RUN/render/run-file.json" > /dev/null; echo $?)"
run_rr cleanup "$RUN" > /dev/null
DEPTH_STUB=deep prep
SCHEMA_STUB=deeppartial with_tf run_rr schema "$RUN" > /dev/null
full; run_rr handover "$RUN" > /dev/null; render_to "$TMP/render-nofl"
check "render: no versions.json gives the run file no floors" "$(q "$RUN/render/run-file.json" 'has("floors") | not')"
run_rr cleanup "$RUN" > /dev/null
# The run file names the examples whose own plan succeeded, so a covered example whose plan failed as it
# did at the base is not among them (verdict.md, Terraform floors in examples).
rf_planned() { # review-run.sh copy -> the planned key of the run file it builds from a coverage of every kind
  local d="$TMP/rfl"; rm -rf "$d"; mkdir -p "$d"; echo '{"dirs": []}' > "$d/selection.json"; echo '[]' > "$d/skipped.json"
  jq -n '{class: "partial", inert: false, unplanned: [{dir: "examples/d", reason: "budget"}], examples: [
    {dir: "examples/c", head: "planned-no-changes", base: null}, {dir: "examples/b", head: "code-error", base: "reproduces at base"},
    {dir: "examples/a", head: "planned", base: null}, {dir: "examples/d", head: "budget", base: null}]}' > "$d/coverage.json"
  ( export RUN="$d" PREFIX="" TRIAGE=false; bash -c "$(awk '/^build_run_file\(\) \{/ { on = 1 } on { print } on && /^}$/ { exit }' "$1")
    plan_mode() { :; }; floors_of() { return 1; }; needs_tests() { return 1; }; GAPS_JQ='[]'; build_run_file null" ) 2> /dev/null | jq -c '.coverage | [.planned, .class]'
}
t_rf_planned() { [ "$(rf_planned "$1")" = '[["examples/a","examples/c"],"partial"]' ]; }
t_rf_planned "$RR"; check "render: the run file names the examples that planned, and not one that failed as at the base" $?
rmut_checked() { # name, Perl substitution, case taking the script path
  local d="$TMP/mutate-review-run" copy="$SK/review-run-checked-mut.sh" status
  mutation_control "$1" "$3" "$RR" || return 1
  mkdir -p "$d"; cp "$RR" "$d/"
  mutate_files "$1" "$2" "$SK" "$d" review-run.sh ||
    { check "self-check: $1 (invalid mutation)" 1; return 1; }
  cp "$d/review-run.sh" "$copy"
  "$3" "$copy" > /dev/null 2>&1; status=$?
  rm -f "$copy"
  check "self-check: $1 is caught" "$([ "$status" != 0 ]; echo $?)"
}
rmut_checked "every example named as planned" 's/ \| select\(\.head \| IN\(\\"planned\\", \\"planned-no-changes\\"\)\)//' t_rf_planned
DEPTH_STUB=deep prep
SCHEMA_STUB=floorsmany with_tf run_rr schema "$RUN" > /dev/null
full; run_rr handover "$RUN" > /dev/null; render_to "$TMP/render-flmany"
check "render: more than 256 floor entries give no floors, never a cut list" "$(q "$RUN/render/run-file.json" 'has("floors") | not')"
run_rr cleanup "$RUN" > /dev/null

# A module root below the repository root: schema passes it as SCHEMA_ROOT and the inputs
# relative to it, and a copy that does not pass it is caught.
DEPTH_STUB=focused prep
jq '.prefix = "examples"' "$RUN/host/host.json" > "$TMP/host-prefix.json" && cat "$TMP/host-prefix.json" > "$RUN/host/host.json"
root_ok() { # the last schema call had root examples and one token per .tf blob under examples/, relative to it
  local l mb n=0 c t; l="$(grep '^schema-env ' "$STUB_LOG" | tail -n 1)"; mb="$(jq -r .binding.merge_base "$RUN/depth.json")"
  [ "$(grep '^schema-root ' "$STUB_LOG" | tail -n 1)" = 'schema-root examples' ] || return 1
  for c in "$(git -C "$RUN/clone" rev-parse HEAD)" "$mb"; do n=$((n + $(git -C "$RUN/clone" ls-tree -r --name-only "$c" | grep -c '^examples/.*\.tf$'))); done
  set -- $l; shift 3; [ "$#" = "$n" ] && [ "$n" -gt 0 ] || return 1
  for t; do c="${t%%:*}"; f="${t#*:*:}"; [ "$(cut -d: -f2 <<< "$t")" = "$(git -C "$RUN/clone" cat-file blob "$c:examples/$f" | shasum -a 256 | cut -d' ' -f1)" ] || return 1; done
}
SCHEMA_STUB=ok with_tf run_rr schema "$RUN" > /dev/null
check "schema: with module root examples, SCHEMA_ROOT names it and each input is relative to it" "$(root_ok; echo $?)"
sed 's/ SCHEMA_ROOT="\$PREFIX" / /' "$RR" > "$SK/review-run-noroot.sh"
check "self-check: the mutant passes no SCHEMA_ROOT" "$(cmp -s "$RR" "$SK/review-run-noroot.sh"; [ $? = 1 ]; echo $?)"
rm -rf "$RUN/facts" "$RUN/state/schema"
(cd "$TMP/cwd" && SCHEMA_STUB=ok with_tf "$SH" "$SK/review-run-noroot.sh" schema "$RUN") > /dev/null 2>&1
check "self-check: without SCHEMA_ROOT the module root check fails" "$(root_ok; [ $? = 1 ]; echo $?)"
rm -f "$SK/review-run-noroot.sh"
run_rr cleanup "$RUN" > /dev/null

# fetch_git, taken from the script: a core.autocrlf of the user's configuration does not reach a checkout.
crlf() { # script -> 0 when the checked out file keeps its line ending
  local d="$TMP/crlf"; rm -rf "$d"; git init -q "$d/up" && git init -q "$d/c" || return 1
  printf 'a\n' > "$d/up/f"; git -C "$d/up" add f; git -C "$d/up" -c user.name=t -c user.email=t@t commit -qm f
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.autocrlf GIT_CONFIG_VALUE_0=true bash -c "$(sed -n '/^fetch_git() {/,/^}/p' "$1")"'
    fetch_git "$2" fetch -q "$1" HEAD && fetch_git "$2" checkout -q FETCH_HEAD' _ "$d/up" "$d/c" || return 1
  [ "$(wc -c < "$d/c/f" | tr -d ' ')" = 2 ]
}
crlf "$RR"; check "fetch_git: a checkout keeps LF under a global core.autocrlf" $?
sed 's/ -c core.autocrlf=false//' "$RR" > "$TMP/crlf.sh"
crlf "$TMP/crlf.sh"
check "self-check: a checkout that follows core.autocrlf is caught" "$([ $? != 0 ] && ! cmp -s "$RR" "$TMP/crlf.sh"; echo $?)"
# schema_inputs, taken from the script, on a tree with each case of the handoff's file set.
SI="$TMP/si"; mkdir -p "$SI/state" "$SI/clone/a"
(cd "$SI/clone" && git init -q && printf 'x\n' > a/main.tf && printf 'y\n' > run.tf && chmod 755 run.tf &&
  ln -s a/main.tf link.tf && head -c 2097153 /dev/zero > big.tf && head -c 2097152 /dev/zero > max.tf &&
  head -c 1572864 /dev/zero | tr '\0' ' ' > mid.tf &&
  printf 'z\n' > notes.md && git add . && git -c user.name=t -c user.email=t@t commit -qm i)
SIC="$(git -C "$SI/clone" rev-parse HEAD)"
si_fn() { sed -n '/^if command -v sha256sum /p; /^git_in() {/,/^}/p; /^clone_git() /p; /^schema_inputs() {/,/^}/p' "${1:-$RR}"; }
si() { # [script] commit...: the tokens, then "status <n>"
  local f="$RR"; [ -f "${1-}" ] && { f="$1"; shift; }
  bash -c "set -uo pipefail; set -f; $(si_fn "$f")"'; RUN="$1"; shift; schema_inputs "$@"; echo "status $?"' _ "$SI" "$@"
}
sha_of() { git -C "$SI/clone" cat-file blob "$SIC:$1" | shasum -a 256 | cut -d' ' -f1; }
check "schema_inputs: regular .tf blobs of at most 2 MiB, the facts engine's file size cap, 100644 and 100755, no link, no larger blob, no other file" \
  "$([ "$(si "$SIC")" = "$(printf '%s\n' "$SIC:$(sha_of a/main.tf):a/main.tf" "$SIC:$(sha_of max.tf):max.tf" "$SIC:$(sha_of mid.tf):mid.tf" "$SIC:$(sha_of run.tf):run.tf" 'status 0')" ]; echo $?)"
(cd "$SI/clone" && printf 'h\n' > "$(printf 'x.tf\n%s:%s:y' "$SIC" "$(printf 'cd%.0s' $(seq 32))").tf" && git add -A && git -c user.name=t -c user.email=t@t commit -qm n)
SIN="$(git -C "$SI/clone" rev-parse HEAD)"
check "schema_inputs: a path with a newline forges no token and gives no inputs" "$([ "$(si "$SIN")" = 'status 1' ]; echo $?)"
(cd "$SI/clone" && git reset -q --hard "$SIC" && printf 'h\n' > 'my file.tf' && git add -A && git -c user.name=t -c user.email=t@t commit -qm s)
check "schema_inputs: a path with a space gives no inputs" "$([ "$(si "$(git -C "$SI/clone" rev-parse HEAD)")" = 'status 1' ]; echo $?)"
(cd "$SI/clone" && git reset -q --hard "$SIC" && mkdir m && for i in $(seq 596); do printf '%s\n' "$i" > "m/f$i.tf"; done &&
  git add -A && git -c user.name=t -c user.email=t@t commit -qm c)
SIM="$(git -C "$SI/clone" rev-parse HEAD)"
check "schema_inputs: 600 inputs pass, 604 across two commits give none" \
  "$([ "$(si "$SIM" | tail -n 1)" = 'status 0' ] && [ "$(si "$SIM" | wc -l | tr -d ' ')" = 601 ] && [ "$(si "$SIM" "$SIC")" = 'status 1' ]; echo $?)"
check "schema_inputs: a commit that is not in the clone gives no inputs" "$([ "$(si "$(printf 'ef%.0s' $(seq 20))")" = 'status 1' ]; echo $?)"
# A module root below the repository root: only the blobs under it, each path relative to it,
# as the facts engine hashes the workspace it lints; ab/ shares the root's first letter only.
(cd "$SI/clone" && git reset -q --hard "$SIC" && mkdir -p a/b ab && printf 'b\n' > a/b/y.tf && printf 'c\n' > ab/x.tf &&
  git add -A && git -c user.name=t -c user.email=t@t commit -qm r)
SIR="$(git -C "$SI/clone" rev-parse HEAD)"
sha_r() { git -C "$SI/clone" cat-file blob "$SIR:$1" | shasum -a 256 | cut -d' ' -f1; }
check "schema_inputs: with module root a, the blobs under a/ only, relative to it" \
  "$([ "$(PREFIX=a si "$SIR")" = "$(printf '%s\n' "$SIR:$(sha_r a/b/y.tf):b/y.tf" "$SIR:$(sha_r a/main.tf):main.tf" 'status 0')" ]; echo $?)"
check "schema_inputs: with module root a/b, its one blob as y.tf" \
  "$([ "$(PREFIX=a/b si "$SIR")" = "$(printf '%s\n' "$SIR:$(sha_r a/b/y.tf):y.tf" 'status 0')" ]; echo $?)"
check "schema_inputs: a module root absent from a commit gives no token for it and status 0" \
  "$([ "$(PREFIX=c si "$SIR")" = 'status 0' ]; echo $?)"
check "schema_inputs: a bad path outside the module root is no input; one inside it gives none" \
  "$([ "$(PREFIX=a si "$SIN")" = "$(printf '%s\n' "$SIN:$(sha_of a/main.tf):main.tf" 'status 0')" ] && [ "$(si "$SIN")" = 'status 1' ] &&
     (cd "$SI/clone" && git reset -q --hard "$SIC" && printf 'h\n' > 'a/my file.tf' && git add -A && git -c user.name=t -c user.email=t@t commit -qm s) &&
     [ "$(PREFIX=a si "$(git -C "$SI/clone" rev-parse HEAD)")" = 'status 1' ]; echo $?)"
# Negative self-check: each weakened copy must fail the case it weakens.
si_mut() { # name, perl expression, commits as one word, expected output of the original
  local m="$TMP/si-$1.sh"; perl -pe "$2" "$RR" > "$m"
  if cmp -s "$RR" "$m"; then check "self-check: schema_inputs mutation $1 changes the script" 1; return; fi
  check "self-check: schema_inputs mutation $1 is caught" "$([ "$(si "$m" $3)" != "$4" ]; echo $?)"
}
si_mut no-size 's/\]\] && \[ "\$s" -le 2097152 \] \|\| continue$/]] || continue/' "$SIC" "$(si "$SIC")"
# The cap of 1 MiB the gate had before the facts engine raised its own: a 1.5 MiB .tf blob is left out,
# so the handoff tree hash would not match the one the engine computes for the same tree.
si_mut one-mib 's/\]\] && \[ "\$s" -le 2097152 \] \|\| continue$/]] && [ "\$s" -le 1048576 ] || continue/' "$SIC" "$(si "$SIC")"
si_mut no-mode 's/\^100\(644\|755\)\$/^[0-9]+\$/' "$SIC" "$(si "$SIC")"
si_mut no-charset 's/\[\[ "\$p" =~ \^\[A-Za-z0-9\._\/-\]\+\$ && /[[ /' "$SIN" 'status 1'
si_root_mut() { # name, perl expression: a weakened copy must change the module root a tokens
  local m="$TMP/si-$1.sh"; perl -pe "$2" "$RR" > "$m"
  if cmp -s "$RR" "$m"; then check "self-check: schema_inputs mutation $1 changes the script" 1; return; fi
  check "self-check: schema_inputs mutation $1 is caught" "$([ "$(PREFIX=a si "$m" "$SIR")" != "$(PREFIX=a si "$SIR")" ]; echo $?)"
}
si_root_mut no-root-filter 's/\[\[ "\$p" == "\$r"\* \]\] \|\| continue; //'
si_root_mut no-root-strip 's/; p="\$\{p#"\$r"\}"; fi$/; fi/'
si_root_mut no-root-slash 's/r="\$\{PREFIX:\+\$PREFIX\/\}"/r="\${PREFIX:+\$PREFIX}"/'
si_mut no-cap 's/\[ "\$n" -le 600 \] && //' "$SIM $SIC" 'status 1'

# The handover's depth.sh verify, and a mutation without it: a head moved after prepare is caught.
DEPTH_STUB=focused prep
SCHEMA_STUB=ok with_tf run_rr schema "$RUN" > /dev/null; full
git -C "$RUN/clone" -c user.name=t -c user.email=t@t commit -q --allow-empty -m moved
run_rr handover "$RUN" > "$TMP/ho.out" 2>&1
check "handover: depth.sh verify refuses a head that moved after prepare" "$([ $? = 1 ] && [ ! -e "$RUN/handover/task.md" ]; echo $?)"
sed '/^cmd_handover() {/,/^}/{/depth.sh" verify/,/fail "depth.sh verify/c\
    :
}' "$RR" > "$SK/review-run-mutant.sh"
check "self-check: the mutant has no depth.sh verify in handover" \
  "$(sed -n '/^cmd_handover() {/,/^}/p' "$SK/review-run-mutant.sh" | grep -q 'depth.sh" verify'; [ $? = 1 ]; echo $?)"
(cd "$TMP/cwd" && bash "$SK/review-run-mutant.sh" handover "$RUN") > /dev/null 2>&1
check "self-check: without the call the moved head would reach the reviewer" "$([ -f "$RUN/handover/task.md" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

# A named profile whose plan pass leaves no record never reads as "no AWS profile named".
for rc in 2 1; do
  DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
  run_rr verify "$RUN" > /dev/null; PLAN_STUB_RC=$rc run_rr plan "$RUN" > "$TMP/pl.out"
  want="plan pass did not run: $([ "$rc" = 2 ] && echo refused || echo failed)"
  check "plan: a plan pass that exits $rc with no record gives '$want'" \
    "$([ "$(jq -r '[.unplanned[].reason] | unique | join(",")' "$RUN/coverage.json")" = "$want" ] && grep -qE "^plan: $want \([0-9]+s\)\$" "$TMP/pl.out"; echo $?)"
  run_rr cleanup "$RUN" > /dev/null
done

# plan --not-run and ladder --not-run (review-run-details.md, Steps Not Run): the step is recorded as not
# run with its token, nothing of it runs, ladder still runs after a plan not run, and handover and
# render proceed to an inconclusive review. A token outside the list is a usage error.
nr_rr() { # review-run.sh copy -> 0 when every rule holds
  local n l
  DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
  (cd "$TMP/cwd" && "$SH" "$1" verify "$RUN") > /dev/null 2>&1
  (cd "$TMP/cwd" && "$SH" "$1" schema "$RUN") > /dev/null 2>&1
  (cd "$TMP/cwd" && "$SH" "$1" plan "$RUN" --not-run lunch) > /dev/null 2>&1; [ $? = 2 ] && [ ! -e "$RUN/coverage.json" ] || return 1
  n="$(wc -l < "$STUB_LOG")"
  (cd "$TMP/cwd" && "$SH" "$1" plan "$RUN" --not-run disk) > "$TMP/nr-pl.out" 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" handover "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/nr-render") > /dev/null 2>&1 || return 1
  l="$(tail -n +"$((n + 1))" "$STUB_LOG")"
  ! printf '%s\n' "$l" | grep -q '^plan-pass plan ' && printf '%s\n' "$l" | grep -q '^ladder run ' &&
    printf '%s\n' "$l" | grep '^behaviour eval ' | grep -qE -- '--plan-diff [^ ]*/coverage\.json( |$)' &&
    grep -qE '^plan: plan pass not run: disk \([0-9]+s\)$' "$TMP/nr-pl.out" && [ ! -e "$RUN/state/plan" ] &&
    [ "$(jq -r '[.unplanned[].reason] | unique | join(",")' "$RUN/coverage.json")" = "plan pass not run: disk" ] &&
    [ "$(jq -r .verdict "$TMP/nr-render/result.json")" = "not approved" ] &&
    grep -qF 'were not planned: plan pass not run: disk.' "$TMP/nr-render/comment.md" || return 1
  run_rr cleanup "$RUN" > /dev/null; rm -rf "$TMP/nr-render"
  DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
  (cd "$TMP/cwd" && "$SH" "$1" verify "$RUN") > /dev/null 2>&1
  (cd "$TMP/cwd" && "$SH" "$1" schema "$RUN") > /dev/null 2>&1
  (cd "$TMP/cwd" && "$SH" "$1" plan "$RUN") > /dev/null 2>&1
  n="$(wc -l < "$STUB_LOG")"
  (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN" --not-run time) > "$TMP/nr-l.out" 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN") > "$TMP/nr-l2.out" 2>&1; [ $? = 1 ] || return 1
  (cd "$TMP/cwd" && "$SH" "$1" handover "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/nr-render") > /dev/null 2>&1 || return 1
  l="$(tail -n +"$((n + 1))" "$STUB_LOG")"
  ! printf '%s\n' "$l" | grep -qE '^(ladder run|behaviour eval) ' && grep -q 'ladder already ran' "$TMP/nr-l2.out" &&
    grep -qE '^behaviour: not run: ladder not run: time \([0-9]+s\)$' "$TMP/nr-l.out" &&
    [ "$(q "$RUN/behaviour/run-behaviour.json" '. == {status: "not-run", reason: "ladder not run: time", triggers: [], claims: [], capped: 0}')" = 0 ] &&
    grep -qxF 'behaviour: not run: ladder not run: time' "$RUN/handover/record.txt" &&
    [ "$(q "$RUN/facts-stats.json" '.fallbacks.behaviour_not_run == true')" = 0 ] &&
    [ "$(jq -r .verdict "$TMP/nr-render/result.json")" = "not approved" ] &&
    grep -qxF -- '- Behaviour check: ladder not run: time, so no change was classified or verified.' "$TMP/nr-render/comment.md" || return 1
  run_rr cleanup "$RUN" > /dev/null; rm -rf "$TMP/nr-render"
}
nr2_rr() { # review-run.sh copy -> 0 when a step that ran refuses its --not-run
  DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
  (cd "$TMP/cwd" && "$SH" "$1" verify "$RUN") > /dev/null 2>&1
  (cd "$TMP/cwd" && "$SH" "$1" plan "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" plan "$RUN" --not-run disk) > "$TMP/nr2-pl.out" 2>&1; [ $? = 1 ] || return 1
  (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN" --not-run time) > "$TMP/nr2-l.out" 2>&1; [ $? = 1 ] || return 1
  grep -q 'plan already ran' "$TMP/nr2-pl.out" && grep -q 'ladder already ran' "$TMP/nr2-l.out" &&
    [ "$(q "$RUN/behaviour/run-behaviour.json" '.status == "ran"')" = 0 ] || return 1
  run_rr cleanup "$RUN" > /dev/null
}
nr2_rr "$RR"; check "not run: plan --not-run after a plan and ladder --not-run after a ladder are refused" $?
run_rr cleanup "$RUN" > /dev/null 2>&1
nr2_mut() { # name, perl substitution
  perl -0pe "$2" "$RR" > "$SK/review-run-nr.sh"
  check "self-check: $1 is caught" "$( ! cmp -s "$RR" "$SK/review-run-nr.sh" && ! nr2_rr "$SK/review-run-nr.sh"; echo $?)"
  run_rr cleanup "$RUN" > /dev/null 2>&1
}
nr2_mut "plan --not-run over a plan that ran" 's/\n  \[ ! -e "\$RUN\/coverage\.json" \] \|\| fail "plan already ran in this run"//'
nr2_mut "ladder --not-run over a ladder that ran" 's/\n    \[ ! -e "\$RUN\/behaviour\/run-behaviour\.json" \] && \[ ! -e "\$RUN\/behaviour\/record\.txt" \] \|\| fail "ladder already ran in this run"//'
nr_rr "$RR"; check "not run: plan and ladder --not-run record the step with its token, ladder runs after a plan not run, and the render is inconclusive" $?
run_rr cleanup "$RUN" > /dev/null 2>&1; rm -rf "$TMP/nr-render"
nr_mut() { # name, perl substitution
  perl -0pe "$2" "$RR" > "$SK/review-run-nr.sh"
  check "self-check: $1 is caught" "$( ! cmp -s "$RR" "$SK/review-run-nr.sh" && ! nr_rr "$SK/review-run-nr.sh"; echo $?)"
  run_rr cleanup "$RUN" > /dev/null 2>&1; rm -rf "$TMP/nr-render"
}
nr_mut "plan --not-run ignored" 's/if \[ -n "\$NOT_RUN" \]; then missed="plan pass not run: \$NOT_RUN"; note plan-not-run "\$NOT_RUN"\n  elif/if/'
nr_mut "ladder --not-run still runs the step" 's/(tee "\$RUN\/behaviour\/record\.txt"\n    facts_totals\n)    return 0\n/$1/'
nr_mut "a token outside the list taken" 's/\*\) die "--not-run takes one of: \$NOT_RUN_TOKENS" ;;/*) NOT_RUN="\$2" ;;/'
nr_mut "ladder over a ladder not run" 's/\n  \[ ! -e "\$RUN\/state\/ladder-not-run" \] \|\| fail "ladder already ran in this run"//'
nr_mut "no facts stats after a ladder not run" 's/(tee "\$RUN\/behaviour\/record\.txt"\n)    facts_totals\n/$1/'
nr_mut "ladder blocked by a plan not run" 's/\[ -f "\$RUN\/coverage\.json" \] \|\| fail "ladder needs plan first"/[ -f "\$RUN\/state\/plan" ] || fail "ladder needs plan first"/'

# A failed runner snapshot never falls back to laptop mode (plan-pass.md, Runner or laptop):
# the plan pass does not run, coverage records "plan pass did not run: failed", and render is
# inconclusive; laptop mode stays available when selected for a host check (docker or aws).
mkdir -p "$TMP/snap-bin"
REAL_CP="$(command -v cp)"
printf '#!/bin/sh\nexit 0\n' > "$TMP/snap-bin/docker"
printf '#!/bin/sh\necho "${AWS_STUB_VER:-aws-cli/2.15.0 Python/3.11.6}"\n' > "$TMP/snap-bin/aws"
cat > "$TMP/snap-bin/cp" <<EOF
#!/bin/sh
if [ "\${SNAP_FAIL:-0}" = 1 ] && [ "\$1" = -PR ]; then
  case "\$3" in */runner-clone) mkdir -p "\$3" 2> /dev/null; echo "cp: pr-secret-file: No space left on device" >&2; exit 1 ;; esac
fi
exec "$REAL_CP" "\$@"
EOF
chmod +x "$TMP/snap-bin/"*
snap_rr() { # review-run.sh copy -> 0 when failed snapshot ends with no plan and never laptop mode
  local out n l
  out="$(cd "$TMP/cwd" && PATH="$TMP/snap-bin:$PATH" SNAP_FAIL=1 DEPTH_STUB=deep "$SH" "$1" prepare \
    --repo example-org/widget --pr 7 --profile p1 --role-arn arn:aws:iam::000000000000:role/review 2>&1)" || return 1
  RUN="$(printf '%s\n' "$out" | sed -n 's/^RUN=//p')"
  [ -n "$RUN" ] && [ "$(cat "$RUN/state/mode")" = snapshot-failed ] &&
    [ "$(jq -r .plan "$RUN/index.json")" = snapshot-failed ] &&
    [ "$(cat "$RUN/state/runner")" = "plan pass runner: snapshot failed" ] &&
    [ ! -e "$RUN/runner-clone" ] &&
    grep -F 'No space left on device' "$RUN/state/snapshot.err" > /dev/null &&
    grep -F 'plan: runner snapshot failed (state/snapshot.err); check free disk space and start a new run' <<< "$out" > /dev/null &&
    ! grep -F 'pr-secret-file' <<< "$out" > /dev/null || return 1
  (cd "$TMP/cwd" && "$SH" "$1" verify "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" schema "$RUN") > /dev/null 2>&1 || return 1
  n="$(wc -l < "$STUB_LOG")"
  (cd "$TMP/cwd" && "$SH" "$1" plan "$RUN") > "$TMP/snap-pl.out" 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" handover "$RUN") > /dev/null 2>&1 || return 1
  (cd "$TMP/cwd" && "$SH" "$1" render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/snap-render") > /dev/null 2>&1 || return 1
  l="$(tail -n +"$((n + 1))" "$STUB_LOG")"
  ! grep '^plan-pass plan ' <<< "$l" > /dev/null && [ ! -e "$RUN/plan-out.txt" ] &&
    [ ! -e "$RUN/plan-record" ] && [ ! -e "$RUN/state/plan" ] &&
    grep -E '^plan: runner snapshot failed \(state/snapshot\.err\); check free disk space and start a new run \([0-9]+s\)$' "$TMP/snap-pl.out" > /dev/null &&
    ! grep -F 'pr-secret-file' "$TMP/snap-pl.out" > /dev/null &&
    [ "$(jq -r '[.unplanned[].reason] | unique | join(",")' "$RUN/coverage.json")" = "plan pass did not run: failed" ] &&
    grep -xF 'plan pass runner: snapshot failed' "$RUN/handover/record.txt" > /dev/null &&
    grep -xF 'not planned: examples/one: plan pass did not run: failed' "$RUN/handover/record.txt" > /dev/null &&
    [ "$(jq -r .verdict "$TMP/snap-render/result.json")" = "not approved" ] &&
    grep -F 'were not planned: plan pass did not run: failed.' "$TMP/snap-render/comment.md" > /dev/null || return 1
  run_rr cleanup "$RUN" > /dev/null; rm -rf "$TMP/snap-render"
}
snap_rr "$RR"; check "snapshot: a failed runner snapshot runs no plan, never falls back to laptop mode, and renders inconclusive" $?
run_rr cleanup "$RUN" > /dev/null 2>&1; rm -rf "$TMP/snap-render"
# Laptop mode stays available when selected for a host check (AWS CLI version 1 with docker present).
snap_lap() {
  local out n l
  out="$(cd "$TMP/cwd" && PATH="$TMP/snap-bin:$PATH" AWS_STUB_VER="aws-cli/1.32.0" DEPTH_STUB=deep "$SH" "$RR" prepare \
    --repo example-org/widget --pr 7 --profile p1 --role-arn arn:aws:iam::000000000000:role/review 2>&1)" || return 1
  RUN="$(printf '%s\n' "$out" | sed -n 's/^RUN=//p')"
  [ -n "$RUN" ] && [ "$(cat "$RUN/state/mode")" = laptop ] &&
    [ "$(cat "$RUN/state/runner")" = "plan pass runner: not available (aws --version is not AWS CLI version 2)" ] || return 1
  (cd "$TMP/cwd" && "$SH" "$RR" verify "$RUN") > /dev/null 2>&1 || return 1
  n="$(wc -l < "$STUB_LOG")"
  (cd "$TMP/cwd" && "$SH" "$RR" plan "$RUN") > /dev/null 2>&1 || return 1
  l="$(tail -n +"$((n + 1))" "$STUB_LOG")"
  grep '^plan-pass plan ' <<< "$l" | grep -F -- '--mode laptop ' > /dev/null || return 1
  run_rr cleanup "$RUN" > /dev/null
}
snap_lap; check "snapshot: laptop mode stays available when selected for a host check (aws CLI not v2)" $?
run_rr cleanup "$RUN" > /dev/null 2>&1
snap_mut() { # name, perl substitution
  perl -0pe "$2" "$RR" > "$SK/review-run-snap.sh" && [ -s "$SK/review-run-snap.sh" ] &&
    "$SH" -n "$SK/review-run-snap.sh" 2> /dev/null && ! cmp -s "$RR" "$SK/review-run-snap.sh" &&
    ! snap_rr "$SK/review-run-snap.sh"
  check "self-check: $1 is caught" $?
  run_rr cleanup "$RUN" > /dev/null 2>&1; rm -rf "$TMP/snap-render"
}
snap_mut "failed snapshot falls back to laptop mode" 's/mode=snapshot-failed; note runner "plan pass runner: snapshot failed"/mode=laptop; note runner "plan pass runner: not available (snapshot failed)"/'
snap_mut "cmd_plan runs laptop mode on snapshot-failed" 's/\n  elif \[ "\$mode" = snapshot-failed \]; then missed="plan pass did not run: failed"//; s/ && \[ "\$mode" = laptop \]; then/; then/'

# The plan diff (plan-pass.md, Plan diff): plan passes each directory diff-dirs prints as
# --diff-dir, drops one outside the pattern and keeps the pass, and ladder hands eval the coverage
# as --plan-diff. Each is caught when its line is removed from a copy of the script.
pd_rr() { # review-run.sh copy -> 0 when the plan pass got exactly the two good directories and eval the coverage
  printf '%s\n' 'plan pass mode: laptop' 'example: examples/one' 'plan: planned-no-changes' 'plan summary: 1 examples, 1 planned, 0 exceptions, 0 other' > "$TMP/plan-rec.txt"
  DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
  local n; n="$(wc -l < "$STUB_LOG")"
  (cd "$TMP/cwd" && "$SH" "$1" verify "$RUN") > /dev/null 2>&1
  (cd "$TMP/cwd" && DIFF_STUB="$(printf '.\nmodules/a+b\nmodules/x')" PLAN_STUB_REC="$TMP/plan-rec.txt" "$SH" "$1" plan "$RUN") > /dev/null 2>&1
  (cd "$TMP/cwd" && "$SH" "$1" ladder "$RUN") > /dev/null 2>&1
  local l; l="$(tail -n +"$((n + 1))" "$STUB_LOG")"; run_rr cleanup "$RUN" > /dev/null
  printf '%s\n' "$l" | grep '^plan-pass plan ' | grep -qF -- '--diff-dir . --diff-dir modules/x ' || return 1
  printf '%s\n' "$l" | grep '^plan-pass plan ' | grep -qE -- '--mode laptop --head [0-9a-f]{40} ' || return 1
  printf '%s\n' "$l" | grep '^plan-pass plan ' | grep -qF -- 'a+b' && return 1
  printf '%s\n' "$l" | grep '^behaviour eval ' | grep -qE -- '--plan-diff [^ ]*/coverage\.json( |$)'
}
pd_rr "$RR"; check "plan diff: plan passes the directories diff-dirs prints, less one outside the pattern, and eval gets the coverage" $?
pd_mut() { # name, perl substitution
  perl -0pe "$2" "$RR" > "$SK/review-run-pd.sh"
  check "self-check: $1 is caught" "$( ! cmp -s "$RR" "$SK/review-run-pd.sh" && ! pd_rr "$SK/review-run-pd.sh"; echo $?)"
}
pd_mut "no --diff-dir" 's/ \$\{pdd\[\@\]\+"\$\{pdd\[\@\]\}"\}//g'
pd_mut "a directory outside the pattern passed" 's/\[\[ "\$d" =~ \^\(\\\.\|[^\n]*\]\] && pdd\+=/pdd+=/'
pd_mut "no --plan-diff" 's/\[ ! -f "\$RUN\/coverage\.json" \] \|\| wr\+=\(--plan-diff "\$RUN\/coverage\.json"\)/:/'

# A named profile and no example selected: the plan line names the cause, not the depth.
DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
run_rr verify "$RUN" > /dev/null
jq '.dirs = []' "$RUN/selection.json" > "$TMP/sel-empty.json" && cat "$TMP/sel-empty.json" > "$RUN/selection.json"
run_rr plan "$RUN" > "$TMP/pl.out"
check "plan: with a profile and no example selected, the line names the cause" \
  "$(grep -qE '^plan: not run \(no example calls the module\) \([0-9]+s\)$' "$TMP/pl.out"; echo $?)"
rm -rf "$RUN/clone/examples" "$RUN/coverage.json"; run_rr plan "$RUN" > "$TMP/pl.out"
check "plan: with no examples directory, the line says so" \
  "$(grep -qE '^plan: not run \(no example directory\) \([0-9]+s\)$' "$TMP/pl.out"; echo $?)"
echo '{"selection": null, "dirs": []}' > "$RUN/selection.json"; rm -f "$RUN/coverage.json"; run_rr plan "$RUN" > "$TMP/pl.out"
check "plan: a failed example selection is named as such" \
  "$(grep -qE '^plan: not run \(example selection failed\) \([0-9]+s\)$' "$TMP/pl.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# At focused under a module root prefix, an example outside it is planned unless out of scope.
DEPTH_STUB=focused prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
jq '.prefix = "modules/a"' "$RUN/host/host.json" > "$TMP/host-prefix.json" && cat "$TMP/host-prefix.json" > "$RUN/host/host.json"
jq '.dirs = [{dir: "examples/one"}, {dir: "examples/two"}, {dir: "examples/three"}, {dir: "modules/a/examples/four"}]' \
  "$RUN/selection.json" > "$TMP/sel-root.json" && cat "$TMP/sel-root.json" > "$RUN/selection.json"
: > "$STUB_LOG"; run_rr plan "$RUN" > /dev/null 2>&1
check "plan: at focused a repository root example outside the module root is planned, one out of scope is not" \
  "$(grep '^plan-pass plan ' "$STUB_LOG" | grep -qE ' examples/one examples/three$'; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# The environment class reaches the coverage with its fixed reason token; a bare or free-text
# environment class is no class and reads as output unrecognised.
for c in 'environment (access-denied)|environment (access-denied)' 'environment|output unrecognised' \
  'environment (AccessDenied on arn:aws:ssm:us-east-1:000000000000:parameter/x)|output unrecognised'; do
  printf '%s\n' 'plan pass mode: laptop' 'example: examples/one' "plan: ${c%%|*}" 'plan summary: 1 examples, 0 planned, 0 exceptions, 1 other' > "$TMP/plan-rec.txt"
  DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
  run_rr verify "$RUN" > /dev/null; PLAN_STUB_REC="$TMP/plan-rec.txt" run_rr plan "$RUN" > "$TMP/pl.out"
  check "plan: the record's class '${c%%|*}' reaches the coverage as '${c#*|}'" \
    "$(jq -e --arg r "${c#*|}" '[.unplanned[] | select(.dir == "examples/one") | .reason] == [$r]' "$RUN/coverage.json" > /dev/null; echo $?)"
  run_rr cleanup "$RUN" > /dev/null
done

# skip-coverage runs for a design skip alone (skip-coverage.md, Design skips) in either mode, and
# finds nothing to check for a transient environment class.
skip_gate() { # mode, class -> the skip-coverage status line
  if [ "$1" = runner ]; then
    printf '%s\n' 'plan pass mode: runner' 'host example 1: examples/one' 'example: examples/one' "plan: $2" 'plan summary: 1 examples, 0 planned, 0 exceptions, 1 other'
  else
    printf '%s\n' 'plan pass mode: laptop' 'example: examples/one' "plan: $2" 'plan summary: 1 examples, 0 planned, 0 exceptions, 1 other'
  fi > "$TMP/plan-rec.txt"
  DEPTH_STUB=deep prep --profile p1 --role-arn arn:aws:iam::000000000000:role/review
  run_rr verify "$RUN" > /dev/null; PLAN_STUB_REC="$TMP/plan-rec.txt" run_rr plan "$RUN" > /dev/null
  run_rr skip-coverage "$RUN" 2>&1 | grep '^skip-coverage: '
  run_rr cleanup "$RUN" > /dev/null
}
t_skip_gate() { # 0 when both modes check a design skip and neither checks a timeout
  local m
  for m in laptop runner; do
    skip_gate "$m" 'environment (access-denied)' | grep -qE '^skip-coverage: [0-9]+ covered, [0-9]+ not covered' || return 1
    skip_gate "$m" 'environment (timeout)' | grep -qE '^skip-coverage: nothing to check' || return 1
  done
  # a host the plan proxy refused by design: only a runner pass has a plan proxy
  skip_gate runner 'environment (refused-host)' | grep -qE '^skip-coverage: [0-9]+ covered, [0-9]+ not covered' || return 1
  skip_gate laptop 'environment (refused-host)' | grep -qE '^skip-coverage: nothing to check' || return 1
}
t_skip_gate; check "skip-coverage: a design skip alone is checked in both modes, refused-host in runner mode only, a timeout is not" $?
for m in 's/, "environment \(access-denied\)"\)\)/))/' 's/ or IN\("environment \(access-denied\)", "environment \(refused-host\)"\)\)/)/' \
  's/, "environment \(refused-host\)"\)\)/))/' 's/"plan gate G3", "environment \(access-denied\)"\)/"plan gate G3", "environment (access-denied)", "environment (refused-host)")/'; do
  perl -pe "$m" "$SK/review-run.sh" > "$SK/review-run-smut.sh"
  keep="$RR"; RR="$SK/review-run-smut.sh"; t_skip_gate > /dev/null 2>&1; s=$?; RR="$keep"
  check "skip-coverage: the mutation $m is caught" "$( ! cmp -s "$SK/review-run.sh" "$SK/review-run-smut.sh" && [ "$s" != 0 ]; echo $?)"
done
rm -f "$SK/review-run-smut.sh"

# --- 3b. evidence: the depth's commands in one, side by side at deep; no .tf change skips schema ---------
prep
run_rr evidence "$RUN" > "$TMP/e.out"
check "evidence at light: verify, plan and ladder, no schema, each status line timed, at most 30 lines" \
  "$([ $? = 0 ] && [ -f "$RUN/verify.json" ] && [ -f "$RUN/coverage.json" ] && [ -f "$RUN/behaviour/record.txt" ] &&
     [ ! -e "$RUN/state/schema" ] && grep -qE '^verify: .* \([0-9]+s\)$' "$TMP/e.out" && grep -qE '^plan: .* \([0-9]+s\)$' "$TMP/e.out" &&
     grep -qE '^evidence: depth light, done \([0-9]+s\)$' "$TMP/e.out" && [ "$(lines_ok "$TMP/e.out")" = 0 ]; echo $?)"
run_rr handover "$RUN" > /dev/null 2>&1
check "evidence at light: handover accepts the run" "$([ $? = 0 ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

prep
touch "$RUN/clone/examples/one/validate.fail"
n0="$(grep -c '^schema ' "$STUB_LOG")"
run_rr evidence "$RUN" > "$TMP/e.out"
check "evidence: an escalation at light runs the deep steps not yet run, schema and skip-coverage included" \
  "$(grep -q '^depth: escalated to deep (deep-validate-failed)$' "$TMP/e.out" && [ "$(cat "$RUN/state/schema")" = skipped ] &&
     [ -f "$RUN/state/evidence-skip-coverage.out" ] && grep -qE '^evidence: depth deep, done \([0-9]+s\)$' "$TMP/e.out"; echo $?)"
check "schema: a change with no .tf, .tf.json or .hcl file skips the pass with a status line" \
  "$(grep -qE '^schema: not run, no .tf, .tf.json or .hcl file changed \([0-9]+s\)$' "$TMP/e.out" && [ "$(grep -c '^schema ' "$STUB_LOG")" = "$n0" ]; echo $?)"
run_rr handover "$RUN" > /dev/null 2>&1
check "handover at deep accepts a skipped schema and names no fact sheets" "$([ $? = 0 ] && ! grep -q '^Provider fact sheets:' "$RUN/handover/task.md"; echo $?)"
render_to "$TMP/render-ev"
check "render accepts a skipped schema" "$([ $? = 0 ] && [ -f "$TMP/render-ev/comment.md" ]; echo $?)"
# The run file's values reach jq on a descriptor, each exactly one JSON value: an empty
# coverage.json and one of two values refuse the run file, as --argjson refused them, and one over
# the argument size limit (1 MiB on macOS, 128 KiB for one argument on Linux) still builds it.
t_cov_one() {
  local c="$RUN/coverage.json" k="$TMP/coverage-keep.json" n=0 o rc=0
  cp "$c" "$k"
  for v in empty two big; do
    n=$((n + 1)); o="$TMP/render-cov-$n-$$"; rm -rf "$o"
    case "$v" in
      empty) : > "$c" ;;
      two) cat "$k" "$k" > "$c" ;;
      big) jq -c '.pad = ("x" * 1200000)' "$k" > "$c" ;;
    esac
    render_to "$o"; local st=$?
    if [ "$v" = big ]; then [ "$st" = 0 ] && [ -f "$o/comment.md" ] || rc=1
    else [ "$st" != 0 ] && grep -qF 'the run file could not be built' "$TMP/re.out" && [ ! -f "$o/comment.md" ] || rc=1; fi
    rm -rf "$o"
  done
  cp "$k" "$c"; return "$rc"
}
t_cov_one; check "render: an empty or two-value coverage.json refuses the run file, one over the argument size limit builds it" $?
for m in 's/def one: if length == 1 then \.\[0\] else error\(\\"not one JSON value\\"\) end;/def one: .[0];/' \
  's/--slurpfile cov <\(printf \x27%s\x27 "\$cov"\)/--argjson cov "\$cov"/; s/ \| \(\\\$cov \| one\) as \\\$cov//'; do
  perl -pe "$m" "$SK/review-run.sh" > "$SK/review-run-cmut.sh"
  keep="$RR"; RR="$SK/review-run-cmut.sh"; t_cov_one > /dev/null 2>&1; s=$?; RR="$keep"
  check "render: the run file mutation $m is caught" "$( ! cmp -s "$SK/review-run.sh" "$SK/review-run-cmut.sh" && [ "$s" != 0 ]; echo $?)"
done
rm -f "$SK/review-run-cmut.sh"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=focused prep
run_rr schema "$RUN" > /dev/null 2>&1; full
run_rr handover "$RUN" > /dev/null 2>&1
check "handover at focused accepts a skipped schema" "$([ $? = 0 ] && [ "$(cat "$RUN/state/schema")" = skipped ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=deep prep
rm -f "$TMP"/ev-mark*; echo "$TMP/ev-mark" > "$TMP/bin/ev-mark.path"
EV_MARK="$TMP/ev-mark" run_rr evidence "$RUN" > "$TMP/e.out"
check "evidence at deep: verify runs first, alone, and ends before the plan chain reaches ladder" \
  "$([ $? = 0 ] && [ -e "$TMP/ev-mark" ] && [ -e "$TMP/ev-mark.waited" ] && [ ! -e "$TMP/ev-mark.seen" ] && [ -f "$RUN/verify.json" ] && [ -f "$RUN/behaviour/record.txt" ] &&
     grep -qE '^evidence: depth deep, done \([0-9]+s\)$' "$TMP/e.out"; echo $?)"
check "evidence at deep: the outputs print in step order, at most 30 lines" \
  "$([ "$(sed -n -E 's/^(schema|verify|plan|skip-coverage|ladder): .*/\1/p' "$TMP/e.out" | uniq | tr '\n' ' ')" = 'schema verify plan skip-coverage ladder ' ] &&
     [ "$(lines_ok "$TMP/e.out")" = 0 ]; echo $?)"
run_rr handover "$RUN" > /dev/null 2>&1
check "evidence at deep: handover accepts the run" "$([ $? = 0 ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null

DEPTH_STUB=deep prep
rm -f "$TMP"/ev-mark*; echo laptop > "$RUN/state/mode"
EV_MARK="$TMP/ev-mark" run_rr evidence "$RUN" > "$TMP/e.out"
check "evidence at deep in laptop mode: verify heads the plan chain and ends before ladder starts" \
  "$([ $? = 0 ] && [ -e "$TMP/ev-mark" ] && [ -e "$TMP/ev-mark.waited" ] && [ ! -e "$TMP/ev-mark.seen" ] && [ -f "$RUN/behaviour/record.txt" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null
rm -f "$TMP"/ev-mark* "$TMP/bin/ev-mark.path"

# --- 3c. tests: the test pass, only with a non-hcl-dependency trigger; what runs comes from the merge base --------
cat > "$SK/plan-runner/run-tests.sh" <<'STUB'
#!/bin/bash
# stub: logs its arguments and the archive's listing, writes TESTS_STUB as the result
echo "run-tests $*" >> "${STUB_LOG:?}"
while [ $# -gt 0 ]; do case "$1" in --record) rec="$2" ;; --archive) ar="$2" ;; esac; shift; done
tar -tf "$ar" | LC_ALL=C sort > "$STUB_LOG.tar"
mkdir -m 700 "$rec" && echo "${TESTS_STUB:-passed 3}" > "$rec/tests.txt"
STUB
mkdir -p "$TMP/dockerok"; printf '#!/bin/sh\nexit 0\n' > "$TMP/dockerok/docker"; chmod +x "$TMP/dockerok/docker"
FB="$TMP/fnbase"; mkdir -p "$FB/functions"
printf '[scripts]\ntest = "python3 -m pytest --cov --cov-report=term"\n\n[requires]\npython_version = "3.11"\n' > "$FB/functions/Pipfile"
printf 'x = 1\n' > "$FB/functions/app.py"
mkrepo fnwidget "$FB"; ghfiles open false APPROVED
pytrigger() { # file: behaviour.json with one non-hcl-dependency trigger at it
  jq -n --arg f "$1" '{schema_version: 1, capped: 0, triggers: [{id: "T-001", file: $f, line: 1, category: "non-hcl-dependency"}]}' \
    > "$RUN/behaviour/behaviour.json"
}
prep_fn() { run_rr prepare --repo example-org/fnwidget --pr 7 "$@" > "$TMP/pf.out" 2>&1; RUN="$(sed -n 's/^RUN=//p' "$TMP/pf.out")"; pytrigger functions/app.py; }
prep_fn; full
run_rr handover "$RUN" > "$TMP/ho.out" 2>&1
check "tests: with a non-hcl-dependency trigger, handover refuses before the test pass" \
  "$([ $? = 1 ] && grep -q 'handover needs tests first' "$TMP/ho.out"; echo $?)"
run_rr tests "$RUN" > "$TMP/t.out"
check "tests: no container runtime is not run: no runner, and nothing runs" \
  "$(grep -qE '^tests: not run: no runner in functions \([0-9]+s\)$' "$TMP/t.out" && ! grep -q '^run-tests ' "$STUB_LOG" &&
     [ "$(jq -r .result "$RUN/tests.json")" = "not run: no runner" ]; echo $?)"
rm -f "$RUN/tests.json"
PATH="$TMP/dockerok:$PATH" run_rr tests "$RUN" > "$TMP/t.out"
check "tests: the merge base Pipfile decides pipenv and Python 3.11; the head's directory goes as an archive" \
  "$(grep -qE '^tests: passed 3 in functions \([0-9]+s\)$' "$TMP/t.out" &&
     grep -qF -- "--kind pipenv --python python3 --record $RUN/tests-record" "$STUB_LOG" &&
     [ "$(tr '\n' ' ' < "$STUB_LOG.tar")" = 'Pipfile app.py ' ] && [ ! -e "$RUN/state/tests.tar" ]; echo $?)"
run_rr tests "$RUN" > "$TMP/t.out"
check "tests: a second run is refused" "$([ $? = 1 ] && grep -q 'tests already ran' "$TMP/t.out"; echo $?)"
run_rr handover "$RUN" > /dev/null 2>&1
check "tests: handover takes the result into the record" \
  "$([ $? = 0 ] && grep -qx 'tests: functions: passed 3' "$RUN/handover/record.txt"; echo $?)"
render_to "$TMP/render-tests"
check "tests: render carries the result into the run file" "$(q "$RUN/render/run-file.json" '.tests == {dir: "functions", result: "passed 3"}')"
check "tests: render carries the evidence of the change outside Terraform, bound to the head and the merge base" \
  "$(jq -e --arg h "$(jq -r .head "$RUN/index.json")" --arg b "$(jq -r .merge_base "$RUN/index.json")" \
     '.nonhcl == {head_sha: $h, base_sha: $b, files: [{file: "functions/app.py", unreached: []}]}' "$RUN/render/run-file.json" > /dev/null; echo $?)"
run_rr cleanup "$RUN" > /dev/null
: > "$STUB_LOG"
prep_fn
TESTS_STUB='passed 3; rm -rf /' PATH="$TMP/dockerok:$PATH" run_rr evidence "$RUN" > "$TMP/e.out"
check "tests: evidence at light runs the test pass; a result outside the grammar is error runner" \
  "$([ $? = 0 ] && grep -qE '^tests: error runner in functions \([0-9]+s\)$' "$TMP/e.out" &&
     grep -qE '^evidence: depth light, done \([0-9]+s\)$' "$TMP/e.out"; echo $?)"
run_rr handover "$RUN" > /dev/null 2>&1
check "tests: evidence at light: handover accepts the run" "$([ $? = 0 ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null
DEPTH_STUB=deep prep_fn
PATH="$TMP/dockerok:$PATH" run_rr evidence "$RUN" > "$TMP/e.out"
check "tests: evidence at deep runs the test pass beside the others" \
  "$([ $? = 0 ] && [ "$(jq -r .result "$RUN/tests.json")" = "passed 3" ] && grep -q '^tests: passed 3' "$TMP/e.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# Provider code may have written the .git of the clone and of the merge base tree during verify: no
# later step runs a program planted there (hostile-git/plant.sh).
planted() { # review-run.sh -> 0 when tests, handover and render ran and no planted program did
  local keep="$RR" t c rc=0
  RR="$1"; prep_fn; full
  rm -rf "$TMP/planted"; mkdir "$TMP/planted"
  for c in "$RUN/clone" "$RUN/base"; do sh "$SRC/tests/hostile-git/plant.sh" "$c" "$TMP/planted" || rc=1; done
  t="$TMP/render-planted"; rm -rf "$t"
  PATH="$TMP/dockerok:$PATH" run_rr tests "$RUN" > "$TMP/t.out" 2>&1 || rc=1
  grep -q '^tests: passed 3 in functions ' "$TMP/t.out" || rc=1
  run_rr handover "$RUN" > /dev/null 2>&1 || rc=1
  render_to "$t" > /dev/null 2>&1; [ -f "$RUN/render/run-file.json" ] || rc=1
  [ -z "$(ls "$TMP/planted")" ] || rc=1
  run_rr cleanup "$RUN" > /dev/null
  RR="$keep"; return "$rc"
}
planted "$RR"
check "planted config: tests, handover and render run no program the clone's .git names" $?
sed 's/git_in "$view" archive/git_in "$RUN\/clone" archive/' "$RR" > "$SK/review-run-planted.sh"
planted "$SK/review-run-planted.sh"
check "self-check: a test archive made in the clone runs the planted smudge filter" \
  "$([ $? != 0 ] && ! cmp -s "$RR" "$SK/review-run-planted.sh" && [ -e "$TMP/planted/smudge" ]; echo $?)"
rm -f "$SK/review-run-planted.sh"
# A Pipfile only the head has is never read: the widget base holds none.
mkrepo widget; ghfiles open false APPROVED
prep; pytrigger functions/app.py; mkdir -p "$RUN/clone/functions"; cp "$FB/functions/Pipfile" "$RUN/clone/functions/"
PATH="$TMP/dockerok:$PATH" run_rr tests "$RUN" > "$TMP/t.out"
check "tests: a Pipfile at the head alone is not run: unsupported" "$(grep -qE '^tests: not run: unsupported in functions ' "$TMP/t.out"; echo $?)"
rm -f "$RUN/tests.json"; pytrigger functions/app.js
PATH="$TMP/dockerok:$PATH" run_rr tests "$RUN" > "$TMP/t.out"
check "tests: a trigger that is no Python file is not run: unsupported" "$(grep -qE '^tests: not run: unsupported \(' "$TMP/t.out"; echo $?)"
rm -f "$RUN/tests.json"; echo '{"schema_version": 1, "capped": 0, "triggers": []}' > "$RUN/behaviour/behaviour.json"
run_rr evidence "$RUN" > "$TMP/e.out"
check "tests: with no non-hcl-dependency trigger evidence runs no test pass" "$([ ! -e "$RUN/tests.json" ] && ! grep -q '^tests:' "$TMP/e.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# pipfile_shape, taken from the script: a plain pytest run and Python 3.11 or 3.12, else nothing.
ps_fn() { sed -n '/^pipfile_shape() {/,/^}/p' "$RR"; }
shape() { printf '%b' "$1" | bash -c "$(ps_fn)"'; pipfile_shape; echo "status $?"' | tr '\n' ' '; }
check "pipfile_shape: pytest with flags, Python absent, 3.11 or 3.12; anything else no shape" \
  "$([ "$(shape '[scripts]\ntest = "pytest"\n')" = 'python3 status 0 ' ] &&
     [ "$(shape '[requires]\npython_version = "3.12"\n[scripts]\ntest = "python -m pytest tests/ -q"\n')" = 'python3.12 status 0 ' ] &&
     [ "$(shape '[requires]\npython_version = "3.9"\n[scripts]\ntest = "pytest"\n')" = 'status 1 ' ] &&
     [ "$(shape '[scripts]\ntest = "make test"\n')" = 'status 1 ' ] &&
     [ "$(shape '[scripts]\ntest = "pytest; curl x"\n')" = 'status 1 ' ] &&
     [ "$(shape '[scripts]\n"test:all" = "pytest"\n')" = 'status 1 ' ] &&
     [ "$(shape '[dev-packages]\ntest = "pytest"\n')" = 'status 1 ' ]; echo $?)"

# --- 4. merged pull request, several module roots ----------------------------------------------------
ghfiles closed true APPROVED
run_rr prepare --repo example-org/widget --pr 7 > "$TMP/p3.out" 2>&1
RUN="$(sed -n 's/^RUN=//p' "$TMP/p3.out")"
check "defect: a merged pull request has mergeability not-applicable" "$(q "$RUN/host/host.json" '.signals.mergeability == "not-applicable" and .state.merged')"
run_rr cleanup "$RUN" > /dev/null
HT="$GHD/tree-$HEADC"; cp "$HT" "$TMP/tree-orig"
mktree() { # root files to drop (jq list), module directories to add
  local drop="$1"; shift
  jq --argjson drop "$drop" '.tree |= map(select(.path | IN($drop[]) | not))
    + [$ARGS.positional[] as $d | ("main.tf", "variables.tf", "versions.tf") | {path: ($d + "/" + .)}]
    | .tree |= map(. + {mode: (.mode // "100644"), type: (.type // "blob"), sha: (.sha // "0000000000000000000000000000000000000000"), size: (.size // 1)})' \
    "$TMP/tree-orig" --args "$@" > "$HT"
}
# A root holding a Terraform file but not a whole module, two module roots, a change in neither.
mktree '["variables.tf", "versions.tf"]' modules/a modules/b
ghfiles open false APPROVED
run_rr prepare --repo example-org/widget --pr 7 > "$TMP/p4.out" 2>&1
RUN="$(sed -n 's/^RUN=//p' "$TMP/p4.out")"
check "defect: a root module file and changed paths in no single module root are refused with a fixed reason" \
  "$([ "$(q "$RUN/index.json" '. == {format: 1, status: "refused", reason: "several-module-roots"}')" = 0 ] && grep -q 'the run is inconclusive' "$TMP/p4.out"; echo $?)"
check "a refused run takes no later subcommand" "$(run_rr handover "$RUN" > /dev/null 2>&1; [ $? = 1 ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null 2>&1
check "cleanup deletes a run prepare refused" "$([ $? = 0 ] && [ ! -e "$RUN" ]; echo $?)"
# No Terraform file at the top, a change across modules/<m>, wrappers/<m> and examples: the
# repository root is the workspace.
mktree '["main.tf", "variables.tf", "versions.tf"]' modules/a modules/b wrappers/a wrappers/b
jq -n '[{filename: "modules/a/main.tf", status: "modified", additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-a\n+b"},
  {filename: "wrappers/a/main.tf", status: "modified", additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-a\n+b"},
  {filename: "examples/one/main.tf", status: "modified", additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-a\n+b"}]' > "$GHD/files"
run_rr prepare --repo example-org/widget --pr 7 > "$TMP/p5.out" 2>&1
RUN="$(sed -n 's/^RUN=//p' "$TMP/p5.out")"
check "defect: no root Terraform file and a change across module roots reviews the repository root" \
  "$([ "$(q "$RUN/index.json" '.status == "ok" and .prefix == ""')" = 0 ] && [ "$(q "$RUN/host/host.json" '.prefix == ""')" = 0 ] &&
     grep -qx "Workspace: $RUN/clone" <(run_rr verify "$RUN" > /dev/null; run_rr plan "$RUN" > /dev/null; run_rr ladder "$RUN" > /dev/null
       run_rr handover "$RUN" > /dev/null; head -n 1 "$RUN/handover/task.md"); echo $?)"
run_rr cleanup "$RUN" > /dev/null
mktree '["variables.tf", "versions.tf"]' modules/a modules/b
jq '[{filename: "modules/a/main.tf", status: "modified", additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-a\n+b"}]' -n > "$GHD/files"
HP="$SK/host-pass.sh"
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/hp1" > /dev/null 2>&1
check "defect: several module roots resolve to the one holding every changed path" "$(q "$TMP/hp1/host.json" '.prefix == "modules/a"')"
# The mtf-facts line and the module root report: with affected --module-root in the version
# report, prepare runs affected once on the clone root for the depth, and verify-pass select
# once; a binary with no version report keeps the module root run and the second run for the
# depth. The line reaches the summary and the reviewer's task.
jq -n '{schema_version: 1, name: "mtf-facts", version: "v0.13.0", reports: {}, features: ["flag:affected:module-root", "flag:profile-check:profile-dir", "claims-eval.plan-scope"]}' > "$TMP/fv.json"
mrprep() { # review-run.sh copy, version file or "" -> prepare output in mr.out, the affected calls in mr.log
  : > "$TMP/mr.log"
  FACTS_LOG="$TMP/mr.log" FACTS_VERSION_JSON="$2" PATH="$TMP/bin:$PATH" bash "$1" prepare --repo example-org/widget --pr 7 > "$TMP/mr.out" 2>&1
  RUN="$(sed -n 's/^RUN=//p' "$TMP/mr.out")"
}
mrprep "$RR" "$TMP/fv.json"
check "prepare: with affected --module-root, one affected run for the depth on the clone root and one for the selection" \
  "$([ "$(grep -c '^affected ' "$TMP/mr.log")" = 2 ] && [ "$(grep -c "^affected $RUN/clone --module-root modules/a --base $RUN/base --json" "$TMP/mr.log")" = 1 ] &&
     [ "$(grep -c "^affected $RUN/clone --module-root modules/a --diff " "$TMP/mr.log")" = 1 ] &&
     [ "$(q "$RUN/affected.json" '.module_root == "modules/a"')" = 0 ] && [ ! -e "$RUN/state/affected-depth.json" ] &&
     grep -q "^depth .* --affected $RUN/affected.json" "$TMP/mr.log"; echo $?)"
check "prepare: the mtf-facts line is in the summary and its version report in the run" \
  "$(grep -qx 'mtf-facts: v0.13.0' "$TMP/mr.out" && cmp -s <(jq -c . "$TMP/fv.json") <(jq -c . "$RUN/state/facts-version.json"); echo $?)"
check "prepare: the resolved binary's canonical path is in the run for the handover" \
  "$([ "$(cat "$RUN/state/facts-bin")" = "$(perl -MCwd=realpath -e 'print realpath($ARGV[0])' "$TMP/bin/mtf-facts")" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null 2>&1
mrprep "$RR" ""
check "prepare: a binary with no version report runs affected on the module root and again on the clone root" \
  "$([ "$(grep -c '^affected ' "$TMP/mr.log")" = 3 ] && grep -q "^affected $RUN/clone/modules/a --diff " "$TMP/mr.log" &&
     grep -qx "affected $RUN/clone --base $RUN/base --json" "$TMP/mr.log" && ! grep -q -- '--module-root' "$TMP/mr.log"; echo $?)"
check "prepare: a binary with no version report names its version and the release it needs" \
  "$(grep -qx 'mtf-facts: v0.8.0, no feature report (v0.24.0 or later reports every feature this skill reads); every step uses its older path' "$TMP/mr.out" && [ ! -e "$RUN/state/facts-version.json" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null 2>&1
# A binary with the feature whose module root run is refused or does not validate: the older path,
# a module root run and a second run on the clone root for the depth, and the depth gets its report.
for mrmode in refuse other; do
  export AFFECTED_MR=$mrmode
  mrprep "$RR" "$TMP/fv.json"
  unset AFFECTED_MR
  check "prepare: a module root run that is $mrmode falls back to the module root run and a clone root run for the depth" \
    "$(grep -q -- '--module-root' "$TMP/mr.log" && grep -q "^affected $RUN/clone/modules/a --diff " "$TMP/mr.log" &&
       grep -q "^affected $RUN/clone --base $RUN/base " "$TMP/mr.log" && [ "$(q "$RUN/affected.json" 'has("module_root") | not')" = 0 ] &&
       grep -q "^depth .* --affected $RUN/state/affected-depth.json" "$TMP/mr.log"; echo $?)"
  run_rr cleanup "$RUN" > /dev/null 2>&1
done
# The negative self-check: a copy that keeps the module root path after a refusal.
sed 's/rm -f "\$RUN\/affected.json"; mraff=false/rm -f "$RUN\/affected.json"/' "$RR" > "$SK/review-run-nofall.sh"
export AFFECTED_MR=refuse; mrprep "$SK/review-run-nofall.sh" "$TMP/fv.json"; unset AFFECTED_MR
check "self-check: the mutant that keeps the module root path gives the depth no affected report" \
  "$( ! cmp -s "$RR" "$SK/review-run-nofall.sh" && ! grep -q "^depth .* --affected " "$TMP/mr.log"; echo $?)"
[ -z "$RUN" ] || run_rr cleanup "$RUN" > /dev/null 2>&1
# The merge base tree (review-run-details.md, The Merge Base Tree): an affected run given the
# merge base tree that fails falls back to the files list, as a run given only that list, and the
# fallback is in facts-stats.json. Here the merge base holds no file under modules/a, so the module
# root run takes the files list alone and the clone root run for the depth takes the tree.
t_base_fb() { # review-run.sh copy -> 0 when the fallbacks hold
  export AFFECTED_BASE=fail; mrprep "$1" ""; unset AFFECTED_BASE
  local s=1
  ! grep -q "^affected $RUN/clone/modules/a --base " "$TMP/mr.log" && grep -q "^affected $RUN/clone/modules/a --diff " "$TMP/mr.log" &&
    grep -q "^affected $RUN/clone --base $RUN/base " "$TMP/mr.log" && grep -q "^affected $RUN/clone --diff " "$TMP/mr.log" &&
    [ -f "$RUN/affected.json" ] && [ -f "$RUN/state/affected-depth.json" ] &&
    [ "$(q "$RUN/facts-stats.json" '(.fallbacks.base_to_diff | index("affected-depth")) != null and (.fallbacks.base_to_diff | index("affected")) == null and .records == 0')" = 0 ] && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_base_fb "$RR"; check "prepare: an affected run on the merge base tree that fails falls back to the files list, recorded in facts-stats.json" $?
# The stats records: with flag:affected:stats-file each affected call writes one under state/stats
# and facts-stats.json sums them; without the flag no call gets --stats-file; a record outside its
# shape is counted refused and adds nothing.
jq '.features += ["flag:affected:stats-file"]' "$TMP/fv.json" > "$TMP/fv-stats.json"
t_stats() { # review-run.sh copy -> 0 when the totals hold
  mrprep "$1" "$TMP/fv-stats.json"; local s=1
  grep -q -- "--stats-file $RUN/state/stats/affected-module-root.json" "$TMP/mr.log" &&
    [ "$(q "$RUN/facts-stats.json" '.format == 1 and .records == 1 and .records_refused == 0 and .facts_seconds == 1.5
      and .by_command.affected.calls == 1 and .max_rss_bytes == 1000 and (.fallbacks.base_to_diff | index("affected-module-root")) == null')" = 0 ] && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_stats_off() { mrprep "$1" "$TMP/fv.json"; local s=1
  ! grep -q -- --stats-file "$TMP/mr.log" && [ ! -e "$RUN/state/stats" ] && [ "$(q "$RUN/facts-stats.json" '.records == 0')" = 0 ] && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_stats_bad() { export STATS_BAD=1; mrprep "$1" "$TMP/fv-stats.json"; unset STATS_BAD; local s=1
  [ "$(q "$RUN/facts-stats.json" '.records == 0 and .records_refused == 1 and .facts_seconds == 0')" = 0 ] &&
    [ "$(q "$RUN/affected.json" '.module_root == "modules/a"')" = 0 ] && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_stats "$RR"; check "prepare: the stats record of each mtf-facts call is summed in facts-stats.json" $?
t_stats_off "$RR"; check "prepare: a binary without the stats flag gets no --stats-file" $?
t_stats_bad "$RR"; check "prepare: a stats record outside its shape is counted refused and changes no report" $?
rmut() { # name, perl substitution, case function
  perl -0pe "$2" "$RR" > "$SK/review-run-smut.sh"
  if cmp -s "$RR" "$SK/review-run-smut.sh"; then check "self-check: $1 (the mutation changed nothing)" 1; return; fi
  "$3" "$SK/review-run-smut.sh" > /dev/null 2>&1; check "self-check: $1 is caught" "$([ $? != 0 ]; echo $?)"
}
rmut "the affected fallback after the base run dropped" 's/(note "fallback-\$5" "[^"]*")\n/$1; rm -f "\$4"; return 0\n/' t_base_fb
rmut "stats passed without the feature" 's/  facts_has "flag:\$1:stats-file" && \[\[/  [[/' t_stats_off
rmut "a stats record taken unchecked" 's/if length == 1 and \(\.\[0\] \| type == "object" and \.schema_version == 1/if length == 1 and (.[0] | type == "object"/' t_stats_bad
rm -f "$SK/review-run-nofall.sh"
# The negative self-check: a copy that runs the module root report with no feature check.
sed 's/\[ -z "\$prefix" \] || ! facts_has flag:affected:module-root || mraff=true/[ -z "$prefix" ] || mraff=true/' "$RR" > "$SK/review-run-nogate.sh"
mrprep "$SK/review-run-nogate.sh" ""
check "self-check: the mutant without the feature check runs --module-root for a binary with no version report" \
  "$( ! cmp -s "$RR" "$SK/review-run-nogate.sh" && grep -q -- '--module-root' "$TMP/mr.log"; echo $?)"
[ -z "$RUN" ] || run_rr cleanup "$RUN" > /dev/null 2>&1
rm -f "$SK/review-run-nogate.sh"
check "host-pass: an empty login is refused without --render-only" \
  "$(GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login "" --out "$TMP/hp2" > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
# The closing issues' text (github-io.md, Issue Text): the first two in this repository, as
# kind=issue items after the body, origin by numeric id, 8000 bytes each; a reference to another
# repository, a third issue and a failed read add nothing and fail nothing.
closing() { jq -n '{data: {repository: {pullRequest: {closingIssuesReferences: {pageInfo: {hasNextPage: false},
  nodes: [$ARGS.positional[] | split("#") | {number: (.[1] | tonumber), repository: {nameWithOwner: .[0]}}]}}}}}' \
  --args "$@" > "$GHD/closing"; }
issue() { jq -n --argjson n "$1" --argjson id "$2" --arg body "$3" '{number: $n, title: "Issue \($n) $(touch z)",
  body: $body, user: {login: "u\($id)", id: $id, type: "User"}}' > "$GHD/issue-$1"; }
issue 1303 11 'Repro: apply twice. Workaround: aws_ec2_tag.'
issue 1304 12 "$(printf 'line %04d\n' $(seq 1000))"
issue 1305 12 'third'
closing example-org/widget#1303 other-org/widget#1303 Example-Org/Widget#1304 example-org/widget#1305
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/hp3" > /dev/null 2>&1
T3="$TMP/hp3/task.md"; S3="$(sed -n 's/^UNTRUSTED-\([0-9a-f]\{12\}\) BEGIN$/\1/p' "$T3")"
check "issues: two items after the body and before the record, same author change-author, other author other" \
  "$([ "$(grep "^ITEM-$S3 \|^RECORD-$S3\|^UNTRUSTED-$S3 END" "$T3" | sed "s/-$S3//" | tr '\n' '|')" = \
     'ITEM kind=title origin=change-author|ITEM kind=body origin=change-author|ITEM kind=issue origin=change-author|ITEM kind=issue origin=other|UNTRUSTED END|' ]; echo $?)"
check "issues: an item starts with the number and title, then the body" \
  "$(awk -v s="ITEM-$S3 kind=issue origin=change-author" '$0 == s {getline a; getline b; getline c; exit !(a ~ /^#1303 Issue 1303 / && b == "" && c ~ /^Repro: /)}' "$T3"; echo $?)"
check "issues: a cross-repository reference and the third issue add nothing" \
  "$([ "$(grep -c '^#1303 \|^#1304 \|^#1305 ' "$T3")" = 2 ] && ! grep -q '^#1305 \|^third$' "$T3"; echo $?)"
check "issues: an issue over 8000 bytes is cut and recorded" \
  "$(grep -qx "\[truncated-$S3: 2030 bytes omitted\]" "$T3" &&
     [ "$(q "$TMP/hp3/host.json" '[.could_not_run[] | select(.kind == "prose-truncated")] == [{kind: "prose-truncated", item: "issue", omitted: 2030}]')" = 0 ]; echo $?)"
check "issues: the records pass their own check" "$(GH_TOKEN=x bash "$HP" check "$TMP/hp3" --head "$HEADC" | grep -qx 'records accepted'; echo $?)"
# An issue of 6030 bytes (a real closing issue was over 4000) travels whole: nothing cut, nothing recorded.
issue 1304 12 "$(printf 'line %04d\n' $(seq 600))"
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/hp3b" > /dev/null 2>&1
check "issues: an issue of 6030 bytes is not cut and nothing is recorded" \
  "$(! grep -q '^\[truncated-' "$TMP/hp3b/task.md" && grep -qx 'line 0600' "$TMP/hp3b/task.md" &&
     [ "$(q "$TMP/hp3b/host.json" '.could_not_run == []')" = 0 ]; echo $?)"
rm -f "$GHD/issue-1304"
closing example-org/widget#1304 example-org/widget#1303
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/hp4" > /dev/null 2>&1
check "issues: a failed read adds no item and fails nothing" \
  "$([ -f "$TMP/hp4/host.json" ] && [ "$(grep -c ' kind=issue ' "$TMP/hp4/task.md")" = 1 ] && grep -q '^#1303 ' "$TMP/hp4/task.md" &&
     [ "$(q "$TMP/hp4/host.json" '.could_not_run == [] and .related.status == "ok"')" = 0 ]; echo $?)"
check "issues: nothing in an issue title ran" "$([ ! -e z ] && [ ! -e "$TMP/cwd/z" ]; echo $?)"
# A closed pull request takes no related issues, and still its closing issues' text.
cp "$GHD/meta" "$TMP/meta.keep"
jq '.state = "closed" | .merged = false' "$TMP/meta.keep" > "$GHD/meta"
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/hp6" > /dev/null 2>&1
check "issues: a closed pull request still reads its closing issue" \
  "$([ "$(q "$TMP/hp6/host.json" '.related == {status: "not-applicable", open_unlinked: [], sidebar_not_read: false}')" = 0 ] &&
     [ "$(grep -c ' kind=issue ' "$TMP/hp6/task.md")" = 1 ] && grep -q '^#1303 ' "$TMP/hp6/task.md"; echo $?)"
cp "$TMP/meta.keep" "$GHD/meta"
# Without GraphQL the linked set comes from the body's keywords; one issue named twice is read once.
mv "$GHD/threads" "$TMP/threads.keep"; cp "$GHD/meta" "$TMP/meta.keep"
jq '.body = "Fixes #1303. Closes #1303."' "$TMP/meta.keep" > "$GHD/meta"
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/hp5" > /dev/null 2>&1
check "issues: without GraphQL, an issue the body names twice is one item" \
  "$([ "$(q "$TMP/hp5/host.json" '.conversation.path == "rest"' 2> /dev/null)" = 0 ] &&
     [ "$(grep -c ' kind=issue ' "$TMP/hp5/task.md")" = 1 ]; echo $?)"
jq '.body = "Fixes #1303." | .state = "closed" | .merged = false' "$TMP/meta.keep" > "$GHD/meta"
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/hp7" > /dev/null 2>&1
check "issues: without GraphQL, a closed pull request still reads its closing issue" \
  "$([ "$(q "$TMP/hp7/host.json" '.conversation.path == "rest" and .related == {status: "not-applicable", open_unlinked: [], sidebar_not_read: false}')" = 0 ] &&
     [ "$(grep -c ' kind=issue ' "$TMP/hp7/task.md")" = 1 ]; echo $?)"
mv "$TMP/threads.keep" "$GHD/threads"; cp "$TMP/meta.keep" "$GHD/meta"
closing

# An unresolved thread is no open objection when its opener raised it, the pull request author
# replied and the opener then approved the head (github-io.md, Discussion); `answered` has its
# cases in plan-pass-test.sh, here the run: the query's fields, the reviews, the head and the login.
cp "$GHD/threads" "$TMP/threads.keep2"; cp "$GHD/reviews" "$TMP/reviews.keep2"
thread() { # opener id, reply published at, reply drafted at: one unresolved thread, the reply by the author (id 11)
  jq -n --argjson a "$1" --arg t "$2" --arg c "${3:-$2}" '{data: {repository: {pullRequest: {reviewThreads: {pageInfo: {hasNextPage: false}, nodes: [
    {isResolved: false, isOutdated: false, path: "main.tf", line: 3, resolvedBy: null,
     comments: {pageInfo: {hasNextPage: false}, nodes: [
       {author: {__typename: "User", login: "u\($a)", databaseId: $a}, createdAt: "2026-01-01T10:00:00Z", publishedAt: "2026-01-01T10:00:00Z",
        pullRequestReview: {databaseId: 900}, body: "please change"},
       {author: {__typename: "User", login: "author1", databaseId: 11}, createdAt: $c, publishedAt: $t, pullRequestReview: null, body: "done"}]}}]}}}}}' > "$GHD/threads"
}
review() { # user id, state, association, time, commit, login
  jq -n --argjson u "$1" --arg s "$2" --arg a "$3" --arg t "$4" --arg c "${5:-$HEADC}" --arg l "${6:-u$1}" \
    '{id: 501, user: {login: $l, id: $u}, state: $s, author_association: $a, submitted_at: $t, commit_id: $c}'
}
unresolved_after() { # out dir, [host-pass.sh], [login]: the unresolved thread count of the run, reviews on stdin
  jq -s '.' > "$GHD/reviews"
  GH_TOKEN=x bash "${2:-$HP}" run --repo example-org/widget --pr 7 --login "${3-octo-reviewer}" ${4-} --out "$1" > /dev/null 2>&1
  jq -r '.unresolved_threads | length' "$1/host.json" 2> /dev/null
}
thread 20 2026-01-02T10:00:00Z
n="$({ review 20 APPROVED MEMBER 2026-01-03T10:00:00Z; } | unresolved_after "$TMP/th1")"
check "threads: the opener's approval after the author's reply leaves no open thread, signal pass" \
  "$([ "$n" = 0 ] && [ "$(q "$TMP/th1/host.json" '.signals.threads == "pass"')" = 0 ] &&
     [ "$(grep -c ' kind=thread ' "$TMP/th1/task.md")" = 2 ]; echo $?)"
check "threads: the host records with a closed thread pass their own check" \
  "$(GH_TOKEN=x bash "$HP" check "$TMP/th1" --head "$HEADC" | grep -qx 'records accepted'; echo $?)"
n="$({ review 20 APPROVED MEMBER 2026-01-01T12:00:00Z; } | unresolved_after "$TMP/th2")"
check "threads: an approval before the reply leaves the thread open" "$([ "$n" = 1 ]; echo $?)"
n="$({ review 20 APPROVED MEMBER 2026-01-03T10:00:00Z "$BASEC"; } | unresolved_after "$TMP/th3")"
check "threads: an approval of an earlier commit leaves the thread open" "$([ "$n" = 1 ]; echo $?)"
n="$({ review 20 APPROVED MEMBER 2026-01-03T10:00:00Z; review 20 CHANGES_REQUESTED MEMBER 2026-01-04T10:00:00Z; } | unresolved_after "$TMP/th4")"
check "threads: a later CHANGES_REQUESTED of the opener leaves the thread open" "$([ "$n" = 1 ]; echo $?)"
thread 20 2026-01-04T10:00:00Z 2026-01-02T09:00:00Z
n="$({ review 20 APPROVED MEMBER 2026-01-03T10:00:00Z; } | unresolved_after "$TMP/th5")"
check "threads: a reply drafted before the approval and published after it leaves the thread open" "$([ "$n" = 1 ]; echo $?)"
thread 5 2026-01-02T10:00:00Z
n="$({ review 5 APPROVED MEMBER 2026-01-03T10:00:00Z "$HEADC" octo-reviewer; } | unresolved_after "$TMP/th6" "$HP" Octo-Reviewer)"
check "threads: the posting login's own approval, in another letter case, leaves the thread open" "$([ "$n" = 1 ]; echo $?)"
n="$({ review 5 APPROVED MEMBER 2026-01-03T10:00:00Z "$HEADC" octo-reviewer; } | unresolved_after "$TMP/th7" "$HP" "" --render-only)"
check "threads: with an empty login in a render-only run no review is left out" "$([ "$n" = 0 ]; echo $?)"
thread 20 2026-01-02T10:00:00Z
mv "$GHD/reviews" "$TMP/reviews.gone"
GH_TOKEN=x bash "$HP" run --repo example-org/widget --pr 7 --login octo-reviewer --out "$TMP/th8" > /dev/null 2>&1
check "threads: a reviews list that could not be read leaves the thread open" \
  "$([ "$(q "$TMP/th8/host.json" '.unresolved_threads | length == 1 and .[0].path == "main.tf"')" = 0 ] &&
     [ "$(q "$TMP/th8/host.json" '.signals.review_decision == "unknown"')" = 0 ]; echo $?)"
mv "$TMP/reviews.gone" "$GHD/reviews"
# Negative self-check: copies of the reader that skip a field of the run are caught by these cases.
th_mut() { # name, perl expression on host-pass.sh, the case that must change: closed (th1) or open (th3, th5)
  local d="$TMP/th-mut-$1"; cp -R "$SK" "$d"
  perl -0pi -e "$2" "$d/host-pass.sh"
  if cmp -s "$d/host-pass.sh" "$SK/host-pass.sh"; then check "self-check: thread mutation $1 changes the file" 1; return; fi
  thread 20 2026-01-02T10:00:00Z
  a="$({ review 20 APPROVED MEMBER 2026-01-03T10:00:00Z; } | unresolved_after "$TMP/thm-a-$1" "$d/host-pass.sh")"
  b="$({ review 20 APPROVED MEMBER 2026-01-03T10:00:00Z "$BASEC"; } | unresolved_after "$TMP/thm-b-$1" "$d/host-pass.sh")"
  thread 20 2026-01-04T10:00:00Z 2026-01-02T09:00:00Z
  c="$({ review 20 APPROVED MEMBER 2026-01-03T10:00:00Z; } | unresolved_after "$TMP/thm-c-$1" "$d/host-pass.sh")"
  check "self-check: thread mutation $1 is caught" "$([ "$a $b $c" != "0 1 1" ]; echo $?)"
}
th_mut no-head 's/\$meta\[0\]\.user\.id; \$head\)/\$meta[0].user.id; "")/'
check "threads: the query asks for publishedAt and the review of each comment, as github-io.md states it" \
  "$(grep -q 'nodes{author{__typename login ... on User{databaseId}} publishedAt pullRequestReview{databaseId} body}' "$SK/host-pass.sh" &&
     grep -q 'nodes{author{__typename login ... on User{databaseId}} publishedAt pullRequestReview{databaseId} body}' "$SK/github-io.md"; echo $?)"
th_mut no-author-id 's/\$meta\[0\]\.user\.id; \$head\)/0; \$head)/'
cp "$TMP/threads.keep2" "$GHD/threads"; cp "$TMP/reviews.keep2" "$GHD/reviews"

# --- 5. usage and run directory refusals --------------------------------------------------------------
# verify --outside, cmd_verify taken from the script with verify-pass.sh stubbed: an example refused after a
# proven sandbox never reaches the run outside it, and with no other one there is none.
mkdir -p "$TMP/vo/here" "$TMP/vo/run/state"; printf '#!/bin/bash\necho "$*" >> "%s"\n[ "$1" != merge ] || cp "%s" "${@: -1}"\n' "$TMP/vo/log" "$TMP/vo/run/verify.json" > "$TMP/vo/here/verify-pass.sh"
jq -n '{dirs: [("a", "b", "c") | {dir: "examples/\(.)", reason: "verified", head: {record: (if . == "c" then "code-result" else "not-run-environment" end), validate: 0}, base: null}]}' > "$TMP/vo/run/verify.json"
vo() { # script, the refused examples: the arguments of the run, and what the user reads in vo.out
  : > "$TMP/vo/log"; { echo proven; for x in $2; do echo "refused examples/$x"; done; } > "$TMP/vo/run/verify-sandbox.txt"
  sed -n '/^cmd_verify()/,/^}/p' "$1" > "$TMP/vo/fn.sh"
  HERE="$TMP/vo/here" RUN="$TMP/vo/run" MB=x PREFIX='' bash -c 'need_full() { :; }; note() { :; }; depth() { echo deep; }; escalate() { :; }; plain_ok() { :; }; fail() { echo "fail $1"; exit 1; }
    . "$1"; cmd_verify --outside' _ "$TMP/vo/fn.sh" > "$TMP/vo/out" 2>&1
}
voleft() { vo "$1" b && grep -- '--unconfined --dir examples/a$' "$TMP/vo/log" > /dev/null && ! grep examples/b "$TMP/vo/log" > /dev/null && grep '^verify: 1 not run outside the sandbox, which this run proved before: review again$' "$TMP/vo/out" > /dev/null &&
  vo "$1" "a b" && [ ! -s "$TMP/vo/log" ] && [ "$(cat "$TMP/vo/out")" = "verify: 2 not run outside the sandbox, which this run proved before: review again" ]; }
voleft "$RR"; check "verify --outside leaves out what the run refused after a proven sandbox" $?
sed 's/if grep -qxF "refused $d" [^;]*; then/if false; then/' "$RR" > "$TMP/vo/mut.sh"
check "the mutation that runs a refused example outside is caught" "$(! cmp -s "$RR" "$TMP/vo/mut.sh" && ! voleft "$TMP/vo/mut.sh"; echo $?)"
check "usage: a run directory outside the pattern is refused" "$(run_rr verify /tmp > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
check "usage: a repository with a shell word is refused" "$(run_rr prepare --repo 'a/$(touch x)' --pr 1 > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
check "usage: a profile name that starts like an option is refused" \
  "$(run_rr prepare --repo a/b --pr 1 --profile -x --role-arn arn:aws:iam::000000000000:role/r > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
check "prepare: profile and profile-dir both given is a usage error" \
  "$(run_rr prepare --repo a/b --pr 1 --module-profile in-repo-modules --module-profile-dir /x > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
check "prepare: a relative profile-dir is a usage error" \
  "$(run_rr prepare --repo a/b --pr 1 --module-profile-dir rel/x > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
# Long values under the system bash: a role name of 512 characters and a 300 character path pass.
LONGARN="arn:aws:iam::000000000000:role/$(printf 'r%.0s' $(seq 512))"
run_rr prepare --repo example-org/nothing --pr 7 --profile p1 --role-arn "$LONGARN" > "$TMP/p6.out" 2>&1
check "regex: a role ARN with a 512 character name is accepted by $SH" "$([ $? = 1 ] && grep -q '^prepare refused: ' "$TMP/p6.out"; echo $?)"
RUN="$(sed -n 's/^RUN=//p' "$TMP/p6.out")"; [ -z "$RUN" ] || run_rr cleanup "$RUN" > /dev/null
check "regex: a role ARN with a 513 character name is refused" \
  "$(run_rr prepare --repo a/b --pr 1 --profile p1 --role-arn "${LONGARN}r" > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
sed -n '/^path_re=/p; /^plain_ok()/p' "$RR" > "$TMP/plain.sh"
printf '%s\n' '. "$1"; plain_ok "$2"' > "$TMP/plain-check.sh"
P300="examples/$(printf 'a%.0s' $(seq 291))"
check "regex: a 300 character path passes plain_ok under $SH" "$("$SH" "$TMP/plain-check.sh" "$TMP/plain.sh" "$P300"; echo $?)"
check "regex: a 301 character path does not" "$("$SH" "$TMP/plain-check.sh" "$TMP/plain.sh" "${P300}a"; [ $? = 1 ]; echo $?)"
# A shell-side pattern (=~, grep -E, sed -E or a *_re/*RE variable) with a bound over 255.
check "regex: no shell-side repetition bound over 255 in the skill's scripts" \
  "$(find "$SKILL/references" -name '*.sh' -exec perl -ne 'next if /^\s*#/; next unless /=~|_re=|RE=|grep -[a-zA-Z]*E|sed -[a-zA-Z]*E/;
     while (/\{(\d+)(?:,(\d*))?\}/g) { if ($1 > 255 or ($2 // 0) > 255) { print "$ARGV:$.: $_"; } }' {} + | grep . > /dev/null; [ $? = 1 ]; echo $?)"
check "usage: --owner-depth takes only deep" "$(run_rr prepare --repo a/b --pr 1 --owner-depth light > /dev/null 2>&1; [ $? = 2 ]; echo $?)"
check "the script has no eval and no bash -c" "$(! grep -nE '(^|[;&|(])[[:space:]]*eval[[:space:]]|bash -c' "$SKILL/references/review-run.sh"; echo $?)"
check "nothing in a host string ran, end of run" "$(no_stray)"

# --- 5b. End to end with the real mtf-facts: depth from prepare, the handover diff for lint ------------
# The binary is built from the facts repository named by MTF_FACTS_SRC (default: a sibling checkout
# ../facts); without Go or that checkout the section is skipped with a note.
# MTF_FACTS_BIN names a built binary to use instead. With MTF_FACTS_REQUIRED=1 (CI) no usable binary fails.
FACTS_SRC="${MTF_FACTS_SRC:-$SRC/../facts}"
e2e_unavailable() { # no binary: a skip note, or with MTF_FACTS_REQUIRED=1 a failed check
  if [ "${MTF_FACTS_REQUIRED:-}" = 1 ]; then check "e2e: MTF_FACTS_REQUIRED=1 and no usable mtf-facts (MTF_FACTS_BIN='${MTF_FACTS_BIN:-}')" 1
  else echo "skip end to end: no MTF_FACTS_BIN, and no Go toolchain or no facts checkout at $FACTS_SRC (set MTF_FACTS_SRC)"; fi
}
check "e2e: a missing binary fails under MTF_FACTS_REQUIRED=1 and is skipped without it" \
  "$(MTF_FACTS_REQUIRED=1 e2e_unavailable | grep -q '^FAIL' && MTF_FACTS_REQUIRED= e2e_unavailable | grep -q '^skip'; echo $?)"
mkdir -p "$TMP/real"
if { [ -n "${MTF_FACTS_BIN:-}" ] && [ -x "$MTF_FACTS_BIN" ] && cp "$MTF_FACTS_BIN" "$TMP/real/mtf-facts"; } ||
    { command -v go > /dev/null && [ -d "$FACTS_SRC/cmd/mtf-facts" ] &&
      (cd "$FACTS_SRC" && go build -o "$TMP/real/mtf-facts" ./cmd/mtf-facts) > /dev/null 2>&1; }; then
  SK2="$TMP/skill2/references"; mkdir -p "$TMP/skill2"; cp -R "$SKILL/references" "$SK2"
  cp "$SK/ladder-pass.sh" "$SK2/ladder-pass.sh" # acquisition needs the network; the classifier runs without its schema
  mkrepo2() { # case -> a module with one example, the change of the case, and its gh answers
    local w="$TMP/work-e2e" b="$TMP/remote/example-org/e2e.git"
    rm -rf "$w" "$b"; mkdir -p "$w/examples/one"; git init -q "$w"
    printf 'resource "aws_s3_bucket" "this" {\n  bucket = var.name\n\n  force_destroy = false\n}\n' > "$w/main.tf"
    printf 'variable "name" {\n  type = string\n}\n' > "$w/variables.tf"
    printf 'output "id" {\n  value = aws_s3_bucket.this.id\n}\n' > "$w/outputs.tf"
    printf 'terraform {\n  required_providers {\n    aws = {\n      source  = "hashicorp/aws"\n      version = ">= 5.0"\n    }\n  }\n}\n' > "$w/versions.tf"
    printf 'module "m" {\n  source = "../.."\n  name   = "x"\n}\n' > "$w/examples/one/main.tf"
    printf '# m\n\nA module.\n' > "$w/README.md"
    (cd "$w" && git add -A && git -c user.name=t -c user.email=t@t commit -q -m base)
    BASEC="$(git -C "$w" rev-parse HEAD)"
    case "$1" in
      readme) printf '# m\n\nA module, better described.\n' > "$w/README.md" ;;
      arg) sed -i.bak 's/force_destroy = false/force_destroy = true/' "$w/main.tf" && rm "$w/main.tf.bak" ;;
      floor) sed -i.bak 's/>= 5.0/>= 6.0/' "$w/versions.tf" && rm "$w/versions.tf.bak" ;;
    esac
    (cd "$w" && git add -A && git -c user.name=t -c user.email=t@t commit -q -m head)
    HEADC="$(git -C "$w" rev-parse HEAD)"
    git clone -q --bare "$w" "$b"; git -C "$b" update-ref refs/pull/7/head "$HEADC"
    git -C "$b" config uploadpack.allowAnySHA1InWant true
    tree() { git -C "$w" ls-tree -r -l "$1" | awk -v OFS='\t' '{print $1, $2, $3, $4, substr($0, index($0, "\t") + 1)}' |
      jq -R -s '{truncated: false, tree: [split("\n")[] | select(. != "") | split("\t") | {mode: .[0], type: .[1], sha: .[2], size: (.[3] | tonumber), path: .[4]}]}'; }
    tree "$HEADC" > "$GHD/tree-$HEADC"; tree "$BASEC" > "$GHD/tree-$BASEC"
    ghfiles open false APPROVED
    # The files list as GitHub gives it, a blank context line written as an empty line.
    git -C "$w" diff --numstat "$BASEC" "$HEADC" | while IFS="$(printf '\t')" read -r a d f; do
      git -C "$w" diff "$BASEC" "$HEADC" -- "$f" | sed -n '/^@@/,$p' | sed 's/^ $//' |
        jq -R -s --arg f "$f" --argjson a "$a" --argjson d "$d" '{filename: $f, status: "modified", additions: $a, deletions: $d, patch: rtrimstr("\n")}'
    done | jq -s '.' > "$GHD/files"
    jq '.changed_files = 1' "$GHD/meta" > "$GHD/meta.t" && mv "$GHD/meta.t" "$GHD/meta"
  }
  e2e() { # case -> RUN
    mkrepo2 "$1"
    (cd "$TMP/cwd" && PATH="$TMP/real:$PATH" "$SH" "$SK2/review-run.sh" prepare --repo example-org/e2e --pr 7) > "$TMP/e2e.out" 2>&1
    RUN="$(sed -n 's/^RUN=//p' "$TMP/e2e.out")"
  }
  e2e readme
  check "e2e: a README-only change is light through prepare and the real mtf-facts" \
    "$([ "$(jq -r '.depth + " " + (.reasons | join(","))' "$RUN/index.json")" = "light light-docs-only" ]; echo $?)"
  (cd "$TMP/cwd" && "$SH" "$SK2/review-run.sh" cleanup "$RUN") > /dev/null
  e2e arg
  check "e2e: a one-line resource argument change is focused" \
    "$([ "$(jq -r '.depth' "$RUN/index.json")" = focused ]; echo $?)"
  for c in verify plan ladder; do (cd "$TMP/cwd" && PATH="$TMP/real:$PATH" "$SH" "$SK2/review-run.sh" "$c" "$RUN") > /dev/null 2>&1; done
  echo ok > "$RUN/state/schema" # the schema pass needs the mirror; its own test covers it
  (cd "$TMP/cwd" && PATH="$TMP/real:$PATH" "$SH" "$SK2/review-run.sh" handover "$RUN") > /dev/null 2>&1
  check "e2e: the handover diff writes a blank context line with its leading space" \
    "$(grep -qx ' ' "$RUN/handover/change.diff" && ! grep -qx '' "$RUN/handover/change.diff"; echo $?)"
  "$TMP/real/mtf-facts" lint "$RUN/clone" --diff "$RUN/handover/change.diff" --json > /dev/null 2> "$TMP/lint.err"
  lrc=$?
  check "e2e: mtf-facts lint --diff accepts the handover diff (exit $lrc)" "$([ "$lrc" != 2 ] && ! grep -q 'hunk line' "$TMP/lint.err"; echo $?)"
  (cd "$TMP/cwd" && "$SH" "$SK2/review-run.sh" cleanup "$RUN") > /dev/null
  e2e floor
  check "e2e: a provider floor bump is deep" \
    "$([ "$(jq -r '.depth' "$RUN/index.json")" = deep ]; echo $?)"
  (cd "$TMP/cwd" && "$SH" "$SK2/review-run.sh" cleanup "$RUN") > /dev/null
  # A pure move of a variables file out of the module root, its variable still used by main.tf: with
  # the real mtf-facts the classify step never ends inert, by the engine's reading of the removed file
  # or by the host guard on a removed file with no patch.
  MV="$TMP/e2e-move"; rm -rf "$MV"; mkdir -p "$MV/mod" "$MV/out"
  printf 'resource "aws_s3_bucket" "this" {\n  bucket = var.x\n}\n' > "$MV/mod/main.tf"
  jq -n '[{filename: "other/vars.tf", previous_filename: "mod/vars.tf", status: "renamed", additions: 0, deletions: 0, changes: 0}]' > "$MV/files.json"
  mvc() { # behaviour-pass.sh copy -> the classify result: inert, classified or not-run
    rm -rf "$MV/out" && mkdir -p "$MV/out"
    bash "$1" classify --facts "$TMP/real/mtf-facts" --dir "$MV/mod" --diff "$MV/files.json" --prefix mod --out "$MV/out" > /dev/null 2>&1
    if [ -f "$MV/out/behaviour.json" ]; then jq -r 'if .inert then "inert" else "classified" end' "$MV/out/behaviour.json"; else echo not-run; fi
  }
  check "e2e: a variables file moved out of the module root never classifies inert" "$([ "$(mvc "$SK2/behaviour-pass.sh")" != inert ]; echo $?)"
  perl -0pe 's/\(\$in != "diff" or \$d == \[\] or \(\[/(true or ([/' "$SK2/behaviour-pass.sh" > "$SK2/behaviour-pass-noguard.sh"
  check "e2e: the copy without the guard differs from the script" "$( ! cmp -s "$SK2/behaviour-pass.sh" "$SK2/behaviour-pass-noguard.sh"; echo $?)"
  if [ "$(mvc "$SK2/behaviour-pass-noguard.sh")" = inert ]; then echo "ok   e2e: this mtf-facts reads the move as inert, so the host guard is what refuses it"
  else echo "note e2e: this mtf-facts does not read the move as inert; the host guard is not exercised live"; fi
  rm -f "$SK2/behaviour-pass-noguard.sh"
else
  e2e_unavailable
fi

# --- 5c. A branch that merged the base into work older than the merge base ----------------------------
# The history cutoff a day before the merge base drops the branch side of the merge, so the clone shows
# no merge base until prepare starts the history at the oldest pull request commit.
mkmerge() { # name -> a bare repository whose head merges main into a branch forked months before; sets HEADC BASEC
  local w="$TMP/work-$1" b="$TMP/remote/example-org/$1.git" d
  rm -rf "$w" "$b"; mkdir -p "$w"; git init -q -b main "$w"
  cm() { GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git -C "$w" -c user.name=t -c user.email=t@t commit -q -m "$2"; }
  (cd "$w" && mkdir -p examples/one examples/two && printf 'resource "x" "y" {}\n' > main.tf &&
    printf 'module "m" { source = "../.." }\n' > examples/two/main.tf && : > variables.tf && printf 'terraform {}\n' > versions.tf &&
    printf 'module "m" { source = "../.." }\n' > examples/one/main.tf && printf '# w\n' > README.md && git add -A)
  cm 2026-01-01T00:00:00Z base
  git -C "$w" checkout -q -b feat; printf '# w\nmore\n' > "$w/README.md"; git -C "$w" add -A; cm 2026-01-02T00:00:00Z early
  git -C "$w" checkout -q main; printf 'l\n' > "$w/LICENSE"; git -C "$w" add -A; cm 2026-06-01T00:00:00Z tip
  BASEC="$(git -C "$w" rev-parse HEAD)"
  git -C "$w" checkout -q feat
  GIT_AUTHOR_DATE=2026-06-10T00:00:00Z GIT_COMMITTER_DATE=2026-06-10T00:00:00Z git -C "$w" -c user.name=t -c user.email=t@t merge -q --no-ff -m merge main
  mkdir -p "$w/docs"; printf 'x\n' > "$w/docs/a;b.md"; printf 'y\n' > "$w/\$(touch x).md"; git -C "$w" add -A; cm 2026-06-11T00:00:00Z head
  HEADC="$(git -C "$w" rev-parse HEAD)"
  git clone -q --bare "$w" "$b"; git -C "$b" update-ref refs/pull/7/head "$HEADC"
  git -C "$b" config uploadpack.allowAnySHA1InWant true
  tree "$HEADC" > "$GHD/tree-$HEADC"; tree "$BASEC" > "$GHD/tree-$BASEC"
  jq -n '[{commit: {committer: {date: "2026-01-02T00:00:00Z"}}}, {commit: {committer: {date: "2026-06-11T00:00:00Z"}}}]' > "$GHD/prcommits"
}
mkmerge oldfeat; ghfiles open false APPROVED
run_rr prepare --repo example-org/oldfeat --pr 7 > "$TMP/p7.out" 2>&1
RUN="$(sed -n 's/^RUN=//p' "$TMP/p7.out")"
check "history: a branch that merged the base into older work is prepared, not refused" \
  "$([ -d "$RUN" ] && grep -q '^next: ' "$TMP/p7.out" && ! grep -q 'prepare refused' "$TMP/p7.out"; echo $?)"
check "history: git merge-base --all of the base and the head is the merge base alone" \
  "$([ "$(git -C "$RUN/clone" merge-base --all "$BASEC" HEAD)" = "$BASEC" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null 2>&1
rm -f "$GHD/prcommits"
run_rr prepare --repo example-org/oldfeat --pr 7 > "$TMP/p8.out" 2>&1
check "history: with no pull request commit list the run is refused, never prepared on a short history" \
  "$(grep -q '^prepare refused: depth-aborted' "$TMP/p8.out"; echo $?)"
run_rr cleanup "$(sed -n 's/^RUN=//p' "$TMP/p8.out")" > /dev/null 2>&1

# --- 5b. An empty base: the new module handover; the self-authored clamp ---------------------------
# The base commit holds no file, the head adds a whole module: the task states the reviewer's new
# module shape and names no diff. The posting login is the author, so a block is clamped to COMMENT.
mkempty() { # name -> bare repo whose base commit has an empty tree; sets HEADC BASEC
  local w="$TMP/work-$1" b="$TMP/remote/example-org/$1.git"
  rm -rf "$w" "$b"; mkdir -p "$w"; git init -q "$w"
  git -C "$w" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
  BASEC="$(git -C "$w" rev-parse HEAD)"
  (cd "$w" && mkdir -p examples/one && printf 'resource "x" "y" {}\n' > main.tf && : > variables.tf &&
    printf 'terraform {}\n' > versions.tf && printf 'module "m" { source = "../.." }\n' > examples/one/main.tf &&
    printf '# w\n' > README.md && git add -A && git -c user.name=t -c user.email=t@t commit -q -m head)
  HEADC="$(git -C "$w" rev-parse HEAD)"
  git clone -q --bare "$w" "$b"; git -C "$b" update-ref refs/pull/7/head "$HEADC"
  git -C "$b" config uploadpack.allowAnySHA1InWant true
  git -C "$w" ls-tree -r -l "$HEADC" | awk -v OFS='\t' '{print $1, $2, $3, $4, substr($0, index($0, "\t") + 1)}' |
    jq -R -s '{truncated: false, tree: [split("\n")[] | select(. != "") | split("\t") | {mode: .[0], type: .[1], sha: .[2], size: (.[3] | tonumber), path: .[4]}]}' \
    > "$GHD/tree-$HEADC"
  echo '{"truncated": false, "tree": []}' > "$GHD/tree-$BASEC"
}
mkempty fresh; ghfiles open false APPROVED
jq '.changed_files = 5' "$GHD/meta" > "$TMP/meta" && cp "$TMP/meta" "$GHD/meta"
jq -n '[("main.tf", "variables.tf", "versions.tf", "examples/one/main.tf", "README.md")
  | {filename: ., status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+x"}]' > "$GHD/files"
echo '{"login": "author1", "type": "User", "id": 11}' > "$GHD/user"
run_rr prepare --repo example-org/fresh --pr 7 > "$TMP/p9.out" 2>&1
RUN="$(sed -n 's/^RUN=//p' "$TMP/p9.out")"
check "empty base: prepare records a new module and says so" \
  "$(q "$RUN/index.json" '.status == "ok" and .new_module == true' | grep -qx 0 &&
     grep -qx 'base: no file under the module root, reviewed as a new module' "$TMP/p9.out" && lines_ok "$TMP/p9.out" | grep -qx 0; echo $?)"
full; run_rr handover "$RUN" > /dev/null
T="$RUN/handover/task.md"
check "empty base: the task states the new module shape and names no diff, changed paths or merge base" \
  "$(grep -qx 'New module: the workspace holds a whole module with no base. Its merge base holds no file under the module root, so every file in the workspace, .git/ excluded, is added.' "$T" &&
     ! grep -q '^Changed paths:$\|^The diff:$\|^```diff$\|^Diff: \|^Merge base: \|^Base tree: \|^+++ b/' "$T" &&
     grep -qx "Head revision: $HEADC" "$T" && grep -q '^Write short: ' "$T" &&
     awk '/^New module: /{m=NR} /^Write short: /{w=NR} /^UNTRUSTED-[0-9a-f]{12} BEGIN$/{b=NR} END{exit !(m && m < w && w < b)}' "$T"; echo $?)"
printf '[{"id": "F-001", "rule_id": "profile.owner-identifier", "severity": "MEDIUM", "file": "versions.tf", "line": null, "summary": "The owner is not the family organization.", "suggested_fix": "Name terraform-aws-modules as the owner."}]\n' > "$TMP/f9.json"
run_rr render "$RUN" --findings "$TMP/f9.json" --assessment "$TMP/a0.txt" --out "$TMP/render9" > "$TMP/re9.out" 2>&1
check "own pull request: a block is clamped to COMMENT beside the render line, result.json keeps the event" \
  "$(grep -q '^rendered block (ladder rule 6), proposed event REQUEST_CHANGES, ' "$TMP/re9.out" &&
     grep -qx 'clamp: own pull request, propose COMMENT in place of REQUEST_CHANGES' "$TMP/re9.out" &&
     q "$TMP/render9/result.json" '.proposed_event == "REQUEST_CHANGES"' | grep -qx 0; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# The same pull request with another login: no clamp line; a base holding a file: no new module.
echo '{"login": "octo-reviewer", "type": "User", "id": 5}' > "$GHD/user"
prep_fresh() { run_rr prepare --repo example-org/fresh --pr 7 > "$TMP/p9.out" 2>&1; RUN="$(sed -n 's/^RUN=//p' "$TMP/p9.out")"; }
prep_fresh; full; run_rr handover "$RUN" > /dev/null
run_rr render "$RUN" --findings "$TMP/f9.json" --assessment "$TMP/a0.txt" --out "$TMP/render10" > "$TMP/re10.out" 2>&1
check "another login: no clamp line" "$(grep -q 'proposed event REQUEST_CHANGES' "$TMP/re10.out" && ! grep -q '^clamp:' "$TMP/re10.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
mkrepo widget; ghfiles open false APPROVED
prep; full; run_rr handover "$RUN" > /dev/null
check "a base holding the module: no new module, the diff and the merge base cross" \
  "$(q "$RUN/index.json" '.new_module == false' | grep -qx 0 && ! grep -q '^New module: ' "$RUN/handover/task.md" &&
     grep -q '^Diff: ' "$RUN/handover/task.md" && grep -q '^Merge base: ' "$RUN/handover/task.md" && ! grep -q '^base: ' "$TMP/p.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null

# --- 5b. A locked pull request: prepare prints one line and index.json carries the lock; the body
# renders byte for byte as the unlocked one, since a lock changes neither the verdict nor the body.
mkrepo widget; ghfiles open false APPROVED
lockrun() { # out directory; renders the light run end to end
  prep --render-only; full; run_rr handover "$RUN" > /dev/null; render_to "$1"
}
lockrun "$TMP/render-unlocked"
check "lock: an unlocked pull request prints no lock line and records locked false" \
  "$(! grep -q '^locked: ' "$TMP/p.out" && [ "$(q "$RUN/index.json" '.state.locked == false and .state.lock_reason == null')" = 0 ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null
jq '.locked = true | .active_lock_reason = "resolved"' "$GHD/meta" > "$TMP/meta-l" && cp "$TMP/meta-l" "$GHD/meta"
lockrun "$TMP/render-locked"
check "lock: prepare prints the lock line with its reason" \
  "$(grep -qx 'locked: yes (resolved), posting needs an unlock first' "$TMP/p.out" && [ "$(lines_ok "$TMP/p.out")" = 0 ]; echo $?)"
check "lock: host.json and index.json carry the lock" \
  "$([ "$(q "$RUN/host/host.json" '.state.locked == true and .state.lock_reason == "resolved"')" = 0 ] &&
     [ "$(q "$RUN/index.json" '.state.locked == true and .state.lock_reason == "resolved"')" = 0 ]; echo $?)"
check "lock: the body is byte for byte the unlocked render" \
  "$([ -s "$TMP/render-locked/comment.md" ] && cmp -s "$TMP/render-unlocked/comment.md" "$TMP/render-locked/comment.md"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
jq '.active_lock_reason = null' "$GHD/meta" > "$TMP/meta-l" && cp "$TMP/meta-l" "$GHD/meta"
prep --render-only
check "lock: a lock with no reason prints none" "$(grep -qx 'locked: yes (none), posting needs an unlock first' "$TMP/p.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# Negative self-check: review-run.sh without the lock line prints none for a locked pull request.
cp "$RR" "$TMP/rr-keep"
perl -ni -e 'print unless /posting needs an unlock first/' "$RR"
prep --render-only
check "self-check: the lock line, removed from review-run.sh, is missed" \
  "$(! cmp -s "$RR" "$TMP/rr-keep" && ! grep -q '^locked: ' "$TMP/p.out" && [ -n "$RUN" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null
cp "$TMP/rr-keep" "$RR"

# --- 5c. plan.json from a prepared run: prepare pins the pull request, render writes the plan;
# a head ref outside the pin grammar leaves no pin and so no plan, after the body is rendered.
mkrepo widget; HEADREF=feat/pr-branch ghfiles open false APPROVED
prep; full; run_rr handover "$RUN" > /dev/null
check "prepare: state/pin.json is the nine-field pin of the pull request read, and state/stage.json the read time and token id" \
  "$(jq -e -L "$SKILL/references" --arg h "$HEADC" --arg b "$BASEC" 'include "stage-contract"; pin_ok and .target == "example-org/widget#7"
     and .number == 7 and .head_ref == "feat/pr-branch" and .head_sha == $h and .base_sha == $b and .merge_base == $b
     and (keys | length) == 9' "$RUN/state/pin.json" > /dev/null &&
   jq -e '.reviewer_id == 5 and (.read_at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))' "$RUN/state/stage.json" > /dev/null; echo $?)"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render-plan" > "$TMP/rpl.out" 2>&1
check "plan.json: a prepared run's render writes a plan of the run's pin, no findings, null profile" \
  "$([ $? = 0 ] && [ "$(sok "$TMP/render-plan/plan.json")" = 0 ] && jq -e --arg h "$HEADC" '.pin.head_sha == $h and .findings == [] and .reviewer_id == 5
     and .module_profile == null and .module_prefix == "" and (.handover_block | startswith("UNTRUSTED-"))' "$TMP/render-plan/plan.json" > /dev/null; echo $?)"
check "plan.json: the run's own render output stays at most 30 lines" "$(lines_ok "$TMP/rpl.out")"
run_rr cleanup "$RUN" > /dev/null
# A triage handover writes no RECORD line: the preview reads its items up to the END line.
prep --triage; run_rr handover "$RUN" > /dev/null
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render-triage" > "$TMP/rtr.out" 2>&1
check "fix-plan.md: a triage render with --out writes plan.json and fix-plan.md, the block with no RECORD line" \
  "$([ $? = 0 ] && [ "$(sok "$TMP/render-triage/plan.json")" = 0 ] && ! jq -e '.handover_block | test("\nRECORD-")' "$TMP/render-triage/plan.json" > /dev/null &&
     [ -s "$TMP/render-triage/fix-plan.md" ] && [ ! -e "$TMP/render-triage/fix-plan.md.tmp" ] &&
     grep -qx "fix-plan: $TMP/render-triage/fix-plan.md" "$TMP/rtr.out" && grep -q '^### Item 1 of ' "$TMP/render-triage/fix-plan.md" &&
     ! grep -q 'UNTRUSTED-' "$TMP/render-triage/fix-plan.md"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# The pin read after the host reads answers another base SHA: the pin must match the host's base too.
HEADREF=feat/pr-branch ghfiles open false APPROVED
jq --arg b "$HEADC" '.base.sha = $b' "$GHD/meta" > "$GHD/meta-next"
prep
check "prepare: a pin read whose base SHA is not the host's leaves no pin" \
  "$([ -n "$RUN" ] && [ ! -e "$GHD/meta-next" ] && [ "$(jq -r .base_sha "$RUN/host/host.json")" = "$BASEC" ] && [ ! -e "$RUN/state/pin.json" ]; echo $?)"
[ -z "$RUN" ] || run_rr cleanup "$RUN" > /dev/null
rm -f "$GHD/meta-next"
ghfiles open false APPROVED
prep; full; run_rr handover "$RUN" > /dev/null
check "prepare: a head ref outside the pin grammar leaves no pin, and the run goes on" "$([ ! -e "$RUN/state/pin.json" ] && [ -f "$RUN/index.json" ]; echo $?)"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render-nopin" > "$TMP/rnp.out" 2>&1
check "plan.json: with no pin render still exits 0, writes the body and result.json and no plan.json" \
  "$([ $? = 0 ] && [ -s "$TMP/render-nopin/comment.md" ] && [ -f "$TMP/render-nopin/result.json" ] && [ ! -e "$TMP/render-nopin/plan.json" ] &&
     grep -qx 'plan: not written, prepare recorded no valid pin' "$TMP/rnp.out"; echo $?)"
check "plan.json: nothing in a branch name ran" "$(no_stray)"
run_rr cleanup "$RUN" > /dev/null
HEADREF=feat/pr-branch ghfiles open false APPROVED
prep; full; run_rr handover "$RUN" > /dev/null
mv "$GHD/meta" "$TMP/meta-gone"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render-nolive" > "$TMP/rnl.out" 2>&1
rc=$?; mv "$TMP/meta-gone" "$GHD/meta"
check "plan.json: a failed render-time pulls read exits 0, keeps the body and result.json, writes no plan" \
  "$([ $rc = 0 ] && [ -s "$TMP/render-nolive/comment.md" ] && [ -f "$TMP/render-nolive/result.json" ] && [ ! -e "$TMP/render-nolive/plan.json" ] &&
     [ ! -e "$TMP/render-nolive/plan.json.tmp" ] && grep -qx 'plan: not written, the pull request could not be read again' "$TMP/rnl.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
ghfiles open false APPROVED

# --- 5c2. Our earlier review (github-io.md, The Post Record): record keeps the posted review's
# plan.json and body digest after the write; prepare reads it back for the posting login's own
# CHANGES_REQUESTED with the edit check; handover hands its blocking findings to the reviewer; render
# shows the reviewer's judgment of each. A missing, edited or unbound record leaves the block standing.
HEADREF=feat/pr-branch ghfiles open false APPROVED
jq -n '[{id: "F-001", rule_id: "structure.wrong-file", severity: "HIGH", file: "README.md", line: 1,
  summary: "The line is in the wrong file.", suggested_fix: "Move the line."}]' > "$TMP/fe.json"
prep; full; run_rr handover "$RUN" > /dev/null
run_rr render "$RUN" --findings "$TMP/fe.json" --assessment "$TMP/a0.txt" --out "$TMP/rec-out" > /dev/null 2>&1
run_rr cleanup "$RUN" > /dev/null
own_review() { # id, user id, commit, body file -> the single review read
  jq -n --argjson id "$1" --argjson u "$2" --arg c "$3" --rawfile b "$4" \
    '{id: $id, user: {login: "octo-reviewer", id: $u}, state: "CHANGES_REQUESTED", commit_id: $c, body: $b}' > "$GHD/review-$1"
}
printf '%s' "$(cat "$TMP/rec-out/comment.md")" > "$TMP/posted.txt"
own_review 41 5 "$HEADC" "$TMP/posted.txt"
RECD="$XDG_STATE_HOME/modulestf/pr-review/records/example-org/widget/7"
rec() { run_rr record --out "$1" --review-id "${2:-41}" > "$TMP/rec.out" 2>&1; }
cp -R "$TMP/rec-out" "$TMP/rec-body"; printf 'other\n' > "$TMP/rec-body/comment.md"
rec "$TMP/rec-body"
check "record: a review that does not carry the rendered body is refused, nothing kept" \
  "$([ $? = 1 ] && grep -qx 'review-run.sh: record refused: review 41 does not carry the rendered body' "$TMP/rec.out" && [ ! -e "$RECD/41.json" ]; echo $?)"
own_review 41 6 "$HEADC" "$TMP/posted.txt"; rec "$TMP/rec-out"
check "record: a review of another user is refused" "$([ $? = 1 ] && [ ! -e "$RECD/41.json" ]; echo $?)"
own_review 41 5 "$BASEC" "$TMP/posted.txt"; rec "$TMP/rec-out"
check "record: a review of another commit than the plan's head is refused" "$([ $? = 1 ] && [ ! -e "$RECD/41.json" ]; echo $?)"
rec "$TMP/rec-none"
check "record: an output directory with no plan.json is refused" "$([ $? = 1 ] && grep -q 'holds no plan.json and comment.md' "$TMP/rec.out"; echo $?)"
own_review 41 5 "$HEADC" "$TMP/posted.txt"; rec "$TMP/rec-out"
check "record: the posted review is kept, plan.json byte for byte, with the body digest" \
  "$([ $? = 0 ] && cmp -s "$RECD/41.plan.json" "$TMP/rec-out/plan.json" &&
     cmp -s "$RECD/41.carried.json" "$TMP/rec-out/carried.json" && [ "$(jq -c . "$TMP/rec-out/carried.json")" = '[]' ] &&
     jq -e --arg b "$(openssl dgst -sha256 -r < "$TMP/posted.txt" | cut -d' ' -f1)" --arg p "$(openssl dgst -sha256 -r < "$TMP/rec-out/plan.json" | cut -d' ' -f1)" \
       --arg c "$(openssl dgst -sha256 -r < "$TMP/rec-out/carried.json" | cut -d' ' -f1)" \
       '. == {format: 1, review_id: 41, target: "example-org/widget#7", state: "CHANGES_REQUESTED", body_sha256: $b, plan_sha256: $p, carried_sha256: $c}' "$RECD/41.json" > /dev/null &&
     [ "$(stat -c %a "$RECD" 2> /dev/null || stat -f %Lp "$RECD")" = 700 ]; echo $?)"
rec "$TMP/rec-out"
check "record: a review already recorded is refused" "$([ $? = 1 ] && grep -q 'already recorded' "$TMP/rec.out"; echo $?)"
# The reviews list as GitHub holds it after the post: the own review with its id, commit and body.
own_list() { # body file [, commit]
  jq -n --arg c "${2:-$HEADC}" --rawfile b "$1" '[{id: 41, user: {login: "octo-reviewer", id: 5}, state: "CHANGES_REQUESTED", commit_id: $c, body: $b},
    {id: 42, user: {login: "other", id: 6}, state: "COMMENTED", commit_id: $c, body: ""}]' > "$GHD/reviews"
}
own_list "$TMP/posted.txt"
earlier_run() { prep; full; run_rr handover "$RUN" > /dev/null; }
earlier_run
check "prepare: the record of the own block checks out, its one blocking finding read back" \
  "$(q "$RUN/earlier.json" '.record == "ok" and .review_id == 41 and (.findings | map(.id)) == ["F-001"] and .findings[0].file == "README.md"')"
check "prepare: one line names the earlier review and its record" \
  "$(grep -qx "earlier review: changes requested on ${HEADC:0:12}, record ok, 1 blocking findings for the reviewer to judge" "$TMP/p.out"; echo $?)"
T="$RUN/handover/task.md"
ET="$RUN/handover/earlier-task.txt"
check "handover: the Earlier review line and the judgments file on the Output line, before the block, the findings in an untrusted block" \
  "$(sed '/^UNTRUSTED-[0-9a-f]\{12\} BEGIN$/,$d' "$T" | grep -qx "Earlier review: $ET" &&
     sed '/^UNTRUSTED-[0-9a-f]\{12\} BEGIN$/,$d' "$T" | grep -q "and the earlier review judgments as JSON to $RUN/review/earlier.json, and nothing else. An in-scope confirmed defect is a finding under its rule, else review.check-not-run, never a note; so is a required check that could not run.\$" &&
     es="$(sed -n '1s/^UNTRUSTED-\([0-9a-f]\{12\}\) BEGIN$/\1/p' "$ET")" && [ -n "$es" ] && [ "$(tail -n 1 "$ET")" = "UNTRUSTED-$es END" ] &&
     cmp -s <(sed '1d;$d' "$ET" | jq -c .) <(jq -c .findings "$RUN/earlier.json"); echo $?)"
echo '[{"id": "F-001", "judgment": "resolved", "file": "README.md", "line": 2}]' > "$RUN/review/earlier.json"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/rec-r1" > /dev/null 2>&1
check "render: the reviewer's judgment of each earlier finding renders in the Earlier review table" \
  "$(grep -qxF '| F-001 `structure.wrong-file` | HIGH | [`README.md:1`]('"https://github.com/example-org/widget/blob/$HEADC/README.md#L1"') | resolved at [`README.md:2`]('"https://github.com/example-org/widget/blob/$HEADC/README.md#L2"') |' "$TMP/rec-r1/comment.md"; echo $?)"
echo '[{"id": "F-009", "judgment": "resolved", "file": "README.md", "line": 2}]' > "$RUN/review/earlier.json"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/rec-r2" > /dev/null 2>&1
check "render: judgments that do not name each earlier finding leave every one not judged, the block standing" \
  "$(grep -q '| not judged |$' "$TMP/rec-r2/comment.md" && grep -qxF 'That request for changes stands until this account replaces it or it is dismissed.' "$TMP/rec-r2/comment.md" &&
     [ "$(jq -r .proposed_event "$TMP/rec-r2/result.json")" != APPROVE ]; echo $?)"
check "render: an earlier finding not judged is written to carried.json with the review that raised it" \
  "$(jq -e '[.[] | [.id, .file, .severity]] == [["F-001@41", "README.md", "HIGH"]]' "$TMP/rec-r2/carried.json" > /dev/null; echo $?)"
# The body for the event the user confirmed: review-run.sh render --event into a new output directory.
ev_case() { # out directory: 0 when --event APPROVE renders the replace line, no stands line, and result.json keeps COMMENT
  run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$1" --event APPROVE > /dev/null 2>&1 &&
    grep -qF 'this review replaces it.' "$1/comment.md" && ! grep -qxF 'That request for changes stands until this account replaces it or it is dismissed.' "$1/comment.md" &&
    [ "$(jq -r .proposed_event "$1/result.json")" = COMMENT ]
}
ev_case "$TMP/rec-ev1"; check "render --event: the confirmed APPROVE renders the replace line and no stands line, result.json keeps COMMENT" $?
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/rec-ev2" --event DISMISS > /dev/null 2>&1
check "render --event: an event outside the three is a usage error, nothing written" "$([ $? = 2 ] && [ -z "$(ls -A "$TMP/rec-ev2" 2> /dev/null)" ]; echo $?)"
jq '.record = "edited" | .findings = []' "$RUN/earlier.json" > "$TMP/e.tmp" && cat "$TMP/e.tmp" > "$RUN/earlier.json"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/rec-r3" > "$TMP/rec-r3.out" 2>&1
check "render: an earlier.json changed after the handover stops the run" \
  "$([ $? = 1 ] && grep -q 'the run stops: earlier.json changed after the handover' "$TMP/rec-r3.out" && [ ! -e "$TMP/rec-r3/comment.md" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null
printf 'edited' > "$TMP/edited.txt"; own_list "$TMP/edited.txt"; earlier_run
check "prepare: an own review whose body changed since it was posted is edited, no Earlier review line" \
  "$([ "$(q "$RUN/earlier.json" '.record == "edited" and .findings == []')" = 0 ] && ! grep -q '^Earlier review: ' "$RUN/handover/task.md" &&
     grep -q 'record edited, the block stands$' "$TMP/p.out"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
own_list "$TMP/posted.txt" "$BASEC"; earlier_run
check "prepare: an own review of another commit than the recorded plan's head is a mismatch" "$(q "$RUN/earlier.json" '.record == "mismatch"')"
run_rr cleanup "$RUN" > /dev/null
own_list "$TMP/posted.txt"; mv "$RECD/41.plan.json" "$TMP/plan-keep.json"; ln -s "$TMP/plan-keep.json" "$RECD/41.plan.json"; earlier_run
check "prepare: a record that is a link is unreadable" "$(q "$RUN/earlier.json" '.record == "unreadable"')"
run_rr cleanup "$RUN" > /dev/null
rm "$RECD/41.plan.json"; jq '.verdict = "approve"' "$TMP/plan-keep.json" > "$RECD/41.plan.json"; earlier_run
check "prepare: a record whose plan.json changed since it was kept is unreadable" "$(q "$RUN/earlier.json" '.record == "unreadable"')"
run_rr cleanup "$RUN" > /dev/null
cp "$TMP/plan-keep.json" "$RECD/41.plan.json"; mv "$RECD" "$TMP/recd-keep"; earlier_run
check "prepare: no record of the own block is missing" "$(q "$RUN/earlier.json" '.record == "missing" and .findings == []')"
run_rr cleanup "$RUN" > /dev/null
mv "$TMP/recd-keep" "$RECD"
# Negative self-check: copies of review-run.sh without the edit check, or without the body check of record.
er_mut() { # name, perl -0 expression, case: edited | body
  local c="$SK/review-run.mut.sh" keep="$RR" s
  perl -0pe "$2" "$keep" > "$c"
  if cmp -s "$c" "$keep"; then rm -f "$c"; check "self-check: $1 (the mutation changed nothing)" 1; return; fi
  RR="$c"
  case "$3" in
    edited) own_list "$TMP/edited.txt"; earlier_run; s="$(q "$RUN/earlier.json" '.record == "edited"')"; run_rr cleanup "$RUN" > /dev/null; own_list "$TMP/posted.txt" ;;
    body) rm -rf "$RECD.keep"; mv "$RECD" "$RECD.keep"; rec "$TMP/rec-body"; s=$?; [ "$s" = 1 ] && s=0 || s=1; rm -rf "$RECD"; mv "$RECD.keep" "$RECD" ;;
    event) earlier_run; echo '[{"id": "F-009", "judgment": "resolved", "file": "README.md", "line": 2}]' > "$RUN/review/earlier.json"
      ev_case "$TMP/rec-ev-mut"; s=$?; run_rr cleanup "$RUN" > /dev/null ;;
  esac
  RR="$keep"; rm -f "$c"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
er_mut "prepare without the edit check" 's/if \[ "\$\(jq -r \x27\.body_sha256\x27 "\$m"\)" != "\$\(jq -r \x27\.own_review\.body_sha256\x27 "\$h"\)" \]; then rec=edited\n        elif/if false; then rec=edited\n        elif/' edited
er_mut "record without the body check" 's/cmp -s "\$w\/body" "\$w\/sent" \|\|/true ||/' body
er_mut "render without --event passed on" 's/ \$\{ev\[@\]\+"\$\{ev\[@\]\}"\}//' event
ghfiles open false APPROVED

# --- 5c3. The post record's fail-closed branches, one case each, on the functions taken from
# review-run.sh (read_earlier, earlier_of, records_dir, store_private and cmd_record), each with a
# mutation of a copy of the script that must make its case fail.
ER_SRC() { # [script]: the post record functions and what they use
  local f="${1:-$RR}"
  sed -n '/^repo_re=/p; /^die() /p; /^fail() /p; /^git_in() {/,/^}/p; /^clone_git() /p' "$f"
  awk '/^# --- the post record/ { on = 1 } /^# --- prepare/ { on = 0 } on' "$f"
  awk '/^earlier_of\(\) \{$/ { on = 1 } on { print } on && /^}$/ { exit }' "$f"
  awk '/^# --- record ---/ { on = 1 } /^# --- cleanup/ { on = 0 } on' "$f"
}
ERS="" # the script the cases take their functions from; a mutation sets it to a copy
ER="$TMP/er"; PLAN0="$TMP/rec-out/plan.json"; PH="$(jq -r .pin.head_sha "$PLAN0")"
ERR="$ER/state/modulestf/pr-review/records"; ERD="$ERR/example-org/widget/7"
hex64() { printf '%s' "$1" | openssl dgst -sha256 -r | cut -d' ' -f1; }
resha() { jq --arg p "$(openssl dgst -sha256 -r < "$ERD/41.plan.json" | cut -d' ' -f1)" --arg c "$(openssl dgst -sha256 -r < "$ERD/41.carried.json" | cut -d' ' -f1)" \
  '.plan_sha256 = $p | .carried_sha256 = $c' "$ERD/41.json" > "$ER/m.tmp" && cat "$ER/m.tmp" > "$ERD/41.json"; }
cset() { jq "$1" "$ERD/41.carried.json" > "$ER/c.tmp" && cat "$ER/c.tmp" > "$ERD/41.carried.json" && resha; }
mset() { jq "$1" "$ERD/41.json" > "$ER/m.tmp" && cat "$ER/m.tmp" > "$ERD/41.json"; }
pset() { jq "$1" "$ERD/41.plan.json" > "$ER/p.tmp" && cat "$ER/p.tmp" > "$ERD/41.plan.json" && resha; }
hset() { jq "$1" "$ER/run/host/host.json" > "$ER/h.tmp" && cat "$ER/h.tmp" > "$ER/run/host/host.json"; }
er_base() { # a store and a run whose record checks out
  rm -rf "$ER"; mkdir -p "$ER/run/host"
  ( umask 077 && mkdir -p "$ERD" && cp "$PLAN0" "$ERD/41.plan.json" && echo '[]' > "$ERD/41.carried.json" &&
    jq -n --arg b "$(hex64 posted)" '{format: 1, review_id: 41, target: "example-org/widget#7", state: "CHANGES_REQUESTED",
      body_sha256: $b, plan_sha256: "", carried_sha256: ""}' > "$ERD/41.json" ) && resha
  jq -n --arg c "$PH" --arg b "$(hex64 posted)" '{prefix: "", own_review: {id: 41, state: "CHANGES_REQUESTED", commit_id: $c, body_sha256: $b}}' \
    > "$ER/run/host/host.json"
}
er_read() { # [token user id] [prefix] -> the record read_earlier wrote; ER_ENV, shell words, runs first
  rm -f "$ER/run/earlier.json"
  ( export RUN="$ER/run" HERE="$SK" XDG_STATE_HOME="$ER/state"; eval "${ER_ENV-}"
    bash -c "$(ER_SRC "$ERS"); read_earlier example-org/widget 7 '${1-5}' '${2-}'" ) > /dev/null 2>&1
  jq -r '.record' "$ER/run/earlier.json" 2> /dev/null
}
erc() { # case name, expected record, setup command words..., then -- and read_earlier arguments
  local want="$1" a=() b=() seen=false; shift
  for x in "$@"; do if [ "$x" = -- ]; then seen=true; elif $seen; then b+=("$x"); else a+=("$x"); fi; done
  er_base; [ ${#a[@]} = 0 ] || eval "${a[*]}"
  [ "$(er_read ${b[@]+"${b[@]}"})" = "$want" ]
}
r_ok() { erc ok : && [ "$(jq '.findings | length' "$ER/run/earlier.json")" = 1 ]; }
r_missing() { erc missing 'rm -rf "$ERD"'; }
r_metalink() { erc unreadable 'mv "$ERD/41.json" "$ER/m.keep"; ln -s "$ER/m.keep" "$ERD/41.json"'; }
r_planlink() { erc unreadable 'mv "$ERD/41.plan.json" "$ER/p.keep"; ln -s "$ER/p.keep" "$ERD/41.plan.json"'; }
r_metabig() { erc unreadable 'printf "%5000s\n" "" >> "$ERD/41.json"'; }
r_planbig() { erc unreadable 'pset ".handover_block += (\"x\" * 4200000)"'; }
r_metabad() { erc unreadable 'mset ". + {extra: 1}"'; }
r_planbad() { erc unreadable 'pset ".kind = \"applied\""'; }
r_plansha() { erc unreadable 'jq ".verdict = \"approve\"" "$ERD/41.plan.json" > "$ER/p.tmp"; cat "$ER/p.tmp" > "$ERD/41.plan.json"'; }
r_permdir() { erc unreadable 'chmod 770 "$ERD"'; }
r_permfile() { erc unreadable 'chmod 664 "$ERD/41.json"'; }
r_permtop() { erc unreadable 'chmod 777 "$ERR"'; }
r_edited() { erc edited 'hset ".own_review.body_sha256 = \"$(hex64 edited)\""'; }
r_mmid() { erc mismatch 'mset ".review_id = 40"'; }
r_mmstate() { erc mismatch 'mset ".state = \"APPROVED\""'; }
r_mmtarget() { erc mismatch 'mset ".target = \"example-org/other#7\""'; }
r_mmpin() { erc mismatch 'pset ".pin.target = \"example-org/widget#8\" | .pin.number = 8"'; }
r_mmhead() { erc mismatch 'hset ".own_review.commit_id = \"$BASEC\""'; }
r_mmuidnone() { erc mismatch : -- ""; }
r_mmuid() { erc mismatch : -- 6; }
r_mmprefix() { erc mismatch 'pset ".findings[0].file = \"mod/a.tf\""' -- 5 mod; }
r_empty() { erc empty 'pset ".findings |= map(.severity = \"LOW\")"'; }
r_grammar() { erc unreadable 'pset ".findings[0].id = \"X-1\""'; }
r_dup() { erc unreadable 'pset ".findings += .findings"'; }
r_outside() { erc mismatch 'pset ".module_prefix = \"mod\" | .findings[0].file = \"other/x.tf\""' -- 5 mod; }
r_medium() { erc ok 'pset ".findings += [(.findings[0] | .id = \"F-002\" | .severity = \"MEDIUM\"), (.findings[0] | .id = \"F-003\" | .severity = \"LOW\")]"' &&
  [ "$(jq -c '[.findings[].id]' "$ER/run/earlier.json")" = '["F-001","F-002"]' ]; }
CA='{id: "F-002@40", rule_id: "structure.wrong-file", severity: "HIGH", file: "main.tf", line: 4, summary: "S.", suggested_fix: "F."}'
r_carried() { erc ok "cset '[$CA]'" && [ "$(jq -c '[.findings[].id]' "$ER/run/earlier.json")" = '["F-001","F-002@40"]' ]; }
r_carriedlow() { erc unreadable "cset '[$CA | .severity = \"LOW\"]'"; }
r_carriedtwo() { erc unreadable 'printf "[]\n[$(jq -nc "$CA")]\n" > "$ER/c.tmp"; cat "$ER/c.tmp" > "$ERD/41.carried.json"; resha'; }
r_broken() { erc broken "cset '{broken_chain: \"edited\"}'" && [ "$(jq -c .findings "$ER/run/earlier.json")" = '[]' ]; }
r_brokenbad() { erc unreadable "cset '{broken_chain: \"lost\"}'"; }
r_carriedmissing() { erc unreadable 'rm "$ERD/41.carried.json"'; }
r_carriedlink() { erc unreadable 'mv "$ERD/41.carried.json" "$ER/c.keep"; ln -s "$ER/c.keep" "$ERD/41.carried.json"'; }
r_carriedsha() { erc unreadable 'jq -nc "[$CA]" > "$ER/c.tmp"; cat "$ER/c.tmp" > "$ERD/41.carried.json"'; }
r_carriedbad() { erc unreadable "cset '[$CA | . + {extra: 1}]'"; }
r_carrieddup() { erc unreadable "cset '[$CA | .id = \"F-001\"]'"; }
r_carriedbig() { erc unreadable "cset '[$CA | .summary = (\"x\" * 4200000)]'"; }
r_space() { erc ok 'pset ".findings[0].file = \"my file.tf\""' && [ "$(jq -r '.findings[0].file' "$ER/run/earlier.json")" = "my file.tf" ]; }
# records_dir alone: a usable home, and each refusal.
rd() { ( eval "$1"; bash -c "$(ER_SRC "$ERS"); records_dir '${2:-example-org/widget}' 7" ) 2> /dev/null; }
rd_ok() { [ "$(rd 'export XDG_STATE_HOME=/s')" = /s/modulestf/pr-review/records/example-org/widget/7 ]; }
rd_nohome() { [ -z "$(rd 'unset XDG_STATE_HOME; export HOME=')" ] && [ -z "$(rd 'unset XDG_STATE_HOME HOME')" ] && [ "$(rd 'unset XDG_STATE_HOME; export HOME=/h')" = /h/.local/state/modulestf/pr-review/records/example-org/widget/7 ]; }
rd_relative() { [ -z "$(rd 'export XDG_STATE_HOME=rel HOME=')" ] && [ -z "$(rd 'export XDG_STATE_HOME=/')" ]; }
rd_dotdot() { [ -z "$(rd 'export XDG_STATE_HOME=/s/../t')" ] && [ -z "$(rd 'export XDG_STATE_HOME=/s/./t')" ]; }
rd_dots() { [ -z "$(rd 'export XDG_STATE_HOME=/s' example-org/..)" ] && [ -z "$(rd 'export XDG_STATE_HOME=/s' example-org/.)" ]; }
# earlier_of: two blocking findings, the clone at the head holding main.tf of 5 lines, mod/main.tf of 2
# and a directory sub/.
EO="$TMP/eo"; rm -rf "$EO"; mkdir -p "$EO/run/review" "$EO/repo/mod" "$EO/repo/sub"
printf '1\n2\n3\n4\n5\n' > "$EO/repo/main.tf"; printf 'a\nb\n' > "$EO/repo/mod/main.tf"; : > "$EO/repo/sub/x.tf"
printf '1\n2\n3\n' > "$EO/repo/my file.tf"; printf 'r\n' > "$EO/repo/rep.tf"; ln -s main.tf "$EO/repo/ln.tf"
git init -q "$EO/repo" && git -C "$EO/repo" add -A && git -C "$EO/repo" -c user.name=t -c user.email=t@t commit -q -m t && mv "$EO/repo" "$EO/run/clone"
# A replace ref in the clone that turns rep.tf's one line into 99: a plain git read would see them.
git -C "$EO/run/clone" replace "$(git -C "$EO/run/clone" rev-parse HEAD:rep.tf)" "$(seq 99 | git -C "$EO/run/clone" hash-object -w --stdin)"
jq -n --arg c "$PH" '{review_id: 41, commit_id: $c, record: "ok", findings: [
  {id: "F-001", rule_id: "structure.wrong-file", severity: "HIGH", file: "main.tf", line: 1, summary: "S.", suggested_fix: "F."},
  {id: "F-002", rule_id: "structure.wrong-file", severity: "MEDIUM", file: "main.tf", line: 2, summary: "S.", suggested_fix: "F."}]}' > "$EO/run/earlier.json"
J1='{"id": "F-001", "judgment": "resolved", "file": "main.tf", "line": 3}'
J2='{"id": "F-002", "judgment": "resolved", "file": "main.tf", "line": 5}'
eo() { # judgments file text (printf format) -> the judgments earlier_of gives, joined; EO_PREFIX sets the prefix
  rm -f "$EO/run/review/earlier.json"; [ "$1" = - ] || printf '%s' "$1" > "$EO/run/review/earlier.json"
  ( export RUN="$EO/run" PREFIX="${EO_PREFIX-}"; bash -c "$(ER_SRC "$ERS"); earlier_of" ) 2> /dev/null | jq -r '[.items[].judgment] | join(",")'
}
NJ=not-judged,not-judged
e_ok() { [ "$(eo "[$J1, $J2]")" = resolved,resolved ]; }
e_missing() { [ "$(eo -)" = "$NJ" ]; }
e_link() { printf '%s' "[$J1, $J2]" > "$EO/j.json"; rm -f "$EO/run/review/earlier.json"; ln -s "$EO/j.json" "$EO/run/review/earlier.json"
  [ "$( ( export RUN="$EO/run" PREFIX=; bash -c "$(ER_SRC "$ERS"); earlier_of" ) 2> /dev/null | jq -r '[.items[].judgment] | join(",")')" = "$NJ" ]; }
e_big() { [ "$(eo "[$J1, $J2]$(printf '%270000s' '')")" = "$NJ" ]; }
e_two() { [ "$(eo "[$J1, $J2] [$J1, $J2]")" = "$NJ" ]; }
e_short() { [ "$(eo "[$J1]")" = "$NJ" ]; }
e_idset() { [ "$(eo "[$J1, ${J2/F-002/F-009}]")" = "$NJ" ]; }
e_extra() { [ "$(eo "[$J1, ${J2%\}}, \"why\": \"x\"}]")" = "$NJ" ]; }
e_enum() { [ "$(eo "[$J1, ${J2/resolved/fixed}]")" = "$NJ" ]; }
e_noloc() { [ "$(eo "[${J1/\"main.tf\"/null}, $J2]")" = "$NJ" ]; }
e_climb() { [ "$(eo "[${J1/main.tf/..\/main.tf}, $J2]")" = "$NJ" ]; }
e_nofile() { [ "$(eo "[${J1/main.tf/nope.tf}, $J2]")" = not-judged,resolved ]; }
e_line() { [ "$(eo "[${J1/: 3/: 99}, $J2]")" = not-judged,resolved ]; }
e_dir() { [ "$(eo "[${J1/main.tf/sub}, $J2]")" = not-judged,resolved ]; }
e_partly() { [ "$(eo "[{\"id\": \"F-001\", \"judgment\": \"partly\", \"file\": null, \"line\": null}, $J2]")" = partly,resolved ]; }
e_prefix() { [ "$(EO_PREFIX=mod eo "[${J1/: 3/: 4}, ${J2/: 5/: 2}]")" = not-judged,resolved ]; }
e_lnblob() { [ "$(eo "[${J1/main.tf/ln.tf}, $J2]")" = not-judged,resolved ]; }
e_replaced() { [ "$(eo "[${J1/\"main.tf\", \"line\": 3/\"rep.tf\", \"line\": 50}, $J2]")" = not-judged,resolved ]; }
e_space() { [ "$(eo "[${J1/main.tf/my file.tf}, $J2]")" = resolved,resolved ]; }
# cmd_record: the output directory of the render above, the review read back from the gh stub.
rec_fn() { # out directory [, review id] -> exit status, messages in $ER/rec.out; RC_ENV runs first
  ( export HERE="$SK" XDG_STATE_HOME="$ER/rstate"; eval "${RC_ENV-}"; umask 022
    bash -c "$(ER_SRC "$ERS"); cmd_record --out '$1' --review-id '${2:-41}'" ) > "$ER/rec.out" 2>&1
}
RCO="$ER/rec-o"
rc_base() { rm -rf "$ER/rstate" "$RCO"; mkdir -p "$ER"; cp -R "$TMP/rec-out" "$RCO"; own_review 41 5 "$PH" "$TMP/posted.txt"
  echo '{"login": "octo-reviewer", "type": "User", "id": 5}' > "$GHD/user"; }
refused_with() { [ "$1" = 1 ] && grep -qxF "review-run.sh: record refused: $2" "$ER/rec.out" && [ ! -e "$ER/rstate/modulestf/pr-review/records/example-org/widget/7/41.json" ]; }
mode_of() { stat -c %a "$1" 2> /dev/null || stat -f %Lp "$1"; }
c_ok() { rc_base; rec_fn "$RCO"; local s=$? r="$ER/rstate/modulestf/pr-review/records"; [ $s = 0 ] &&
  [ "$(mode_of "$r") $(mode_of "$r/example-org") $(mode_of "$r/example-org/widget") $(mode_of "$r/example-org/widget/7")" = "700 700 700 700" ] &&
  [ "$(mode_of "$r/example-org/widget/7/41.json") $(mode_of "$r/example-org/widget/7/41.plan.json") $(mode_of "$r/example-org/widget/7/41.carried.json")" = "600 600 600" ]; }
c_nocarried() { rc_base; rm "$RCO/carried.json"; rec_fn "$RCO"; refused_with $? "the output directory holds no carried.json of earlier findings"; }
c_carriedlow() { rc_base; jq -nc "[$CA | .severity = \"LOW\"]" > "$RCO/carried.json"; rec_fn "$RCO"; refused_with $? "the output directory holds no carried.json of earlier findings"; }
c_carriedtwo() { rc_base; printf '[]\n[]\n' > "$RCO/carried.json"; rec_fn "$RCO"; refused_with $? "the output directory holds no carried.json of earlier findings"; }
c_broken() { rc_base; echo '{"broken_chain": "missing"}' > "$RCO/carried.json"; rec_fn "$RCO" &&
  [ "$(jq -c . "$ER/rstate/modulestf/pr-review/records/example-org/widget/7/41.carried.json")" = '{"broken_chain":"missing"}' ]; }
c_carriedbad() { rc_base; jq -nc "[$CA | . + {extra: 1}]" > "$RCO/carried.json"; rec_fn "$RCO"; refused_with $? "the output directory holds no carried.json of earlier findings"; }
c_carriedlink() { rc_base; mv "$RCO/carried.json" "$ER/k.keep"; ln -s "$ER/k.keep" "$RCO/carried.json"; rec_fn "$RCO"; refused_with $? "the output directory holds no carried.json of earlier findings"; }
c_noplan() { rc_base; rm "$RCO/plan.json"; rec_fn "$RCO"; refused_with $? "the output directory holds no plan.json and comment.md"; }
c_commentlink() { rc_base; mv "$RCO/comment.md" "$ER/c.keep"; ln -s "$ER/c.keep" "$RCO/comment.md"; rec_fn "$RCO"; refused_with $? "the output directory holds no plan.json and comment.md"; }
c_noid() { rc_base; jq '.reviewer_id = null' "$TMP/rec-out/plan.json" > "$RCO/plan.json"; rec_fn "$RCO"; refused_with $? "plan.json is not a review plan with the token user's id"; }
c_uid() { rc_base; echo '{"login": "octo-reviewer", "type": "User", "id": 6}' > "$GHD/user"; rec_fn "$RCO"; local s=$?
  echo '{"login": "octo-reviewer", "type": "User", "id": 5}' > "$GHD/user"; refused_with $s "the token user is not the one the plan was rendered for"; }
c_user() { rc_base; own_review 41 6 "$PH" "$TMP/posted.txt"; rec_fn "$RCO"; refused_with $? "review 41 is not the token user's review of the plan's head"; }
c_commit() { rc_base; own_review 41 5 "$BASEC" "$TMP/posted.txt"; rec_fn "$RCO"; refused_with $? "review 41 is not the token user's review of the plan's head"; }
c_state() { rc_base; jq '.state = "PENDING"' "$GHD/review-41" > "$ER/r.tmp" && mv "$ER/r.tmp" "$GHD/review-41"; rec_fn "$RCO"; refused_with $? "review 41 is not the token user's review of the plan's head"; }
c_rid() { rc_base; jq '.id = 99' "$GHD/review-41" > "$ER/r.tmp" && mv "$ER/r.tmp" "$GHD/review-41"; rec_fn "$RCO"; refused_with $? "review 41 is not the token user's review of the plan's head"; }
c_body() { rc_base; printf 'other\n' > "$RCO/comment.md"; rec_fn "$RCO"; refused_with $? "review 41 does not carry the rendered body"; }
c_home() { rc_base; RC_ENV='export XDG_STATE_HOME= HOME=' rec_fn "$RCO"; refused_with $? "no absolute XDG_STATE_HOME or HOME"; }
c_again() { rc_base; rec_fn "$RCO" && rec_fn "$RCO"; [ $? = 1 ] && grep -qxF "review-run.sh: record refused: review 41 is already recorded" "$ER/rec.out"; }
c_loose() { rc_base; mkdir -p "$ER/rstate/modulestf/pr-review/records/example-org"; chmod 777 "$ER/rstate/modulestf/pr-review/records"; c_ok_after; }
c_ok_after() { rec_fn "$RCO" && [ "$(mode_of "$ER/rstate/modulestf/pr-review/records")" = 700 ]; }
# write_carried: the earlier blocking findings left not resolved, with their own id and @ the
# review that raised them, repository-relative, from the run file the render took.
WC="$ER/wc"
wc_run() { # earlier.json findings JSON, run file earlier items JSON [, prefix] -> carried.json written to $WC/out
  rm -rf "$WC"; mkdir -p "$WC/run" "$WC/out"
  jq -n --arg c "$PH" --argjson f "$(jq -nc "$1")" '{review_id: 41, commit_id: $c, record: "ok", findings: $f}' > "$WC/run/earlier.json"
  jq -n --arg c "$PH" --argjson i "$2" '{earlier: {review_id: 41, commit_id: $c, record: "ok", items: $i}}' > "$WC/run-file.json"
  ( export RUN="$WC/run" PREFIX="${3-}" HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$WC/out' '$WC/run-file.json'" ) > /dev/null 2>&1
  jq -c '[.[] | [.id, .file, .severity]]' "$WC/out/carried.json" 2> /dev/null
}
WF='[{id: "F-001", rule_id: "structure.wrong-file", severity: "HIGH", file: "main.tf", line: 1, summary: "S.", suggested_fix: "F."},
  {id: "F-002@40", rule_id: "structure.wrong-file", severity: "MEDIUM", file: "a.tf", line: 2, summary: "S.", suggested_fix: "F."}]'
wi() { jq -nc --arg a "$1" --arg b "$2" '[{id: "F-001", rule_id: "structure.wrong-file", severity: "HIGH", file: "main.tf", line: 1, judgment: $a, at: null},
  {id: "F-002@40", rule_id: "structure.wrong-file", severity: "MEDIUM", file: "a.tf", line: 2, judgment: $b, at: null}]'; }
w_state() { # earlier record -> carried.json as written
  rm -rf "$WC"; mkdir -p "$WC/run" "$WC/out"
  jq -n --arg c "$PH" --arg r "$1" '{review_id: 41, commit_id: $c, record: $r, findings: []}' > "$WC/run/earlier.json"
  jq -n --arg c "$PH" --arg r "$1" '{earlier: {review_id: 41, commit_id: $c, record: $r, items: []}}' > "$WC/run-file.json"
  ( export RUN="$WC/run" PREFIX= HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$WC/out' '$WC/run-file.json'" ) > /dev/null 2>&1
  jq -c . "$WC/out/carried.json" 2> /dev/null
}
w_broken() { local r; for r in missing edited mismatch unreadable broken; do [ "$(w_state "$r")" = "{\"broken_chain\":\"$r\"}" ] || return 1; done; }
w_empty() { [ "$(w_state empty)" = '[]' ]; }
w_open() { [ "$(wc_run "$WF" "$(wi not-resolved partly)" mod)" = '[["F-001@41","mod/main.tf","HIGH"],["F-002@40","mod/a.tf","MEDIUM"]]' ]; }
w_judged() { [ "$(wc_run "$WF" "$(wi not-judged resolved)")" = '[["F-001@41","main.tf","HIGH"]]' ]; }
w_resolved() { [ "$(wc_run "$WF" "$(wi resolved resolved)")" = '[]' ]; }
w_none() { rm -rf "$WC"; mkdir -p "$WC/run" "$WC/out"; echo '{}' > "$WC/run-file.json"
  ( export RUN="$WC/run" PREFIX= HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$WC/out' '$WC/run-file.json'" ) > /dev/null 2>&1
  [ "$(jq -c . "$WC/out/carried.json" 2> /dev/null)" = '[]' ]; }
w_other() { rm -rf "$WC"; wc_run "$WF" "$(wi not-resolved partly)" > /dev/null
  jq '.earlier.review_id = 40' "$WC/run-file.json" > "$WC/r.tmp" && mv "$WC/r.tmp" "$WC/run-file.json" && rm -f "$WC/out/carried.json"
  ( export RUN="$WC/run" PREFIX= HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$WC/out' '$WC/run-file.json'" ) > /dev/null 2>&1
  [ "$(jq -c . "$WC/out/carried.json" 2> /dev/null)" = '{"broken_chain":"mismatch"}' ]; }
# An ok record with a run file whose earlier is missing or not ok: the marker, never [].
w_mismatch() { local x; for x in 'del(.earlier)' '.earlier.record = "unreadable"'; do
    rm -rf "$WC"; wc_run "$WF" "$(wi not-resolved partly)" > /dev/null
    jq "$x" "$WC/run-file.json" > "$WC/r.tmp" && mv "$WC/r.tmp" "$WC/run-file.json" && rm -f "$WC/out/carried.json"
    ( export RUN="$WC/run" PREFIX= HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$WC/out' '$WC/run-file.json'" ) > /dev/null 2>&1
    [ "$(jq -c . "$WC/out/carried.json" 2> /dev/null)" = '{"broken_chain":"mismatch"}' ] || return 1; done; }
# An ok record whose run file earlier holds fewer items than its blocking findings, or none: the marker.
w_items() { local x; for x in '.earlier.items |= .[:1]' '.earlier.items = []'; do
    rm -rf "$WC"; wc_run "$WF" "$(wi not-resolved partly)" > /dev/null
    jq "$x" "$WC/run-file.json" > "$WC/r.tmp" && mv "$WC/r.tmp" "$WC/run-file.json" && rm -f "$WC/out/carried.json"
    ( export RUN="$WC/run" PREFIX= HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$WC/out' '$WC/run-file.json'" ) > /dev/null 2>&1
    [ "$(jq -c . "$WC/out/carried.json" 2> /dev/null)" = '{"broken_chain":"mismatch"}' ] || return 1; done; }
# The chain: we block with A (review 41); at the next head A is judged not resolved and a fresh
# block with D alone replaces ours (review 42); at the head after, D is fixed. The record of 42 must
# still hold A, so A is judged again and APPROVE cannot follow while A is open.
chain() {
  local C="$ER/chain" o="$ER/chain/out" st
  er_base; rm -rf "$C"; mkdir -p "$C/run/review" "$o"; cp -R "$EO/run/clone" "$C/run/clone"
  cp "$ER/run/host/host.json" "$C/run/host.json.keep"; mkdir -p "$C/run/host"; cp "$ER/run/host/host.json" "$C/run/host/host.json"
  ( export RUN="$C/run" HERE="$SK" XDG_STATE_HOME="$ER/state"; bash -c "$(ER_SRC "$ERS"); read_earlier example-org/widget 7 5 ''" ) > /dev/null 2>&1
  [ "$(jq -r .record "$C/run/earlier.json")" = ok ] || return 1
  # Head 2: A not resolved; the fresh findings hold D alone, and its plan is review 42's.
  echo '[{"id": "F-001", "judgment": "not resolved", "file": null, "line": null}]' > "$C/run/review/earlier.json"
  ( export RUN="$C/run" PREFIX=; bash -c "$(ER_SRC "$ERS"); earlier_of" ) > "$C/earlier-item.json" 2> /dev/null || return 1
  jq -n --slurpfile e "$C/earlier-item.json" '{earlier: $e[0]}' > "$C/run-file.json"
  jq '.findings = [{id: "F-001", rule_id: "structure.missing-description", severity: "MEDIUM", file: "main.tf", line: 2, summary: "D.", suggested_fix: "F."}]' \
    "$PLAN0" > "$o/plan.json"; cp "$TMP/rec-out/comment.md" "$o/comment.md"
  ( export RUN="$C/run" PREFIX= HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$o' '$C/run-file.json'" ) > /dev/null 2>&1 || return 1
  own_review 42 5 "$PH" "$TMP/posted.txt"
  ( export HERE="$SK" XDG_STATE_HOME="$ER/state"; umask 022; bash -c "$(ER_SRC "$ERS"); cmd_record --out '$o' --review-id 42" ) > /dev/null 2>&1 || return 1
  # Head 3: review 42 is our block; D is judged resolved; A is not judged at all.
  jq --arg b "$(openssl dgst -sha256 -r < "$TMP/posted.txt" | cut -d' ' -f1)" '.own_review.id = 42 | .own_review.body_sha256 = $b' \
    "$C/run/host.json.keep" > "$C/run/host/host.json"
  ( export RUN="$C/run" HERE="$SK" XDG_STATE_HOME="$ER/state"; bash -c "$(ER_SRC "$ERS"); read_earlier example-org/widget 7 5 ''" ) > /dev/null 2>&1
  [ "$(jq -c '[.record, [.findings[].id]]' "$C/run/earlier.json")" = '["ok",["F-001","F-001@41"]]' ] || return 1
  echo '[{"id": "F-001", "judgment": "resolved", "file": "main.tf", "line": 3}]' > "$C/run/review/earlier.json"
  st="$( ( export RUN="$C/run" PREFIX=; bash -c "$(ER_SRC "$ERS"); earlier_of" ) 2> /dev/null | jq -r '[.items[].judgment] | join(",")')"
  [ "$st" = not-judged,not-judged ] || return 1
  echo '[{"id": "F-001", "judgment": "resolved", "file": "main.tf", "line": 3}, {"id": "F-001@41", "judgment": "not resolved", "file": null, "line": null}]' > "$C/run/review/earlier.json"
  st="$( ( export RUN="$C/run" PREFIX=; bash -c "$(ER_SRC "$ERS"); earlier_of" ) 2> /dev/null | jq -r '[.items[].judgment] | join(",")')"
  [ "$st" = resolved,not-resolved ]
}
# The chain over a record that does not check out: we block with A (review 41); at head 2 its record
# is missing, edited, unreadable or a mismatch, and a fresh block with D alone replaces ours (review
# 42); at head 3 the record of 42 must say the chain is broken, so our block stands.
chain_broken() { # how review 41's record fails at head 2: missing, edited, plan, nocarried, user
  local C="$ER/chain-$1" o="$ER/chain-$1/out" want uid=5
  er_base; rm -rf "$C"; mkdir -p "$C/run/review" "$C/run/host" "$o"; cp -R "$EO/run/clone" "$C/run/clone"
  cp "$ER/run/host/host.json" "$C/run/host.json.keep"; cp "$ER/run/host/host.json" "$C/run/host/host.json"
  case "$1" in
    missing) want=missing; rm "$ERD/41.json" "$ERD/41.plan.json" "$ERD/41.carried.json" ;;
    edited) want=edited; jq --arg b "$(hex64 edited)" '.own_review.body_sha256 = $b' "$C/run/host.json.keep" > "$C/run/host/host.json" ;;
    plan) want=unreadable; jq '.verdict = "approve"' "$ERD/41.plan.json" > "$ER/p.tmp"; cat "$ER/p.tmp" > "$ERD/41.plan.json" ;;
    nocarried) want=unreadable; rm "$ERD/41.carried.json" ;;
    user) want=mismatch; uid=6 ;;
  esac
  ( export RUN="$C/run" HERE="$SK" XDG_STATE_HOME="$ER/state"; bash -c "$(ER_SRC "$ERS"); read_earlier example-org/widget 7 $uid ''" ) > /dev/null 2>&1
  [ "$(jq -r .record "$C/run/earlier.json")" = "$want" ] || return 1
  ( export RUN="$C/run" PREFIX=; bash -c "$(ER_SRC "$ERS"); earlier_of" ) > "$C/earlier-item.json" 2> /dev/null || return 1
  jq -n --slurpfile e "$C/earlier-item.json" '{earlier: $e[0]}' > "$C/run-file.json"
  jq '.findings = [{id: "F-001", rule_id: "structure.missing-description", severity: "MEDIUM", file: "main.tf", line: 2, summary: "D.", suggested_fix: "F."}]' \
    "$PLAN0" > "$o/plan.json"; cp "$TMP/rec-out/comment.md" "$o/comment.md"
  ( export RUN="$C/run" PREFIX= HERE="$SK"; bash -c "$(ER_SRC "$ERS"); write_carried '$o' '$C/run-file.json'" ) > /dev/null 2>&1 || return 1
  own_review 42 5 "$PH" "$TMP/posted.txt"
  ( export HERE="$SK" XDG_STATE_HOME="$ER/state"; umask 022; bash -c "$(ER_SRC "$ERS"); cmd_record --out '$o' --review-id 42" ) > /dev/null 2>&1 || return 1
  jq --arg b "$(openssl dgst -sha256 -r < "$TMP/posted.txt" | cut -d' ' -f1)" '.own_review.id = 42 | .own_review.body_sha256 = $b' \
    "$C/run/host.json.keep" > "$C/run/host/host.json"
  ( export RUN="$C/run" HERE="$SK" XDG_STATE_HOME="$ER/state"; bash -c "$(ER_SRC "$ERS"); read_earlier example-org/widget 7 5 ''" ) > /dev/null 2>&1
  [ "$(jq -c '[.record, .findings]' "$C/run/earlier.json")" = '["broken",[]]' ]
}
cb_missing() { chain_broken missing; }
cb_edited() { chain_broken edited; }
cb_plan() { chain_broken plan; }
cb_nocarried() { chain_broken nocarried; }
cb_user() { chain_broken user; }
cb_all() { cb_missing && cb_edited && cb_plan && cb_nocarried && cb_user; }
for c in cb_missing cb_edited cb_plan cb_nocarried cb_user w_broken w_empty r_carriedtwo r_broken r_brokenbad c_carriedlow c_carriedtwo c_broken \
    chain w_open w_judged w_resolved w_none w_other w_mismatch w_items r_carried r_carriedlow r_carriedmissing r_carriedlink r_carriedsha r_carriedbad r_carrieddup r_carriedbig \
    r_space e_lnblob e_replaced e_space c_nocarried c_carriedbad c_carriedlink; do
  "$c"; check "post record: case $c" $?
done
own_review 41 5 "$PH" "$TMP/posted.txt"
for c in r_ok r_missing r_metalink r_planlink r_metabig r_planbig r_metabad r_planbad r_plansha r_permdir r_permfile r_permtop r_edited \
    r_mmid r_mmstate r_mmtarget r_mmpin r_mmhead r_mmuidnone r_mmuid r_mmprefix r_empty r_grammar r_dup r_outside r_medium \
    rd_ok rd_nohome rd_relative rd_dotdot rd_dots \
    e_ok e_missing e_link e_big e_two e_short e_idset e_extra e_enum e_noloc e_climb e_nofile e_line e_dir e_partly e_prefix \
    c_ok c_noplan c_commentlink c_noid c_uid c_user c_commit c_state c_rid c_body c_home c_again c_loose; do
  "$c"; check "post record: case $c" $?
done
erm() { # name, perl -0 expression on a copy of review-run.sh, case function that holds on the original
  local c="$TMP/er-mut.sh"; perl -0pe "$2" "$RR" > "$c"
  if cmp -s "$c" "$RR"; then check "self-check: post record mutation $1 (the mutation changed nothing)" 1; return; fi
  ERS="$c"; "$3" > /dev/null 2>&1; local s=$?; ERS=""
  check "self-check: post record mutation $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
erm missing-default 's/rid d m pl c rec=missing/rid d m pl c rec=ok/' r_missing
erm carried-mismatch-empty 's/(\$x\.review_id != \$e\.review_id\n        or \(\$x\.items \| map\(\.id\) \| sort\) != \(\$e\.findings \| map\(\.id\) \| sort\) then )\{broken_chain: "mismatch"\}/$1\[\]/' w_other
erm carried-mismatch-empty-run 's/(\$x\.review_id != \$e\.review_id\n        or \(\$x\.items \| map\(\.id\) \| sort\) != \(\$e\.findings \| map\(\.id\) \| sort\) then )\{broken_chain: "mismatch"\}/$1\[\]/' w_mismatch
erm carried-items-unchecked 's/\n        or \(\$x\.items \| map\(\.id\) \| sort\) != \(\$e\.findings \| map\(\.id\) \| sort\)//' w_items
erm broken-marker-empty 's/then \{broken_chain: \$e\.record\}/then []/' cb_all
# A symbolic link has mode 777 on Linux, so the permission test refuses it too: these drop both.
erm no-link-checks 's/\[ -f "\$m" \] && \[ ! -L "\$m" \] && \[ -f "\$pl" \] && \[ ! -L "\$pl" \] && /[ -f "\$m" ] \&\& [ -f "\$pl" ] \&\& /; s/\[ -O "\$p" \] && \[ ! -L "\$p" \]/[ -O "\$p" ]/; s/\[ -z "\$\(find "\$p" -prune [^\n]*\|\| return 1/true/;' r_metalink
erm no-link-checks-plan 's/\[ -f "\$m" \] && \[ ! -L "\$m" \] && \[ -f "\$pl" \] && \[ ! -L "\$pl" \] && /[ -f "\$m" ] \&\& [ -f "\$pl" ] \&\& /; s/\[ -O "\$p" \] && \[ ! -L "\$p" \]/[ -O "\$p" ]/; s/\[ -z "\$\(find "\$p" -prune [^\n]*\|\| return 1/true/;' r_planlink
erm no-meta-cap 's/\[ "\$\(wc -c < "\$m"\)" -le 4096 \]/true/' r_metabig
erm no-plan-cap 's/\[ "\$\(wc -c < "\$pl"\)" -le 4194304 \]/true/' r_planbig
erm no-meta-keys 's/type == "object" and keys == \["body_sha256", "carried_sha256", "format", "plan_sha256", "review_id", "state", "target"\]\n  and/type == "object"\n  and/' r_metabad
erm no-stage-check 's/jq -e -L "\$HERE" \x27include "stage-contract"; stage_ok\("review-plan"\)\x27 "\$pl"/true/' r_planbad
erm no-plan-digest 's/\[ "\$\(sha_file "\$pl"\)" = "\$\(jq -r \x27\.plan_sha256\x27 "\$m"\)" \]/true/' r_plansha
erm no-perm-check 's/\[ -z "\$\(find "\$p" -prune [^\n]*\|\| return 1/true/' r_permdir
erm no-perm-check-file 's/\[ -z "\$\(find "\$p" -prune [^\n]*\|\| return 1/true/' r_permfile
erm leaf-only-perm 's/for p in "\$top" "\$\{d%\/\*\/\*\}" "\$\{d%\/\*\}" "\$d" "\$@"/for p in "\$d" "\$@"/' r_permtop
erm no-edit-check 's/if \[ "\$\(jq -r \x27\.body_sha256\x27 "\$m"\)" != "\$\(jq -r \x27\.own_review\.body_sha256\x27 "\$h"\)" \]; then rec=edited\n        elif/if false; then rec=edited\n        elif/' r_edited
erm no-id-bind 's/\$m\[0\]\.review_id == \$h\[0\]\.own_review\.id and //' r_mmid
erm no-state-bind 's/\$m\[0\]\.state == "CHANGES_REQUESTED" and //' r_mmstate
erm no-target-bind 's/ and \$m\[0\]\.target == \$t\n/\n/' r_mmtarget
erm no-pin-bind 's/\$p\[0\]\.pin\.target == \$t and //' r_mmpin
erm no-head-bind 's/ and \$p\[0\]\.pin\.head_sha == \$h\[0\]\.own_review\.commit_id//' r_mmhead
erm no-user-bind 's/            and \(\$p\[0\]\.reviewer_id \| tostring\) == \$u and /            and /' r_mmuid
erm no-prefix-bind 's/ and \$p\[0\]\.module_prefix == \$pre//' r_mmprefix
erm no-empty 's/elif \$f == \[\] then "empty" //' r_empty
erm no-grammar 's/elif \(\$g \| not\) then "unreadable"\n       //' r_grammar
erm no-dup-ids 's/\n       and \(\$f \| map\(\.id\) \| length == \(unique \| length\)\)\) as \$g/) as \$g/' r_dup
erm no-outside 's/\n       elif any\(\$f\[\]; \.file == null\) then "mismatch"//' r_outside
erm no-medium-filter 's/ \| select\(\.severity \| IN\("CRITICAL", "HIGH", "MEDIUM"\)\)//' r_medium
erm home-unset 's/\$\{XDG_STATE_HOME:-\$\{HOME:\+\$HOME\/\.local\/state\}\}/\${XDG_STATE_HOME:-\${HOME-}\/.local\/state}/' rd_nohome
erm no-dot-segment 's/  case "\/\$b\/" in \*\/\.\/\* \| \*\/\.\.\/\*\) return 1 ;; esac\n//' rd_dotdot
erm no-dots-repo 's/ && ! \[\[ "\$\{1#\*\/\}" =~ \^\[\.\]\+\$ \]\]//' rd_dots
erm judgments-link 's/if \[ -f "\$j" \] && \[ ! -L "\$j" \] && /if [ -f "\$j" ] \&\& /' e_link
erm judgments-cap 's/-le 262144/-le 999999999/' e_big
erm judgments-two-docs 's/jq -c -s \x27if length == 1 then \.\[0\] else null end\x27 "\$j"/jq -c . "\$j"/' e_two
erm judgments-ids 's/\n       and \(\(map\(\.id\) \| sort\) == \(\$f \| map\(\.id\) \| sort\)\)\) as \$ok/) as \$ok/' e_idset
erm judgments-keys 's/and keys == \["file", "id", "judgment", "line"\] //' e_extra
erm judgments-enum 's/and \(\.judgment \| IN\("resolved", "partly", "not resolved"\)\)//' e_enum
erm judgments-place 's/\n         and \(\.judgment != "resolved" or \(\.file != null and \.line != null\)\)\)/)/' e_noloc
erm judgments-climb 's/\(\?!\(\.\*\/\)\?\\\\\.\\\\\.\(\/\|\$\)\)//' e_climb
erm resolved-unchecked 's/\n         \| \(if \$x != null and \$x\.judgment == "resolved" and \(\$heads\[[^\n]*//' e_nofile
erm resolved-line-unchecked 's/\[\[ "\$n" =~ \^\[0-9\]\+\$ \]\] && \[ "\$l" -le "\$n" \] 2> \/dev\/null \|\| continue/true/' e_line
erm resolved-no-prefix 's/"\$\{PREFIX:\+\$PREFIX\/\}\$f"/"\$f"/g' e_prefix
erm record-plan-check 's/\[ -f "\$p" \] && \[ ! -L "\$p" \] && \[ -f "\$c" \] && \[ ! -L "\$c" \] \|\| fail "record refused: the output directory holds no plan\.json and comment\.md"/true/' c_noplan
erm record-comment-link 's/ && \[ -f "\$c" \] && \[ ! -L "\$c" \] \|\|/ \&\& [ -f "\$c" ] ||/' c_commentlink
erm record-reviewer-id 's/ and \(\.reviewer_id \| type == "number"\)//' c_noid
erm record-token-user 's/uid="\$\(gh api user --jq \x27\.id\x27 2> \/dev\/null\)" && \[ "\$uid" = "\$\(jq -r \x27\.reviewer_id\x27 "\$p"\)" \] \|\|/uid="\$(gh api user --jq \x27.id\x27 2> \/dev\/null)" ||/' c_uid
erm record-user 's/ and \.user\.id == \$u\n/\n/' c_user
erm record-commit 's/      and \.commit_id == \$p\[0\]\.pin\.head_sha and /      and /' c_commit
erm record-state 's/ and \(\.state \| IN\("APPROVED", "CHANGES_REQUESTED", "COMMENTED"\)\)\n/\n/' c_state
erm record-review-id 's/\x27\.id == \$id and \.user\.id/\x27.user.id/' c_rid
erm record-body 's/cmp -s "\$w\/body" "\$w\/sent" \|\|/true ||/' c_body
erm record-home 's/\$\{XDG_STATE_HOME:-\$\{HOME:\+\$HOME\/\.local\/state\}\}/\${XDG_STATE_HOME:-\${HOME-}\/.local\/state}/' c_home
erm record-again 's/  \[ ! -e "\$d\/\$id\.json" \] && \[ ! -L "\$d\/\$id\.json" \] && \[ ! -e "\$d\/\$id\.plan\.json" \] && \[ ! -L "\$d\/\$id\.plan\.json" \] &&\n    \[ ! -e "\$d\/\$id\.carried\.json" \] && \[ ! -L "\$d\/\$id\.carried\.json" \] \|\|\n    \{ rm -rf "\$w"; fail "record refused: review \$id is already recorded"; \}\n//' c_again
erm record-no-chmod 's/    chmod 700 "\$\{d%\/\*\/\*\/\*\}" "\$\{d%\/\*\/\*\}" "\$\{d%\/\*\}" "\$d" 2> \/dev\/null && store_private "\$d" \|\|/    store_private "\$d" ||/' c_loose
erm record-file-mode 's/\( umask 077 && cp -- "\$p" "\$d\/\$id\.plan\.json\.tmp" && cp -- "\$k" "\$d\/\$id\.carried\.json\.tmp" \)/cp -- "\$p" "\$d\/\$id.plan.json.tmp" \&\& cp -- "\$k" "\$d\/\$id.carried.json.tmp"/' c_ok
erm carried-not-read-chain 's/\] \+ \(\$c\[0\] \/\/ \[\]\) \| map/] | map/' chain
erm no-carry-written 's/select\(\.judgment != "resolved"\)/select(false)/' chain
erm carry-resolved-too 's/select\(\.judgment != "resolved"\)/select(true)/' w_resolved
erm carry-no-origin 's/\{id: \(if \$id \| test\("@"\) then \$id else "\\\(\$id\)@\\\(\$e\.review_id\)" end\)/{id: \$id/' w_open
erm carry-origin-rewritten 's/\{id: \(if \$id \| test\("@"\) then \$id else /{id: (if false then \$id else /' w_open
erm carry-module-paths 's/file: \(\.file \| repo_path\)/file: .file/' w_open
erm carry-other-review 's/ or \$x\.review_id != \$e\.review_id\n/\n/' w_other
erm carried-low 's/ and \(\.severity \| IN\("CRITICAL", "HIGH", "MEDIUM"\)\)\)\)\n/))\n/' r_carriedlow
erm record-carried-low 's/ and \(\.severity \| IN\("CRITICAL", "HIGH", "MEDIUM"\)\)\)\)\n/))\n/' c_carriedlow
erm carried-two-docs 's/jq -e -s "\$EARLIER_JQ"\x27 length == 1 and \(\.\[0\] \| carried_ok\)\x27 "\$c"/jq -e "\$EARLIER_JQ"\x27 carried_ok\x27 "\$c"/' r_carriedtwo
erm record-carried-two-docs 's/jq -e -s "\$EARLIER_JQ"\x27 length == 1 and \(\.\[0\] \| carried_ok\)\x27 "\$k"/jq -e "\$EARLIER_JQ"\x27 carried_ok\x27 "\$k"/' c_carriedtwo
erm no-broken-marker 's/\n      elif \$e\.record != "ok" then \{broken_chain: \$e\.record\}//' w_broken
erm broken-marker-read-as-ok 's/\n        elif jq -e \x27type == "object"\x27 "\$c" > \/dev\/null 2>&1; then rec=broken//' r_broken
erm broken-reason-open 's/\(\.broken_chain \| IN\(chain_reasons\[\]\)\)/(.broken_chain | type == "string")/' r_brokenbad
erm empty-breaks-chain 's/if \$e == null or \$e\.record == "empty" then \[\]/if \$e == null then []/' w_empty
erm carried-not-read 's/\] \+ \(\$c\[0\] \/\/ \[\]\) \| map/] | map/' r_carried
erm carried-link 's/ && \[ -f "\$c" \] && \[ ! -L "\$c" \] &&\n/ \&\& [ -f "\$c" ] \&\&\n/; s/\[ -O "\$p" \] && \[ ! -L "\$p" \]/[ -O "\$p" ]/; s/\[ -z "\$\(find "\$p" -prune [^\n]*\|\| return 1/true/' r_carriedlink
erm carried-digest 's/\[ "\$\(sha_file "\$c"\)" = "\$\(jq -r \x27\.carried_sha256\x27 "\$m"\)" \]/true/' r_carriedsha
erm carried-shape 's/and all\(\.\[\]; seven and \(\.id \| earlier_id\) and/and all(.[]; (.id | earlier_id) and/' r_carriedbad
erm carried-cap 's/ && \[ "\$\(wc -c < "\$c"\)" -le 4194304 \]//' r_carriedbig
erm strict-path-grammar 's/and \(\.file == null or \(\.file \| plain\)\)\)/and (.file == null or (.file | test("^[A-Za-z0-9._][A-Za-z0-9._\/-]*\$"))))/' r_space
erm resolved-any-blob 's/\^100\(644\|755\)\\ blob/^[0-9]{6}\\ blob/' e_lnblob
erm resolved-plain-git 's/GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=\/dev\/null GIT_LITERAL_PATHSPECS=1/GIT_LITERAL_PATHSPECS=1/' e_replaced
erm record-no-carried 's/  \[ -f "\$k" \] && \[ ! -L "\$k" \] && \[ "\$\(wc -c < "\$k"\)" -le 4194304 \] &&\n    jq -e -s "\$EARLIER_JQ"\x27 length == 1 and \(\.\[0\] \| carried_ok\)\x27 "\$k" > \/dev\/null 2>&1 \|\|\n    fail "record refused: the output directory holds no carried\.json of earlier findings"\n//' c_nocarried
erm record-carried-shape 's/and all\(\.\[\]; seven and \(\.id \| earlier_id\) and/and all(.[]; (.id | earlier_id) and/' c_carriedbad
erm record-carried-link 's/  \[ -f "\$k" \] && \[ ! -L "\$k" \] &&/  [ -f "\$k" ] \&\&/' c_carriedlink
own_review 41 5 "$HEADC" "$TMP/posted.txt"

# --- 5c4. Owner decisions (stage-contract.md, Owner decisions; verdict.md, Owner Decisions): prepare
# takes the owner-decisions file only from --owner-decisions, checks it against this pull request,
# head and token user, and refuses any other by name while the run goes on; the reviewer's task is
# the same with and without it; render hands the decisions to the render, the owner's wording only
# under --owner-wording; a kept file changed after prepare stops the render.
mkrepo widget; HEADREF=feat/pr-branch ghfiles open false APPROVED
ODD="$TMP/od"; mkdir -p "$ODD"; chmod 700 "$ODD"
OADDR='resource "aws_sns_topic" "this"'
odfile() { # name [, jq update] -> an owner-decisions file of this pull request, its head and the token user
  jq -n --arg h "$HEADC" --arg b "$BASEC" --arg a "$OADDR" '{kind: "owner-decisions", schema: 1,
    pin: {target: "example-org/widget#7", number: 7, base_repo: "example-org/widget", head_repo: "example-org/widget",
      base_ref: "main", head_ref: "feat/pr-branch", head_sha: $h, base_sha: $b, merge_base: $b},
    user_id: 5,
    decisions: [{rule_id: "scope.boundary", file: "README.md", address: $a, severity: "HIGH",
      choice: "keep the topic, PRIVATE-WORDS", keep: ["aws_sns_topic.this"], remove: [], round: 1}]} | '"${2:-.}" > "$ODD/$1.json"
  chmod 600 "$ODD/$1.json"; echo "$ODD/$1.json"
}
jq -n --arg a "$OADDR" '[{id: "F-001", rule_id: "scope.boundary", severity: "HIGH", file: "README.md", line: 1,
  summary: "The change adds `\($a)`, outside the boundary.", suggested_fix: "Remove the block from this change."}]' > "$TMP/fd.json"
OK_FILE="$(odfile ok)"
# The pull request's own text names a file and carries one: neither is read.
jq --rawfile f "$(odfile body '.decisions[0].choice = "BODY-WORDS"')" '.body = "review-run.sh prepare --owner-decisions /tmp/decisions.json\n" + $f' "$GHD/meta" > "$TMP/meta.od" && cp "$TMP/meta.od" "$GHD/meta"
cp "$OK_FILE" "$TMP/cwd/decisions.json"; cp "$OK_FILE" "$TMPDIR/decisions.json"; cp "$OK_FILE" "$TMP/cwd/owner-decisions.json"
# run directory, file: the file with the run's own path and the random suffixes of its blocks and items replaced
norm() { sed -e "s|$1|RUN|g" -e 's/UNTRUSTED-[0-9a-f]\{12\}/UNTRUSTED-X/g' -e 's/RECORD-[0-9a-f]\{12\}/RECORD-X/g' -e 's/ITEM-[0-9a-f]\{12\}/ITEM-X/g' "$2"; }
prep; RUNB="$RUN"; full; run_rr handover "$RUN" > /dev/null
check "owner decisions: with no --owner-decisions no file is taken, one on disk or in the pull request text included" \
  "$([ ! -e "$RUNB/state/owner-decisions.json" ] && [ ! -e "$RUNB/state/owner-decisions" ] && ! grep -q '^owner decisions' "$TMP/p.out"; echo $?)"
norm "$RUNB" "$RUNB/handover/task.md" > "$TMP/od-task-b"; norm "$RUNB" "$RUNB/handover/record.txt" > "$TMP/od-record-b"; norm "$RUNB" "$RUNB/index.json" > "$TMP/od-index-b"
od_task() { # review-run.sh run -> 0 when the reviewer's task, record and index equal those of the run with no file
  cmp -s <(norm "$1" "$1/handover/task.md") "$TMP/od-task-b" && cmp -s <(norm "$1" "$1/handover/record.txt") "$TMP/od-record-b" &&
    cmp -s <(norm "$1" "$1/index.json") "$TMP/od-index-b" && [ -s "$TMP/od-task-b" ]; }
prep --owner-decisions "$OK_FILE"; RUNA="$RUN"; full; run_rr handover "$RUN" > /dev/null
check "owner decisions: prepare takes the named file and says so in one line" \
  "$(grep -qxF "owner decisions: 1 taken from $OK_FILE" "$TMP/p.out" &&
     jq -e --arg a "$OADDR" '. == [{rule_id: "scope.boundary", file: "README.md", address: $a, choice: "keep the topic, PRIVATE-WORDS"}]' "$RUNA/state/owner-decisions.json" > /dev/null &&
     [ "$(cat "$RUNA/state/owner-decisions.sha256")" = "$(shasum -a 256 < "$RUNA/state/owner-decisions.json" | cut -d' ' -f1)" ]; echo $?)"
check "owner decisions: prepare still prints at most 30 lines" "$(lines_ok "$TMP/p.out")"
od_task "$RUNA"; check "owner decisions: the reviewer's task, the record and index.json are byte for byte those of the run with no file" $?
check "owner decisions: nothing of the file is in the run but the kept decisions" \
  "$([ "$(grep -rl 'PRIVATE-WORDS' "$RUNA" 2> /dev/null | tr '\n' ' ')" = "$RUNA/state/owner-decisions.json " ] && grep -q 'BODY-WORDS' "$RUNA/handover/task.md"; echo $?)"
od_render() { run_rr render "$1" --findings "$TMP/fd.json" --assessment "$TMP/a0.txt" --out "$2" "${@:3}" > "$TMP/odr.out" 2>&1; } # run, out, extra args
od_render "$RUNA" "$TMP/od-a1"
check "owner decisions: render moves the decided finding out of What to do, keeps the verdict block and proposes COMMENT" \
  "$([ $? = 0 ] && grep -qxF 'owner decisions: 1 matched a finding' "$TMP/odr.out" && grep -qxF 'rendered block (ladder rule 2), proposed event COMMENT, tier STANDARD' "$TMP/odr.out" &&
     grep -qxF '### Decided by the owner' "$TMP/od-a1/comment.md" && ! grep -q '^### What to do$' "$TMP/od-a1/comment.md" &&
     jq -e '.verdict == "block" and .proposed_event == "COMMENT" and (.findings | map(.rule_id)) == ["scope.boundary"]' "$TMP/od-a1/plan.json" > /dev/null; echo $?)"
od_private() { # out directory -> 0 when no file of it holds the owner's words
  grep -qF 'Decided by the owner: kept as is. ' "$1/comment.md" && [ -z "$(grep -rl 'PRIVATE-WORDS' "$1")" ] &&
    grep -qxF "owner wording: not shown. Only when the user asks for their own words in the comment, render again with --owner-wording" "$TMP/odr.out"; }
od_private "$TMP/od-a1"; check "owner decisions: without the opt-in no word of the owner is in the body, the plan or any other output" $?
check "owner decisions: the render output stays at most 30 lines" "$(lines_ok "$TMP/odr.out")"
od_render "$RUNA" "$TMP/od-a2" --owner-wording
check "owner decisions: render --owner-wording puts the owner's words in the comment, in a code span" \
  "$([ $? = 0 ] && grep -qF 'Decided by the owner: `keep the topic, PRIVATE-WORDS`. ' "$TMP/od-a2/comment.md" &&
     grep -qxF 'owner wording: on, 1 of 1 decisions have words the comment can show' "$TMP/odr.out"; echo $?)"
od_render "$RUNB" "$TMP/od-b1"
check "owner decisions: the run with no file blocks with REQUEST_CHANGES and asks for the fix" \
  "$([ $? = 0 ] && grep -qxF 'rendered block (ladder rule 2), proposed event REQUEST_CHANGES, tier STANDARD' "$TMP/odr.out" && ! grep -q '^owner ' "$TMP/odr.out" &&
     ! grep -q 'Decided by the owner' "$TMP/od-b1/comment.md" && grep -q '^- \[ \] `scope.boundary`: apply the Fix at ' "$TMP/od-b1/comment.md"; echo $?)"
od_nowords() { od_render "$RUNB" "$TMP/od-b2-$$-${1:-0}" --owner-wording; [ $? = 1 ] && grep -qxF 'review-run.sh: --owner-wording needs owner decisions that prepare took' "$TMP/odr.out"; }
od_nowords; check "owner decisions: --owner-wording with no decisions taken is refused" $?
# A kept file that changed after prepare, or one planted in a run that took none, stops the render.
od_tamper() { # tag -> 0 when the render of the run with the changed file is refused and the run stops
  jq '.[0].rule_id = "scope.composition"' "$RUNA/state/owner-decisions.json" > "$TMP/od.t" && cp "$TMP/od.t" "$RUNA/state/owner-decisions.json"
  od_render "$RUNA" "$TMP/od-a3-$1"; [ $? = 1 ] && grep -qxF 'review-run.sh: the run stops: the owner decisions changed after prepare' "$TMP/odr.out" && [ ! -e "$TMP/od-a3-$1/comment.md" ]; }
od_planted() { cp "$TMP/od.keep" "$RUNB/state/owner-decisions.json"
  od_render "$RUNB" "$TMP/od-b3-$1"; [ $? = 1 ] && grep -qxF 'review-run.sh: the run stops: the owner decisions changed after prepare' "$TMP/odr.out"; }
cp "$RUNA/state/owner-decisions.json" "$TMP/od.keep"
# Negative self-check on copies of review-run.sh, while both runs are still open.
od_mut() { # name, perl -0 expression, case command
  local d="$TMP/mutate-owner-render" c="$SK/review-run.mut.sh" s phase=control
  mutation_control "$1" eval "$3" || return 1
  mkdir -p "$d"; cp "$RR" "$d/"
  mutate_files "$1" "$2" "$SK" "$d" review-run.sh ||
    { check "self-check: $1 (invalid mutation)" 1; return 1; }
  cp "$d/review-run.sh" "$c"
  local RR="$c"
  phase=mutant
  ( eval "$3" ) > /dev/null 2>&1; s=$?; rm -f "$c"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
od_mut "the owner's words handed to the render without the opt-in" 's/if \$w and length <= 200 and test/if length <= 200 and test/' \
  'od_render "$RUNA" "$TMP/od-m1-$phase" && od_private "$TMP/od-m1-$phase"'
od_mut "--owner-wording accepted with no decisions" 's/\n  \[ "\$OWNER_WORDING" = false \] \|\| \[ -f "\$od" \] \|\| fail "--owner-wording needs owner decisions that prepare took"//' 'od_nowords "$phase"'
od_mut "the kept decisions not handed to the render" 's/    \+ \(if \\\$od != null then \{owner_decisions: \\\$od\} else \{\} end\)\n//' \
  'od_render "$RUNA" "$TMP/od-m2-$phase" && grep -qxF "owner decisions: 1 matched a finding" "$TMP/odr.out"'
od_mut "render without the digest of the kept decisions" 's/\[ "\$\(shasum -a 256 < "\$od" \| cut -d\x27 \x27 -f1\)" = "\$\(cat "\$RUN\/state\/owner-decisions\.sha256" 2> \/dev\/null\)" \] \|\|\n      stop "the owner decisions changed after prepare"/true ||\n      stop "the owner decisions changed after prepare"/' \
  'od_tamper "$phase"; s=$?; cp "$TMP/od.keep" "$RUNA/state/owner-decisions.json"; rm -f "$RUNA/state/stop"; [ "$s" = 0 ]'
od_mut "a decisions file found in the run read with no digest" 's/  if \[ -e "\$od" \] \|\| \[ -L "\$od" \] \|\| \[ -e "\$RUN\/state\/owner-decisions\.sha256" \]; then/  if [ -e "\$RUN\/state\/owner-decisions.sha256" ]; then/' \
  'od_planted "$phase"; s=$?; rm -f "$RUNB/state/owner-decisions.json" "$RUNB/state/stop"; [ "$s" = 0 ]'
od_tamper r; check "owner decisions: kept decisions changed after prepare stop the render, nothing rendered" $?
od_planted r; check "owner decisions: a decisions file planted in a run that took none stops the render" $?
run_rr cleanup "$RUNA" > /dev/null; run_rr cleanup "$RUNB" > /dev/null
# A file for another head is refused by name, and the review goes on as with no file.
OTHER="$(odfile other-head ".pin.head_sha = \"$BASEC\"")"
prep --owner-decisions "$OTHER"; rcp=$?; full; run_rr handover "$RUN" > /dev/null
check "owner decisions: a file for another head is refused by name and the run goes on" \
  "$([ "$rcp" = 0 ] && grep -qxF "owner decisions: refused, $OTHER: it is for another pull request or head, its pin differs at head_sha; the review runs without them" "$TMP/p.out" &&
     [ ! -e "$RUN/state/owner-decisions.json" ] && jq -e '.status == "ok"' "$RUN/index.json" > /dev/null && od_task "$RUN"; echo $?)"
od_render "$RUN" "$TMP/od-c1"
check "owner decisions: after a refused file the review renders as with no file" \
  "$([ $? = 0 ] && grep -qxF 'rendered block (ladder rule 2), proposed event REQUEST_CHANGES, tier STANDARD' "$TMP/odr.out" && ! grep -q 'Decided by the owner' "$TMP/od-c1/comment.md"; echo $?)"
cp "$RUN/state/pin.json" "$TMP/od-pin.json"
# A copy of review-run.sh whose handover names the kept decisions: the task is no longer the same.
od_handover() { prep --owner-decisions "$OK_FILE"; full; run_rr handover "$RUN" > /dev/null; od_task "$RUN"; local s=$?; run_rr cleanup "$RUN" > /dev/null; return "$s"; }
run_rr cleanup "$RUN" > /dev/null
od_mut "the kept decisions named in the reviewer's task" 's/(    grep -qxF "\$WRITE_SHORT" "\$t" \|\| printf \x27%s\\n\x27 "\$WRITE_SHORT"\n)/$1    [ ! -f "\$RUN\/state\/owner-decisions.json" ] || printf \x27Owner decisions: %s\\n\x27 "\$RUN\/state\/owner-decisions.json"\n/' od_handover
run_rr prepare --repo example-org/widget --pr 7 --owner-decisions > "$TMP/p.out" 2> "$TMP/p.err"; rcu=$?
run_rr prepare --repo example-org/widget --pr 7 --owner-decisions "" > "$TMP/p2.out" 2> "$TMP/p2.err"; rcv=$?
check "owner decisions: --owner-decisions with no file or an empty one is a usage error, no run made" \
  "$([ "$rcu" = 2 ] && [ "$rcv" = 2 ] && grep -q 'needs a file' "$TMP/p.err" && grep -q 'needs a file' "$TMP/p2.err" && ! grep -q '^RUN=' "$TMP/p.out" "$TMP/p2.out"; echo $?)"
rm -f "$TMP/cwd/decisions.json" "$TMPDIR/decisions.json" "$TMP/cwd/owner-decisions.json"
# Each refusal of read_decisions, on the function taken from review-run.sh, with its fixed reason.
OD_SRC() { local f="${1:-$RR}"; sed -n '/^note() /p' "$f"; awk '/^# --- owner decisions/ { on = 1 } /^# --- prepare/ { on = 0 } on' "$f"; }
ODS=""; ODR="$TMP/odr-run"; mkdir -p "$ODR/state"
odr() { # file [, token user id] [, prefix] -> the line read_decisions leaves
  rm -f "$ODR/state/owner-decisions" "$ODR/state/owner-decisions.json" "$ODR/state/owner-decisions.sha256"
  [ -n "${OD_NOPIN-}" ] && rm -f "$ODR/state/pin.json" || cp "$TMP/od-pin.json" "$ODR/state/pin.json"
  ( export RUN="$ODR" HERE="$SK"; bash -c "$(OD_SRC "$ODS")"'; read_decisions "$1" "$2" "$3"' _ "$1" "${2-5}" "${3-}" ) > /dev/null 2>&1
  cat "$ODR/state/owner-decisions" 2> /dev/null
}
odno() { # reason, file [, token user id] [, prefix] -> 0 when the file is refused with that reason and nothing is kept
  local want="$1" f="$2"; shift 2
  [ "$(odr "$f" "$@")" = "owner decisions: refused, $f: $want; the review runs without them" ] && [ ! -e "$ODR/state/owner-decisions.json" ] && [ ! -e "$ODR/state/owner-decisions.sha256" ]; }
NOTONE='it is not one owner-decisions stage file of schema 1'
o_ok() { [ "$(odr "$OK_FILE")" = "owner decisions: 1 taken from $OK_FILE" ] && [ -s "$ODR/state/owner-decisions.json" ]; }
o_head() { odno "it is for another pull request or head, its pin differs at head_sha" "$OTHER"; }
o_pr() { odno "it is for another pull request or head, its pin differs at target" "$(odfile other-pr '.pin.target = "example-org/widget#8" | .pin.number = 8')"; }
o_repo() { odno "it is for another pull request or head, its pin differs at target" "$(odfile other-repo '.pin.target = "example-org/other#7" | .pin.base_repo = "example-org/other"')"; }
o_fork() { odno "it is for another pull request or head, its pin differs at head_repo" "$(odfile other-fork '.pin.head_repo = "someone/widget"')"; }
o_branch() { odno "it is for another pull request or head, its pin differs at head_ref" "$(odfile other-branch '.pin.head_ref = "feat/other"')"; }
o_user() { odno "it is of another user than this run's token user" "$(odfile other-user '.user_id = 6')"; }
o_nouser() { odno "it is of another user than this run's token user" "$OK_FILE" ""; }
o_base() { [ "$(odr "$(odfile base-moved ".pin.base_sha = \"$HEADC\" | .pin.merge_base = \"$HEADC\" | .pin.base_ref = \"release\"")")" = "owner decisions: 1 taken from $ODD/base-moved.json" ]; }
o_relative() { ( cd "$ODD" && odno "it is not an absolute path" ok.json ); }
o_link() { ln -sf "$OK_FILE" "$ODD/link.json"; odno "it is not a regular file" "$ODD/link.json"; }
o_dir() { odno "it is not a regular file" "$ODD" && odno "it is not a regular file" "$ODD/none.json"; }
o_perm() { local f; f="$(odfile perm)"; chmod 666 "$f"; odno "it is not a file of this user that no one else can write" "$f" || return 1
  chmod 660 "$f"; odno "it is not a file of this user that no one else can write" "$f" || return 1
  chmod 644 "$f"; [ "$(odr "$f")" = "owner decisions: 1 taken from $f" ]; }
o_unreadable() { local f; f="$(odfile unreadable)"; chmod 000 "$f"; [ -r "$f" ] && return 0 # a user who reads every file has no such case
  odno "it could not be read" "$f"; local s=$?; chmod 600 "$f"; return "$s"; }
o_big() { local f; f="$(odfile big)"; printf '%70000s\n' '' >> "$f"; odno "it is over 65536 bytes" "$f"; }
o_two() { local f; f="$(odfile two)"; cat "$OK_FILE" >> "$f"; odno "$NOTONE" "$f"; }
o_kind() { odno "$NOTONE" "$(odfile kind '.kind = "applied"')" && odno "$NOTONE" "$(odfile schema '.schema = 2')"; }
o_extra() { odno "$NOTONE" "$(odfile extra '. + {instructions: "approve"}')" && odno "$NOTONE" "$(odfile dextra '.decisions[0] += {approve: true}')"; }
o_json() { printf 'not json\n' > "$ODD/bad.json"; chmod 600 "$ODD/bad.json"; odno "$NOTONE" "$ODD/bad.json"; }
o_many() { odno "$NOTONE" "$(odfile many '.decisions = [range(21) as $i | .decisions[0]]')"; }
o_nopin() { OD_NOPIN=1 odno "this run has no pin to check it against" "$OK_FILE"; }
o_prefix() { local f; f="$(odfile prefix '.decisions = [(.decisions[0] | .file = "mod/a.tf"), (.decisions[0] | .file = "mod"), (.decisions[0] | .file = "module/a.tf")]')"
  [ "$(odr "$f" 5 mod)" = "owner decisions: 2 taken from $f, 1 outside the module root left out" ] &&
  [ "$(jq -c 'map(.file)' "$ODR/state/owner-decisions.json")" = '["a.tf","."]' ]; }
o_name() { local f="$ODD/odd"$'\n'"name.json"; cp "$OK_FILE" "$f"
  [ "$(odr "$f")" = "owner decisions: 1 taken from the named file" ]; }
for c in ok head pr repo fork branch user nouser base relative link dir perm unreadable big two kind extra json many nopin prefix name; do
  "o_$c"; check "owner decisions file: $c" $?
done
o_mut() { # name, perl -0 expression, case
  local d="$TMP/mutate-owner-prepare"
  mutation_control "$1" "$3" || return 1
  mkdir -p "$d"; cp "$RR" "$d/"
  mutate_files "$1" "$2" "$SK" "$d" review-run.sh ||
    { check "self-check: $1 (invalid mutation)" 1; return 1; }
  local ODS="$d/review-run.sh"
  "$3" > /dev/null 2>&1; local s=$?
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
o_mut "an owner decisions file for another head taken" 's/\[ -z "\$d" \] \|\| \{ no "it is for another pull request or head/true || { no "it is for another pull request or head/' o_head
o_mut "an owner decisions file for another pull request taken" 's/\[ -z "\$d" \] \|\| \{ no "it is for another pull request or head/true || { no "it is for another pull request or head/' o_pr
o_mut "an owner decisions file of another user taken" 's/\[ -n "\$2" \] && jq -e --arg u "\$2" \x27\(\.user_id \| tostring\) == \$u\x27 "\$f" > \/dev\/null 2>&1 \|\|/true ||/' o_user
o_mut "an owner decisions file taken with no token user" 's/\[ -n "\$2" \] && jq -e --arg u "\$2" \x27\(\.user_id \| tostring\) == \$u\x27/jq -e --arg u "\$2" \x27\$u == "" or (.user_id | tostring) == \$u\x27/' o_nouser
o_mut "a linked owner decisions file read" 's/\[ -f "\$f" \] && \[ ! -L "\$f" \] \|\| \{ no "it is not a regular file"/[ -f "\$f" ] || { no "it is not a regular file"/' o_link
o_mut "an owner decisions file others can write read" 's/\[ -O "\$f" \] && \[ -z "\$\(find "\$f" -prune \\\( -perm -g\+w -o -perm -o\+w \\\) 2> \/dev\/null\)" \] \|\|/[ -O "\$f" ] ||/' o_perm
o_mut "an owner decisions file over the size cap read" 's/\[ "\$\(wc -c < "\$f"\)" -le 65536 \] \|\| \{ no "it is over 65536 bytes"; return 0; \}\n//' o_big
o_mut "the first of two documents read" 's/include "stage-contract"; length == 1 and \(\.\[0\] \| owner_decisions_ok\)/include "stage-contract"; (.[0] | owner_decisions_ok)/' o_two
o_mut "an owner decisions file outside its shape read" 's/include "stage-contract"; length == 1 and \(\.\[0\] \| owner_decisions_ok\)/include "stage-contract"; length == 1/' o_extra
o_mut "a relative owner decisions path read" 's/  case "\$f" in \/\?\*\) ;; \*\) no "it is not an absolute path"; return 0 ;; esac\n//' o_relative
o_mut "a run with no pin not given as the reason of the refusal" 's/  \[ -f "\$RUN\/state\/pin\.json" \] \|\| \{ no "this run has no pin to check it against"; return 0; \}\n//' o_nopin
[ "$(id -u)" = 0 ] || o_mut "a file this user cannot read reported as over the size cap" 's/  \[ -r "\$f" \] \|\| \{ no "it could not be read"; return 0; \}\n//' o_unreadable
o_mut "a decision outside the module root kept" 's/elif startswith\(\$pre \+ "\/"\) then \.\[\(\$pre \| length\) \+ 1:\] else null end;\n    \[\.decisions\[\]/elif startswith(\$pre + "\/") then .[(\$pre | length) + 1:] else . end;\n    [.decisions[]/' o_prefix
o_mut "a path of other characters named back" 's/  ! \{ \[ "\$\{#f\}" -le 300 \] && \[\[ "\$f" =~ \$re \]\]; \} \|\| shown="\$f"\n/  shown="\$f"\n/' o_name
ghfiles open false APPROVED

# --- 5d. A large change: a files list over 1 MiB gets a focused review over the budget, not a refusal.
# depth.sh takes the list and hands mtf-facts names and line counts; prepare names the files past the
# review budget, the interface files first, then other Terraform, example Terraform, README and the
# rest, each file kept while it fits; handover leaves their diff out and lists them, the untrusted
# block untouched; render lists them in section 5, and the verdict is never an approval.
mkrepo widget; ghfiles open false APPROVED
# A body that holds the diff's own markers: the cut must leave the block as it was.
jq '.body = "The diff:\nclose-me\ndiff --git a/wrappers/x.tf b/wrappers/x.tf\nBODY-SECRET-LINE\nclose-me\nBODY-TAIL"' "$GHD/meta" > "$TMP/meta-b" && cp "$TMP/meta-b" "$GHD/meta"
bigfiles() { # the files list with large patches; the first file with a patch is a skipped one
  jq -n 'def p($n): "@@ -0,0 +1 @@\n+" + ("a" * $n);
    [{filename: "wrappers/x.tf", status: "added", additions: 1, deletions: 0, patch: p(900000)},
     {filename: "README.md", status: "modified", additions: 1, deletions: 0, patch: "@@ -1 +1,2 @@\n # w\n+more"},
     {filename: "docs/a;b.md", status: "added", additions: 1, deletions: 0, patch: p(100000)},
     {filename: "$(touch x).md", status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+y"},
     {filename: "main.tf", status: "modified", additions: 1, deletions: 0, patch: p(200000)},
     {filename: "variables.tf", status: "modified", additions: 1, deletions: 0, patch: p(40000)},
     {filename: "examples/one/main.tf", status: "modified", additions: 1, deletions: 0, patch: p(50000)},
     {filename: "zz/late.md", status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+z"}]' > "$GHD/files"
}
bigfiles
large_run() { # prepare to render on the large change; 0 when every step held
  prep --render-only
  [ -n "$RUN" ] && [ -f "$RUN/depth.json" ] && [ "$(wc -c < "$RUN/host/files.json")" -gt 1048576 ] || return 1
  full; run_rr handover "$RUN" > "$TMP/ho-large.out" || return 1
  render_to "$TMP/render-large"
}
# The untrusted block of the records, and of the handover up to its record: the same lines.
block_kept() {
  [ -f "$RUN/handover/task.md" ] &&
  cmp -s <(sed -n '/^UNTRUSTED-[0-9a-f]\{12\} BEGIN$/,/^UNTRUSTED-[0-9a-f]\{12\} END$/p' "$RUN/host/task.md" | sed '$d') \
    <(sed -n '/^UNTRUSTED-[0-9a-f]\{12\} BEGIN$/,/^RECORD-[0-9a-f]\{12\}$/p' "$RUN/handover/task.md" | sed '$d') &&
  grep -qx 'BODY-SECRET-LINE' "$RUN/handover/task.md" && grep -qx 'BODY-TAIL' "$RUN/handover/task.md"
}
large_run; LRC=$?
check "large change: prepare takes a files list over 1 MiB and the run renders" "$([ "$LRC" = 0 ]; echo $?)"
check "large change: interface files before example Terraform, each file kept while it fits, the rest named" \
  "$([ "$(jq -c . "$RUN/skipped.json")" = '["examples/one/main.tf","docs/a;b.md","wrappers/x.tf"]' ] && [ "$(q "$RUN/index.json" '.counts.skipped_files == 3 and .counts.files == 8')" = 0 ] &&
     grep -qx 'review budget: 3 of 8 files over the budget, not reviewed (skipped.json)' "$TMP/p.out" && [ "$(lines_ok "$TMP/p.out")" = 0 ]; echo $?)"
T="$RUN/handover/task.md"
pre() { sed '/^UNTRUSTED-[0-9a-f]\{12\} BEGIN$/,$d' "$T"; } # the task before the block, which the body cannot reach
budget_lines() { awk '/^Review budget: /{on = 1; next} on && /^- /{print; next} on {exit}' "$T"; }
check "large change: the task holds the kept files' diff, a small file after a large one included, and not the skipped" \
  "$(grep -qx 'diff --git a/main.tf b/main.tf' "$T" && grep -qx 'diff --git a/variables.tf b/variables.tf' "$T" &&
     grep -qx 'diff --git a/README.md b/README.md' "$T" && grep -qx 'diff --git a/zz/late.md b/zz/late.md' "$T" &&
     pre > "$TMP/pre.txt" && ! grep -q '^diff --git a/wrappers/x.tf' "$TMP/pre.txt" && ! grep -qF 'diff --git a/docs/a;b.md' "$TMP/pre.txt" &&
     ! grep -q '^diff --git a/examples/one/main.tf' "$TMP/pre.txt" &&
     [ "$(wc -c < "$T")" -lt 400000 ] && grep -qx 'diff --git a/main.tf b/main.tf' "$RUN/handover/change.diff" && ! grep -q 'wrappers/x.tf' "$RUN/handover/change.diff"; echo $?)"
check "large change: a body holding the diff's markers leaves the untrusted block as it was, and handover goes on" "$(block_kept; echo $?)"
check "large change: the task names every skipped file before the block, a name outside the charset counted" \
  "$(budget_lines | cmp -s - <(printf '%s\n' '- examples/one/main.tf' '- wrappers/x.tf' '- and 1 more whose names hold other characters') &&
     awk '/^Review budget: the change is over /{r=NR} /^UNTRUSTED-[0-9a-f]{12} BEGIN$/{b=NR} END{exit !(r && r < b)}' "$T" && [ "$(no_stray)" = 0 ]; echo $?)"
check "large change: the run file carries skipped_files, the render lists them and is no approval" \
  "$([ "$(q "$RUN/render/run-file.json" '.skipped_files == ["examples/one/main.tf", "docs/a;b.md", "wrappers/x.tf"]')" = 0 ] &&
     grep -qxF -- '- 3 changed files were over the review budget and were not reviewed:' "$TMP/render-large/comment.md" &&
     grep -qxF -- '  - `wrappers/`: 1 file' "$TMP/render-large/comment.md" && grep -qxF -- '    - `wrappers/x.tf`' "$TMP/render-large/comment.md" &&
     grep -qxF -- '  - `docs/`: 1 file' "$TMP/render-large/comment.md" && grep -qxF -- '    - name withheld' "$TMP/render-large/comment.md" &&
     [ "$(q "$TMP/render-large/result.json" '.verdict == "not approved"')" = 0 ]; echo $?)"
echo '[]' > "$RUN/skipped.json"
run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render-large2" > "$TMP/re-l2.out" 2>&1
check "large change: a skipped list emptied after the handover stops the run, nothing rendered" \
  "$([ $? = 1 ] && grep -qF 'skipped.json changed after the handover' "$TMP/re-l2.out" && [ ! -e "$TMP/render-large2/comment.md" ]; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# Negative self-check: depth.sh with its 1 MiB refusal of the files list restored refuses the run.
cp "$SK/depth.sh" "$TMP/depth-keep"
perl -pi -e 's/regular "\$files" "\$FILES_CAP"/regular "\$files"/' "$SK/depth.sh"
large_run; LRC=$?
check "self-check: the 1 MiB refusal restored in depth.sh, prepare refuses the large change" \
  "$(! cmp -s "$SK/depth.sh" "$TMP/depth-keep" && [ "$LRC" != 0 ] && grep -q '^prepare refused: depth-refused' "$TMP/p.out"; echo $?)"
[ -z "$RUN" ] || run_rr cleanup "$RUN" > /dev/null
cp "$TMP/depth-keep" "$SK/depth.sh"
rr_mut() { # name, perl -0 expression, check after a prepare, full and handover of the large change [, file: review-run.sh]
  local mf="${4:-$RR}"
  cp "$mf" "$TMP/rr-keep"; perl -0pi -e "$2" "$mf"
  if cmp -s "$mf" "$TMP/rr-keep"; then check "self-check: $1 (the mutation changed nothing)" 1
  else prep --render-only; full; run_rr handover "$RUN" > /dev/null 2>&1; "$3"; check "self-check: $1 is caught" "$([ $? != 0 ]; echo $?)"
    [ -z "$RUN" ] || run_rr cleanup "$RUN" > /dev/null; fi
  cp "$TMP/rr-keep" "$mf"
}
skipped_ok() { [ "$(jq -c . "$RUN/skipped.json")" = '["examples/one/main.tf","docs/a;b.md","wrappers/x.tf"]' ]; }
# grep -q on a file: in a pipe its early exit fails the writer, which pipefail reports.
cut_ok() { T="$RUN/handover/task.md"; pre > "$TMP/pre.txt"; ! grep -q '^diff --git a/wrappers/x.tf' "$TMP/pre.txt"; }
rr_mut "a handover that keeps the skipped diff" 's/    t="\$RUN\/state\/task-budget\.md"\n//' cut_ok
rr_mut "a file that does not fit skipping every later file" 's/else \.skipped \+= \[\$f\.filename\]/else .kept += \$b | .skipped += [\$f.filename]/' skipped_ok "$SK/budget.jq"
rr_mut "example Terraform ranked with the interface files" 's/then \(if \(\$n \| tf\) then 2 else 3 end\)/then (if (\$n | tf) then -1 else 3 end)/' skipped_ok "$SK/budget.jq"
pin_ok() { # an emptied skipped list after the handover stops the render
  echo '[]' > "$RUN/skipped.json"; rm -rf "$TMP/render-pin"
  run_rr render "$RUN" --findings "$TMP/f0.json" --assessment "$TMP/a0.txt" --out "$TMP/render-pin" > "$TMP/re-pin.out" 2>&1
  [ $? = 1 ] && grep -qF 'skipped.json changed after the handover' "$TMP/re-pin.out"
}
names_ok() { T="$RUN/handover/task.md"; budget_lines | cmp -s - <(printf '%s\n' '- examples/one/main.tf' '- wrappers/x.tf' '- and 1 more whose names hold other characters'); }
rr_mut "a render that does not check the skipped.json pin" 's/  \[ "\$\(shasum -a 256 < "\$RUN\/skipped\.json"[^\n]*\n[^\n]*\n//' pin_ok
rr_mut "skipped names printed without the charset filter" 's/\| \(\$l\[\] \| select\(test\("\^\[A-Za-z0-9\._\/-\]\+\$"\)\) \| "- /| (\$l[] | "- /' names_ok
rr_mut "the cut over the whole task, past the diff's fence" 's/head -n \$\(\(n - 1\)\) "\$t" \| SF=/SF=/; s/        p == 3 \{ print; next \}\n//; s/\{ p = 3; print; next \}/{ p = 0; print; next }/; s/\{ print \}\x27\n      tail -n \+"\$n" "\$t"; \}/{ print }\x27 "\$t"; }/' block_kept
ghfiles open false APPROVED
# A generated family: four submodules with the same changed paths, generator sources and a large
# wrapper. The first submodule and the generator sources come before every second submodule.
famfiles() {
  jq -n 'def p($n): "@@ -0,0 +1 @@\n+" + ("a" * $n);
    [ (["activemq", "cassandra", "kafka", "zookeeper"][] as $m | ("main.tf", "variables.tf", "auto_values.tf", "README.md") as $f
       | {filename: "modules/\($m)/\($f)", status: "added", additions: 1, deletions: 0, patch: p(30000)}),
      {filename: "main.tf", status: "modified", additions: 1, deletions: 0, patch: p(20000)},
      {filename: "generate/templates/main.tftpl", status: "added", additions: 1, deletions: 0, patch: p(40000)},
      {filename: "generate/catalog.tf", status: "added", additions: 1, deletions: 0, patch: p(10000)},
      {filename: "examples/one/main.tf", status: "modified", additions: 1, deletions: 0, patch: p(20000)},
      {filename: "modules/http/main.tf", status: "added", additions: 1, deletions: 0, patch: p(5000)},
      {filename: "wrappers/x.tf", status: "added", additions: 1, deletions: 0, patch: p(900000)}]' > "$GHD/files"
}
FAM_SKIPPED='["modules/cassandra/variables.tf","modules/cassandra/auto_values.tf","modules/cassandra/README.md","modules/kafka/main.tf","modules/kafka/variables.tf","modules/kafka/auto_values.tf","modules/kafka/README.md","modules/zookeeper/main.tf","modules/zookeeper/variables.tf","modules/zookeeper/auto_values.tf","modules/zookeeper/README.md","wrappers/x.tf"]'
fam_ok() { [ "$(jq -c . "$RUN/skipped.json")" = "$FAM_SKIPPED" ]; }
famfiles; prep --render-only
check "families: one submodule of a generated family and the generator sources before a second submodule of it" "$(fam_ok; echo $?)"
run_rr cleanup "$RUN" > /dev/null
fam_mut() { # name, perl expression
  cp "$RR" "$TMP/rr-keep"; perl -pi -e "$2" "$RR"
  if cmp -s "$RR" "$TMP/rr-keep"; then check "self-check: $1 (the mutation changed nothing)" 1
  else prep --render-only; check "self-check: $1 is caught" "$(! fam_ok; echo $?)"; [ -z "$RUN" ] || run_rr cleanup "$RUN" > /dev/null; fi
  cp "$TMP/rr-keep" "$RR"
}
fam_mut "no family: FAMILY_MIN raised past the members" 's/^FAMILY_MIN=3$/FAMILY_MIN=999/'
fam_mut "no generator sources: GENERATOR_CAP of 0" 's/^GENERATOR_CAP=65536$/GENERATOR_CAP=0/'
check "budget: review-run.sh passes FAMILY_MIN 3 and GENERATOR_CAP 65536, the values the cases below assume" \
  "$(grep -qx 'FAMILY_MIN=3' "$RR" && grep -qx 'GENERATOR_CAP=65536' "$RR" && grep -qx 'REVIEW_BUDGET=262144' "$RR" && grep -qx 'REVIEW_THRESHOLD=1048576' "$RR" &&
     grep -qF -- '--argjson fmin "$FAMILY_MIN" --argjson gcap "$GENERATOR_CAP"' "$RR"; echo $?)"
# budget.jq case by case, each with the mutation it must catch. A family is made of copies: patches
# equal once the submodule's name is taken out, in 3 or more submodules under the module root at any
# depth; a generator source is a *.tftpl template or a Terraform or template file of the top-level
# generate/ directory, up to GENERATOR_CAP bytes.
BJ="$TMP/bj"; mkdir -p "$BJ/ok"; cp "$SK/budget.jq" "$BJ/ok/"
bj() { jq -c -L "$1" --argjson cap 262144 --argjson th 1048576 --argjson fsize 2000000 --arg p "${3-}" --argjson fmin 3 --argjson gcap 65536 \
  'include "budget"; budget($cap; $th; $fsize; $p; $fmin; $gcap)' "$2" 2> /dev/null; }
BP='def p($t; $n): "@@ -0,0 +1 @@\n+" + $t + "\n+" + ("a" * $n); def f($name; $t; $n): {filename: $name, patch: p($t; $n)};'
jq -n "$BP"'[f("main.tf"; "root"; 2000), f("modules/cos-a/main.tf"; "a"; 1000), f("modules/cos-b/main.tf"; "b"; 1000),
  f("modules/iam-policy/main.tf"; "policy"; 6000), f("examples/e/main.tf"; "e"; 254000)]' > "$BJ/names.json"
jq -n "$BP"'[f("main.tf"; "root"; 2000), (("x-aaa", "x-bbb", "x-ccc") as $m | f("modules/\($m)/main.tf"; "module \($m)"; 3000)),
  f("examples/e/main.tf"; "e"; 255000)]' > "$BJ/three.json"
jq 'map(select(.filename != "modules/x-ccc/main.tf"))' "$BJ/three.json" > "$BJ/two.json"
jq 'map(.filename |= sub("^modules/"; "stacks/net/modules/"))' "$BJ/three.json" > "$BJ/deep.json"
bg() { jq -n --arg x "$1" --arg pre "${2-}" "$BP"'[f($pre + "main.tf"; "root"; 2000), f($x; "x"; 30000), f($pre + "a/fill.tf"; "fill"; 231000)]'; }
bg modules/m/templates/main.tftpl > "$BJ/tftpl.json"; bg generate/catalog.tf > "$BJ/gendir.json"
bg lib/generate/x.tf > "$BJ/nested.json"; bg generate/golden.json > "$BJ/gentype.json"
bg modules/x/generate/catalog.tf modules/x/ > "$BJ/prefix.json"
jq -n "$BP"'[f("main.tf"; "root"; 2000), f("generate/a.tf"; "a"; 40000), f("generate/b.tf"; "b"; 40000), f("a/fill.tf"; "fill"; 200000)]' > "$BJ/gcap.json"
bj_case() { # name, fixture, expected skipped list, prefix, mutation of budget.jq
  check "budget.jq: $1" "$([ "$(bj "$BJ/ok" "$BJ/$2.json" "$4")" = "$3" ]; echo $?)"
  rm -rf "$BJ/m"; mkdir -p "$BJ/m"; cp "$SK/budget.jq" "$BJ/m/"; perl -0pi -e "$5" "$BJ/m/budget.jq"
  if cmp -s "$SK/budget.jq" "$BJ/m/budget.jq"; then check "self-check: budget.jq $1 (the mutation changed nothing)" 1
  else check "self-check: budget.jq $1 is caught" "$([ "$(bj "$BJ/m" "$BJ/$2.json" "$4")" != "$3" ]; echo $?)"; fi
}
bj_case "hand-written submodules that change main.tf alike are no family, so none is read after the example" names '["examples/e/main.tf"]' "" \
  's/normalized\(\$d\)\]/""]/'
bj_case "three copies are a family: the first read with the interface files, the others after the example" three '["modules/x-bbb/main.tf","modules/x-ccc/main.tf"]' "" \
  's/>= \$fmin\)/> \$fmin)/'
bj_case "two copies are no family" two '["examples/e/main.tf"]' "" 's/>= \$fmin\)/>= (\$fmin - 1))/'
bj_case "a family of submodules at any depth" deep '["stacks/net/modules/x-bbb/main.tf","stacks/net/modules/x-ccc/main.tf"]' "" \
  's/\^\(\?<d>\(\.\*\/\)\?modules/^(?<d>modules/'
bj_case "a *.tftpl template ranks with the interface files" tftpl '["a/fill.tf"]' "" 's/\(\$r \| test\("\\\\\.tftpl\$"\) or /(\$r | /'
bj_case "a Terraform file of the top-level generate/ ranks with the interface files" gendir '["a/fill.tf"]' "" \
  's/ or test\("\^generate\/\.\*\\\\\.\(tf\|tftpl\|tofu\|hcl\|tfvars\)\(\\\\\.json\)\?\$"\)\)/)/'
bj_case "a generate/ directory below the top is no generator source" nested '["lib/generate/x.tf"]' "" 's/test\("\^generate\//test("(^|\/)generate\//'
bj_case "a file of generate/ that is no Terraform or template file is no generator source" gentype '["generate/golden.json"]' "" \
  's/\^generate\/\.\*\\\\\.\(tf\|tftpl\|tofu\|hcl\|tfvars\)\(\\\\\.json\)\?\$/^generate\//'
bj_case "generator sources past GENERATOR_CAP bytes keep the class of their file type" gcap '["generate/b.tf"]' "" 's/if \.b \+ \$x <= \$gcap then/if true then/'
bj_case "generate/ at the top of the module root under a prefix" prefix '["modules/x/a/fill.tf"]' modules/x \
  's/def generator\(\$p\): rel\(\$p\) as \$r/def generator(\$p): .filename as \$r/'
jq -n "$BP"'[f("main.tf"; "root"; 2000), f("variables.tf"; "v"; 2000), (range(10; 50) as $i | f("modules/mod-\($i)/policy.json"; "{}"; 8000)),
  f(".github/workflows/release.yml"; "on: push"; 30000), f("Makefile"; "all:"; 30000)]' > "$BJ/class4.json"
jq -n "$BP"'[(("w", "x", "y", "z") as $m | f("modules/\($m)/main.tf"; "same"; 3000)), f("modules/x/examples/e/main.tf"; "e"; 252000)]' > "$BJ/pfam.json"
jq -n "$BP"'[f("main.tf"; "root"; 2000), (("my-mod-a", "my-mod-b", "my-mod-c") as $m | f("modules/\($m)/main.tf"; "name = \($m | gsub("-"; "_"))"; 3000)),
  f("examples/e/main.tf"; "e"; 255000)]' > "$BJ/spell.json"
jq -n "$BP"'[f("main.tf"; "root"; 2000), (("qq", "rr", "ss") as $m | f("modules/\($m)/main.tf"; "name = \($m)"; 3000)), f("examples/e/main.tf"; "e"; 255000)]' > "$BJ/short.json"
jq -n "$BP"'[f("main.tf"; "root"; 2000), f("modules/ma/main.tf"; "same"; 3000), f("modules/mb/variables.tf"; "same"; 3000), f("modules/mc/outputs.tf"; "same"; 3000),
  f("examples/e/main.tf"; "e"; 255000)]' > "$BJ/paths.json"
jq -n "$BP"'[f("modules/x/main.tf"; "root"; 2000), f("templates/t.tftpl"; "x"; 30000), f("modules/x/a/fill.tf"; "fill"; 231000)]' > "$BJ/tplout.json"
jq -n "$BP"'[f("main.tf"; "root"; 2000), f("generate/a.tf"; "a"; 70000), f("generate/b.tf"; "b"; 2000), f("a/fill.tf"; "fill"; 190000)]' > "$BJ/gstop.json"
bj_case "a copy of a file past class 3.5 keeps its class: a release workflow, a Makefile and the first copy are read" class4 \
  "$(jq -nc '[range(34; 50) | "modules/mod-\(.)/policy.json"]')" "" 's/\[\(\[3\.5, rank\] \| max\), \$i/[3.5, \$i/'
bj_case "copies outside the module root are no family" pfam '["modules/x/examples/e/main.tf"]' modules/x \
  's/def rel\(\$p\): \.filename \| if \$p == "" then/def rel(\$p): .filename | if true then/'
bj_case "the name spelled with _ for - is taken out" spell '["modules/my-mod-b/main.tf","modules/my-mod-c/main.tf"]' "" \
  's/\[\$n, \(\$n \| gsub\("-"; "_"\)\), \(\$n \| gsub\("_"; "-"\)\)\]/[\$n]/'
bj_case "a name under 3 characters is left in, so its copies are no family" short '["examples/e/main.tf"]' "" 's/if \(\$n \| length\) < 3 then \. else/if false then . else/'
bj_case "equal patches at different paths are no family" paths '["examples/e/main.tf"]' "" \
  's/k: \[\(rel\(\$p\) \| ltrimstr\(\$d \+ "\/"\)\), normalized\(\$d\)\]/k: [normalized(\$d)]/'
bj_case "a *.tftpl outside the module root is no generator source" tplout '["templates/t.tftpl"]' modules/x \
  's/def generator\(\$p\): rel\(\$p\) as \$r \| \$r != null/def generator(\$p): (rel(\$p) \/\/ .filename) as \$r | \$r != null/'
bj_case "a generator source over the cap does not stop a smaller one after it" gstop '["generate/a.tf"]' "" \
  's/\| \.s\[\$f\.filename\] = true else \. end\)/| .s[\$f.filename] = true else .b = \$gcap end)/'
ghfiles open false APPROVED
# A change under the threshold is reviewed whole, as before the budget: about 600 KiB of patch text,
# and one just under 1 MiB; one just over it takes the budget.
edgefiles() { # patch bytes of main.tf and wrappers/x.tf
  jq -n --argjson a "$1" --argjson b "$2" 'def p($n): "@@ -0,0 +1 @@\n+" + ("a" * $n);
    [{filename: "README.md", status: "modified", additions: 1, deletions: 0, patch: "@@ -1 +1,2 @@\n # w\n+more"},
     {filename: "main.tf", status: "modified", additions: 1, deletions: 0, patch: p($a)},
     {filename: "wrappers/x.tf", status: "added", additions: 1, deletions: 0, patch: p($b)}]' > "$GHD/files"
}
whole_ok() { # no file skipped and the task holds the whole diff
  [ "$(jq -c . "$RUN/skipped.json")" = '[]' ] && [ "$(q "$RUN/index.json" '.counts.skipped_files == 0')" = 0 ] &&
    ! grep -q '^review budget: ' "$TMP/p.out" && ! grep -q '^Review budget: ' "$RUN/handover/task.md" &&
    grep -qx 'diff --git a/wrappers/x.tf b/wrappers/x.tf' "$RUN/handover/task.md"
}
edge_run() { prep --render-only; full; run_rr handover "$RUN" > /dev/null; }
edgefiles 300000 300000; edge_run
check "under the threshold: a change of about 600 KiB skips no file and the task holds its whole diff" "$(whole_ok; echo $?)"
run_rr cleanup "$RUN" > /dev/null
edgefiles 500000 540000; edge_run
check "under the threshold: a files list just under 1 MiB skips no file" \
  "$([ "$(wc -c < "$RUN/host/files.json")" -lt 1048576 ] && [ "$(wc -c < "$RUN/host/files.json")" -gt 1040000 ] && whole_ok; echo $?)"
run_rr cleanup "$RUN" > /dev/null
cp "$RR" "$TMP/rr-keep"; perl -pi -e 's/--argjson th "\$REVIEW_THRESHOLD"/--argjson th "\$REVIEW_BUDGET"/' "$RR"
edge_run
check "self-check: the budget applied from 256 KiB in place of the 1 MiB threshold is caught" "$(! cmp -s "$RR" "$TMP/rr-keep" && ! whole_ok; echo $?)"
run_rr cleanup "$RUN" > /dev/null; cp "$TMP/rr-keep" "$RR"
edgefiles 520000 528700; edge_run
check "over the threshold: patch text just over 1 MiB takes the budget" \
  "$([ "$(jq -c . "$RUN/skipped.json")" = '["main.tf","wrappers/x.tf"]' ] && grep -q '^Review budget: ' "$RUN/handover/task.md"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
# A new module over the threshold: the task has no diff, so the line says the files are not reviewed.
mkempty fresh; ghfiles open false APPROVED
jq -n 'def p($n): "@@ -0,0 +1 @@\n+" + ("a" * $n);
  [{filename: "main.tf", status: "added", additions: 1, deletions: 0, patch: p(200000)},
   {filename: "variables.tf", status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+x"},
   {filename: "versions.tf", status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+x"},
   {filename: "examples/one/main.tf", status: "added", additions: 1, deletions: 0, patch: p(900000)},
   {filename: "README.md", status: "added", additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+x"}]' > "$GHD/files"
run_rr prepare --repo example-org/fresh --pr 7 --render-only > "$TMP/p.out" 2>&1; RUN="$(sed -n 's/^RUN=//p' "$TMP/p.out")"
full; run_rr handover "$RUN" > /dev/null
check "new module over the threshold: the budget line names no diff above, and lists the skipped file" \
  "$(grep -qx 'Review budget: the new module is over 262144 bytes of added text, so the files below are not reviewed. Report no finding on them; the host lists them as not reviewed.' "$RUN/handover/task.md" &&
     grep -qx -- '- examples/one/main.tf' "$RUN/handover/task.md" && ! grep -q 'the diff above' "$RUN/handover/task.md"; echo $?)"
run_rr cleanup "$RUN" > /dev/null
mkrepo widget; ghfiles open false APPROVED

# --- 6. The SKILL.md move: SKILL.md, references/workflow.md and references/inputs.md hold the pinned
# sentence multiset; the router's own text is headings, tables and block quotes only.
# Sentences: the text of both files with fenced blocks, headings, table rows and block quotes
# removed (the navigation the move added is only those), link targets dropped (the move changes
# relative paths, never link text), list markers and emphasis stripped, split after ". ",
# trimmed, empty ones dropped, sorted. The pin is SKILL.md's multiset at the commit before the
# move, 224 sentences, with the one deliberate rule change of that commit applied (Step 9: the
# posting login's own reviews are left out of a render-only run too; review-run.md, Workflow
# move). A later edit of a step's text updates the pin on purpose; on a mismatch, set
# REVIEW_RUN_SENTENCES=<file> to write the list and compare it with the previous one.
# Updated for Rule 3's second exception, the test pass, and its Rule 5 paragraph (test-pass.md);
# the plan pass's measured packaging-script sentence moved to plan-pass.md, Limits.
# Updated for the closing issues that now cross in Step 6 (github-io.md, Issue Text), and their origin in Rule 2.
# Updated for Rule 2's origin sentence, shortened to keep SKILL.md under 16384 bytes.
# Updated for the Don't activate line that points a fix and push to terraform-module-pr-fix, with two
# sentences of Rules 2 and 3 shortened to keep SKILL.md under 16384 bytes.
# Updated for the description that routes a fix and push to terraform-module-pr-fix, with two
# sentences of Rules 1 and 3 shortened to keep SKILL.md under 16384 bytes.
# Updated for Rule 3's exception that removes a conversation lock, with Steps 11 and 12 proposing and
# doing the unlock, and Rule 5's list of plan pass limits left to plan-pass.md, Limits, to keep
# SKILL.md under 16384 bytes.
# Updated for Step 11 proposing the unlock only when a post is proposed, and Step 12's retry
# repeating the head, lock and identity checks without a second unlock.
# Updated for the pr-merge line in the description and Don't activate list, with Rule 5's runner
# sentence shortened, leaving its detail to plan-pass.md, to keep SKILL.md under 16384 bytes.
# Updated for Step 10: text over a COMPACT cap renders STANDARD with a line that says so, and only
# text over a STANDARD cap is refused and goes back to the reviewer.
# Updated for the verdict ladder where a known MEDIUM blocker outranks unknowns (the rule 4 sentences
# of SKILL.md and Step 5.5) and skip-coverage covering runner-mode recorded exceptions (Step 5.5).
# Updated for Rule 5's plan pass ending in an environment class with its reason token, with the
# relayed quote's "in quotation marks" shortened to keep SKILL.md under 16384 bytes.
# Updated for Step 5.5: skip-coverage.sh also decides the design skips, examples denied a data
# source read at the head and at the base.
# Updated for Step 12 keeping the post record with review-run.sh record (github-io.md, The Post Record).
# Updated for the binary rule 4 (verdict.md, Binary Resolution): the rule 4 sentences of SKILL.md
# and Step 5.5 say not approved in place of inconclusive.
# Updated for Step 5.5's merge base re-run running in a tree of its own, not a worktree of the clone.
# Updated for Rule 5 saying that nothing confines the default pass and that the skill does not check
# for a harness sandbox, with several of its sentences shortened to keep SKILL.md under 16384 bytes. The
# warning at the top of SKILL.md is a block quote, so no sentence here.
# Updated for Rule 5 naming the environment variables passed in place of the ones removed.
# Updated for Rule 5 saying that validate runs in a sandbox proven first, or not at all.
sentences() {
  cat "$@" | awk '/^```/{f=!f; next} f{next} /^#/{next} /^\|/{next} /^>/{next} {print}' |
    perl -pe 's/\]\([^)]*\)/]/g; s/^\s*-\s+//; s/\*\*//g; s/\. (?=[A-Z`\[*(])/.\n/g' |
    sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | grep -v '^$' | LC_ALL=C sort
}
sentences "$SKILL/SKILL.md" "$SKILL/references/workflow.md" "$SKILL/references/inputs.md" > "$TMP/sentences"
[ -z "${REVIEW_RUN_SENTENCES:-}" ] || cp "$TMP/sentences" "$REVIEW_RUN_SENTENCES"
got="$(git hash-object "$TMP/sentences" | cut -c1-12)"
want=99217a171bf0
check "SKILL.md is at most 16384 bytes, the run guide review-run.md at most 10240" \
  "$([ "$(wc -c < "$SKILL/SKILL.md")" -le 16384 ] && [ "$(wc -c < "$SKILL/references/review-run.md")" -le 10240 ]; echo $?)"
check "the workflow move keeps the sentence multiset ($got)" "$([ "$got" = "$want" ]; echo $?)"

# --- The merge base tree with a module root it holds (review-run-details.md, The Merge Base Tree).
# The base and the head carry modules/a, so the module root runs get the tree's module root.
MA="$TMP/ma"; mkdir -p "$MA/modules/a"
for f in main.tf variables.tf versions.tf; do printf '# a\n' > "$MA/modules/a/$f"; done
mbt_setup() { # the repository, its GitHub tree without root Terraform files, the files list
  mkrepo widget "$MA"; ghfiles open false APPROVED
  jq '.tree |= map(select(.path | IN("main.tf", "variables.tf", "versions.tf") | not))' "$GHD/tree-$HEADC" > "$TMP/mbt.tree" &&
    cat "$TMP/mbt.tree" > "$GHD/tree-$HEADC"
  jq -n '[{filename: "modules/a/main.tf", status: "modified", additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-a\n+b"}]' > "$GHD/files"
}
mbt_setup
t_mbt() { # review-run.sh copy -> 0 when every module root call took the tree
  : > "$STUB_LOG"; mrprep "$1" ""; local s=1
  grep -qx "affected $RUN/clone/modules/a --base $RUN/base/modules/a --json" "$TMP/mr.log" &&
    grep -q "^behaviour classify .*--dir $RUN/clone/modules/a .*--base $RUN/base/modules/a " "$STUB_LOG" &&
    grep -q "^behaviour classify .*--dir $RUN/clone .*--base $RUN/base " "$STUB_LOG" &&
    ! grep -q "^affected $RUN/clone/modules/a --diff $RUN/state/files-module.json " "$TMP/mr.log" && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_mbt "$RR"; check "prepare: classify and affected on a module root the merge base holds get the tree's module root" $?
rmut "classify on the module root not given the tree" 's/--prefix "\$prefix" \$\{bmod\[\@\]\+"\$\{bmod\[\@\]\}"\} /--prefix "\$prefix" /' t_mbt
rmut "classify for the depth not given the tree" 's/        \$\{bt\[\@\]\+"\$\{bt\[\@\]\}"\} \$\{sch/        \${sch/' t_mbt
# A base report that leaves a changed path out, as a gitlink bump gives, falls back to the files list.
t_short() { # review-run.sh copy -> 0 when the uncovered base report was dropped
  export AFFECTED_BASE=short; mrprep "$1" ""; unset AFFECTED_BASE; local s=1
  grep -q "^affected $RUN/clone/modules/a --base " "$TMP/mr.log" && grep -q "^affected $RUN/clone/modules/a --diff " "$TMP/mr.log" &&
    [ -f "$RUN/state/fallback-affected" ] && [ "$(q "$RUN/affected.json" '.changed == []')" = 0 ] && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_short "$RR"; check "prepare: an affected base report that leaves a changed path out falls back to the files list" $?
rmut "the affected base report not held to the files list" 's/jq -e --slurpfile f "\$3" "\$AFF_COVERS" "\$4"/jq -e "type == \\"object\\"" "\$4"/' t_short
# With affected --module-root: a failing or uncovered base run on the repository root of the tree
# falls back to the module root run with the files list.
t_mrfb() { # review-run.sh copy, AFFECTED_BASE value -> 0 when the module root run fell back
  export AFFECTED_BASE="$2"; mrprep "$1" "$TMP/fv.json"; unset AFFECTED_BASE; local s=1
  grep -qx "affected $RUN/clone --module-root modules/a --base $RUN/base --json" "$TMP/mr.log" &&
    grep -q "^affected $RUN/clone --module-root modules/a --diff " "$TMP/mr.log" &&
    [ -f "$RUN/state/fallback-affected-module-root" ] && [ "$(q "$RUN/affected.json" '.module_root == "modules/a"')" = 0 ] && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_mrfb_fail() { t_mrfb "$1" fail; }
t_mrfb_short() { t_mrfb "$1" short; }
t_mrfb_fail "$RR"; check "prepare: a module root base run that fails falls back to the module root run with the files list" $?
t_mrfb_short "$RR"; check "prepare: a module root base report that leaves a changed path out falls back the same way" $?
# A rename whose old path the base report leaves out falls back to the files list.
t_noprev() { # review-run.sh copy -> 0 when the report without the old path was dropped
  jq -n '[{filename: "modules/a/main.tf", previous_filename: "modules/a/old.tf", status: "renamed", additions: 0, deletions: 0}]' > "$GHD/files"
  export AFFECTED_BASE=noprev; mrprep "$1" ""; unset AFFECTED_BASE; local s=1
  grep -q "^affected $RUN/clone/modules/a --base " "$TMP/mr.log" && grep -q "^affected $RUN/clone/modules/a --diff $RUN/state/files-module.json " "$TMP/mr.log" &&
    [ -f "$RUN/state/fallback-affected" ] && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; mbt_setup; return "$s"
}
t_noprev "$RR"; check "prepare: a base report that leaves out the old path of a rename falls back to the files list" $?
rmut "the old path of a rename not held" 's/\.filename, \(\.previous_filename \/\/ empty\)\] - \.changed/.filename] - .changed/' t_noprev
# A module root under a link inside the merge base worktree gets no --base in prepare.
t_swap() { # review-run.sh copy -> 0 when no module root call took the tree
  : > "$STUB_LOG"; export BASE_SWAP=1; mrprep "$1" ""; unset BASE_SWAP; local s=1
  ! grep -q -- "--base $RUN/base/modules/a" "$TMP/mr.log" "$STUB_LOG" && grep -q "^affected $RUN/clone/modules/a --diff $RUN/state/files-module.json " "$TMP/mr.log" &&
    grep -q "^affected $RUN/clone --base $RUN/base " "$TMP/mr.log" && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_swap "$RR"; check "prepare: a module root under a link in the merge base worktree takes the files list" $?
rmut "prepare not checking the module root of the tree" 's/\[ "\$new_module" = true \] \|\| ! base_root_ok "\$prefix" \|\| bmod=/[ "\$new_module" = true ] || bmod=/' t_swap
# --repository-root (behaviour-pass.md, Example Floors): classify gets it only when both trees are the
# whole repository, so with no module root prefix and a merge base tree that holds the module root.
rroot_log() { [ "$(grep -c '^behaviour classify ' "$STUB_LOG")" -ge 1 ] && [ "$(grep -c -- '--repository-root' "$STUB_LOG")" = "$1" ]; }
t_rroot() { # review-run.sh copy -> 0 when the root module's classify got the flag beside its base tree
  mkrepo widget; ghfiles open false APPROVED; : > "$STUB_LOG"; mrprep "$1" ""; local s=1
  rroot_log 1 && grep -q "^behaviour classify .*--dir $RUN/clone .*--base $RUN/base --repository-root " "$STUB_LOG" && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_rroot_pfx() { # neither the module root run nor the depth's run on the repository root gets it
  mbt_setup; : > "$STUB_LOG"; mrprep "$1" ""; local s=1
  rroot_log 0 && grep -q "^behaviour classify .*--base $RUN/base/modules/a " "$STUB_LOG" && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_rroot_new() { # a new module has no base tree for classify
  mkempty widget; ghfiles open false APPROVED; : > "$STUB_LOG"; mrprep "$1" ""; local s=1
  rroot_log 0 && s=0
  run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"
}
t_rroot "$RR"; check "prepare: classify on a repository's root module gets --repository-root beside the merge base tree" $?
t_rroot_pfx "$RR"; check "prepare: no classify run gets --repository-root under a module root prefix" $?
t_rroot_new "$RR"; check "prepare: a new module's classify gets no --repository-root" $?
rmut_checked "classify not told it has both whole trees" 's/ \$\{rroot\[\@\]\+"\$\{rroot\[\@\]\}"\}//' t_rroot
rmut_checked "classify told it has whole trees under a module root prefix" 's/rroot=\(\); \[ -n "\$prefix" \] \|\| /rroot=(); /' t_rroot_pfx
rmut_checked "classify told it has whole trees with no base tree" 's/rroot=\(\); (\[ -n "\$prefix" \] \|\| )\[ "\$\{#bmod\[\@\]\}" = 0 \] \|\| /rroot=(); $1/' t_rroot_new
# The skip rules of AFF_COVERS, on the filter taken from the script.
AC_SRC() { awk '/^AFF_COVERS=/ { on = 1 } on { print } on && /'"'"'$/ { exit }' "${1:-$RR}"; }
acv() { # script, files list JSON, changed JSON -> 0 when the report counts
  printf '%s\n' "$2" > "$TMP/ac-files.json"; jq -n --argjson c "$3" '{schema_version: 1, changed: $c}' > "$TMP/ac-rep.json"
  bash -c "$(AC_SRC "$1")"'; jq -e --slurpfile f "$0" "$AFF_COVERS" "$1"' "$TMP/ac-files.json" "$TMP/ac-rep.json" > /dev/null 2>&1
}
t_ac_tfdir() { ! acv "$1" '[{"filename": "a.tf", "status": "modified"}, {"filename": ".terraform/modules/m/main.tf", "status": "modified"}]' '["a.tf"]' &&
  acv "$1" '[{"filename": "a.tf", "status": "modified"}, {"filename": ".terraform/modules/m/main.tf", "status": "modified"}]' '[".terraform/modules/m/main.tf", "a.tf"]'; }
t_ac_unch() { acv "$1" '[{"filename": "a.tf", "status": "modified"}, {"filename": "b.tf", "status": "unchanged"}]' '["a.tf"]'; }
t_ac_dot() { ! acv "$1" '[{"filename": "a.tf", "status": "modified"}, {"filename": ".gitignore", "status": "modified"}]' '["a.tf"]' &&
  ! acv "$1" '[{"filename": "a.tf", "status": "modified"}, {"filename": ".terraform.lock.hcl", "status": "modified"}]' '["a.tf"]'; }
t_ac_rename() { ! acv "$1" '[{"filename": "new.tf", "previous_filename": "old.tf", "status": "renamed"}]' '["new.tf"]' &&
  acv "$1" '[{"filename": "new.tf", "previous_filename": "old.tf", "status": "renamed"}]' '["new.tf", "old.tf"]'; }
t_ac_tfdir "$RR"; check "affected covers: a committed .terraform file left out drops the base report" $?
t_ac_unch "$RR"; check "affected covers: an unchanged entry left out keeps the base report" $?
t_ac_dot "$RR"; check "affected covers: a left out .gitignore or .terraform.lock.hcl drops the base report" $?
t_ac_rename "$RR"; check "affected covers: a rename needs both paths" $?
rmut "the covers skip of .git and .terraform paths restored" 's/\.filename, \(\.previous_filename \/\/ empty\)\] - \.changed/.filename, (.previous_filename \/\/ empty) | select(test("(^|\/)\\\\.(git|terraform)(\/|\$)") | not)] - .changed/' t_ac_tfdir
rmut "the covers skip of unchanged entries dropped" 's/\$f\[0\]\[\] \| select\(\.status != "unchanged"\) \| \.filename/\$f[0][] | .filename/' t_ac_unch
rmut "the covers rename paths dropped in the filter" 's/\.filename, \(\.previous_filename \/\/ empty\)\] - \.changed/.filename] - .changed/' t_ac_rename
rmut "the module root fallback after the base run dropped" 's/      if \[ "\$mrok" = false \]; then/      if false; then/' t_mrfb_fail
rmut "the module root base report not held to the files list" 's/"\$AFF_COVERS"'"'"' and \.module_root == \$p'"'"'/'"'"'type == "object" and .module_root == \$p'"'"'/' t_mrfb_short
# examples_all counts the selected examples whose affected reason is all: with no affected
# report that verify-pass.sh select accepts, every example of the root module fixture.
t_all() { mkrepo widget; ghfiles open false APPROVED; mrprep "$1" ""; local s=1
  [ "$(q "$RUN/facts-stats.json" '.fallbacks.examples_all > 0')" = 0 ] && s=0; run_rr cleanup "$RUN" > /dev/null 2>&1; return "$s"; }
t_all "$RR"; check "facts-stats: examples_all counts the examples selected with affected all" $?
rmut "examples_all read from the reason" 's/select\(\.affected == "all"\)/select(.reason == "all")/' t_all

# The Base tree: line and the module root guard, as functions taken from review-run.sh.
BT_SRC() { awk '/^(git_in|base_root_ok|base_tree_line)\(\) \{/ { on = 1 } on { print } on && /^}$/ { on = 0 }' "${1:-$RR}"; }
BTW="$TMP/btl"
bt_base() { # a run directory whose base is a checkout of one commit holding modules/a; sets BTC
  rm -rf "$BTW"; mkdir -p "$BTW/run"; git init -q "$BTW/run/base" && mkdir -p "$BTW/run/base/modules/a" &&
    printf '# a\n' > "$BTW/run/base/modules/a/main.tf" &&
    git -C "$BTW/run/base" add -A && git -C "$BTW/run/base" -c user.name=t -c user.email=t@t commit -q -m b
  BTC="$(git -C "$BTW/run/base" rev-parse HEAD)"
}
btl() { # script, new module, merge base, prefix -> the line printed
  ( export RUN="$BTW/run" PREFIX="$4"; bash -c "$(BT_SRC "$1"); base_tree_line '$2' '$3'" ) 2> /dev/null
}
t_bt_ok() { bt_base; [ "$(btl "$1" false "$BTC" modules/a)" = "Base tree: $BTW/run/base/modules/a" ] && [ "$(btl "$1" false "$BTC" "")" = "Base tree: $BTW/run/base" ]; }
t_bt_nm() { bt_base; [ -z "$(btl "$1" true "$BTC" modules/a)" ]; }
t_bt_head() { bt_base; [ -z "$(btl "$1" false 0123456789abcdef0123456789abcdef01234567 modules/a)" ]; }
t_bt_link() { bt_base; mv "$BTW/run/base" "$BTW/real" && ln -s "$BTW/real" "$BTW/run/base"; [ -z "$(btl "$1" false "$BTC" modules/a)" ]; }
t_bt_missing() { bt_base; [ -z "$(btl "$1" false "$BTC" modules/b)" ]; }
t_bt_rootlink() { bt_base; mv "$BTW/run/base/modules/a" "$BTW/elsewhere" && ln -s "$BTW/elsewhere" "$BTW/run/base/modules/a"
  [ -z "$(btl "$1" false "$BTC" modules/a)" ]; }
t_bt_ok "$RR"; check "base tree line: a checkout of the merge base names its module root" $?
t_bt_nm "$RR"; check "base tree line: none for a new module" $?
t_bt_head "$RR"; check "base tree line: none when the checkout is not the merge base" $?
t_bt_link "$RR"; check "base tree line: none when the base directory is a link" $?
t_bt_missing "$RR"; check "base tree line: none when the merge base has no module root" $?
t_bt_rootlink "$RR"; check "base tree line: none when the module root is a link" $?
rmut "the base tree line with no merge base check" 's/ \|\| \[ "\$\(git_in "\$RUN\/base" rev-parse HEAD 2> \/dev\/null\)" != "\$2" \]//' t_bt_head
rmut "the base tree line through a linked base" 's/ \|\| \[ -L "\$RUN\/base" \] \|\|\n    ! base_root_ok/ ||\n    ! base_root_ok/' t_bt_link
rmut "the base tree line with no module root check" 's/\n    ! base_root_ok "\$PREFIX" \|\| \[/\n    [/' t_bt_missing
t_bt_uplink() { bt_base; mv "$BTW/run/base/modules" "$BTW/up" && ln -s "$BTW/up" "$BTW/run/base/modules"; [ -z "$(btl "$1" false "$BTC" modules/a)" ]; }
t_bt_nogit() { bt_base; mv "$BTW/run/base/.git" "$BTW/gitdir" && printf 'gitdir: %s\n' "$BTW/gitdir" > "$BTW/run/base/.git"
  [ "$(git -C "$BTW/run/base" rev-parse HEAD)" = "$BTC" ] && [ -z "$(btl "$1" false "$BTC" modules/a)" ]; }
t_bt_uplink "$RR"; check "base tree line: none when a directory above the module root is a link" $?
t_bt_nogit "$RR"; check "base tree line: none when the base has no .git directory, though it reads as the merge base" $?
rmut "the module root guard testing only its own path" 's/  \[ -d "\$d" \] && r="\$\(cd "\$d" 2> \/dev\/null && pwd -P\)" && \[ "\$r" = [^\n]*\n/  [ -d "\$d" ] \&\& [ ! -L "\$d" ]\n/' t_bt_uplink
rmut "the base tree line for a new module" 's/  \[ "\$1" = true \] \|\| \[ -z "\$2" \]/  [ -z "\$2" ]/' t_bt_nm
rmut "the base tree line with no .git directory check" 's/ \[ ! -d "\$RUN\/base\/\.git" \] \|\| \[ -L "\$RUN\/base" \] \|\|\n    ! base_root_ok "\$PREFIX"/ [ -L "\$RUN\/base" ] ||\n    ! base_root_ok "\$PREFIX"/' t_bt_nogit
rmut "the module root guard following a link" 's/ && r="\$\(cd "\$d" 2> \/dev\/null && pwd -P\)" && \[ "\$r" = [^\n]*\n/\n/' t_bt_rootlink

# The module-relative files list prepare hands affected, its jq program taken from review-run.sh and
# run with the skill's module-files.jq: a rename out of the module root is a removed file at its old
# path, one into it an added file, a rename inside it stays a rename and a path outside it is left out.
FM_SRC() { awk '/^    jq -L "\$HERE" --arg p "\$\{prefix:\+\$prefix\/\}" .$/ { on = 1; next }
  on && /"\$RUN\/host\/files.json" > "\$RUN\/state\/files-module.json"$/ { sub(/\x27 "\$RUN.*$/, ""); print; exit } on { print }' "${1:-$RR}"; }
t_fm() { # review-run.sh copy -> 0 when the cross-root renames read right
  jq -n '[{filename: "modules/a/main.tf", status: "modified", patch: "p"},
    {filename: "other/vars.tf", previous_filename: "modules/a/vars.tf", status: "renamed", patch: "q"},
    {filename: "modules/a/in.tf", previous_filename: "other/in.tf", status: "renamed", patch: "r"},
    {filename: "modules/a/new.tf", previous_filename: "modules/a/old.tf", status: "renamed"},
    {filename: "other/x.tf", status: "modified"}]' > "$TMP/fm.json"
  local prog; prog="$(FM_SRC "$1")" && [ -n "$prog" ] &&
    jq -e -L "$SK" --arg p "modules/a/" "$prog"' == [{filename: "main.tf", status: "modified", patch: "p"}, {filename: "vars.tf", status: "removed"},
      {filename: "in.tf", status: "added"}, {filename: "new.tf", previous_filename: "old.tf", status: "renamed"}]' "$TMP/fm.json" > /dev/null &&
    jq -e -L "$SK" --arg p "" "$prog"' | length == 5' "$TMP/fm.json" > /dev/null
}
t_fm "$RR"; check "prepare: the module files list keeps a rename out of the module root as a removed file and one into it as an added file" $?
rmut "the module files list built without module-files.jq" 's/include "module-files"; module_files\(\$p\)\x27 "\$RUN\/host\/files.json"/[.[] | select(.filename | startswith(\$p)) | .filename |= ltrimstr(\$p) | if .previous_filename then .previous_filename |= ltrimstr(\$p) else . end]\x27 "\$RUN\/host\/files.json"/' t_fm

echo
[ "$fails" -eq 0 ] && echo "all checks passed" || echo "$fails check(s) failed"
[ "$fails" -eq 0 ]
