#!/bin/bash
# Self-check for host-pass.sh accept (terraform-module-pr-review, references/host-pass.md,
# Incremental Review): the review it writes is the render's, byte for byte, for a set of input
# shapes; the four things it checks itself, each with a case that passes and one that is refused;
# after an incremental prior, the carried findings it adds and the scope; and that a refusal leaves
# nothing behind. prior's carried selection and record's schema are checked with the real rule-facts.md.
# A negative self-check mutates temp copies of the scripts and confirms each weakened copy is caught.
# No network. Needs bash, jq and perl.
# Run: tests/incremental-accept-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
SK="$SRC/.agents/skills"
REF="$SK/terraform-module-pr-review/references"
RF="$SK/terraform-module-reviewer/references/rule-facts.md"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/incremental-accept-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
[ -n "${KEEP:-}" ] || trap 'rm -rf "$TMP"' EXIT
HPA="$REF/host-pass.sh" # the script under test; the self-check swaps in mutated copies
HEAD=0123456789abcdef0123456789abcdef01234567
BASE=89abcdef0123456789abcdef0123456789abcdef
MB=76543210fedcba9876543210fedcba9876543210
DIG="$(printf '%064d' 0)"
fails=0 n=0

check() { # name, status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# --- The inputs of a render with nothing open, each a file an update can change.

host() { # name [, jq update]
  jq -n --arg h "$HEAD" --arg b "$BASE" --arg m "$MB" '{format: 1, repo: "example/terraform-aws-thing", number: 7,
    head_sha: $h, base_sha: $b, merge_base: $m, prefix: "",
    state: {state: "open", merged: false, draft: false, base_is_default: true, self_authored: false, locked: false, lock_reason: null},
    signals: {threads: "pass", review_decision: "none", mergeability: "pass"}, own_review: null, could_not_run: [], unresolved_threads: [],
    conversation: {path: "graphql", omitted: null, considered: 0, bot_considered: 0, counts: {}, notes: []},
    related: {status: "not-applicable", open_unlinked: [], sidebar_not_read: false}} | '"${2-.}" > "$TMP/host-$1.json"
  echo "$TMP/host-$1.json"
}
runf() { # name [, jq update]
  jq -n --arg h "$HEAD" --arg b "$BASE" --arg m "$MB" --arg d "$DIG" '{format: 1, triage: false, plan_ran: true, verify_gaps: [],
    coverage: {class: "complete", inert: false, unplanned: []},
    behaviour: {status: "ran", reason: null, triggers: [], claims: [], capped: 0}, counts: null} | '"${2-.}" > "$TMP/run-$1.json"
  echo "$TMP/run-$1.json"
}
CHK="$TMP/checks"; mkdir "$CHK"
jq -n --arg h "$HEAD" '{format: 1, head_sha: $h, signal: "pass", reads: "ok", own_check: null, own_check_dropped: 0, own_jobs_dropped: 0,
  own_jobs_unreadable: false, jobless: [], check_runs: [], statuses: {state: "success", total_count: 0}}' > "$CHK/checks.json"
printf 'The change looks right.\n' > "$TMP/assess.txt"
fd() { # rule, severity, file, line, summary [, jq update] -> one finding as the model gives it, with no id
  jq -nc --arg r "$1" --arg s "$2" --arg f "$3" --argjson l "$4" --arg t "$5" --arg d "$DIG" \
    '{file: $f, line: $l, rule_id: $r, severity: $s, summary: $t, suggested_fix: "Fix it.", source: "llm"} | '"${6-.}"
}
list() { # name, findings... -> the merged list, numbered
  printf '%s\n' "${@:2}" | jq -s 'map(select(. != null)) | to_entries | map(.value + {id: "F-00\(.key + 1)"})' > "$TMP/f-$1.json"
  echo "$TMP/f-$1.json"
}
prior() { # name, meta update, carried JSON list, scope JSON list -> a prior directory
  local d="$TMP/prior-$1"; rm -rf "$d"; mkdir "$d"
  jq -n --arg h "$HEAD" --arg b "$BASE" --arg m "$MB" '{format: 1, mode: "incremental", reason: "ok", head: $h, previous_head: $b, previous_merge_base: $m, depth: 1,
    last_full: "2026-11-14T00:00:00Z", scope: ["main.tf"], metrics: {changed_since: 1, changed_total: 1, commits: 1, pages: 1}} | '"$2" > "$d/meta.json"
  printf '%s\n' "$3" > "$d/carried.json"; cp "$d/carried.json" "$d/carried-task.json"; printf '%s\n' "$4" > "$d/scope-task.json"
  echo "$d"
}
NOF="$(list none null)" H="$(host plain)" RUN="$(runf plain)"
FULL="$(prior full '.mode = "full" | .reason = "no-record" | .previous_head = null | .previous_merge_base = null | .depth = 0 | .scope = []' '[]' '[]')"

acc() { # findings [, host, run, prior, further options] -> A the output, ST the status, O the output directory
  n=$((n + 1)); O="$TMP/out-$n"; mkdir -p "$TMP/t"
  local f="$1" h="${2:-$H}" r="${3:-$RUN}" p="${4:-$FULL}"; shift 4 2> /dev/null || shift $#
  A="$(TMPDIR="$TMP/t" bash "$HPA" accept --prior "$p" --findings "$f" --host "$h" --checks "$CHK" --run "$r" --assessment "$TMP/assess.txt" \
    --repo example/terraform-aws-thing --pr 7 --head "$HEAD" --base "$BASE" --out "$O" "$@" 2>&1)"; ST=$?
}
last() { printf '%s\n' "$A" | tail -n 1; }
bare() { [ ! -e "$O" ] && [ ! -e "$O.tmp" ] && [ -z "$(ls -A "$TMP/t")" ]; } # a refusal leaves nothing
no() { [ "$ST" = 1 ] && [ "$A" = "findings rejected: $1" ] && bare; }
yes() { [ "$ST" = 0 ] && [ "$(last)" = "findings accepted: $1" ] && [ ! -e "$O.tmp" ] && [ -z "$(ls -A "$TMP/t")" ]; }

# --- What accept writes is the render's own output, for shapes a second reading of the review got wrong.

same() { # verdict, findings [, host, run] -> accept takes it and its three files are the render's
  acc "$2" "${3-}" "${4-}"; yes full || return 1
  local d="$TMP/direct-$n"; mkdir -p "$d/run" "$d/out"
  bash "$REF/render-comment.sh" --head "$HEAD" --findings "$2" --host "${3:-$H}" --checks "$CHK" --run "${4:-$RUN}" --assessment "$TMP/assess.txt" \
    --run-dir "$d/run" --out "$d/out" > /dev/null 2>&1 || return 1
  [ "$(LC_ALL=C ls "$O" | tr '\n' ' ')" = "comment.md findings.json result.json " ] && [ "$(jq -r .verdict "$O/result.json")" = "$1" ] &&
    cmp -s "$O/comment.md" "$d/out/comment.md" && cmp -s "$O/findings.json" "$d/out/findings.json" && cmp -s "$O/result.json" "$d/out/result.json"
}
TRG='.behaviour.triggers = [{id: "T-001", file: "main.tf", line: 3, category: "wrapper-change", state: "unverifiable", complete: true, outstanding: ["T-001|L1|a|known"], evidence_digest: $d}]'
EXPL="$(fd compat.expression-behaviour-changed LOW main.tf 3 "The value changes." '. + {explains: ["T-001|L1|a|known"], evidence_digest: $d}')"
THREAD="$(host thread '.unresolved_threads = [{path: "main.tf", line: 2}]')"
t_plain() { same approve "$NOF"; }
t_low() { same "approve with nits" "$(list low "$(fd structure.grouping LOW a.tf 1 "S.")")"; }
t_merge() { same block "$NOF" "$(host conflict '.signals.mergeability = "fail"')"; }
t_rule5() { same "changes suggested" "$(list expl "$EXPL")" "$THREAD" "$(runf expl "$TRG")"; }
t_expl() { same "approve with nits" "$(list expl "$EXPL")" "" "$(runf expl "$TRG")"; }
t_noexpl() { same "not approved" "$(list noexpl "$(fd compat.expression-behaviour-changed LOW main.tf 3 "The value changes.")")" "" "$(runf expl "$TRG")"; }
t_claim() { # over a refuted state, the only place a claim finding may stand
  same block "$(list claim "$(fd claim.refuted HIGH main.tf 3 "The description is wrong.")")" "" "$(runf claim \
    '.behaviour.triggers = [{id: "T-001", file: "main.tf", line: 3, category: "wrapper-change", state: "refuted"}]')"
}
t_witness() { # covered skips beside floors of another head and a behaviour step that classified nothing
  same "not approved" "$NOF" "" "$(runf wit '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/b", reason: "environment (access-denied)"}],
    covered_skips: [{dir: "examples/b", gate: "design", reason: "access-denied", witnesses: [{attribute: "x", example: "examples/a", address: "aws_x.this"}]}], skip_head_sha: $h, skip_base_sha: $m}
    | .plan_mode = "laptop" | .examples = {count: 2, skipped: 0, validated: 2} | .floors = {head_sha: $b, base_sha: $h, dirs: []}')"
}
t_prefix() { same "approve with nits" "$(list pfx "$(fd structure.grouping LOW a.tf 1 "S.")")" "$(host pfx '.prefix = "modules/x"')" && [ "$(jq -r '.[0].file' "$O/findings.json")" = modules/x/a.tf ]; }
t_ag_pair() {
  local h f r floor path
  h="$(host pair '.prefix = "modules/x"')"
  floor="$(fd compat.provider-floor-raised LOW versions.tf 7 "The provider floor was raised.")"
  f="$(list pair "$floor")"
  r="$(runf pair '.floors = {head_sha: $h, base_sha: $m, dirs: [{dir: "modules/x", provider: "hashicorp/aws", old_floor: "6.42.0", floor: "6.44.0", read: true}]}
    | .behaviour.triggers = [{id: "T-001", file: "versions.tf", line: 7, category: "provider-version-floor-change", state: "unverifiable", constraint: "hashicorp/aws", floor_move: "raised"},
      {id: "T-002", file: "variables.tf", line: 3, category: "unclassified-change", state: "unverifiable", identical: ["examples/complete"]}]')"
  same "approve with nits" "$f" "$h" "$r" || return 1
  for path in modules/x/main.tf ././main.tf .//main.tf; do
    same "not approved" "$(list amb "$floor" "$(fd compat.default-changed LOW "$path" 3 "The default changed.")")" "$h" "$r" || return 1
  done
  jq '.floors.dirs[0].read = false' "$r" > "$TMP/unread.json"
  same "not approved" "$f" "$h" "$TMP/unread.json"
}
t_ag_pair; check "render: equal plans with read or unread floors and ambiguous compatibility paths under a prefix" $?
t_plain; check "render: nothing open is approve, the files byte for byte the render's" $?
t_low; check "render: a LOW finding is approve with nits" $?
t_merge; check "render: a failing mergeability signal of the host record is block" $?
t_rule5; check "render: an unresolved thread beside a fully explained trigger is changes suggested" $?
t_expl; check "render: a trigger whose differences a finding explains is taken" $?
t_noexpl; check "render: the same finding with no explains leaves the trigger an unknown" $?
t_claim; check "render: a claim.* finding over a refuted state is block" $?
t_witness; check "render: covered skips beside stale floors and an empty behaviour object are not approved" $?
t_prefix; check "render: the module root prefix of the host record is put back" $?

# --- The render refuses an input: its reason is given and nothing is left.

t_badrun() { acc "$NOF" "" "$(runf mark "$TRG | .behaviour.triggers[0].floor = true")"; no "the render refused the input: render-comment.sh: the run file does not fit its grammar"; }
t_leak() { acc "$(list leak "$(fd structure.grouping LOW a.tf 1 "See /Users/x.")")"; [ "$ST" = 1 ] && [[ "$A" == "findings rejected: the render refused the input: "*"leak scan"* ]] && bare; }
t_badrun; check "refused: a run file with a mark the render computes itself" $?
t_leak; check "refused: a leak scan match" $?

# --- accept's own checks.

OTHER="the host record is of another repository, pull request or base"
t_repo() { acc "$NOF" "" "" "" --repo example/other; no "$OTHER"; }
t_pr() { acc "$NOF" "" "" "" --pr 8; no "$OTHER"; }
t_base() { acc "$NOF" "" "" "" --base "$MB"; no "$OTHER"; }
t_head() { acc "$NOF" "" "" "" --head "$BASE"; no "the host record is not valid for this head"; }
t_hostkey() { acc "$NOF" "$(host key '.extra = 1')"; no "the host record is not valid for this head"; }
NOTFILE="the host record, the findings, the run file, the checks file or the assessment is not a regular file within the size cap"
t_link() { ln -sf "$H" "$TMP/host-link.json"; acc "$NOF" "$TMP/host-link.json"; no "$NOTFILE"; }
pipe() { # accept refuses the named pipe $P handed as one input, and does not wait on it: a reader is let go after some seconds
  local pid; ( while sleep 3; do : > "$P"; done ) 2> /dev/null & pid=$!
  acc "$@"; kill "$pid" 2> /dev/null && wait "$pid" 2> /dev/null; no "$NOTFILE"
}
t_pipe() { # each input; the prior's files are read by check_prior, which has its own reason
  local s=0 c="$CHK"; P="$TMP/pipe"; rm -f "$P"; mkfifo "$P" || return 1
  pipe "$P" && pipe "$NOF" "$P" && pipe "$NOF" "" "$P" && pipe "$NOF" "" "" "" --assessment "$P" || s=1
  mkdir -p "$TMP/checks-pipe"; rm -f "$TMP/checks-pipe/checks.json"; mkfifo "$TMP/checks-pipe/checks.json"
  P="$TMP/checks-pipe/checks.json"; pipe "$NOF" "" "" "" --checks "$TMP/checks-pipe" || s=1
  return "$s"
}
t_big() { # over the cap, valid JSON before it; the run file's cap is 64 KiB, as the render's
  { cat "$NOF"; head -c 1048576 /dev/zero | tr '\0' ' '; } > "$TMP/big.json"; acc "$TMP/big.json"; no "$NOTFILE" || return 1
  { cat "$RUN"; head -c 65536 /dev/zero | tr '\0' ' '; } > "$TMP/big-run.json"; acc "$NOF" "" "$TMP/big-run.json"; no "$NOTFILE"
}
t_prior() { local p="$TMP/prior-extra"; rm -rf "$p"; cp -R "$FULL" "$p"; echo x > "$p/extra"; acc "$NOF" "" "" "$p"; no "the prior directory did not pass its check"; }
t_repo; check "binding: a host record of another repository is refused" $?
t_pr; check "binding: one of another pull request is refused" $?
t_base; check "binding: one of another base is refused" $?
t_head; check "binding: one of another head is refused" $?
t_hostkey; check "binding: one outside its grammar is refused" $?
t_link; check "binding: a linked host record is refused" $?
t_pipe; check "input: a named pipe is refused before it is read, each of the five files" $?
t_big; check "input: a file over the size cap is refused" $?
t_prior; check "prior: one that fails its check is refused" $?
t_twice() { # each JSON input written twice; a prior's meta file read as two modes would drop the carried findings
  local f d m="the host record, the findings, the run file or the checks file is not one JSON value"
  local med; med="$(six "$CARRIED" | jq -c '.severity = "MEDIUM"')"
  acc "$NOF" "" "" "$(prior tw . "[$med]" '["main.tf"]')"; yes incremental && [ "$(jq -r .verdict "$O/result.json")" = block ] || return 1
  for f in meta carried carried-task scope-task; do
    d="$(prior tw . "[$med]" '["main.tf"]')"; cp "$d/$f.json" "$TMP/one.json"; cat "$TMP/one.json" "$TMP/one.json" > "$d/$f.json"
    acc "$NOF" "" "" "$d"; no "the prior directory did not pass its check" || return 1
  done
  cat "$H" "$H" > "$TMP/h2.json"; acc "$NOF" "$TMP/h2.json"; no "$m" || return 1
  cat "$RUN" "$RUN" > "$TMP/r2.json"; acc "$NOF" "" "$TMP/r2.json"; no "$m" || return 1
  cat "$NOF" "$NOF" > "$TMP/f2.json"; acc "$TMP/f2.json"; no "$m" || return 1
  mkdir -p "$TMP/chk2"; cat "$CHK/checks.json" "$CHK/checks.json" > "$TMP/chk2/checks.json"; acc "$NOF" "" "" "" --checks "$TMP/chk2"; no "$m"
}
t_usage() { # every option is required, and each value has its form
  local k a args=(--prior "$FULL" --findings "$NOF" --host "$H" --checks "$CHK" --run "$RUN" --assessment "$TMP/assess.txt"
    --repo example/terraform-aws-thing --pr 7 --head "$HEAD" --base "$BASE" --out "$TMP/use")
  for ((k = 0; k < ${#args[@]}; k += 2)); do
    a=("${args[@]:0:k}" "${args[@]:k+2}"); bash "$HPA" accept "${a[@]}" > /dev/null 2>&1; [ $? = 2 ] || return 1
    a=("${args[@]}"); a[k + 1]=""; bash "$HPA" accept "${a[@]}" > /dev/null 2>&1; [ $? = 2 ] || return 1
  done
  for k in "--repo x" "--pr 0" "--head abc" "--base abc" "--out use" "--out $TMP" "--result x"; do
    # shellcheck disable=SC2086
    bash "$HPA" accept "${args[@]}" $k > /dev/null 2>&1; [ $? = 2 ] || return 1
  done
  [ ! -e "$TMP/use" ]
}
t_usage; check "usage: a missing, empty or malformed option, an unknown one and an output directory that exists end with 2" $?

# --- An incremental prior: one carried finding of a file rule outside the scope, main.tf. The Carry
# values used: structure.missing-description is file, structure.grouping never, and
# structure.third-party-promotion is no row of the table.

carry_of() { grep -E "^\| \`$1\` \|" "$RF" | cut -d'|' -f6 | tr -d ' '; }
check "fixture: the Carry values of the rules used" \
  "$([ "$(carry_of structure.missing-description)" = file ] && [ "$(carry_of structure.grouping)" = never ] &&
     [ -z "$(carry_of structure.third-party-promotion)" ]; echo $?)"
six() { jq -c 'del(.source, .id)' <<< "$1"; } # a finding as a record keeps it
CARRIED="$(fd structure.missing-description LOW outside.tf 1 "S.")"
INSCOPE="$(fd structure.missing-description LOW main.tf 2 "T.")"
NEVER="$(fd structure.grouping LOW other.tf 3 "U.")"
OUTSCOPE="$(fd structure.missing-description LOW other.tf 4 "V.")"
NOROW="$(fd structure.third-party-promotion LOW other.tf 5 "W.")"
INC="$(prior inc . "[$(six "$CARRIED")]" '["main.tf"]')"
OUT_OF="a finding outside the scope of an incremental review" UNFIT="the prior does not fit the host record"
inc() { acc "$(list "inc$n" "$@")" "" "" "$INC"; }
rows() { jq -c '[.[] | "\(.id) \(.file)"] | sort' "$O/findings.json"; } # the ids and files of the review
t_add() {
  inc "$INSCOPE"; yes incremental && [ "$(rows)" = '["F-001 main.tf","F-002 outside.tf"]' ] &&
    [ "$(jq -r .verdict "$O/result.json")" = "approve with nits" ] && grep -F 'outside.tf' "$O/comment.md" > /dev/null
}
t_alone() { acc "$NOF" "" "" "$INC"; yes incremental && [ "$(rows)" = '["F-001 outside.tf"]' ] && [ "$(jq -cS '.[0] | del(.id)' "$O/findings.json")" = "$(six "$CARRIED" | jq -cS .)" ]; }
t_ids() { # the next free id goes on after the highest, with its zeros
  jq -c '[. + {id: "F-009"}]' <<< "$INSCOPE" > "$TMP/f-ids.json"
  acc "$TMP/f-ids.json" "" "" "$INC"; yes incremental && [ "$(rows)" = '["F-009 main.tf","F-010 outside.tf"]' ]
}
t_copy() { inc "$CARRIED" "$INSCOPE" "$CARRIED"; yes incremental && [ "$(rows)" = '["F-002 main.tf","F-003 outside.tf"]' ]; }
t_changed() { inc "$(jq -c '.summary = "Another summary."' <<< "$CARRIED")" "$INSCOPE"; no "$OUT_OF"; }
t_scope() { inc "$INSCOPE" "$OUTSCOPE"; no "$OUT_OF"; }
t_never() { inc "$NEVER"; yes incremental; }
t_norow() { inc "$NOROW"; yes incremental; }
t_kind() { # a carried set holds only file rules
  local x; for x in "$NEVER" "$NOROW"; do acc "$NOF" "" "" "$(prior kind . "[$(six "$x")]" '["main.tf"]')"; no "a carried finding is not of a file rule" || return 1; done
}
t_modroot() {
  acc "$NOF" "" "" "$(prior mr1 '.scope = ["."]' "[$(six "$CARRIED")]" '["."]')"; no "$UNFIT" || return 1
  acc "$NOF" "" "" "$(prior mr2 . "[$(six "$CARRIED" | jq -c '.file = "."')]" '["main.tf"]')"; no "$UNFIT" || return 1
  acc "$NOF" "$(host mr '.prefix = "modules/x"')" "" "$(prior mr3 '.scope = ["modules/x"]' "[$(six "$CARRIED" | jq -c '.file = "modules/x/outside.tf"')]" '["."]')"; no "$UNFIT"
}
t_mb() { acc "$NOF" "" "" "$(prior mb '.previous_merge_base = $b' "[$(six "$CARRIED")]" '["main.tf"]')"; no "$UNFIT"; }
t_pfx() { # the prior is repository-relative, the findings module-relative
  local h p; h="$(host pfx '.prefix = "modules/x"')"
  p="$(prior pfx '.scope = ["modules/x/main.tf"]' "[$(six "$CARRIED" | jq -c '.file = "modules/x/outside.tf"')]" '["main.tf"]')"
  acc "$(list pfx1 "$CARRIED" "$INSCOPE")" "$h" "" "$p"
  yes incremental && [ "$(rows)" = '["F-002 modules/x/main.tf","F-003 modules/x/outside.tf"]' ]
}
t_pfxout() { acc "$NOF" "$(host pfx '.prefix = "modules/x"')" "" "$(prior pfx2 '.scope = ["modules/x/main.tf"]' "[$(six "$CARRIED")]" '["main.tf"]')"; no "$UNFIT"; }
t_schema() { inc "$(jq -c '.extra = 1' <<< "$INSCOPE")"; no "the findings do not fit the merged findings schema"; }
t_fullscope() { acc "$(list fs "$OUTSCOPE")"; yes full && [ "$(rows)" = '["F-001 other.tf"]' ]; }
t_twice; check "one value: a JSON input that holds two values is refused, each of the eight files" $?
t_add; check "carried: accept adds the carried finding the reviewer left out, and the body and the verdict hold it" $?
t_alone; check "carried: alone it is the review, every field but the id unchanged" $?
t_ids; check "carried: its id goes on after the highest one" $?
t_copy; check "carried: exact copies the reviewer returned are dropped, so it is there once" $?
t_changed; check "carried: a changed copy is a finding outside the scope" $?
t_scope; check "scope: a file rule on a file outside the scope is refused" $?
t_never; check "scope: a never rule outside the scope is taken" $?
t_norow; check "scope: a rule the table does not name is never, and taken" $?
t_kind; check "carried: a prior that carries a never rule or a rule with no row is refused" $?
t_mb; check "carried: a prior of another merge base is refused" $?
t_pfx; check "carried: under a module root prefix the paths meet" $?
t_modroot; check "carried: the module root itself as a carried file or in the scope is refused, with a prefix and without" $?
t_pfxout; check "carried: a carried file outside the module root is refused" $?
t_schema; check "carried: findings outside the merged schema are refused" $?
t_fullscope; check "scope: a full prior sets none and adds nothing" $?

# --- prior's carried selection, with the map carry_map reads from the real rule-facts.md: a file
# rule on a file outside the scope is carried; the same rule in the scope, a never rule and a rule
# with no row are not.

tree() { # directory -> a copy of the scripts beside the rule facts, as the skills lie
  rm -rf "$1"; mkdir -p "$1/terraform-module-pr-review/references" "$1/terraform-module-reviewer/references"
  cp "$REF"/*.sh "$REF"/*.jq "$1/terraform-module-pr-review/references/"; cp "$RF" "$1/terraform-module-reviewer/references/"
}
eval "$(sed -n '/^carry_map() {/,/^}/p' "$HPA")"
t_select() {
  local map; map="$(carry_map "$RF")" || return 1
  printf '%s\n' "$CARRIED" "$INSCOPE" "$NEVER" "$NOROW" | jq -s 'map(del(.source))' |
    jq -e -L "$(dirname "$HPA")" --argjson carry "$map" --argjson c "$(six "$CARRIED")" 'include "incremental"; carry_select($carry; ["main.tf"]) == [$c]' > /dev/null
}
t_nocarry() { # rule facts whose Carry column holds no carry value; NCJ is a mutation of host-pass.sh beside them
  local keep="$HPA" d="$TMP/nocarry" s; tree "$d"
  perl -pi -e 's/^(\| `[a-z]+\.[a-z0-9-]+` \|(?: [^|]* \|){3}) (?:file|never) \|/$1 maybe |/' "$d/terraform-module-reviewer/references/rule-facts.md"
  cp "$HPA" "$d/terraform-module-pr-review/references/host-pass.sh"
  HPA="$d/terraform-module-pr-review/references/host-pass.sh"; inc "$INSCOPE"; no "no carry column"; s=$?; HPA="$keep"; return $s
}
t_select; check "prior: the carried selection with the real Carry column keeps only a file rule outside the scope" $?
t_nocarry; check "carry: rule facts with no carry value are refused" $?

# --- record and prior take every finding the render writes, claim.* among them.

t_record() {
  t_claim || return 1; rm -f "$TMP/record.txt"
  bash "$HPA" record --repo example/terraform-aws-thing --pr 7 --head "$HEAD" --base-ref master --merge-base "$MB" --skills "$HEAD" --facts none --verify v1 \
    --mode full --depth 0 --last-full 2026-11-14T00:00:00Z --findings "$O/findings.json" --out "$TMP/record.txt" > /dev/null 2>&1 && [ -s "$TMP/record.txt" ]
}
t_rules() {
  jq -n -e -L "$(dirname "$HPA")" 'include "incremental";
    def f($r): [{file: "a.tf", id: "F-001", line: 1, rule_id: $r, severity: "LOW", suggested_fix: "F.", summary: "S."}] | findings_list(true);
    f("claim.refuted") and f("scope.boundary") and (f("other.rule") | not) and (f("claim.x-") | not)' > /dev/null
}
t_record; check "record: a review with a claim.* finding is recorded" $?
t_rules; check "record: the schema takes the render's rule names and no other" $?

# --- Negative self-check: each mutation of a temp copy must make its named case fail.

mutate() { # name, file, perl substitution, case function
  local d="$TMP/mut" keep="$HPA" before="$fails" s r; tree "$d"; r="$d/terraform-module-pr-review/references"
  perl -0pi -e "$3" "$r/$2"
  if cmp -s "$r/$2" "$REF/$2"; then check "self-check: $1 (the mutation changed nothing)" 1; return; fi
  case "$2" in *.sh) bash -n "$r/$2" ;; *) jq -n -L "$r" "include \"${2%.jq}\"; 1" ;; esac > /dev/null 2>&1 ||
    { check "self-check: $1 (the mutant does not parse)" 1; return; }
  HPA="$r/host-pass.sh"; "$4" > /dev/null 2>&1; s=$?; HPA="$keep"; fails="$before"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
HS=host-pass.sh IQ=incremental.jq
mutate "accept ignores the exception" render-comment.jq 's/or beside_raise\([^\n]+/or false/' t_ag_pair
mutate "the repository not compared" $HS 's/\.repo == \$repo and \.number/.number/' t_repo
mutate "the pull request not compared" $HS 's/ and \.number == \$pr and/ and/' t_pr
mutate "the base not compared" $HS 's/ and \.base_sha == \$base\x27/\x27/' t_base
mutate "the host record not checked" $HS 's/ \|\|\n    reject "the host record is not valid for this head"/ || true/' t_hostkey
mutate "an input read before its type is known" $HS 's/(  for k in "\$host" "\$findings" "\$run" "\$checks\/checks\.json" "\$assessment"; do\n[^\n]*\n[^\n]*\n  done\n)(  for k in [^\n]*\n)/$2$1/' t_pipe
mutate "the type of the assessment not checked" $HS 's/ "\$assessment"; do\n/; do\n/' t_pipe
mutate "an input over the cap taken" $HS 's/ && \[ "\$\(wc -c < "\$k"\)" -le "\$cap" \] \|\| reject "the host record, the/ || reject "the host record, the/' t_big
mutate "the run file read under the general cap" $HS 's/ \|\| cap="\$CAP_RUN"/ || :/' t_big
mutate "a linked input taken" $HS 's/\[ -f "\$k" \] && \[ ! -L "\$k" \]/[ -f "\$k" ]/' t_link
mutate "the prior not checked" $HS 's/ \|\| reject "the prior directory did not pass its check"/ || true/' t_prior
mutate "the prior check run in the same shell" $HS 's/\( check_prior "\$prior" "\$head" \)/check_prior "\$prior" "\$head"/' t_scope
mutate "an empty option taken" $HS 's/\[ -n "\$\{!k\}" \] \|\| die "--\$k is required"/:/' t_usage
mutate "a render that failed taken" $HS 's/ \|\|\n    reject "the render refused the input: [^\n]*/ || true/' t_badrun
mutate "the partial output left" $HS 's/ \$\{ACC_STAGE:\+"\$ACC_STAGE"\}//' t_badrun
mutate "a prior file of two values taken" $HS 's/\n    one_json "\$dir\/\$f" [^\n]*//' t_twice
mutate "an input of two values taken" $HS 's/do one_json "\$k" \|\| reject [^\n]*; done/do :; done/' t_twice
mutate "the carried rule kind not checked" $HS 's/ \|\|\n      reject "a carried finding is not of a file rule"/ || true/' t_kind
mutate "the scope not checked" $HS 's/ \|\| reject "a finding outside the scope of an incremental review"/ || true/' t_scope
mutate "the module root taken as a file" $HS 's/\. == null or \. == "\."\) then error\("prefix"\)/. == null) then error("prefix")/' t_modroot
mutate "the merge base not compared" $HS 's/if \$h\[0\]\.merge_base != \$m\[0\]\.previous_merge_base then/if false then/' t_mb
mutate "the findings schema not checked" $HS 's/ \|\|\n      reject "the findings do not fit the merged findings schema"/ || true/' t_schema
mutate "an empty carry column taken" $HS 's/ && \[ "\$carry" != "\{\}" \] \|\| reject "no carry column"//' t_nocarry
mutate "the carried findings not added" $HS 's/\n    findings="\$w\/findings\.json"\n/\n/' t_add
mutate "an incremental prior read as full" $HS 's/if \[ "\$mode" = incremental \]; then/if false; then/' t_add
mutate "copies of a carried finding kept" $IQ 's/select\(six \| IN\(\$carried\[\]\) \| not\)/./' t_copy
mutate "a copy matched by its place alone" $IQ 's/select\(six \| IN\(\$carried\[\]\) \| not\)/select([.file, .line, .rule_id] | IN(\$carried[] | [.file, .line, .rule_id]) | not)/' t_changed
mutate "the ids started again" $IQ 's/ \| max \/\/ 0\) as \$n/ | 0) as \$n/' t_ids
mutate "a rule the table does not name taken as file" $IQ 's/def carry_kind\(\$carry\): \$carry\[\.rule_id\] \/\/ "never";/def carry_kind(\$carry): \$carry[.rule_id] \/\/ "file";/' t_norow
mutate "prior carrying a file rule in the scope" $IQ 's/ \| select\(\.file \| IN\(\$scope\[\]\) \| not\)\];/];/' t_select
mutate "prior carrying every rule" $IQ 's/\[\.\[\] \| select\(carry_kind\(\$carry\) == "file"\) \|/[.[] |/' t_select
mutate "claim.* unknown to the record" $IQ 's/render::rule_pat/(render::rule_pat | sub("[|]claim"; ""))/' t_record

echo
if [ "$fails" -eq 0 ]; then echo "accept: all checks hold"; else echo "accept: $fails failed"; exit 1; fi
