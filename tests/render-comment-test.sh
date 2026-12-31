#!/bin/bash
# Self-check for the host render of terraform-module-pr-review (references/render-comment.sh and
# render-comment.jq): the worked examples of comment-format.md byte for byte, the verdict of
# every rule of verdict.md's ladder and the clamps on the proposed event, the What to do section
# and the Fix block of grouping rule 7, the leak scan, the at-mention step and refused inputs. A negative self-check mutates temp copies of the script
# and confirms each weakened copy is caught. No network. Needs bash and jq.
# Run: tests/render-comment-test.sh (RENDER_TEST_SHARD=i/N runs ordinary cases in shard 0
# and mutations with their controls in the shard matching their index modulo N)
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$SRC/tests/helpers/mutations.sh" || { echo "FAIL cannot load the mutation helper"; exit 1; }
mutation_shard_init RENDER_TEST_SHARD "${RENDER_TEST_SHARD-}" || exit 1
REF="$SRC/.agents/skills/terraform-module-pr-review/references"
# The step text of SKILL.md, Step 10 included: references/workflow.md once it moved there.
STEPS="$REF/workflow.md"; [ -f "$STEPS" ] || STEPS="$SRC/.agents/skills/terraform-module-pr-review/SKILL.md"
CF="$REF/comment-format.md"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/render-comment-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
[ -z "${KEEP:-}" ] || echo "kept: $TMP" >&2
[ -n "${KEEP:-}" ] || trap 'rm -rf "$TMP"' EXIT
fails=0
HEAD=0123456789abcdef0123456789abcdef01234567
BASE=89abcdef0123456789abcdef0123456789abcdef
RCU="$REF/render-comment.sh" # the script under test; the self-check swaps in mutated copies
RF="$SRC/.agents/skills/terraform-module-reviewer/references/rule-facts.md" # the rule registry the script reads
REGISTRY="$(jq -c -R -s -L "$REF" 'include "render-comment"; registry_ids' "$RF")"
mkdir -p "$TMP/rundir"

check() { # name, status (0 = holds)
  if [ "$1" != "" ] && [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# Guard ordinary invocations. Every shard still defines the cases for mutation controls.
ordinary_cases() { [ "$mutation_shard_index" -eq 0 ]; }

ordinary_case() { # name, case function and its arguments
  ordinary_cases || return 0
  local case_name="$1"
  shift
  "$@"; check "$case_name" $?
}

# --- Fixtures.

n=0
f() { # rule, severity, file, line|null, summary, fix [, extra jq object] -> one finding
  n=$((n + 1))
  jq -nc --arg id "$(printf 'F-%03d' "$n")" --arg r "$1" --arg s "$2" --arg f "$3" --arg l "$4" \
    --arg sum "$5" --arg fix "$6" --argjson x "${7-"{}"}" \
    '{id: $id, rule_id: $r, severity: $s, file: $f, line: (if $l == "null" then null else ($l | tonumber) end),
      summary: $sum, suggested_fix: $fix, source: "llm"} + $x'
}
# Three distinct registry rules, for fixtures that need several rule groups.
rid() { case "$1" in 1) echo structure.wrong-file ;; 2) echo structure.missing-description ;; *) echo structure.variable-untyped ;; esac; }
# stdin findings -> file, numbered F-001 on in order, since f runs in subshells
list() {
  jq -s 'to_entries | map(.value + {id: ("F-" + ("00\(.key + 1)" | .[-3:]))})' > "$TMP/$1.json"
  echo "$TMP/$1.json"
}

host() { # name [, jq update] -> host.json path
  jq -n --arg h "$HEAD" --arg b "$BASE" '{format: 1, repo: "example/terraform-aws-thing", number: 7,
    head_sha: $h, base_sha: $b, merge_base: $b, prefix: "",
    state: {state: "open", merged: false, draft: false, base_is_default: true, self_authored: false, locked: false, lock_reason: null},
    signals: {threads: "pass", review_decision: "none", mergeability: "pass"}, own_review: null,
    could_not_run: [], unresolved_threads: [],
    conversation: {path: "graphql", omitted: null, considered: 0, bot_considered: 0, counts: {}, notes: []},
    related: {status: "not-applicable", open_unlinked: [], sidebar_not_read: false}} | '"${2-.}" > "$TMP/host-$1.json"
  echo "$TMP/host-$1.json"
}

checks() { # name, pass|fail|unknown [, jq update] -> checks directory
  local d="$TMP/checks-$1" runs='[]'
  case "$2" in
    fail) runs='[{"app_slug":"ci","check_suite_id":2,"conclusion":"failure","id":1,"status":"completed"}]' ;;
    unknown) runs='[{"app_slug":"ci","check_suite_id":2,"conclusion":null,"id":1,"status":"in_progress"}]' ;;
  esac
  mkdir -p "$d"
  jq -n --arg h "$HEAD" --arg s "$2" --argjson runs "$runs" '{format: 1, head_sha: $h, signal: $s, reads: "ok",
    own_check: null, own_check_dropped: 0, own_jobs_dropped: 0, own_jobs_unreadable: false, jobless: [],
    check_runs: $runs, statuses: {state: "success", total_count: 0}} | '"${3-.}" > "$d/checks.json"
  echo "$d"
}

runf() { # name [, jq update] -> run file
  jq -n '{format: 1, triage: false, plan_ran: false, verify_gaps: [],
    coverage: {class: "complete", inert: false, unplanned: []},
    behaviour: {status: "ran", reason: null, triggers: [], claims: [], capped: 0},
    counts: {"instruction-like-text-from-others": 0, "conversation-claims-unread": 0,
             "review.quoted-claim-unverifiable": 0}} | '"${2-.}" > "$TMP/run-$1.json"
  echo "$TMP/run-$1.json"
}

HOST="$(host default)"
CHK="$(checks pass pass)"
RUNF="$(runf default)"
printf 'The change looks right.\n' > "$TMP/assess.txt"
ASSESS="$TMP/assess.txt"

# render findings [host] [checks] [run] [assessment file] [extra args...]: runs the script into a
# fresh output directory. Sets O (the directory), ST (the exit status) and MSG (stdout and stderr).
oc=0
render() {
  oc=$((oc + 1)); O="$TMP/out-$oc"; mkdir -p "$O"
  local fi="$1" ho="${2:-$HOST}" ch="${3:-$CHK}" ru="${4:-$RUNF}" as="${5:-$ASSESS}"
  shift 5 2> /dev/null || shift $#
  MSG="$(bash "$RCU" --head "$HEAD" --findings "$fi" --host "$ho" --checks "$ch" --run "$ru" \
    --assessment "$as" --run-dir "$TMP/rundir" --out "$O" "$@" 2>&1)"; ST=$?
}
verdict() { jq -r '.verdict + " " + .proposed_event' "$O/result.json" 2> /dev/null; }
rule() { printf '%s' "$MSG" | sed -n 's/^rendered .* (ladder rule \([0-9]\)), .*/\1/p'; }
empty_out() { [ -z "$(ls -A "$O")" ]; }

# The Nth markdown fence of comment-format.md, without its fence lines.
fence() { awk -v want="$1" '/^```markdown$/ { k++; if (k == want) { on = 1; next } } on && /^```$/ { exit } on' "$CF"; }
nofix() { grep -v -e '^ *- Fix: ' -e '^ *- Fix for each location above: '; }
# Run 1 of pull request 410 predates the Fix lines, the Fix blocks of grouping rule 7, the shared
# Fix line of rule 8 and the What to do section, so all are removed from a render before it is
# compared with run 1.
run1() {
  perl -0pe 's/### What to do\n\n.*?\n\n(?=### Findings)//s;
    s/\n\n<details><summary>Fix for each location \(\d+\)<\/summary>\n\n.*?\n\n<\/details>(?:\n(?=\n- ))?//gs' | nofix
}

# --- Worked example (comment-format.md, Worked Example): three renders of one change.

WFIX1='In `modules/logging/main.tf`, set `retention_in_days` on the log group from a new `variable "log_retention_in_days"` in `modules/logging/variables.tf`, with the current literal as its default so existing callers keep it.'
WM="$(f coverage.optional-argument-unexposed MEDIUM modules/logging/main.tf 31 "The log group's retention argument is set to a literal, so callers cannot change how long logs are kept." "$WFIX1")"
WL="$(f structure.grouping LOW variables.tf 88 "The new variable sits between two unrelated groups instead of with the other logging inputs." 'Move the new variable in `variables.tf` into the logging inputs'"'"' group.')"
WF="$(printf '%s\n%s\n' "$WM" "$WL" | list worked)"
fence 6 | sed -n 1,3p > "$TMP/assess-worked.txt"

if ordinary_cases; then
  render "$WF" "" "" "" "$TMP/assess-worked.txt"
  check "worked example 1: the body byte for byte" "$(cmp -s "$O/comment.md" <(fence 6); echo $?)"
  check "worked example 1: block at rule 6, proposes REQUEST_CHANGES" "$([ "$(verdict)" = "block REQUEST_CHANGES" ] && [ "$(rule)" = 6 ]; echo $?)"
fi

H2="$(host threads '.signals.threads = "unknown" | .could_not_run = [{kind: "thread-resolution-unknown"}]')"
if ordinary_cases; then
  render "$WF" "$H2" "" "" "$TMP/assess-worked.txt"
  check "worked example 2: the body byte for byte" "$(cmp -s "$O/comment.md" <(fence 7); echo $?)"
  # The known MEDIUM outranks the unknown thread resolution, which section 5 still lists.
  check "worked example 2: block at rule 6 over the unknown, proposes REQUEST_CHANGES" "$([ "$(verdict)" = "block REQUEST_CHANGES" ] && [ "$(rule)" = 6 ]; echo $?)"
fi

fence 8 | sed -n 1,2p > "$TMP/assess-worked3.txt"
if ordinary_cases; then
  render "$(printf '%s\n' "$WL" | list worked3)" "" "" "" "$TMP/assess-worked3.txt"
  awk '/^### Findings$/ { exit } { print }' "$O/comment.md" | sed '$d' > "$TMP/worked3-head.md"
  check "worked example 3: the body up to its findings byte for byte" "$(cmp -s "$TMP/worked3-head.md" <(fence 8); echo $?)"
  check "worked example 3: approve with nits at rule 7" "$([ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(rule)" = 7 ]; echo $?)"
fi

# --- Example: Fix lines.

n=0
{ f scope.profile-file HIGH .github/workflows/security.yml null "New workflow file running Trivy, Checkov and Gitleaks; the profile's workflow set is exactly the five templates." "Remove the workflow."
  f scope.profile-file HIGH .github/workflows/test.yml null "New workflow file running Terraform native tests; the profile's workflow set is exactly the five templates." "Remove the workflow."
  f structure.comment-redundant LOW main.tf 7 "The comment at line 7 restates the conditional on the next line." "Remove the comment."
  f coverage.attribute-not-output MEDIUM outputs.tf null "No output exposes the created role's \`unique_id\`, a stable computed attribute of \`aws_iam_role\`." "Add an \`iam_role_unique_id\` output with a \`try()\` fallback."
  f structure.flag-polarity MEDIUM variables.tf 200 "\`create_air_gapped_vault\` is a \`create_*\` boolean that defaults to \`false\`." "Rename it to \`enable_air_gapped_vault\`, since the air-gapped vault is opt in, or default it to \`true\`."
} | list fixlines > /dev/null
if ordinary_cases; then
  render "$TMP/fixlines.json"
  awk '/^### Findings$/ { on = 1; getline; next } on && /^### / { exit } on' "$O/comment.md" > "$TMP/fixlines.md"
  check "fix lines example: the findings byte for byte" "$(cmp -s "$TMP/fixlines.md" <(fence 3); echo $?)"
fi

# --- Pull request 410. The reviewer's order is the Before block for MEDIUM and LOW, and the
# HIGH section of the collapsed render. Both examples predate the Fix line, so each finding gets
# the same placeholder fix, which merges nothing the summaries keep apart, and the Fix lines are
# removed from the render before the comparison.

parse_flat() { # severity-labelled "- `rule` - `loc` - summary" lines -> findings
  awk '/^\*\*[A-Z]+\*\*$/ { gsub(/\*/, ""); sev = $0; next } /^- `/ { print sev "\t" $0 }' |
  while IFS="$(printf '\t')" read -r sev line; do
    rule="${line#- \`}"; rule="${rule%%\`*}"
    rest="${line#- \`$rule\` - \`}"; loc="${rest%%\`*}"; sum="${rest#"$loc"\` - }"
    case "$loc" in *:[0-9]*) file="${loc%:*}"; ln="${loc##*:}" ;; *) file="$loc"; ln=null ;; esac
    f "$rule" "$sev" "$file" "$ln" "$sum" "Fix placeholder."
  done
}
n=0
{ fence 5 | awk '/^\*\*HIGH\*\*$/ { on = 1 } /^\*\*MEDIUM\*\*$/ { exit } on' |
    awk '/^- `[^`]*` \([0-9]+\):$/ { r = $2; next } /^  - `/ { sub(/^  - /, "- " r " - "); print; next } { print }' |
    parse_flat
  fence 1 | parse_flat
} | list pr410 > /dev/null
if ordinary_cases; then
  check "pull request 410: 30 findings, 3 HIGH, 16 MEDIUM, 11 LOW" "$(jq -e 'length == 30 and ([.[] | .severity] | group_by(.) | map(length)) == [3, 11, 16]' "$TMP/pr410.json" > /dev/null; echo $?)"

  jq -r -L "$REF" 'include "render-comment"; findings_md(2; 1000; "")' "$TMP/pr410.json" |
    awk '/^\*\*MEDIUM\*\*$/ { on = 1 } on' | run1 > "$TMP/grouped.md"
  check "pull request 410: grouped MEDIUM and LOW byte for byte" "$(cmp -s "$TMP/grouped.md" <(fence 2); echo $?)"
fi

fence 5 | sed -n 1p > "$TMP/assess-410.txt"
H410="$(host pr410 '.conversation.considered = 1')"
if ordinary_cases; then
  render "$TMP/pr410.json" "$H410" "" "" "$TMP/assess-410.txt"
  check "pull request 410: grouped and collapsed body byte for byte" "$(run1 < "$O/comment.md" | cmp -s - <(fence 5); echo $?)"
  check "pull request 410: block at rule 2" "$([ "$(verdict)" = "block REQUEST_CHANGES" ] && [ "$(rule)" = 2 ]; echo $?)"
  check "pull request 410: findings.json in body order with the seven fields" "$(jq -e --slurpfile in "$TMP/pr410.json" '
  length == 30 and (map(.id) | sort) == ($in[0] | map(.id) | sort)
  and .[0].rule_id == "examples.example-broken" and .[3].rule_id == "review.check-not-run"
  and all(.[]; keys == ["file","id","line","rule_id","severity","suggested_fix","summary"])' "$O/findings.json" > /dev/null; echo $?)"
  check "pull request 410: result.json" "$(jq -e --arg h "$HEAD" --arg b "$BASE" '. == {target: "example/terraform-aws-thing#7",
  number: 7, head_sha: $h, base_sha: $b, verdict: "block", proposed_event: "REQUEST_CHANGES"}' "$O/result.json" > /dev/null; echo $?)"
fi

# --- The ladder: one case per rule, and the orderings verdict.md calls out.

n=0
one() { f "$@" | list "case$n"; } # one finding -> file
pair() { { f "$1" "$2" a.tf 1 "First." "Fix."; f "$3" "$4" b.tf 2 "Second." "Fix."; } | list "case$n"; }
NONE="$(printf '' | list none)"
# The What to do section of the last render, without trailing blank lines; empty when absent.
todo() {
  awk '/^### What to do$/ { on = 1; print; next } on && /^### / { exit }
    on { if ($0 == "") b++; else { while (b > 0) { print ""; b-- } print } }' "$O/comment.md"
}
# The four facts comment-format.md, What to Do, says the ladder makes hold. The renderer does
# not check them, so every ladder case does.
invariant() {
  case "$(rule)" in
    1|2|3|5|6) todo | grep -q '^- \[ \] ' ;;
    # Rule 7 boxes only the maintainer's item for a workflow that never started a job.
    7) jq -e 'all(.[]; .severity == "LOW")' "$O/findings.json" > /dev/null && ! todo | grep '^- \[ \] ' | grep -qv '^- \[ \] Maintainer: approve or re-run ' ;;
    8) jq -e 'all(.[]; .rule_id == "review.tool-disputed")' "$O/findings.json" > /dev/null && [ -z "$(todo)" ] ;;
    0) todo | grep -q '^- `[^`]*`.* one way to restore compatibility; see Findings\.$' ;;
    # Rule 4 renders What to do only with an item other than Optional and the gaps line; a list
    # of those alone gives way to the action line, and section 4 or 5 holds the unknowns.
    4) if [ -n "$(todo)" ]; then todo | grep -v -e '^- Optional: ' -e ' could not run; see Checks that could not run\.$' | grep -q '^- '
       else grep -qE '^### (Findings|Checks that could not run)$' "$O/comment.md"; fi ;;
    *) false ;;
  esac
}
ladder() { # name, expected "verdict EVENT", expected rule, render args...
  local name="$1" want="$2" r="$3"; shift 3
  render "$@"
  check "ladder: $name -> $want, rule $r" "$([ "$ST" = 0 ] && [ "$(verdict)" = "$want" ] && [ "$(rule)" = "$r" ]; echo $?)"
  check "ladder: $name, What to do invariant" "$(invariant; echo $?)"
}
if ordinary_cases; then
  ladder "a CRITICAL compat break alone" "hold for the next major COMMENT" 0 "$(pair compat.type-narrowed CRITICAL structure.grouping MEDIUM)"
  ladder "a CRITICAL compat break and a HIGH non-compat finding" "block REQUEST_CHANGES" 1 "$(pair compat.type-narrowed CRITICAL structure.docs-contradict-code HIGH)"
  ladder "a HIGH compat break alone" "block REQUEST_CHANGES" 2 "$(one compat.variable-removed HIGH a.tf 1 "S." "F.")"
  # compat.claim-contradicts-analysis sits one band below the compat.* code finding that refutes its
  # claim: HIGH only beside a CRITICAL one, which arms rule 0 itself.
  ladder "a CRITICAL compat break and the HIGH description finding it refutes" "hold for the next major COMMENT" 0 "$(pair compat.type-narrowed CRITICAL compat.claim-contradicts-analysis HIGH)"
  ladder "a HIGH compat break and the MEDIUM description finding it refutes" "block REQUEST_CHANGES" 2 "$(pair compat.variable-removed HIGH compat.claim-contradicts-analysis MEDIUM)"
  ladder "a CRITICAL non-compat finding" "block REQUEST_CHANGES" 1 "$(one structure.docs-contradict-code CRITICAL a.tf 1 "S." "F.")"
  ladder "a HIGH finding and a failing check" "block REQUEST_CHANGES" 2 "$(one structure.docs-contradict-code HIGH a.tf 1 "S." "F.")" "" "$(checks fail fail)"
  ladder "a failing check" "block REQUEST_CHANGES" 3 "$NONE" "" "$(checks fail fail)"
  grep -qxF 'Failing host signal: checks. A failing host signal blocks merge (ladder rule 3).' "$O/comment.md"; check "ladder: rule 3 names the signal" $?
  ladder "a conflict with a queued check" "block COMMENT" 3 "$NONE" "$(host conflict '.signals.mergeability = "fail"')" "$(checks unknown unknown)"
  grep -qxF 'The branch has a merge conflict, and no finding or other host signal blocks merge, so this review is a comment and requests no changes (ladder rule 3). Some checks could not run, so a maintainer must also check them.' "$O/comment.md"; check "ladder: the conflict is named and the queued check is an unknown beside it" $?
  ladder "changes requested by a reviewer" "block REQUEST_CHANGES" 3 "$NONE" "$(host cr '.signals.review_decision = "fail"')"
  ladder "a queued check" "not approved COMMENT" 4 "$NONE" "" "$(checks unknown unknown)"
  ladder "thread resolution unread and no finding" "not approved COMMENT" 4 "$NONE" "$(host tu '.signals.threads = "unknown"')"
  ladder "reviews unread" "not approved COMMENT" 4 "$NONE" "$(host ru '.signals.review_decision = "unknown"')"
  ladder "mergeability null twice" "not approved COMMENT" 4 "$NONE" "$(host mu '.signals.mergeability = "unknown"')"
  ladder "a review.check-not-run finding" "not approved COMMENT" 4 "$(one review.check-not-run MEDIUM . null "Check B did not run." "no code change: none.")"
  ladder "a review.no-change-identified finding" "not approved COMMENT" 4 "$(one review.no-change-identified MEDIUM . null "The workspace is stale." "no code change: none.")"
fi
# A rule that is no row of the reviewer's rule-facts.md is an unknown at rule 4 at any severity
# (verdict.md): kept in section 4 and findings.json, named in section 5, never read at rules 0 to 2, 6 or 7.
UNREG='- `structure.third-party-promotion` at `a.tf:3`: rule not in the registry, so this MEDIUM finding does not decide the verdict.'
if ordinary_cases; then
  ladder "an unregistered rule at MEDIUM" "not approved COMMENT" 4 "$(one structure.third-party-promotion MEDIUM a.tf 3 "S." "F.")"
fi
t_unreg_lines() {
  grep -qxF -- "$UNREG" "$O/comment.md" &&
    grep -qxF -- "$(jq -nr -L "$REF" 'include "render-comment"; texts["rationale-4-unregistered"]')" "$O/comment.md" &&
    grep -qxF -- '- `structure.third-party-promotion` - `a.tf:3` - S.' "$O/comment.md" &&
    jq -e 'map(.rule_id) == ["structure.third-party-promotion"]' "$O/findings.json" > /dev/null
}
if ordinary_cases; then
  t_unreg_lines; check "unregistered rule: section 5 names it, the rationale says why, section 4 and findings.json keep it" $?
  ladder "an unregistered rule at HIGH" "not approved COMMENT" 4 "$(one structure.third-party-promotion HIGH a.tf 3 "S." "F.")"
  grep -qxF -- "${UNREG/MEDIUM/HIGH}" "$O/comment.md"; check "unregistered rule: the HIGH line names the rule" $?
  ladder "an unregistered compat rule at CRITICAL" "not approved COMMENT" 4 "$(one compat.made-up-break CRITICAL a.tf 3 "S." "F.")"
  ladder "a registry HIGH beside an unregistered MEDIUM" "block REQUEST_CHANGES" 2 "$(pair structure.docs-contradict-code HIGH structure.third-party-promotion MEDIUM)"
  ladder "a registry MEDIUM" "block REQUEST_CHANGES" 6 "$(one structure.grouping MEDIUM a.tf 3 "S." "F.")"
fi
t_no_registry() {
  local d="$TMP/lone" keep="$RCU"; mkdir -p "$d"
  cp "$REF/render-comment.sh" "$REF/render-comment.jq" "$REF/host-records.jq" "$REF/host-pass.sh" "$d/"
  RCU="$d/render-comment.sh"; render "$NONE"; RCU="$keep"
  [ "$ST" = 2 ] && empty_out && printf '%s' "$MSG" | grep -qF "the rule registry, the reviewer's rule-facts.md"
}
ordinary_case "unregistered rule: a render with no rule registry beside it is refused" t_no_registry
# At LOW an unregistered rule counts as any LOW finding: approve with nits, listed in section 5.
UNREG_L='- `structure.third-party-promotion` at `a.tf:3`: rule not in the registry; this LOW finding counts as any LOW finding.'
t_unreg_low() { render "$(one structure.third-party-promotion LOW a.tf 3 "S." "F.")"; [ "$(rule)" = 7 ] && grep -qxF -- "$UNREG_L" "$O/comment.md"; }
if ordinary_cases; then
  ladder "an unregistered rule at LOW" "approve with nits COMMENT" 7 "$(one structure.third-party-promotion LOW a.tf 3 "S." "F.")"
  grep -qxF -- "$UNREG_L" "$O/comment.md"; check "unregistered rule: the LOW line names the rule and counts it as a LOW" $?
  grep -qF 'Optional: `structure.third-party-promotion`' "$O/comment.md"; check "unregistered rule: a LOW is an optional item of What to do" $?
  ladder "an unregistered LOW beside a registry MEDIUM" "block REQUEST_CHANGES" 6 "$(pair structure.grouping MEDIUM structure.third-party-promotion LOW)"
  # A registry MEDIUM beside an unregistered one: the ladder reads only the registry finding, a known
  # MEDIUM blocker, so rule 6 stands above the rule 4 unknown; the unregistered rule is never a
  # blocking item of What to do.
  ladder "a registry MEDIUM beside an unregistered MEDIUM" "block REQUEST_CHANGES" 6 "$(pair structure.grouping MEDIUM structure.third-party-promotion MEDIUM)"
fi
UNREG_B='- `structure.third-party-promotion` at `b.tf:2`: rule not in the registry, so this MEDIUM finding does not decide the verdict.'
t_unreg_todo() { ! grep -qF -- '- [ ] `structure.third-party-promotion`' "$O/comment.md" && grep -qxF -- "$UNREG_B" "$O/comment.md"; }
ordinary_case "unregistered rule: beside a registry MEDIUM it is no blocking item, and section 5 names it" t_unreg_todo
t_bad_registry() { # how: link | empty | fenced
  local m="$TMP/badreg-$1-$oc" keep="$RCU"; local d="$m/terraform-module-pr-review/references" rr="$m/terraform-module-reviewer/references"
  mkdir -p "$d" "$rr"; cp "$RCU" "$(dirname "$RCU")/render-comment.jq" "$REF/host-records.jq" "$REF/host-pass.sh" "$d/"
  case "$1" in
    link) cp "$RF" "$m/rf.md"; ln -s "$m/rf.md" "$rr/rule-facts.md" ;;
    empty) : > "$rr/rule-facts.md" ;;
    # rule rows outside the registry table: in a fence and in another table, no registry header
    fenced) printf '%s\n' '```' '| `structure.grouping` | none |' '```' '' '| Pair | Kept |' '| `structure.grouping` | x |' > "$rr/rule-facts.md" ;;
  esac
  RCU="$d/render-comment.sh"; render "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")"; RCU="$keep"
  [ "$ST" = 2 ] && empty_out && printf '%s' "$MSG" | grep -qF "the rule registry, the reviewer's rule-facts.md"
}
t_bad_link() { t_bad_registry link; }
t_bad_empty() { t_bad_registry empty; }
t_bad_fenced() { t_bad_registry fenced; }
if ordinary_cases; then
  t_bad_link; check "unregistered rule: a registry that is a symbolic link is refused" $?
  t_bad_empty; check "unregistered rule: an empty registry is refused" $?
  t_bad_fenced; check "unregistered rule: rows outside the registry table register nothing, so the render is refused" $?
fi
# host-pass.sh accept checks the rendered verdict with host_verdict after any prior: the same
# registry rule, read from the same rule-facts.md, so an unregistered HIGH or CRITICAL passes.
PRIOR="$TMP/prior-full"; mkdir -p "$PRIOR"
jq -n --arg h "$HEAD" '{format: 1, mode: "full", reason: "no-record", head: $h, previous_head: null,
  previous_merge_base: null, depth: 0, last_full: "2026-11-14T00:00:00Z", scope: [],
  metrics: {changed_since: 0, changed_total: 0, commits: 0, pages: 0}}' > "$PRIOR/meta.json"
for x in carried carried-task scope-task; do echo '[]' > "$PRIOR/$x.json"; done
HPA="$REF/host-pass.sh"
accept() { bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$1" --rules "${2:-$RF}"; }
t_accept() { # severity [rule] -> the render accepted by host-pass.sh accept
  render "$(one "${2:-structure.third-party-promotion}" "$1" a.tf 3 "S." "F.")"
  [ "$ST" = 0 ] && [ "$(accept "$O/result.json")" = "findings accepted: full" ]
}
t_accept_high() { t_accept HIGH; }
t_accept_crit() { t_accept CRITICAL compat.made-up-break; }
if ordinary_cases; then
  t_accept_high; check "accept: a render with an unregistered HIGH is accepted after a prior" $?
  t_accept_crit; check "accept: a render with an unregistered compat CRITICAL is accepted after a prior" $?
  t_accept MEDIUM structure.grouping; check "accept: a render with a registry MEDIUM is still accepted" $?
fi
t_accept_low() { t_accept LOW && [ "$(jq -r .verdict "$O/result.json")" = "approve with nits" ]; }
ordinary_case "accept: a render with an unregistered LOW, approve with nits, is accepted after a prior" t_accept_low
t_accept_forged() { # an approval beside an unregistered HIGH does not follow from the findings
  render "$(one structure.third-party-promotion HIGH a.tf 3 "S." "F.")"
  jq '.verdict = "approve"' "$O/result.json" > "$TMP/forged.json" &&
    [ "$(accept "$TMP/forged.json")" = "findings rejected: the verdict does not follow from the findings" ]
}
ordinary_case "accept: approve beside an unregistered HIGH is rejected" t_accept_forged
t_accept_norules() {
  render "$NONE"; printf 'no table\n' > "$TMP/norules.md"
  [ "$(accept "$O/result.json" "$TMP/norules.md")" = "findings rejected: the rule facts file holds no rule" ]
}
ordinary_case "accept: a rules file with no registry row is rejected" t_accept_norules
# After an incremental prior accept checks the verdict first (host-pass.md, Incremental Review).
IPRIOR="$TMP/prior-inc"; mkdir -p "$IPRIOR"
jq -n --arg h "$HEAD" --arg b "$BASE" '{format: 1, mode: "incremental", reason: "ok", head: $h,
  previous_head: $b, previous_merge_base: $b, depth: 1, last_full: "2026-11-14T00:00:00Z", scope: ["main.tf"],
  metrics: {changed_since: 1, changed_total: 1, commits: 1, pages: 1}}' > "$IPRIOR/meta.json"
CARRIED='{"file": "outside.tf", "line": 1, "rule_id": "structure.missing-description", "severity": "LOW", "summary": "S.", "suggested_fix": "F."}'
printf '[%s]\n' "$CARRIED" > "$IPRIOR/carried.json"; cp "$IPRIOR/carried.json" "$IPRIOR/carried-task.json"
echo '["main.tf"]' > "$IPRIOR/scope-task.json"
inc() { # verdict, findings as JSON objects without id -> the accept line
  printf '%s\n' "${@:2}" | jq -s 'to_entries | map(.value + {id: ("F-00\(.key + 1)")})' > "$TMP/inc-f.json"
  jq -n --arg h "$HEAD" --arg v "$1" '{head_sha: $h, verdict: $v}' > "$TMP/inc-r.json"
  bash "$HPA" accept --prior "$IPRIOR" --findings "$TMP/inc-f.json" --result "$TMP/inc-r.json" --rules "$RF"
}
INSCOPE='{"file": "main.tf", "line": 2, "rule_id": "structure.missing-description", "severity": "LOW", "summary": "T.", "suggested_fix": "G."}'
t_inc_verdict() { [ "$(inc approve "$CARRIED" "$INSCOPE")" = "findings rejected: the verdict does not follow from the findings" ]; }
COVERAGE_NONE="$(runf cov-none '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}, {dir: "examples/b", reason: "no AWS profile named"}]}')"
if ordinary_cases; then
  t_inc_verdict; check "accept incremental: an approval beside LOW findings is rejected" $?
  ladder "a patch unavailable" "not approved COMMENT" 4 "$NONE" "$(host pu '.could_not_run = [{kind: "patch-unavailable", path: "main.tf"}]')"
  ladder "an example not verified" "not approved COMMENT" 4 "$NONE" "" "" "$(runf gap '.verify_gaps = [{dir: "examples/complete", reason: "not run: environment"}]')"
  grep -qxF -- '- Verification of `examples/complete`: not run: environment.' "$O/comment.md"; check "ladder: the unverified example is listed in section 5" $?
  # Plan coverage (verify-pass.md, Plan coverage): a non-inert change without complete coverage is
  # an unknown, whatever the findings below rule 4; each unplanned example is listed after the
  # verification gaps, and the What to do count takes them.
  ladder "coverage none for want of a profile" "not approved COMMENT" 4 "$NONE" "" "" \
    "$COVERAGE_NONE"
fi
t_cov_lines() {
  awk '/^### Checks that could not run$/ { on = 1; next } on' "$O/comment.md" > "$TMP/cov-s5.txt"
  printf '%s\n' '' '- 2 examples were not planned: no AWS profile named.' '  - `examples/a`' '  - `examples/b`' | cmp -s - "$TMP/cov-s5.txt" &&
    [ -z "$(todo)" ] && sed -n 3,5p "$O/comment.md" | cmp -s - <(printf '%s\n' '**Not approved. A maintainer must check the points below before merge.**' '' 'To get a conclusive review: name an AWS profile.') &&
    grep -qxF -- "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["rationale-4-listed"]')" "$O/comment.md"
}
DRAFT="$(host draft '.state.draft = true')"
if ordinary_cases; then
  t_cov_lines; check "coverage: the unplanned examples are section 5, one clause per reason with the names under it, golden; the action line in place of What to do" $?
  render "$NONE" "$(host covcnt '.signals.mergeability = "unknown"')" "" "$COVERAGE_NONE"
  grep -qxF -- '- 2 checks could not run; see Checks that could not run.' "$O/comment.md" && ! grep -qF 'To get a conclusive review' "$O/comment.md"
  check "coverage: beside another rule 4 item, What to do counts the unplanned examples and no action line renders" $?
  ladder "partial coverage under a LOW finding" "not approved COMMENT" 4 "$(one structure.grouping LOW a.tf 1 "S." "F.")" "" "" \
    "$(runf cov-part '.verify_gaps = [{dir: "examples/c", reason: "init failed"}] | .coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/d", reason: "plan gate G1"}]}')"
  grep -A4 -xF '### Checks that could not run' "$O/comment.md" | tail -n 3 | cmp -s - <(printf '%s\n' '- Verification of `examples/c`: `init` failed.' '- 1 example was not planned: plan gate G1.' '  - `examples/d`')
  check "coverage: the verification gaps come first, then the unplanned examples" $?
  ladder "an example ended by the environment" "not approved COMMENT" 4 "$NONE" "" "" \
    "$(runf cov-env '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/d", reason: "environment (access-denied)"}]}')"
  grep -A3 -xF '### Checks that could not run' "$O/comment.md" | tail -n 2 | cmp -s - <(printf '%s\n' '- 1 example was not planned: environment (access-denied).' '  - `examples/d`')
  check "coverage: an environment class renders with its fixed reason token" $?
  ladder "a module with no example directory" "not approved COMMENT" 4 "$NONE" "" "" \
    "$(runf cov-noex '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples", reason: "no example directory"}]}')"
  awk '/^### Checks that could not run$/ { on = 1; next } on' "$O/comment.md" |
    cmp -s - <(printf '%s\n' '' "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["unplanned-no-examples"]')")
  check "coverage: no example directory renders its own fixed line" $?
  ladder "an inert change: unplanned examples are information, not unknowns" "approve APPROVE" 8 "$NONE" "" "" \
    "$(runf cov-inert '.coverage = {class: "none", inert: true, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}]}')"
  awk '/^### Checks that could not run$/ { on = 1; next } on' "$O/comment.md" |
    cmp -s - <(printf '%s\n' '' "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["unplanned-inert"]')" '- 1 example was not planned: no AWS profile named.' '  - `examples/a`')
  check "coverage: an inert change lists its unplanned examples under the inert line" $?
  ! grep -qF 'checks could not run' "$O/comment.md" && ! grep -qF 'check could not run' "$O/comment.md"
  check "coverage: an inert change counts no unplanned example as a gap" $?
  ladder "a triage run with a LOW finding" "not approved COMMENT" 4 "$(one structure.grouping LOW a.tf 1 "S." "F.")" "" "" "$(runf triage '.triage = true')"
  grep -qxF 'Triage only: the full review of this change has not run yet.' "$O/comment.md"; check "ladder: the triage line follows the verdict" $?
  ladder "a triage run with a HIGH finding" "block REQUEST_CHANGES" 2 "$(one structure.docs-contradict-code HIGH a.tf 1 "S." "F.")" "" "" "$TMP/run-triage.json"
  ladder "an unresolved thread" "changes suggested COMMENT" 5 "$(one structure.grouping LOW a.tf 1 "S." "F.")" "$(host ut '.unresolved_threads = [{path: "a.tf", line: 1}, {path: "b.tf", line: null}]')"
  grep -qxF -- '- `a.tf:1`: this review has a finding at the same path and line.' "$O/comment.md" \
    && grep -qxF -- '- `b.tf`: this review has no finding at the same path and line.' "$O/comment.md"
  check "ladder: existing threads matched by path and line" $?
  ladder "a MEDIUM finding" "block REQUEST_CHANGES" 6 "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")"
  ladder "a LOW finding" "approve with nits COMMENT" 7 "$(one structure.grouping LOW a.tf 1 "S." "F.")"
  ladder "nothing" "approve APPROVE" 8 "$NONE"
  ladder "a LOW tool finding and a note disputing it" "approve with nits COMMENT" 7 "$(pair structure.grouping LOW review.tool-disputed LOW)"
  ladder "a HIGH finding and a note disputing it" "block REQUEST_CHANGES" 2 "$(pair structure.docs-contradict-code HIGH review.tool-disputed LOW)"
  ladder "a disputed note alone" "approve APPROVE" 8 "$(one review.tool-disputed LOW a.tf 1 "S." "F.")"
  grep -qxF '**Disputed tool findings**' "$O/comment.md" && ! grep -q '^\*\*LOW\*\*' "$O/comment.md"
  check "ladder: the disputed note renders under its own label" $?
  ladder "a draft with a MEDIUM finding" "block COMMENT" 6 "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")" "$DRAFT"
  ladder "a closed pull request with nothing" "approve COMMENT" 8 "$NONE" "$(host closed '.state.state = "closed"')"
  ladder "a merged pull request with nothing" "approve COMMENT" 8 "$NONE" "$(host merged '.state.state = "closed" | .state.merged = true')"
fi
CR="$(checks rejected pass)"; touch "$CR/extra"
if ordinary_cases; then
  ladder "a rejected checks file" "not approved COMMENT" 4 "$NONE" "" "$CR"
  grep -qxF "Checks: the host's check runs file was rejected." "$O/comment.md"; check "ladder: the rejected checks file is said" $?
fi

# --- Collapsing: the check-not-run rule, and the disputed note outside the count.

n=0
{ f review.verification-incomplete MEDIUM a.tf 1 "M." "F."
  f review.check-not-run LOW . null "Check B did not run." "no code change: none."
  for i in 1 2 3 4 5 6 7 8 9; do f structure.argument-order LOW "f$i.tf" 1 "L$i." "F."; done
} | list fold4 > /dev/null
if ordinary_cases; then
  render "$TMP/fold4.json"
  check "collapse: under rule 4 the check-not-run group stays in full" "$([ "$(rule)" = 4 ] && grep -qF -- '- `review.check-not-run` - `.` - Check B did not run.' "$O/comment.md" && grep -qF '<details><summary><code>structure.argument-order</code> (9)</summary>' "$O/comment.md"; echo $?)"
fi
jq '. + [{id: "F-900", rule_id: "structure.docs-contradict-code", severity: "HIGH", file: "h.tf", line: 1, summary: "H.", suggested_fix: "F.", source: "llm"}]' "$TMP/fold4.json" > "$TMP/fold2.json"
if ordinary_cases; then
  render "$TMP/fold2.json"
  check "collapse: under rule 2 the check-not-run group folds" "$([ "$(rule)" = 2 ] && grep -qF '<details><summary><code>review.check-not-run</code> (1)</summary>' "$O/comment.md"; echo $?)"
fi
n=0
{ for i in 1 2 3 4 5 6 7 8 9 10; do f structure.argument-order LOW "f$i.tf" 1 "L$i." "F."; done
  f review.tool-disputed LOW a.tf 1 "D." "F."; } | list ten > /dev/null
if ordinary_cases; then
  render "$TMP/ten.json"
  check "collapse: a disputed note does not count toward the threshold" "$([ "$ST" = 0 ] && ! grep -q '<details><summary><code>' "$O/comment.md"; echo $?)"
fi

# --- Sections 6 and 8 from host.json.

H68="$(host s68 '.related = {status: "ok", open_unlinked: ["#12"], sidebar_not_read: true}
  | .conversation = {path: "rest", omitted: null, considered: 2, bot_considered: 3,
                     counts: {"minimized-excluded": 3, "over-size": 1, "bot-over-size": 1}, notes: []}')"
C68="$(checks s68 pass '.own_check = "modulestf review" | .own_check_dropped = 1')"
R68="$(runf s68 '.counts["instruction-like-text-from-others"] = 1 | .counts["review.quoted-claim-unverifiable"] = 2')"
if ordinary_cases; then
  render "$NONE" "$H68" "$C68" "$R68"
fi
cat > "$TMP/s68.md" <<'EOF'
### Pull request state

Open issue #12 is not set to close on merge. Add `Closes #12` to the description.

Sidebar links not read.

Checks: the host's own check `modulestf review` excluded.

### Conversation comments

Conversation comments considered: 2. Not considered: over-size:1, minimized-excluded:3. Notes: instruction-like-text-from-others:1.

Bot comments considered: 3. Not considered: bot-over-size:1.

Claims quoted from the discussion and not confirmed from the code: 2.
EOF
if ordinary_cases; then
  check "sections 6 and 8: the fixed lines" "$(awk '/^### Pull request state$/ { on = 1 } on' "$O/comment.md" | cmp -s - "$TMP/s68.md"; echo $?)"
fi
# A judgment reply with no counts: the run file carries null, never 0, and no count line is rendered.
RNULL="$(runf nullcounts '.counts = null')"
t_null_counts() {
  render "$NONE" "$H68" "$C68" "$RNULL"
  [ "$ST" = 0 ] && awk '/^### Conversation comments$/ { on = 1 } on' "$O/comment.md" |
    cmp -s - <(printf '### Conversation comments\n\nConversation comments considered: 2. Not considered: over-size:1, minimized-excluded:3.\n\nBot comments considered: 3. Not considered: bot-over-size:1.\n\nCounts: not reported by the review run.\n')
}
ordinary_case "section 8: null counts render the one counts line and keep the rest" t_null_counts
# Null counts alone are enough for the section: one line, never a 0.
t_null_alone() {
  render "$NONE" "" "" "$RNULL"
  [ "$ST" = 0 ] && awk '/^### Conversation comments$/ { on = 1 } on' "$O/comment.md" |
    cmp -s - <(printf '### Conversation comments\n\nCounts: not reported by the review run.\n')
}
ordinary_case "section 8: null counts alone render the one counts line" t_null_alone
t_zero_counts() { render "$NONE"; [ "$ST" = 0 ] && ! grep -q 'Counts: not reported' "$O/comment.md"; }
if ordinary_cases; then
  t_zero_counts; check "section 8: zero counts render no counts line" $?
  render "$NONE" "$(host omit '.conversation.omitted = "fetch-failed" | .conversation.considered = 4')"
  grep -qxF 'Conversation and bot comments not considered: fetch-failed.' "$O/comment.md" \
    && ! grep -q 'considered: 4' "$O/comment.md"
  check "section 8: a whole-class omission is one line" $?
  render "$NONE" "$(host relfail '.related.status = "failed"')"
  check "section 6: related issues that could not be read" "$([ "$ST" = 0 ] && awk '/^### Pull request state$/ { on = 1 } on' "$O/comment.md" | cmp -s - <(printf '### Pull request state\n\nRelated issues could not be read, so closing keywords were not checked.\n'); echo $?)"
fi

# --- Prefix: Step 8 puts the module root back in front of every path.

n=0
t_prefix() {
render "$(one structure.grouping LOW main.tf 3 "S." "F.")" "$(host prefix '.prefix = "modules/x" | .unresolved_threads = [{path: "modules/x/main.tf", line: 3}]')"
grep -qF -- '- `structure.grouping` - `modules/x/main.tf:3` - S.' "$O/comment.md" \
  && grep -qxF -- '- `modules/x/main.tf:3`: this review has a finding at the same path and line.' "$O/comment.md" \
  && jq -e '.[0].file == "modules/x/main.tf"' "$O/findings.json" > /dev/null
}
ordinary_case "prefix: paths in the body, a thread already repository-relative and findings.json" t_prefix

# --- Collapse rule 3 with Fix lines: over 10 findings, MEDIUM the highest severity, so MEDIUM
# stays in full and LOW folds with its Fix lines inside the block.

t_fold_medium() {
  n=0
  { f structure.grouping MEDIUM a.tf 1 "M." "Fix M."
    for i in 1 2 3 4 5 6 7 8 9; do f structure.argument-order LOW "f$i.tf" 2 "Order." "Reorder."; done
    f structure.argument-order LOW g.tf null "Other." "Move."
  } | list foldm > /dev/null
  render "$TMP/foldm.json"
  cat > "$TMP/foldm.md" <<'EOF'
**MEDIUM**

- `structure.grouping` - `a.tf:1` - M.
  - Fix: Fix M.

**LOW**

<details><summary><code>structure.argument-order</code> (10)</summary>

- `f1.tf:2`, `f2.tf:2`, `f3.tf:2`, `f4.tf:2`, `f5.tf:2`, `f6.tf:2`, `f7.tf:2`, `f8.tf:2`, `f9.tf:2` - Order.
  - Fix: Reorder.
- `g.tf` - Other.
  - Fix: Move.

</details>
EOF
  [ "$(rule)" = 6 ] && awk '/^### Findings$/ { on = 1; getline; next } on' "$O/comment.md" | cmp -s - "$TMP/foldm.md"
}
ordinary_case "collapse: MEDIUM highest stays in full, LOW folds with its Fix lines, byte for byte" t_fold_medium
n=0
{ for i in 1 2 3 4 5 6 7 8 9 10 11; do f structure.argument-order LOW "f$i.tf" 1 "L$i." "F."; done; } | list allow > /dev/null
if ordinary_cases; then
  render "$TMP/allow.json"
  check "collapse: over 10 findings all LOW stay in full" "$([ "$(rule)" = 7 ] && ! grep -q '<details><summary><code>' "$O/comment.md" && [ "$(grep -c '^- `structure.argument-order` (11):$' "$O/comment.md")" = 1 ]; echo $?)"
fi

# --- Every fixed line of sections 5 and 6 at once, the whole body compared.

t_sections() {
  local h c r
  h="$(host s56 '.prefix = "modules/x" | .signals = {threads: "unknown", review_decision: "unknown", mergeability: "fail"}
    | .could_not_run = [{kind: "patch-unavailable", path: "main.tf"}, {kind: "thread-resolution-unknown"},
                        {kind: "prose-truncated"}, {kind: "threads-over-count", count: 3}]
    | .related = {status: "too-many", open_unlinked: [], sidebar_not_read: false}')"
  c="$(checks s56 unknown '.check_runs = [] | .own_jobs_dropped = 1 | .own_jobs_unreadable = true')"
  r="$(runf s56 '.verify_gaps = [{dir: "examples/complete", reason: "init failed"}]')"
  render "$NONE" "$h" "$c" "$r"
  cat > "$TMP/s56.md" <<'EOF'
The change looks right.

**Rebase needed before merge.**

The branch has a merge conflict, and no finding or other host signal blocks merge, so this review is a comment and requests no changes (ladder rule 3). Some checks could not run, so a maintainer must also check them.

### What to do

To make this mergeable, resolve each checklist item below and push.

- [ ] Rebase the branch on its base branch to resolve the merge conflict.

### Checks that could not run

- The patch of `modules/x/main.tf` was unavailable, so its changes could not be read.
- Review thread resolution: the thread query was unavailable, so review comments were grouped by reply instead. Whether the open threads are resolved is unknown.
- Quoted prose was truncated, so part of the discussion was not read.
- 3 review thread comments over the count did not reach the review.
- Verification of `examples/complete`: `init` failed.

### Pull request state

Checks: unknown. Not mergeable. Review decision: unknown. Thread resolution: unknown.

Related issues exceed 10, so closing keywords were not checked.

Checks: the jobs of the host's own workflow runs excluded.

Checks: the host's own jobs could not be read.
EOF
  cmp -s "$O/comment.md" "$TMP/s56.md"
}
ordinary_case "sections 5 and 6: every fixed line, the whole body byte for byte" t_sections

# --- The fixed strings: comment-format.md, Host Render Strings, equals the script's table.

t_table() {
  awk '/^## Host Render Strings$/ { on = 1; next } on && /^## / { exit } on && /^\| `/' "$CF" |
    jq -R -s 'split("\n") | map(select(length > 0)
      | capture("^\\| `(?<key>[^`]+)` \\| (?<value>.*) \\|$")) | from_entries' > "$TMP/doc-texts.json" &&
  jq -e -n -L "$(dirname "$RCU")" --slurpfile d "$TMP/doc-texts.json" \
    'include "render-comment"; ($d[0] | length) > 30 and $d[0] == texts' > /dev/null 2>&1
}
ordinary_case "strings: the Host Render Strings table equals the script's strings" t_table

# The reviewer writes short by default: the length targets, the COMPACT caps below, are stated
# word for word in the findings schema and in the caller instruction of the handover.
LT='Write short: a `summary` of at most 200 characters and a `suggested_fix` of at most 250, or at most 600 for a `needs decision:` fix, one clause per option. The hard caps stay 500 and 600. A finding over the short targets is valid; the comment then renders in STANDARD.'
t_targets_stated() {
  awk '/^## Length Targets$/ { on = 1; next } on && /^## / { exit } on' \
    "$SRC/.agents/skills/terraform-module-reviewer/references/findings-schema.md" | grep -qF -- "$LT" &&
    awk '/^## Handover$/ { on = 1; next } on && /^## / { exit } on' "$REF/github-io.md" | grep -F -- "$LT" > /dev/null
}
ordinary_case "strings: the length targets are stated in the findings schema and the handover" t_targets_stated
# Text over a COMPACT cap renders STANDARD, never a refusal: the script prints the fallback line,
# and SKILL.md Step 10, the handover and Tiers state it.
FALLBACK='rendered STANDARD, over the COMPACT limits:'
t_fallback_stated() {
  grep -qF -- '"rendered STANDARD, \(.)"' "$RCU" &&
    grep -F -- '- **Step 10 - Render.**' "$STEPS" | grep -qF -- "\`$FALLBACK" &&
    awk '/^## Handover$/ { on = 1; next } on && /^## / { exit } on' "$REF/github-io.md" | grep -F -- "\`$FALLBACK" > /dev/null &&
    awk '/^## Tiers$/ { on = 1; next } on && /^## / { exit } on' "$CF" | grep -qF -- "\`$FALLBACK"
}
ordinary_case "strings: the COMPACT fallback line is stated in SKILL.md Step 10, the handover and Tiers" t_fallback_stated

# --- Leak scan: a match blocks every file and says what matched and where.

t_leak_path() {
  render "$(one structure.grouping LOW a.tf 1 "See /home/alice/src/x for details." "F.")"
  [ "$ST" = 1 ] && empty_out && printf '%s' "$MSG" | grep -qF 'leak scan: /home/ in finding F-'
}
if ordinary_cases; then
  t_leak_path; check "leak scan: an absolute path in a summary blocks the render" $?
  render "$NONE" "" "" "" "$(printf 'Built in %s.\n' "$TMP/rundir/clone" > "$TMP/a-run.txt"; echo "$TMP/a-run.txt")"
  check "leak scan: the run directory in the assessment" "$([ "$ST" = 1 ] && empty_out && printf '%s' "$MSG" | grep -qF 'the run directory in the assessment'; echo $?)"
  render "$(one structure.grouping LOW a.tf 1 "Token ghp_abc in a comment." "F.")"
  check "leak scan: a token shape" "$([ "$ST" = 1 ] && empty_out; echo $?)"
fi
FAKE_SERVICE_TOKEN=s3cr3tvalue-0123456789
export FAKE_SERVICE_TOKEN
if ordinary_cases; then
  render "$(one structure.grouping LOW a.tf 1 "S." "Set it to s3cr3tvalue-0123456789.")"
  check "leak scan: the value of a secret-named variable, by name only" "$([ "$ST" = 1 ] && empty_out && printf '%s' "$MSG" | grep -qF 'the value of FAKE_SERVICE_TOKEN' && ! printf '%s' "$MSG" | grep -qF 's3cr3tvalue'; echo $?)"
fi
unset FAKE_SERVICE_TOKEN
AK="$(one structure.grouping LOW a.tf 1 "Key AKIAABCDEFGHIJKLMNOP seen." "F.")"
if ordinary_cases; then
  render "$AK"
  check "leak scan: a credential shape passes when no plan pass ran" "$([ "$ST" = 0 ]; echo $?)"
  render "$AK" "" "" "$(runf plan '.plan_ran = true')"
  check "leak scan: a credential shape blocks after a plan pass" "$([ "$ST" = 1 ] && empty_out; echo $?)"
  render "$(one structure.grouping LOW a.tf 1 "See /home/runner." "F.")" "$(host tmpref '.related = {status: "ok", open_unlinked: ["a/b#1"], sidebar_not_read: false}')"
  check "leak scan: the source is the finding, not the host records" "$(printf '%s' "$MSG" | grep -qF 'in finding F-'; echo $?)"
fi

# --- At-mentions: wrapped outside code spans, left alone inside them.

t_mention() {
  printf 'Thanks to @alice.\n' > "$TMP/a-at.txt"
  render "$(one structure.grouping LOW a.tf 1 'Ask @octo-org/team, not `@kept` or ``a @b``.' "F.")" "" "" "" "$TMP/a-at.txt"
  [ "$ST" = 0 ] && grep -qxF 'Thanks to `@alice`.' "$O/comment.md" \
    && grep -qF 'Ask `@octo-org/team`, not `@kept` or ``a @b``.' "$O/comment.md"
}
if ordinary_cases; then
  t_mention; check "at-mention: bare mentions wrapped, spans untouched" $?
  render "$(one structure.grouping LOW a.tf 1 'An odd ` backtick and @x.' "F.")"
  check "at-mention: a mention a wrap cannot neutralize blocks the render" "$([ "$ST" = 1 ] && empty_out; echo $?)"
fi

# --- Location links (comment-format.md, Location links): --links turns each location into a link to
# the file at the head; without it the location stays a plain code span.

LINKF="$(one structure.grouping LOW sub/a.tf 12 'Summary.' 'Fix.')"
if ordinary_cases; then
  render "$LINKF"
  check "links: off by default, the location is a plain code span" "$(grep -qF -- '- `structure.grouping` - `sub/a.tf:12` - Summary.' "$O/comment.md"; echo $?)"
  render "$LINKF" "" "" "" "" --links
  check "links: --links links a location to the file and line at the head" "$([ "$ST" = 0 ] && grep -qF -- "[\`sub/a.tf:12\`](https://github.com/example/terraform-aws-thing/blob/$HEAD/sub/a.tf#L12)" "$O/comment.md"; echo $?)"
  render "$(one structure.grouping LOW sub/a.tf null 'Summary.' 'Fix.')" "" "" "" "" --links
  check "links: a finding with no line links to the file without a fragment" "$(grep -qF -- "[\`sub/a.tf\`](https://github.com/example/terraform-aws-thing/blob/$HEAD/sub/a.tf)" "$O/comment.md"; echo $?)"
  render "$(one structure.grouping LOW 'sub/a b.tf' 3 'Summary.' 'Fix.')" "" "" "" "" --links
  check "links: a path outside the allowed set stays a plain code span" "$(grep -qF -- '`sub/a b.tf:3`' "$O/comment.md" && ! grep -qF -- 'blob/' "$O/comment.md"; echo $?)"
  render "$(one structure.grouping LOW . null 'Summary.' 'Fix.')" "" "" "" "" --links
  check "links: the module root stays a plain code span" "$(grep -qF -- '- `structure.grouping` - `.` - Summary.' "$O/comment.md" && ! grep -qF -- 'blob/' "$O/comment.md"; echo $?)"
  render "$LINKF" "$(host badrepo '.repo = "a b/c"')" "" "" "" --links
  check "links: a repository outside owner/name is refused by the host.json check" "$([ "$ST" = 2 ] && printf "%s" "$MSG" | grep -qF "host.json is not valid"; echo $?)"
fi

# --- Refused inputs: exit 2 and nothing written.

refused() { # name, render args...
  local name="$1"; shift
  render "$@"
  check "refused: $name" "$([ "$ST" = 2 ] && empty_out; echo $?)"
}
GOOD="$(f structure.grouping LOW a.tf 1 "S." "F.")"
bad() { printf '%s\n' "$GOOD" | jq -c "$1" | jq -s . > "$TMP/bad-$2.json"; echo "$TMP/bad-$2.json"; }
printf 'not json' > "$TMP/notjson.json"
if ordinary_cases; then
  refused "findings that are not JSON" "$TMP/notjson.json"
fi
printf '[]\n[]\n' > "$TMP/two.json"
if ordinary_cases; then
  refused "two JSON values" "$TMP/two.json"
fi
printf '{}' > "$TMP/obj.json"
if ordinary_cases; then
  refused "findings that are not an array" "$TMP/obj.json"
  refused "an unknown key" "$(bad '.extra = 1' key)"
  refused "no source" "$(bad 'del(.source)' nosrc)"
  refused "a source outside the list" "$(bad '.source = "model"' src)"
  refused "a bad id" "$(bad '.id = "X-1"' id)"
  refused "a bad severity" "$(bad '.severity = "INFO"' sev)"
  refused "a bad rule_id" "$(bad '.rule_id = "style.x"' rule)"
  refused "a review rule at CRITICAL" "$(bad '.rule_id = "review.check-not-run" | .severity = "CRITICAL" | .source = "host" | .subject = "compat.x@.:a"' revcrit)"
  refused "a disputed note above LOW" "$(bad '.rule_id = "review.tool-disputed" | .severity = "MEDIUM"' disp)"
  refused "an absolute path" "$(bad '.file = "/etc/passwd"' abs)"
  refused "a .. segment" "$(bad '.file = "a/../../b.tf"' dotdot)"
  refused "a backtick in a path" "$(bad '.file = "a`b.tf"' tick)"
  refused "a line of 0" "$(bad '.line = 0' line)"
  refused "a newline in a summary" "$(bad '.summary = "a\nb"' nl)"
  refused "an empty fix" "$(bad '.suggested_fix = ""' fix)"
  refused "a summary over 500 characters" "$(bad '.summary = ("a" * 501)' sumbig)"
  refused "a fix over 600 characters" "$(bad '.suggested_fix = ("a" * 601)' fixbig)"
  refused "a tool finding with no subject" "$(bad '.source = "tool"' toolsub)"
  refused "a tool finding under a review rule" "$(bad '.source = "tool" | .subject = ".:a" | .rule_id = "review.check-not-run"' toolrev)"
  refused "a candidate_id with no confirmed_by" "$(bad '.candidate_id = "C-001" | .subject = ".:a"' pair)"
  refused "an llm finding confirmed by small" "$(bad '.candidate_id = "C-001" | .confirmed_by = "small" | .subject = ".:a"' llmsmall)"
  refused "a host check-not-run with a plain subject" "$(bad '.source = "host" | .rule_id = "review.check-not-run" | .subject = ".:a"' hostsub)"
  refused "a host fallback with no candidate_id" "$(bad '.source = "host" | .subject = ".:a"' hostcand)"
fi
printf '%s\n%s\n' "$GOOD" "$GOOD" | jq -s . > "$TMP/dup.json"
if ordinary_cases; then
  refused "a duplicate id" "$TMP/dup.json"
fi
G="$(printf '%s\n' "$GOOD" | list good)"
if ordinary_cases; then
  refused "host.json for another head" "$G" "$(host other '.head_sha = "89abcdef0123456789abcdef0123456789abcdef"')"
  refused "host.json with an extra key" "$G" "$(host extra '.extra = 1')"
  refused "a coverage class that does not match its list" "$G" "" "" "$(runf cov-bad1 '.coverage = {class: "complete", inert: false, unplanned: [{dir: "examples/a", reason: "budget"}]}')"
  refused "an unplanned reason outside the list" "$G" "" "" "$(runf cov-bad2 '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "flaky"}]}')"
  refused "a bare environment reason" "$G" "" "" "$(runf cov-bad4 '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "environment"}]}')"
  refused "an environment reason with text of its own" "$G" "" "" "$(runf cov-bad5 '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "environment (AccessDenied for x)"}]}')"
  refused "a run file without coverage" "$G" "" "" "$(runf cov-bad3 'del(.coverage)')"
  refused "a run file with an unknown reason" "$G" "" "" "$(runf badreason '.verify_gaps = [{dir: "examples/a", reason: "flaky"}]')"
  refused "a run file with an extra key" "$G" "" "" "$(runf extra '.extra = true')"
  refused "a run file with a negative count" "$G" "" "" "$(runf neg '.counts["conversation-claims-unread"] = -1')"
fi
t_partial_counts() { render "$G" "" "" "$(runf partial 'del(.counts["conversation-claims-unread"])')"; [ "$ST" = 2 ] && empty_out; }
if ordinary_cases; then
  t_partial_counts; check "refused: a run file with a count missing" $?
  refused "a run file with empty counts" "$G" "" "" "$(runf emptycounts '.counts = {}')"
fi

# --- The review budget (review-run-details.md, Review Budget): the changed files the reviewer was not
# handed are a rule 4 unknown, never an approval, listed in section 5 as data, the first 100 by name.
SKIPPED='["modules/a/main.tf", "wrappers/a/main.tf"]'
t_skipped() {
  render "$(one structure.grouping LOW a.tf 1 "S." "F.")" "" "" "$(runf skipped ".skipped_files = $SKIPPED")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "not approved COMMENT" ] && [ "$(rule)" = 4 ] &&
    grep -qxF -- "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["rationale-4-skipped"]')" "$O/comment.md" &&
    awk '/^### Checks that could not run$/ { on = 1; next } on && /^### / { exit } on' "$O/comment.md" |
      cmp -s - <(printf '%s\n' '' '- 2 changed files were over the review budget and were not reviewed:' '  - `modules/`: 1 file' '    - `modules/a/main.tf`' '  - `wrappers/`: 1 file' '    - `wrappers/a/main.tf`')
}
if ordinary_cases; then
  t_skipped; check "budget: skipped files with a LOW finding are inconclusive at rule 4, section 5 golden" $?
  # Beside an unread thread resolution, the What to do section counts the list as one gap.
  render "$(one structure.grouping LOW a.tf 1 "S." "F.")" "$(host skipped-tu '.signals.threads = "unknown"')" "" "$TMP/run-skipped.json"
  check "budget: the skipped list counts once among the gaps of What to do" "$([ "$ST" = 0 ] && grep -qxF -- '- 1 check could not run; see Checks that could not run.' "$O/comment.md"; echo $?)"
fi
# Beside a cause of the COMPACT table, no AWS profile named, the skipped files are a cause outside it:
# the body is STANDARD and section 5 lists them. Without them the same run is COMPACT.
NOPLAN='.examples = {count: 1, skipped: 0, validated: 1} | .coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}]}'
t_skipped_clean() { render "$NONE" "" "" "$(runf skipped-clean "$NOPLAN | .skipped_files = $SKIPPED")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && printf '%s' "$MSG" | grep -q ', tier STANDARD$' && grep -qxF '    - `wrappers/a/main.tf`' "$O/comment.md"; }
if ordinary_cases; then
  render "$NONE" "" "" "$(runf noplan-compact "$NOPLAN")"
  check "budget: the control run without skipped files is COMPACT" "$([ "$ST" = 0 ] && printf '%s' "$MSG" | grep -q ', tier COMPACT$'; echo $?)"
  t_skipped_clean; check "budget: skipped files beside a COMPACT cause are inconclusive and STANDARD" $?
  render "$NONE" "" "" "$(runf skipped-hostile '.skipped_files = ["a b.tf", "$(touch x).tf", "@user.tf", "c\\d.tf", "ok.tf"]')"
  check "budget: a skipped name outside the allowlist, a backslash included, is withheld, never a bare mention" "$([ "$ST" = 0 ] && [ "$(grep -cxF '    - name withheld' "$O/comment.md")" = 4 ] && grep -qxF '    - `ok.tf`' "$O/comment.md" && grep -qxF '  - the module root: 5 files' "$O/comment.md" && ! grep -qF '@user' "$O/comment.md"; echo $?)"
  render "$NONE" "" "" "$(runf skipped-many '.skipped_files = [range(130) | "f\(.).tf"]')"
  check "budget: 130 skipped files list the first 100 and the count of the rest" "$([ "$ST" = 0 ] && [ "$(grep -c '^    - `f[0-9]*\.tf`$' "$O/comment.md")" = 100 ] && grep -qxF -- '- 130 changed files were over the review budget and were not reviewed:' "$O/comment.md" && grep -qxF -- '    - and 30 more.' "$O/comment.md"; echo $?)"
fi
# By top-level directory: 22 directories of 6 files; 20 shown, the 100 names going round them, so
# each shows 5 and the count of its last; the files of the other two are counted.
t_skipped_groups() {
  render "$NONE" "" "" "$(runf skipped-groups '.skipped_files = [range(22) as $d | range(6) as $i | "d\($d + 10)/f\($i).tf"]')"
  [ "$ST" = 0 ] && [ "$(grep -c '^  - `d[0-9]*/`: 6 files$' "$O/comment.md")" = 20 ] &&
    [ "$(grep -c '^    - `d[0-9]*/f[0-9]\.tf`$' "$O/comment.md")" = 100 ] && [ "$(grep -cxF '    - and 1 more.' "$O/comment.md")" = 20 ] &&
    grep -qxF '    - `d29/f4.tf`' "$O/comment.md" && ! grep -qF 'd30/' "$O/comment.md" &&
    grep -qxF -- '  - 12 more files in other top-level directories.' "$O/comment.md"
}
# At most 100 files: every directory and every file named, past 20 directories too.
if ordinary_cases; then
  render "$NONE" "" "" "$(runf skipped-dirs '.skipped_files = [range(25) | "d\(. + 10)/f.tf"]')"
  check "budget: 25 skipped files in 25 directories are all named" \
    "$([ "$ST" = 0 ] && [ "$(grep -c '^  - `d[0-9]*/`: 1 file$' "$O/comment.md")" = 25 ] && [ "$(grep -c '^    - `d[0-9]*/f\.tf`$' "$O/comment.md")" = 25 ] &&
       ! grep -qF 'other top-level directories' "$O/comment.md"; echo $?)"
  t_skipped_groups; check "budget: the skipped list by top-level directory, 20 shown with a count each, the 100 names going round them" $?
fi
# Past 20 directories the files outside the module root keep their own line, after the count of the rest.
t_skipped_outside_cap() {
  render "$NONE" "$(host skipped-ocap '.prefix = "m/x"')" "" "$(runf skipped-ocap '.skipped_files = ([range(25) as $d | range(5) as $i | "m/x/d\($d + 10)/f\($i).tf"] + ["m/x/main.tf", ".github/workflows/release.yml", "m/y/main.tf"])')"
  [ "$ST" = 0 ] && awk '/^### Checks that could not run$/ { on = 1; next } on && /^### / { exit } on' "$O/comment.md" | grep -v '^$' | tail -n 4 |
    cmp -s - <(printf '%s\n' '  - 30 more files in other top-level directories.' '  - outside the module root: 2 files' '    - `.github/workflows/release.yml`' '    - `m/y/main.tf`')
}
SKIPPED_PREFIX="$(runf skipped-prefix '.skipped_files = ["sub/b.tf", "modules/x/sub/a.tf", "modules/x/main.tf"]')"
if ordinary_cases; then
  t_skipped_outside_cap; check "budget: past 20 directories the files outside the module root keep their own line" $?
  render "$NONE" "$(host skipped-prefix '.prefix = "modules/x"')" "" "$SKIPPED_PREFIX"
fi
t_skipped_prefix() { render "$NONE" "$(host skipped-prefix '.prefix = "modules/x"')" "" "$SKIPPED_PREFIX"
  awk '/^### Checks that could not run$/ { on = 1; next } on && /^### / { exit } on' "$O/comment.md" |
    cmp -s - <(printf '%s\n' '' '- 3 changed files were over the review budget and were not reviewed:' '  - the module root: 1 file' '    - `modules/x/main.tf`' '  - `sub/`: 1 file' '    - `modules/x/sub/a.tf`' '  - outside the module root: 1 file' '    - `sub/b.tf`'); }
if ordinary_cases; then
  check "budget: with a module root prefix the directories are under the module root, its own files first, a file outside it in its own group last" \
    "$([ "$ST" = 0 ] && awk '/^### Checks that could not run$/ { on = 1; next } on && /^### / { exit } on' "$O/comment.md" |
       cmp -s - <(printf '%s\n' '' '- 3 changed files were over the review budget and were not reviewed:' '  - the module root: 1 file' '    - `modules/x/main.tf`' '  - `sub/`: 1 file' '    - `modules/x/sub/a.tf`' '  - outside the module root: 1 file' '    - `sub/b.tf`'); echo $?)"
  ladder "a known MEDIUM beside skipped files still blocks" "block REQUEST_CHANGES" 6 "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")" "" "" "$TMP/run-skipped.json"
  refused "a run file with an empty skipped list" "$G" "" "" "$(runf skipped-empty '.skipped_files = []')"
  refused "a run file with a skipped path that is not plain" "$G" "" "" "$(runf skipped-ctl '.skipped_files = ["a\nb.tf"]')"
  refused "a run file with a skipped path twice" "$G" "" "" "$(runf skipped-dup '.skipped_files = ["a.tf", "a.tf"]')"
fi
printf 'Caf\303\251 change.\n' > "$TMP/a-utf8.txt"
if ordinary_cases; then
  refused "a non-ASCII assessment" "$G" "" "" "" "$TMP/a-utf8.txt"
fi
printf '  \n' > "$TMP/a-blank.txt"
if ordinary_cases; then
  refused "a blank assessment" "$G" "" "" "" "$TMP/a-blank.txt"
  head -c 5000 /dev/zero | tr '\0' a > "$TMP/a-big.txt"; refused "an assessment over the cap" "$G" "" "" "" "$TMP/a-big.txt"
fi
assess() { printf "$2" > "$TMP/a-$1.txt"; echo "$TMP/a-$1.txt"; } # name, printf format
ASSESS_HEADING="$(assess head 'Fine.\n### Findings\n')"
ASSESS_SETEXT="$(assess setext 'Good to merge\n===\n')"
ASSESS_THREE="$(assess three 'One.\n\nTwo.\n\nThree.\n')"
if ordinary_cases; then
  refused "an assessment line that is a heading" "$G" "" "" "" "$ASSESS_HEADING"
  refused "an assessment line that fakes the verdict line" "$G" "" "" "" "$(assess bold '**Good to merge.**\n')"
  refused "an assessment line of HTML" "$G" "" "" "" "$(assess html 'Fine.\n<details>\n')"
  refused "an assessment line that is a list item" "$G" "" "" "" "$(assess list 'Fine.\n- `structure.grouping` - `a.tf` - x\n')"
  refused "an assessment line that underlines a setext heading" "$G" "" "" "" "$ASSESS_SETEXT"
  refused "an assessment line that is a quote" "$G" "" "" "" "$(assess quote 'Fine.\n> quoted\n')"
  refused "an assessment line that is a table row" "$G" "" "" "" "$(assess table 'Fine.\n| a | b |\n')"
  refused "an assessment of three paragraphs" "$G" "" "" "" "$ASSESS_THREE"
  { head -c 701 /dev/zero | tr '\0' a; echo; } > "$TMP/a-long.txt"; refused "an assessment over 700 characters" "$G" "" "" "" "$TMP/a-long.txt"
  { head -c 400 /dev/zero | tr '\0' a; printf '\n\n'; head -c 301 /dev/zero | tr '\0' b; echo; } > "$TMP/a-long2.txt"; refused "an assessment of two paragraphs over 700 characters in all" "$G" "" "" "" "$TMP/a-long2.txt"
  { head -c 400 /dev/zero | tr '\0' a; printf '\n\n'; head -c 300 /dev/zero | tr '\0' b; echo; } > "$TMP/a-edge.txt"; render "$G" "" "" "" "$TMP/a-edge.txt"
  check "assessment: 700 characters in two paragraphs are accepted" "$([ "$ST" = 0 ]; echo $?)"
  render "$G" "" "" "" "$(assess two 'First paragraph.\nSame paragraph.\n\nSecond paragraph.\n')"
  check "assessment: two paragraphs are accepted" "$([ "$ST" = 0 ]; echo $?)"
fi
ln -s "$G" "$TMP/link.json"
if ordinary_cases; then
  refused "a findings symbolic link" "$TMP/link.json"
fi
mkdir -p "$TMP/held"; touch "$TMP/held/result.json.tmp"
if ordinary_cases; then
  MSG="$(bash "$RCU" --head "$HEAD" --findings "$G" --host "$HOST" --checks "$CHK" --run "$RUNF" --assessment "$ASSESS" --run-dir "$TMP/rundir" --out "$TMP/held" 2>&1)"
  check "refused: an output directory that holds a file already" "$([ $? = 2 ] && [ "$(ls -A "$TMP/held")" = result.json.tmp ]; echo $?)"
fi
mkdir -p "$TMP/rundir/out"
if ordinary_cases; then
  MSG="$(bash "$RCU" --head "$HEAD" --findings "$G" --host "$HOST" --checks "$CHK" --run "$RUNF" --assessment "$ASSESS" --run-dir "$TMP/rundir" --out "$TMP/rundir/out" 2>&1)"
  check "refused: an output directory in the run directory" "$([ $? = 2 ] && [ -z "$(ls -A "$TMP/rundir/out")" ]; echo $?)"
  MSG="$(bash "$RCU" --head "$HEAD" --findings "$G" --host "$HOST" --checks "$CHK" --run "$RUNF" --assessment "$ASSESS" --run-dir "$TMP/rundir" --out "$TMP/missing" 2>&1)"
  check "refused: a missing output directory" "$([ $? = 2 ] && [ ! -e "$TMP/missing" ]; echo $?)"
  refused "an unknown argument" "$G" "" "" "" "" --extra
  MSG="$(bash "$RCU" --head abc --findings "$G" 2>&1)"; check "refused: a head that is not a SHA" "$([ $? = 2 ]; echo $?)"
fi

RUN150C="$(runf manycov '.coverage = {class: "none", inert: false, unplanned: [range(150) | {dir: "examples/e\(.)", reason: "budget"}]}')"
if ordinary_cases; then
  render "$G" "" "" "$RUN150C"
  [ "$ST" = 0 ] && grep -qxF -- '- 150 examples were not planned: budget.' "$O/comment.md" && [ "$(grep -c -e '^  - `examples/e[0-9]*`$' "$O/comment.md")" = 100 ] &&
    grep -qxF -- '- 50 more examples that were not planned are not listed.' "$O/comment.md"
  check "coverage: more than 100 unplanned examples render the first 100 and a count of the rest" $?
fi

# --- More than 100 verification gaps: all count for the verdict, section 5 lists the first 100
# and one line with the count of the rest.
RUN150="$(runf many '.verify_gaps = [range(150) | {dir: "examples/e\(.)", reason: "init failed"}]')"
t_many_gaps() {
  render "$G" "" "" "$RUN150"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(grep -c -e '^- Verification of `examples/e[0-9]*`: `init` failed\.$' "$O/comment.md")" = 100 ] &&
    grep -qxF -- '- Verification of `examples/e99`: `init` failed.' "$O/comment.md" && ! grep -qF 'examples/e100`' "$O/comment.md" &&
    grep -qxF -- '- 50 more example directories with a check that could not run are not listed.' "$O/comment.md"
}
if ordinary_cases; then
  t_many_gaps; check "more than 100 verification gaps render the first 100 and a count of the rest" "$?"
fi

# --- What to do (comment-format.md, What to Do) and the Fix block of grouping rule 7.

# todo_is name, expected lines...: the What to do section of the last render, byte for byte.
todo_is() { local name="$1"; shift; check "what to do: $name" "$([ "$ST" = 0 ] && todo | cmp -s - <(printf '%s\n' "$@"); echo $?)"; }
LEAD_BLOCK='To make this mergeable, resolve each checklist item below and push.'
LEAD_4='This review is incomplete, so a later run may add items. The items below are known.'
LEAD_7='Nothing blocks merge. The items below are optional.'
LEAD_0='This change is breaking. Merge it in the next major release. To merge it sooner, restore compatibility with the fixes named below. Any checklist items below also block merge.'
GEN='Documentation tables are generated. After the edits above, run `pre-commit run -a` and commit the result. Do not edit them by hand.'

# Pull request 88 of terraform-aws-modules/terraform-aws-cloudwatch: six MEDIUM findings of one
# rule, rule 6, a Fix block, and five fixes that name generated content. The assessment is pinned.
pr88() { # example directory, old floor, "three times " or "", what goes stale
  f structure.version-floor-understated MEDIUM "examples/$1/versions.tf" 7 \
    "This example declares hashicorp/aws >= $2 while the modules/log-group it calls $3now declares >= 6.25, so the example states a lower floor than its callee; the two sets still intersect, so it initializes." \
    "In the terraform block of examples/$1/versions.tf, set required_providers.aws version to \">= 6.25\", the floor modules/log-group declares, per code-conventions.md \"A caller does not declare less than what it calls\". Generated content made stale: $4"
}
t_pr88() {
  { pr88 complete-log-metric-filter-and-alarm 5.81 "" "the terraform-docs region of examples/complete-log-metric-filter-and-alarm/README.md."
    pr88 log-account-policy 5.81 "three times " "the terraform-docs region of examples/log-account-policy/README.md."
    pr88 log-anomaly-detector 5.81 "" "the terraform-docs region of examples/log-anomaly-detector/README.md."
    pr88 log-group-with-data-protection-policy 5.0 "three times " "the terraform-docs region of examples/log-group-with-data-protection-policy/README.md."
    pr88 log-subscription-filter 5.81 "" "none, the directory has no README.md."
    pr88 query-definition 5.81 "" "the terraform-docs region of examples/query-definition/README.md."
  } | list pr88 > /dev/null
  printf '%s\n' 'The change adds `deletion_protection_enabled` to `modules/log-group` and `wrappers/log-group`, and the pass-through, the wrapper line and the generated docs match the code. The `>= 6.25` floor is declared as breaking and names the new floor. What is missing is the same floor in the six examples that call `modules/log-group`. `terraform validate` passed in `examples/log-group-with-log-stream` with the providers this change declares, and a `plan` of that example planned: 7 to add, 0 to change, 0 to destroy.' > "$TMP/assess-88.txt"
  render "$TMP/pr88.json" "" "" "" "$TMP/assess-88.txt"
  cat > "$TMP/pr88.md" <<'EOF'
The change adds `deletion_protection_enabled` to `modules/log-group` and `wrappers/log-group`, and the pass-through, the wrapper line and the generated docs match the code. The `>= 6.25` floor is declared as breaking and names the new floor. What is missing is the same floor in the six examples that call `modules/log-group`. `terraform validate` passed in `examples/log-group-with-log-stream` with the providers this change declares, and a `plan` of that example planned: 7 to add, 0 to change, 0 to destroy.

**Changes requested before merge.**

Six MEDIUM findings are open. Any MEDIUM finding blocks merge (ladder rule 6).

### What to do

To make this mergeable, resolve each checklist item below and push.

- [ ] `structure.version-floor-understated` (6): apply the Fix at `examples/complete-log-metric-filter-and-alarm/versions.tf:7`, `examples/log-account-policy/versions.tf:7`, `examples/log-anomaly-detector/versions.tf:7`, `examples/log-group-with-data-protection-policy/versions.tf:7`, `examples/log-subscription-filter/versions.tf:7`, `examples/query-definition/versions.tf:7`.
- [ ] Documentation tables are generated. After the edits above, run `pre-commit run -a` and commit the result. Do not edit them by hand.

### Findings

**MEDIUM**

- `structure.version-floor-understated` (6):
  - `examples/complete-log-metric-filter-and-alarm/versions.tf:7` - This example declares hashicorp/aws >= 5.81 while the modules/log-group it calls now declares >= 6.25, so the example states a lower floor than its callee; the two sets still intersect, so it initializes.
  - `examples/log-account-policy/versions.tf:7` - This example declares hashicorp/aws >= 5.81 while the modules/log-group it calls three times now declares >= 6.25, so the example states a lower floor than its callee; the two sets still intersect, so it initializes.
  - `examples/log-anomaly-detector/versions.tf:7` - This example declares hashicorp/aws >= 5.81 while the modules/log-group it calls now declares >= 6.25, so the example states a lower floor than its callee; the two sets still intersect, so it initializes.
  - `examples/log-group-with-data-protection-policy/versions.tf:7` - This example declares hashicorp/aws >= 5.0 while the modules/log-group it calls three times now declares >= 6.25, so the example states a lower floor than its callee; the two sets still intersect, so it initializes.
  - `examples/log-subscription-filter/versions.tf:7` - This example declares hashicorp/aws >= 5.81 while the modules/log-group it calls now declares >= 6.25, so the example states a lower floor than its callee; the two sets still intersect, so it initializes.
  - `examples/query-definition/versions.tf:7` - This example declares hashicorp/aws >= 5.81 while the modules/log-group it calls now declares >= 6.25, so the example states a lower floor than its callee; the two sets still intersect, so it initializes.

<details><summary>Fix for each location (6)</summary>

- `examples/complete-log-metric-filter-and-alarm/versions.tf:7` - Fix: In the terraform block of examples/complete-log-metric-filter-and-alarm/versions.tf, set required_providers.aws version to ">= 6.25", the floor modules/log-group declares, per code-conventions.md "A caller does not declare less than what it calls". Generated content made stale: the terraform-docs region of examples/complete-log-metric-filter-and-alarm/README.md.
- `examples/log-account-policy/versions.tf:7` - Fix: In the terraform block of examples/log-account-policy/versions.tf, set required_providers.aws version to ">= 6.25", the floor modules/log-group declares, per code-conventions.md "A caller does not declare less than what it calls". Generated content made stale: the terraform-docs region of examples/log-account-policy/README.md.
- `examples/log-anomaly-detector/versions.tf:7` - Fix: In the terraform block of examples/log-anomaly-detector/versions.tf, set required_providers.aws version to ">= 6.25", the floor modules/log-group declares, per code-conventions.md "A caller does not declare less than what it calls". Generated content made stale: the terraform-docs region of examples/log-anomaly-detector/README.md.
- `examples/log-group-with-data-protection-policy/versions.tf:7` - Fix: In the terraform block of examples/log-group-with-data-protection-policy/versions.tf, set required_providers.aws version to ">= 6.25", the floor modules/log-group declares, per code-conventions.md "A caller does not declare less than what it calls". Generated content made stale: the terraform-docs region of examples/log-group-with-data-protection-policy/README.md.
- `examples/log-subscription-filter/versions.tf:7` - Fix: In the terraform block of examples/log-subscription-filter/versions.tf, set required_providers.aws version to ">= 6.25", the floor modules/log-group declares, per code-conventions.md "A caller does not declare less than what it calls". Generated content made stale: none, the directory has no README.md.
- `examples/query-definition/versions.tf:7` - Fix: In the terraform block of examples/query-definition/versions.tf, set required_providers.aws version to ">= 6.25", the floor modules/log-group declares, per code-conventions.md "A caller does not declare less than what it calls". Generated content made stale: the terraform-docs region of examples/query-definition/README.md.

</details>
EOF
  [ "$ST" = 0 ] && [ "$(rule)" = 6 ] && cmp -s "$O/comment.md" "$TMP/pr88.md"
}
ordinary_case "what to do: pull request 88, the whole body byte for byte" t_pr88

HI="$(f structure.docs-contradict-code HIGH a.tf 1 "S." "F." | list wt-hi)"
if ordinary_cases; then
  render "$HI" "" "$(checks wt-fail fail)"
  todo_is "rule 2 and a failing check" '### What to do' '' "$LEAD_BLOCK" '' '- [ ] Fix the failing checks, or re-run them if your change did not cause the failure.' \
    '- [ ] `structure.docs-contradict-code`: apply the Fix at `a.tf:1`.'
  render "$HI" "$(host wt-conflict '.signals.mergeability = "fail" | .unresolved_threads = [{path: "a.tf", line: 1}, {path: "b.tf", line: null}]')"
  todo_is "rule 2, a merge conflict and two open threads" '### What to do' '' "$LEAD_BLOCK" '' '- [ ] Resolve the merge conflict.' \
    '- [ ] Resolve the 2 open review threads.' '- [ ] `structure.docs-contradict-code`: apply the Fix at `a.tf:1`.'
  render "$NONE" "$(host wt-r3 '.signals.mergeability = "fail" | .signals.review_decision = "fail"')" "$(checks wt-r3 fail)"
  todo_is "rule 3 alone, every failing signal in order" '### What to do' '' "$LEAD_BLOCK" '' '- [ ] Fix the failing checks, or re-run them if your change did not cause the failure.' \
    '- [ ] Resolve the merge conflict.' '- [ ] Address the requested changes.'
fi
t_r4() {
  { f review.check-not-run MEDIUM . null "Check B did not run." "no code change: none."
    f structure.grouping LOW a.tf 1 "S." "F. Generated content made stale: the terraform-docs region of README.md."
  } | list wt-r4 > /dev/null
  render "$TMP/wt-r4.json" "$(host wt-r4 '.signals = {threads: "unknown", review_decision: "unknown", mergeability: "unknown"}
      | .could_not_run = [{kind: "prose-truncated"}]')" "$(checks wt-r4 unknown)" \
    "$(runf wt-r4 '.triage = true | .verify_gaps = [{dir: "examples/a", reason: "init failed"}]')"
  [ "$(rule)" = 4 ]
}
if ordinary_cases; then
  t_r4; check "what to do: rule 4 setup" $?
  # The review.* finding is no item of its own: the gaps line counts it, with the could_not_run
  # entry and the example that did not verify.
  todo_is "rule 4 with every unknown, triage and a check-not-run finding" '### What to do' '' "$LEAD_4" '' \
    '- Optional: `structure.grouping` at `a.tf:1`.' "- $GEN" \
    '- This was a triage run. The full review has not run.' '- Check results could not be read or are still running.' \
    '- Review thread resolution could not be read.' '- The reviews could not be read.' '- Mergeability could not be read.' \
    '- 3 checks could not run; see Checks that could not run.'
  render "$(f review.check-not-run LOW . null "Check B did not run." "no code change: none." | list wt-r4c)" "" "$(checks wt-r4c unknown)"
  todo_is "rule 4 with a LOW review finding, counted once and no Optional item" '### What to do' '' "$LEAD_4" '' \
    '- Check results could not be read or are still running.' '- 1 check could not run; see Checks that could not run.'
fi
# Quiet items alone, Optional ones and the gaps line, give way to the action line; a cause
# outside the cause table, here a review.* finding, has no action clause, so no line renders.
t_quiet_other() {
  render "$({ f review.check-not-run LOW . null "Check B did not run." "no code change: none."; f structure.grouping LOW a.tf 1 "S." "F."; } | list wt-r4q)" "" "" \
    "$(runf wt-r4q '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}]}')"
  [ "$(rule)" = 4 ] && [ -z "$(todo)" ] && ! grep -qF 'To get a conclusive review' "$O/comment.md" && grep -qxF '### Findings' "$O/comment.md"
}
ordinary_case "what to do: rule 4 with Optional items and the gaps line alone renders none, and a cause outside the table no action line" t_quiet_other
t_quiet_action() {
  render "$(f structure.grouping LOW a.tf 1 "S." "F." | list wt-r4qa)" "" "" \
    "$(runf wt-r4qa '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}]}')"
  [ "$(rule)" = 4 ] && [ -z "$(todo)" ] && grep -qxF -- '- `structure.grouping` - `a.tf:1` - S.' "$O/comment.md" &&
    sed -n 3,7p "$O/comment.md" | cmp -s - <(printf '%s\n' '**Not approved. A maintainer must check the points below before merge.**' '' 'To get a conclusive review: name an AWS profile.' '' \
      'A check this review needs could not run, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).')
}
ordinary_case "what to do: rule 4 with quiet items and table causes alone: the action line right under the verdict" t_quiet_action
t_r4_threads() { render "$NONE" "$H2"; [ "$(rule)" = 4 ]; }
REVIEW_GROUP="$({ f review.path-missing MEDIUM a.tf null "P." "no code change: none."; f structure.grouping MEDIUM b.tf 2 "S." "F."; } | list wt-rev6)"
if ordinary_cases; then
  t_r4_threads
  todo_is "rule 4, thread resolution unknown is not also counted as a gap" '### What to do' '' "$LEAD_4" '' \
    '- Review thread resolution could not be read.'
  render "$REVIEW_GROUP"
  todo_is "a blocking review group is no item" '### What to do' '' "$LEAD_BLOCK" '' '- [ ] `structure.grouping`: apply the Fix at `b.tf:2`.'
  # A review.* finding alone at a blocking severity leaves no item: the lead stands alone. The
  # ladder invariant does not hold here; comment-format.md, What to Do, names the exception.
  render "$(f review.untrusted-instruction HIGH . null "U." "no code change: none." | list wt-rev2)"
  todo_is "a HIGH review finding alone leaves the lead with no item" '### What to do' '' "$LEAD_BLOCK"
  render "$(f structure.grouping LOW a.tf 1 "S." "F. Generated content made stale: README.md." | list wt-r4b)" "" "" "$(runf wt-r4b '.triage = true')"
  todo_is "rule 4 with no checkbox above it leaves item e a bullet" '### What to do' '' "$LEAD_4" '' \
    '- Optional: `structure.grouping` at `a.tf:1`.' "- $GEN" '- This was a triage run. The full review has not run.'
  render "$(f structure.grouping MEDIUM a.tf 1 "S." "F." | list wt-r5)" "$(host wt-r5 '.unresolved_threads = [{path: "z.tf", line: 2}]')"
  todo_is "rule 5 with one thread and a MEDIUM finding" '### What to do' '' "$LEAD_BLOCK" '' '- [ ] Resolve the open review thread.' \
    '- [ ] `structure.grouping`: apply the Fix at `a.tf:1`.'
  render "$({ f structure.grouping LOW a.tf 1 "S." "F."; f structure.argument-order LOW b.tf null "T." "G."
    f structure.argument-order LOW c.tf 3 "U." "H."; } | list wt-r7)"
  todo_is "rule 7, LOW only, a null line and one and two findings" '### What to do' '' "$LEAD_7" '' \
    '- Optional: `structure.grouping` at `a.tf:1`.' '- Optional: `structure.argument-order` (2) at `b.tf`, `c.tf:3`.'
  render "$({ f structure.grouping LOW a.tf 4 "S." "F."; f structure.grouping LOW a.tf 4 "T." "G."; } | list wt-r7d)"
  todo_is "rule 7, two findings at one location name it once" '### What to do' '' "$LEAD_7" '' \
    '- Optional: `structure.grouping` (2) at `a.tf:4`.'
fi
R0="$({ f compat.type-narrowed CRITICAL a.tf 1 "S." "F. Generated content made stale: the terraform-docs region of README.md."
  f compat.type-narrowed CRITICAL b.tf 2 "T." "G."; f compat.variable-removed HIGH c.tf null "U." "H."
  f structure.grouping LOW d.tf 4 "V." "I."; } | list wt-r0)"
if ordinary_cases; then
  render "$R0"
  todo_is "rule 0, the groups as plain bullets and item e a bullet" '### What to do' '' "$LEAD_0" '' \
    '- `compat.type-narrowed` (2): the Fixes at `a.tf:1`, `b.tf:2` are one way to restore compatibility; see Findings.' \
    '- `compat.variable-removed`: the Fix at `c.tf` is one way to restore compatibility; see Findings.' '- Optional: `structure.grouping` at `d.tf:4`.' "- $GEN"
  render "$R0" "" "$(checks wt-r0 fail)"
  todo_is "rule 0 with a failing check, which makes item e a checkbox" '### What to do' '' "$LEAD_0" '' '- [ ] Fix the failing checks, or re-run them if your change did not cause the failure.' \
    '- `compat.type-narrowed` (2): the Fixes at `a.tf:1`, `b.tf:2` are one way to restore compatibility; see Findings.' \
    '- `compat.variable-removed`: the Fix at `c.tf` is one way to restore compatibility; see Findings.' '- Optional: `structure.grouping` at `d.tf:4`.' "- [ ] $GEN"
fi
R0M="$(jq '. + [{id: "F-900", rule_id: "structure.flag-polarity", severity: "MEDIUM", file: "e.tf", line: 5, summary: "W.", suggested_fix: "J.", source: "llm"}]' "$TMP/wt-r0.json" > "$TMP/wt-r0m.json"; echo "$TMP/wt-r0m.json")"
if ordinary_cases; then
  render "$R0M"
  todo_is "rule 0, a MEDIUM non-compat group is a checkbox and makes item e one" '### What to do' '' "$LEAD_0" '' \
    '- `compat.type-narrowed` (2): the Fixes at `a.tf:1`, `b.tf:2` are one way to restore compatibility; see Findings.' \
    '- `compat.variable-removed`: the Fix at `c.tf` is one way to restore compatibility; see Findings.' '- [ ] `structure.flag-polarity`: apply the Fix at `e.tf:5`.' \
    '- Optional: `structure.grouping` at `d.tf:4`.' "- [ ] $GEN"
  render "$NONE"
  check "what to do: rule 8 renders no section" "$([ "$(rule)" = 8 ] && ! grep -q 'What to do' "$O/comment.md"; echo $?)"
  render "$(f review.tool-disputed LOW a.tf 1 "D." "F. Generated content made stale: README.md." | list wt-r8d)"
  check "what to do: rule 8 with a disputed note renders no section" "$([ "$(rule)" = 8 ] && ! grep -q 'What to do' "$O/comment.md"; echo $?)"
  render "$({ f structure.docs-contradict-code HIGH a.tf 1 "S." "F."; f structure.grouping MEDIUM b.tf 2 "T." "G."
    f structure.grouping MEDIUM c.tf 3 "U." "H."; f structure.argument-order LOW d.tf 4 "V." "I."; } | list wt-mixed)"
  todo_is "mixed blocking and LOW groups under block" '### What to do' '' "$LEAD_BLOCK" '' \
    '- [ ] `structure.docs-contradict-code`: apply the Fix at `a.tf:1`.' '- [ ] `structure.grouping` (2): apply the Fix at `b.tf:2`, `c.tf:3`.' \
    '- Optional: `structure.argument-order` at `d.tf:4`.'
fi
# A group whose every finding is at the module root, `.`, has no place to apply a Fix at: it
# takes the fixed todo-fix-root item. A group with a real location keeps its locations.
t_root_one() {
  render "$({ f scope.boundary MEDIUM . null "S." "F."; f structure.grouping MEDIUM b.tf 2 "T." "G."; } | list wt-root1)"
}
if ordinary_cases; then
  t_root_one
  todo_is "a blocking finding at the module root takes the fixed item" '### What to do' '' "$LEAD_BLOCK" '' \
    '- [ ] Resolve `scope.boundary`: see its Fix under Findings.' '- [ ] `structure.grouping`: apply the Fix at `b.tf:2`.'
  render "$({ f scope.boundary HIGH . null "S." "F."; f scope.boundary HIGH . null "T." "G."; } | list wt-root2)"
  todo_is "two blocking findings at the module root take the fixed item with the count" '### What to do' '' "$LEAD_BLOCK" '' \
    '- [ ] Resolve `scope.boundary` (2): see its Fixes under Findings.'
  render "$(f scope.boundary MEDIUM . null "S." "F." | list wt-root3)" "$(host wt-root3 '.prefix = "modules/x"')"
  todo_is "a module root finding under a module root prefix takes the fixed item" '### What to do' '' "$LEAD_BLOCK" '' \
    '- [ ] Resolve `scope.boundary`: see its Fix under Findings.'
fi
t_root_rule0() {
  render "$({ f compat.type-narrowed CRITICAL a.tf 1 "S." "F."; f compat.claim-contradicts-analysis HIGH . null "T." "no code change: G."; } | list wt-root0)"
}
if ordinary_cases; then
  t_root_rule0
  todo_is "rule 0, a description finding at the module root takes the fixed item" '### What to do' '' "$LEAD_0" '' \
    '- `compat.type-narrowed`: the Fix at `a.tf:1` is one way to restore compatibility; see Findings.' '- [ ] Resolve `compat.claim-contradicts-analysis`: see its Fix under Findings.'
  render "$({ f scope.boundary MEDIUM . null "S." "F."; f scope.boundary MEDIUM a.tf 1 "T." "G."; } | list wt-root4)"
  todo_is "a group with a real location keeps its locations" '### What to do' '' "$LEAD_BLOCK" '' \
    '- [ ] `scope.boundary` (2): apply the Fix at `.`, `a.tf:1`.'
fi

# Commit and repository targets: the host render takes a pull request only, so the rule that
# they carry no What to do section is held in comment-format.md, under each target's heading.
t_targets() {
  awk '/^## A Commit Target$/ { on = 1; next } on && /^## / { exit } on' "$CF" | grep -qF 'No What to do section renders, heading included: it is for a pull request only.' &&
    awk '/^## A Repository Target$/ { on = 1; next } on && /^## / { exit } on' "$CF" | grep -qF 'No What to do section renders either, as for a commit.'
}
ordinary_case "what to do: commit and repository targets render no section" t_targets

# Locations: eight are listed in full, past eight the count of the rest.
locs_case() { # count of findings -> renders one LOW group of that many locations
  local i; for i in $(seq 1 "$1"); do f structure.argument-order LOW "f$i.tf" 1 "S." "F."; done | list "wt-loc$1" > /dev/null
  render "$TMP/wt-loc$1.json"
}
L8='`f1.tf:1`, `f2.tf:1`, `f3.tf:1`, `f4.tf:1`, `f5.tf:1`, `f6.tf:1`, `f7.tf:1`, `f8.tf:1`'
if ordinary_cases; then
  locs_case 8; todo_is "eight locations, all listed" '### What to do' '' "$LEAD_7" '' "- Optional: \`structure.argument-order\` (8) at $L8."
  locs_case 9; todo_is "nine locations, the ninth counted" '### What to do' '' "$LEAD_7" '' "- Optional: \`structure.argument-order\` (9) at $L8, and 1 more."
  locs_case 10; todo_is "ten locations, two counted" '### What to do' '' "$LEAD_7" '' "- Optional: \`structure.argument-order\` (10) at $L8, and 2 more."
fi

# Item e: which phrases add it.
stale_case() { # name, expected 0 (item) or 1 (none), fixes...
  local name="$1" want="$2" i=0 fx; shift 2
  for fx in "$@"; do i=$((i + 1)); f structure.grouping LOW "s$i.tf" 1 "S$i." "$fx"; done | list wt-stale > /dev/null
  render "$TMP/wt-stale.json"
  check "what to do: item e, $name" "$([ "$(rule)" = 7 ] && { todo | grep -qxF -- "- $GEN"; [ $? = "$want" ]; }; echo $?)"
}
if ordinary_cases; then
  stale_case "absent" 1 "Do it."
  stale_case "none at the end" 1 "Do it. Generated content made stale: none"
  stale_case "none." 1 "Do it. Generated content made stale: none."
  stale_case "none, no README" 1 "Do it. Generated content made stale: none, no README.md."
  stale_case "nonempty" 0 "Do it. Generated content made stale: nonempty."
  stale_case "None" 0 "Do it. Generated content made stale: None."
  stale_case "none of" 0 "Do it. Generated content made stale: none of the README.md regions."
  stale_case "two findings, one with a qualifying marker" 0 "Do it. Generated content made stale: none." "Do it. Generated content made stale: the terraform-docs region of README.md."
  stale_case "two findings, neither qualifying" 1 "Do it. Generated content made stale: none." "Do it."
  render "$(f structure.grouping MEDIUM a.tf 1 "S." "F. Generated content made stale: README.md." | list wt-ebox)"
  todo_is "item e as a checkbox under a blocking group" '### What to do' '' "$LEAD_BLOCK" '' '- [ ] `structure.grouping`: apply the Fix at `a.tf:1`.' "- [ ] $GEN"
fi

# The Fix block: two entries keep their Fix lines nested, three move them under the group.
t_fold2() {
  render "$({ f structure.grouping MEDIUM a.tf 1 "A." "Fix A."; f structure.grouping MEDIUM b.tf null "B." "Fix B."; } | list wt-f2)"
  awk '/^### Findings$/ { on = 1; getline; next } on' "$O/comment.md" | cmp -s - <(printf '%s\n' '**MEDIUM**' '' \
    '- `structure.grouping` (2):' '  - `a.tf:1` - A.' '    - Fix: Fix A.' '  - `b.tf` - B.' '    - Fix: Fix B.')
}
ordinary_case "fix block: a group of two entries keeps its Fix lines nested" t_fold2
t_fold3() {
  render "$({ f structure.argument-order MEDIUM z.tf 9 "Z." "Fix Z."
    f structure.grouping MEDIUM a.tf 1 "A." "Fix A."; f structure.grouping MEDIUM b.tf null "B." "Fix B."
    f structure.grouping MEDIUM c.tf 3 "C." "Fix C."; f structure.grouping MEDIUM d.tf 4 "C." "Fix C."
    f structure.flag-polarity MEDIUM e.tf 5 "E." "Fix E."; } | list wt-f3)"
  cat > "$TMP/wt-f3.md" <<'EOF'
### What to do

To make this mergeable, resolve each checklist item below and push.

- [ ] `structure.argument-order`: apply the Fix at `z.tf:9`.
- [ ] `structure.grouping` (4): apply the Fix at `a.tf:1`, `b.tf`, `c.tf:3`, `d.tf:4`.
- [ ] `structure.flag-polarity`: apply the Fix at `e.tf:5`.

### Findings

**MEDIUM**

- `structure.argument-order` - `z.tf:9` - Z.
  - Fix: Fix Z.
- `structure.grouping` (4):
  - `a.tf:1` - A.
  - `b.tf` - B.
  - `c.tf:3`, `d.tf:4` - C.

<details><summary>Fix for each location (4)</summary>

- `a.tf:1` - Fix: Fix A.
- `b.tf` - Fix: Fix B.
- `c.tf:3`, `d.tf:4` - Fix: Fix C.

</details>

- `structure.flag-polarity` - `e.tf:5` - E.
  - Fix: Fix E.
EOF
  awk '/^### What to do$/ { on = 1 } on' "$O/comment.md" | cmp -s - "$TMP/wt-f3.md"
}
ordinary_case "fix block: a group of three entries moves its Fix lines into one block, byte for byte" t_fold3
unfolded() { # name, the third finding's file, summary, fix
  render "$({ f structure.grouping LOW a.tf 1 "A." "Fix A."; f structure.grouping LOW b.tf 2 "B." "Fix B."
    f structure.grouping LOW "$2" 3 "$3" "$4"; } | list wt-unf)"
  check "fix block: $1 renders unfolded" "$([ "$ST" = 0 ] && ! grep -q 'Fix for each location' "$O/comment.md" \
    && [ "$(grep -c '^    - Fix: ' "$O/comment.md")" = 3 ]; echo $?)"
}
if ordinary_cases; then
  unfolded "a fix holding </details>" c.tf "C." 'Close the </details> tag.'
  unfolded "a summary holding <DETAILS" c.tf 'An open <DETAILS block.' "Fix C."
  unfolded "a location holding </details" 'x/</details>.tf' "C." "Fix C."
fi
t_newline() { # a newline cannot pass the input grammar, so the grouping is checked directly
  jq -e -n -L "$REF" --arg s "$(printf 'Two\nlines.')" 'include "render-comment";
    [{id: "F-001", rule_id: "structure.grouping", severity: "LOW", file: "a.tf", line: 1, summary: "A.", suggested_fix: "F1."},
     {id: "F-002", rule_id: "structure.grouping", severity: "LOW", file: "b.tf", line: 1, summary: "B.", suggested_fix: "F2."},
     {id: "F-003", rule_id: "structure.grouping", severity: "LOW", file: "c.tf", line: 1, summary: $s, suggested_fix: "F3."}]
    | findings_md(7; 10; "") | (contains("Fix for each location") | not) and contains("    - Fix: F3.")' > /dev/null
}
ordinary_case "fix block: a newline in a summary renders unfolded" t_newline

# The leak scan and the at-mention step reach the new section.
t_leak_todo() {
  render "$(f structure.grouping MEDIUM a.tf 1 "S." "F." | list wt-leak)" "$(host wt-leak '.prefix = "x/home/y"')"
  [ "$ST" = 1 ] && empty_out && printf '%s' "$MSG" | grep -qF 'leak scan: /home/ in the host records' &&
  jq -e -n -L "$REF" --slurpfile f "$TMP/wt-leak.json" --slurpfile h "$TMP/host-wt-leak.json" --slurpfile r "$RUNF" \
    --argjson reg "$REGISTRY" '
    include "render-comment";
    render({findings: $f[0], host: $h[0], run: $r[0], assessment: "A.", registry: $reg,
            checks: {accepted: true, signal: "pass", own_check: null, own_check_dropped: 0, own_jobs_dropped: 0, own_jobs_unreadable: false}})
    | .parts[-1] | .src == "the host records" and (.text | contains("### What to do\n\n" + texts["todo-lead-block"]))' > /dev/null
}
ordinary_case "what to do: the leak scan covers the section" t_leak_todo
t_mention_todo() {
  render "$({ f structure.grouping MEDIUM a/@team.tf 1 "A." "Ask @alice."; f structure.grouping MEDIUM b.tf 2 "B." "Fix B."
    f structure.grouping MEDIUM c.tf 3 "C." "Fix C."; } | list wt-at)"
  [ "$ST" = 0 ] && todo | grep -qxF -- '- [ ] `structure.grouping` (3): apply the Fix at `a/@team.tf:1`, `b.tf:2`, `c.tf:3`.' &&
    grep -qxF -- '- `a/@team.tf:1` - Fix: Ask `@alice`.' "$O/comment.md"
}
ordinary_case "what to do: at-mentions in the section and the Fix block" t_mention_todo

# --- Negative self-check: each mutation of a temp copy must make its named case fail.

mutate() { # name, perl substitution, case function [, check of the mutant's result]
  mutation_shard_next || return 0
  # The copies sit as the skill does, with the reviewer's rule registry beside them.
  local d="$TMP/mut-$oc/terraform-module-pr-review/references" rr="$TMP/mut-$oc/terraform-module-reviewer/references"
  mkdir -p "$d" "$rr"; cp "$REF/render-comment.sh" "$REF/render-comment.jq" "$REF/host-records.jq" "$REF/host-pass.sh" "$d/"
  cp "$RF" "$rr/"
  local RCU="$d/render-comment.sh"
  mutation_control "$1" "$3" || return 1
  mutate_files "$1" "$2" "$REF" "$d" render-comment.sh render-comment.jq ||
    { check "self-check: $1 (invalid mutation)" 1; return 1; }
  local before="$fails"
  "$3" > /dev/null 2>&1; local s=$?
  fails="$before"
  check "self-check: $1 is caught" "$([ "$s" != 0 ] && { [ "$#" = 3 ] || "$4"; }; echo $?)"
}
t_rule2() { render "$(one structure.docs-contradict-code HIGH a.tf 1 "S." "F.")"; [ "$(rule)" = 2 ]; }
t_cov_rule() { render "$NONE" "" "" "$COVERAGE_NONE"; [ "$(rule)" = 4 ] && grep -qxF -- '  - `examples/a`' "$O/comment.md"; }
t_unreg() { render "$(one structure.third-party-promotion HIGH a.tf 3 "S." "F.")"; [ "$(rule)" = 4 ] && grep -qxF -- "${UNREG/MEDIUM/HIGH}" "$O/comment.md"; }
mutate "unregistered rules read by the ladder" 's/\(\$in\.findings \| map\(select\(ladder_read\(\$in\.registry\)\)\)\) as \$known/\$in.findings as \$known/' t_unreg
mutate "an unregistered LOW held as an unknown" 's/def ladder_read\(\$reg\): registered\(\$reg\) or \.severity == "LOW";/def ladder_read(\$reg): registered(\$reg);/' t_unreg_low
mutate "the unregistered line dropped from section 5" 's/\[\$unreg_all\[\] \| tx\(/[empty | tx(/' t_unreg
mutate "skipped files not counted as gaps" 's/\(\$in\.run \| skipped_gap\) \+ //' t_skipped
mutate "skipped files dropped from section 5" 's/\+ skipped_lines\(\$in\.run; \$p\); /; /' t_skipped
mutate "the skipped names not taken round the directories" 's/sort_by\(\.i, \.gi\)/sort_by(.gi, .i)/' t_skipped_groups
mutate "the 20 directory cap moved" 's/else \$inner\[:20\] end/else \$inner[:21] end/' t_skipped_groups
mutate "the files of the directories past the cap not counted" 's/if \. > 0 then \[tx\("skipped-groups-more"/if false then [tx("skipped-groups-more"/' t_skipped_groups
mutate "the module root not first" 's/else \[0, null\] end end/else [3, null] end end/' t_skipped_prefix
mutate "the files outside the module root cut with the directories past 20" 's/\| \(\$kept \+ \[\$groups\[\] \| select\(\.\[0\]\.g\[0\] == 2\)\]\) as \$shown/| \$kept as \$shown/' t_skipped_outside_cap
mutate "a file outside the module root grouped by its own first directory" 's/then \[2, null\]/then [1, (split("\/")[0])]/' t_skipped_prefix
mutate "skipped files no cause outside the COMPACT table" 's/ or \$l\.skipped > 0 or / or /' t_skipped_clean
mutate "unregistered rules not counted as gaps" 's/ \+ \(\$unreg \| length\) \+ \(\$in\.run/ + (\$in.run/' t_unreg
mutate "the registry read from every table row" 's/\| if \$h == null then \[\] else/| if true then [\$l[] | capture("^\\\\| `(?<id>" + rule_pat + ")` \\\\|") | .id] else/' t_bad_fenced
mutate_hp() { # name, perl substitution on host-pass.sh, incremental.jq and render-comment.jq, case function
  mutation_shard_next || return 0
  local d="$TMP/muthp-$oc/terraform-module-pr-review/references"; mkdir -p "$d"
  cp "$REF/host-pass.sh" "$REF/incremental.jq" "$REF/render-comment.jq" "$REF/host-records.jq" "$d/"
  local HPA="$d/host-pass.sh"
  mutation_control "$1" "$3" || return 1
  mutate_files "$1" "$2" "$REF" "$d" host-pass.sh incremental.jq render-comment.jq ||
    { check "self-check: $1 (invalid mutation)" 1; return 1; }
  local before="$fails"
  "$3" > /dev/null 2>&1; local s=$?; fails="$before"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
mutate_hp "accept without the registry" 's/host_verdict_run\(\$v; \$reg; \$nr; \$r7\)/host_verdict_known(\$v)/' t_accept_high
mutate_hp "host_verdict reading unregistered rules" 's/map\(select\(\(\.rule_id \| IN\(\$reg\[\]\)\) or \.severity == "LOW"\)\) as \$k/. as \$k/' t_accept_crit
mutate_hp "host_verdict holding an unregistered LOW as an unknown" 's/ or \.severity == "LOW"\)\) as \$k/)) as \$k/' t_accept_low
mutate_hp "the verdict check skipped" 's/\|\|\n    reject "the verdict does not follow from the findings"/|| true/' t_inc_verdict
mutate_hp "the prior check run in the same shell" 's/\( check_prior "\$prior" "\$head" \)/check_prior "\$prior" "\$head"/' t_accept_forged
mutate "unplanned examples left out of the ladder" 's/ or \.unplanned_open > 0//' t_cov_rule
mutate "unplanned example names left out of section 5" 's/\| tx\("unplanned-name"; \{dir\}\)\]/| empty]/' t_cov_rule
t_rule0() { render "$(pair compat.type-narrowed CRITICAL structure.docs-contradict-code HIGH)"; [ "$(rule)" = 1 ]; }
t_rule4() { render "$NONE" "$(host tu2 '.signals.threads = "unknown"')"; [ "$(rule)" = 4 ]; }
t_draft() { render "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")" "$DRAFT"; [ "$(verdict)" = "block COMMENT" ]; }
t_dup() { render "$TMP/dup.json"; [ "$ST" = 2 ] && empty_out; }
t_worked() { render "$WF" "$H2" "" "" "$TMP/assess-worked.txt"; cmp -s "$O/comment.md" <(fence 7); }
t_assess_head() { render "$G" "" "" "" "$ASSESS_HEADING"; [ "$ST" = 2 ] && empty_out; }
t_assess_setext() { render "$G" "" "" "" "$ASSESS_SETEXT"; [ "$ST" = 2 ] && empty_out; }
t_assess_three() { render "$G" "" "" "" "$ASSESS_THREE"; [ "$ST" = 2 ] && empty_out; }
t_collapsed() { render "$TMP/pr410.json" "$H410" "" "" "$TMP/assess-410.txt"; run1 < "$O/comment.md" | cmp -s - <(fence 5); }
mutate "the leak scan ignored" 's/\[ -z "\$leak" \] \|\|/true ||/' t_leak_path
mutate "no at-mention wrap" 's/\| \.body \|= wrap_mentions//' t_mention
mutate "HIGH not read by the ladder" 's/elif has_sev\("HIGH"\)/elif false/' t_rule2
mutate "rule 0 armed by any CRITICAL compat finding" 's/and all\(\$f\[\] \| select\(\.severity == "CRITICAL" or \.severity == "HIGH"\); \.rule_id \| startswith\("compat\."\)\)//' t_rule0
mutate "unknown signals not read at rule 4" 's/or any\(\$g\[\]; \. == "unknown"\)//' t_rule4
mutate "the draft clamp dropped" 's/\$state\.draft or //' t_draft
mutate "duplicate ids accepted" 's/and \(map\(\.id\) \| length == \(unique \| length\)\)//' t_dup
mutate "the section 5 line reworded" 's/so review comments were grouped by reply instead/so review comments were grouped/' t_worked
mutate "collapsing never applies" 's/\(\(\$f \| length\) > \$limit\)/false/' t_collapsed
mutate "the Fix line dropped from a collapsed block" 's/ - \\\(\.\[0\]\.summary\)\\n  - Fix: \\\(\.\[0\]\.suggested_fix\)"\]/ - \\(.[0].summary)"]/' t_fold_medium
mutate "the highest severity collapsed too" 's/elif \$s == \$top then "full"/elif false then "full"/' t_fold_medium
mutate "the prefix added to a thread path" 's/\(\.file \| repo_path\(\$p\)\) == \$t\.path/(.file | repo_path(\$p)) == (\$t.path | repo_path(\$p))/' t_prefix
mutate "a section 5 string changed in the script only" 's/so part of the discussion was not read/so part of the discussion was skipped/' t_table
mutate "the threads-over-count line reworded" 's/review thread comments over the count did not reach/thread comments over the count did not reach/' t_sections
mutate "assessment headings accepted" 's/\(#\|/(<|/' t_assess_head
mutate "setext underlines accepted" 's/\|=\+\\\\s\*\$//' t_assess_setext
mutate "assessment paragraphs uncapped" 's/\(\$ps \| length\) <= 2/true/' t_assess_three
mutate "the null counts line dropped" 's/\+ \(if \$n == null then \["Counts: not reported by the review run\."\] else \[\] end\)//' t_null_alone
mutate "the counts line on zero counts too" 's/if \$n == null then \["Counts: not reported/if true then ["Counts: not reported/' t_zero_counts
mutate "null counts refused" 's/\.counts == null or //' t_null_counts
mutate "the 100 verification gap cap restored" 's/\(\.verify_gaps \| type == "array" and all/(.verify_gaps | type == "array" and length <= 100 and all/' t_many_gaps
mutate "every verification gap listed" 's/\$run\.verify_gaps\[:100\]\[\]/\$run.verify_gaps[]/' t_many_gaps
mutate "any counts accepted" 's/\(\.counts == null or \(/(true or (/' t_partial_counts
t_none_fires() { render "$(f structure.grouping LOW a.tf 1 "S." "Do it. Generated content made stale: None." | list wt-nf)"; todo | grep -qxF -- "- $GEN"; }
t_rule8_none() { render "$NONE"; [ "$ST" = 0 ] && ! grep -q 'What to do' "$O/comment.md"; }
t_loc9() { locs_case 9; todo | grep -qxF -- "- Optional: \`structure.argument-order\` (9) at $L8, and 1 more."; }
t_rule0_plain() { render "$R0"; todo | grep -qxF -- '- `compat.type-narrowed` (2): the Fixes at `a.tf:1`, `b.tf:2` are one way to restore compatibility; see Findings.'; }
t_unf_fix() {
  render "$({ f structure.grouping LOW a.tf 1 "A." "Fix A."; f structure.grouping LOW b.tf 2 "B." "Fix B."
    f structure.grouping LOW c.tf 3 "C." 'Close the </details> tag.'; } | list wt-unf2)"
  [ "$ST" = 0 ] && ! grep -q 'Fix for each location' "$O/comment.md"
}
mutate "a What to do lead reworded" 's/resolve each checklist item below and push/resolve every checklist item below and push/' t_pr88
mutate "a What to do lead changed in the script only" 's/The items below are optional\./The items below are nits./' t_table
mutate "item e never a checkbox" 's/\{box: any\(\$abc\[\]; \.box\), t: tx\("todo-generated"\)\}/{box: false, t: tx("todo-generated")}/' t_pr88
mutate "the none suppression made case-insensitive" 's/"\^ none\(/"^ (?i)none(/' t_none_fires
mutate "the Fix block from four entries" 's/\(\.entries \| length\) >= 3/(.entries | length) >= 4/' t_fold3
mutate "the Fix block guard dropped" 's/\n  and all\(\.items\[\]; all\(\.summary, \.suggested_fix, loc\(\$p\); test\("<\/\?details\|\\n"; "i"\) \| not\)\)//' t_unf_fix
mutate "What to do rendered at rule 8" 's/if \$v\.rule == 8 or \$quiet or/if \$quiet or/' t_rule8_none
mutate "a quiet What to do rendered at rule 4" 's/if \$v\.rule == 8 or \$quiet or/if \$v.rule == 8 or/' t_quiet_other
mutate "the STANDARD action line dropped" 's/\(if \$quiet then action_line\(\$c\) else \[\] end\)/[]/' t_quiet_action
mutate "the action line beside a cause outside the table" 's/if \$c\.other or \$c\.admitted == \[\] then/if \$c.admitted == [] then/' t_quiet_other
mutate "the Optional items not quiet" 's/\{box: false, quiet: true, t: grp\("todo-optional"\)\}/{box: false, t: grp("todo-optional")}/' t_quiet_action
t_rule7_todo() { render "$G"; [ "$(rule)" = 7 ] && todo | grep -qxF "$LEAD_7"; }
mutate "What to do quiet at a rule other than 4" 's/\(\$v\.rule == 4 and all\(\$items\[\]; \.quiet\)\)/all(\$items[]; .quiet)/' t_rule7_todo
mutate "nine locations listed" 's/\$l\[:8\]/\$l[:9]/' t_loc9
mutate "rule 0 groups as checkboxes" 's/if \$rule == 0 and/if false and/' t_rule0_plain
mutate "the compat item says its Fix restores compatibility" 's/the Fixes at \{locations\} are one way to restore compatibility; see Findings\./the Fix at {locations} restores compatibility./' t_rule0_plain
t_compat_one() { t_root_rule0; todo | grep -qxF -- '- `compat.type-narrowed`: the Fix at `a.tf:1` is one way to restore compatibility; see Findings.'; }
mutate "the single compat item says its Fix restores compatibility" 's/(compat-one": "`\{rule_id\}`: the Fix at \{locations\}) is one way to restore compatibility; see Findings\./$1 restores compatibility./' t_compat_one
t_rule0_mixed() { render "$R0M"; todo | grep -qxF -- '- [ ] `structure.flag-polarity`: apply the Fix at `e.tf:5`.'; }
mutate "every rule 0 group a compat bullet" 's/(\$rule == 0) and compat_item/$1/' t_rule0_mixed
t_rev_noitem() { render "$REVIEW_GROUP"; [ "$ST" = 0 ] && ! todo | grep -qF 'review.path-missing'; }
mutate "review groups listed as items" 's/select\(\.rule \| startswith\("review\."\) \| not\)/select(true)/' t_rev_noitem
t_r4_once() { render "$NONE" "$H2"; [ "$(rule)" = 4 ] && ! todo | grep -qF 'could not run; see'; }
mutate "thread resolution counted as a gap too" 's/select\(\.kind != "thread-resolution-unknown"\)/select(true)/' t_r4_once

# --- Behaviour evidence (behaviour-pass.md, The run object): verified, covered and inert pass;
# an unverified trigger or claim, a trigger over the cap and a step that did not run are unknowns
# at rule 4, listed in section 5; a refuted state blocks at rule 2.
bt() { # id, category, state -> one trigger on main.tf
  jq -nc --arg i "$1" --arg c "$2" --arg s "$3" '{id: $i, file: "main.tf", line: 2, category: $c, state: $s}'
}
brun() { # name, triggers json, claims json [, capped] -> run file
  runf "b-$1" ".behaviour = {status: \"ran\", reason: null, triggers: $2, claims: $3, capped: ${4:-0}}"
}
LOWF="$(f structure.argument-order LOW main.tf 43 "S." "F." | list lowf)" # its own file: one() reuses a name
BOK="$(brun ok "[$(bt T-001 wrapper-change verified), $(bt T-002 unknown-propagation-candidate covered), $(bt T-003 literal-argument-change inert)]" '[{claim_id: "C-1", state: "verified"}]')"
if ordinary_cases; then
  ladder "behaviour verified, covered and inert with a LOW finding" "approve with nits COMMENT" 7 "$LOWF" "" "" "$BOK"
  ! grep -q 'Behaviour evidence' "$O/comment.md"; check "behaviour: every trigger and claim passed renders no evidence line" $?
fi
BUV="$(brun uv "[$(bt T-001 wrapper-change unverifiable), $(bt T-002 unknown-propagation-candidate unverifiable)]" '[{claim_id: "C-1", state: "unverifiable"}]')"
if ordinary_cases; then
  render "$LOWF" "" "" "$BUV"
  grep -qxF 'Behaviour evidence: 2 changes classified: 0 verified, 0 covered by a plan, 0 inert, 0 refuted, 2 not verified; 1 claim: 0 verified, 0 refuted, 1 not verified.' "$O/comment.md"
  check "behaviour: the evidence line follows the rationale" $?
  awk 'p == "A check this review needs could not run, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4)." && /^$/ { getline; print; exit } { p = $0 }' "$O/comment.md" | grep -q '^Behaviour evidence: '
  check "behaviour: the evidence line is the paragraph after the rationale" $?
  render "$LOWF" "" "" "$(brun one-uv "[$(bt T-001 wrapper-change verified)]" '[{claim_id: "C-1", state: "verified"}, {claim_id: "C-2", state: "unverifiable"}]')"
fi
t_one_change() { render "$LOWF" "" "" "$(brun one-uv "[$(bt T-001 wrapper-change verified)]" '[{claim_id: "C-1", state: "verified"}, {claim_id: "C-2", state: "unverifiable"}]')"
  grep -qxF 'Behaviour evidence: 1 change classified: 1 verified, 0 covered by a plan, 0 inert, 0 refuted, 0 not verified; 2 claims: 1 verified, 0 refuted, 1 not verified.' "$O/comment.md"; }
ordinary_case "behaviour: one unverified claim beside passing triggers keeps the evidence line, 1 change in the one form" t_one_change
# The classifier cap: one cause, so one gap and one clause of the evidence line, however many changes.
t_capped() {
  render "$NONE" "$(host capped-tu '.signals.threads = "unknown"')" "" "$(brun capped "[$(bt T-001 wrapper-change covered)]" '[]' 10019)"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] &&
    grep -qxF 'Behaviour evidence: 1 change classified: 0 verified, 1 covered by a plan, 0 inert, 0 refuted, 0 not verified; 0 claims: 0 verified, 0 refuted, 0 not verified. 10019 changes are over the classifier cap and were not classified, one unknown listed below.' "$O/comment.md" &&
    grep -qxF -- '- 10019 more behaviour changes over the classifier cap: not verified.' "$O/comment.md" &&
    grep -qxF -- '- 1 check could not run; see Checks that could not run.' "$O/comment.md"
}
ordinary_case "behaviour: the changes over the classifier cap reported once and counted as one gap" t_capped
# The cap alone holds rule 4, and every trigger capped reads with no "more" and the one forms.
t_capped_alone() { render "$NONE" "" "" "$(brun cap-alone "[$(bt T-001 wrapper-change covered)]" '[]' 3)"; [ "$ST" = 0 ] && [ "$(rule)" = 4 ]; }
ordinary_case "behaviour: the classifier cap alone keeps the review inconclusive (rule 4)" t_capped_alone
mutate "the classifier cap not counted" 's/\+ \(if \.capped > 0 then 1 else 0 end\) end;/+ 0 end;/' t_capped_alone
mutate "the classifier cap counted per change" 's/\+ \(if \.capped > 0 then 1 else 0 end\) end;/+ .capped end;/' t_capped
mutate "the classifier cap counted among the changes not verified" 's/unverifiable: \(n\(\$b\.triggers; "unverifiable"\) - \(\$b \| example_floor_count\)\),/unverifiable: (n(\$b.triggers; "unverifiable") + \$b.capped),/' t_capped
if ordinary_cases; then
  render "$NONE" "" "" "$(brun cap-one '[]' '[]' 1)"
  check "behaviour: one change over the cap and nothing classified, in the one forms" \
    "$([ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF 'Behaviour evidence: 0 changes classified: 0 verified, 0 covered by a plan, 0 inert, 0 refuted, 0 not verified; 0 claims: 0 verified, 0 refuted, 0 not verified. 1 change is over the classifier cap and was not classified, one unknown listed below.' "$O/comment.md" &&
       grep -qxF -- '- 1 more behaviour change over the classifier cap: not verified.' "$O/comment.md"; echo $?)"
  ladder "an inert change" "approve APPROVE" 8 "$NONE" "" "" "$(brun inert '[]' '[]')"
  ! grep -q 'Behaviour evidence' "$O/comment.md"; check "behaviour: nothing classified renders no evidence line" $?
fi
# Triggers that all ended inert (a derived wrapper's among them) make the change inert for plan
# coverage (verdict.md, rule 4); any trigger or claim that is not, a cap, or a step that did not run
# keeps the coverage unknown. The one example here was not planned.
ci_run() { # name, triggers json, claims json [, capped] -> run file with one example not planned
  runf "ci-$1" ".plan_ran = true | .behaviour = {status: \"ran\", reason: null, triggers: $2, claims: $3, capped: ${4:-0}}
    | .coverage = {class: \"partial\", inert: false, unplanned: [{dir: \"examples/complete\", reason: \"environment (timeout)\"}]}"
}
CI_LINE='- 1 example was not planned: environment (timeout).'
TI2="[$(bt T-001 unclassified-change inert), $(bt T-002 unclassified-change inert)]"
t_ti_ok() {
  render "$NONE" "" "" "$(ci_run ok "$TI2" '[]')"
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve APPROVE" ] && [ "$(rule)" = 8 ] &&
    awk '/^### Checks that could not run$/ { on = 1; next } on' "$O/comment.md" |
    cmp -s - <(printf '%s\n' '' "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["unplanned-triggers-inert"]')" "$CI_LINE" '  - `examples/complete`')
}
ordinary_case "inert triggers: every trigger inert leaves the unplanned example information, approve at rule 8" t_ti_ok
t_ti_stays() { # name, triggers, claims, capped, expected rule
  render "$NONE" "" "" "$(ci_run "$1" "$2" "$3" "$4")"
  [ "$ST" = 0 ] && [ "$(rule)" = "$5" ] && grep -qxF -- "$CI_LINE" "$O/comment.md" && ! grep -qF 'Every behaviour change is inert' "$O/comment.md"
}
t_ti_mixed() { t_ti_stays mixed "[$(bt T-001 unclassified-change inert), $(bt T-002 wrapper-change verified)]" '[]' 0 4; }
t_ti_unver() { t_ti_stays unver "[$(bt T-001 unclassified-change inert), $(bt T-002 wrapper-change unverifiable)]" '[]' 0 4; }
t_ti_capped() { t_ti_stays capped "$TI2" '[]' 1 4; }
t_ti_claim() { t_ti_stays claim "$TI2" '[{claim_id: "C-1", state: "unverifiable"}]' 0 4; }
t_ti_none() { t_ti_stays none '[]' '[]' 0 4; }
t_ti_notrun() {
  render "$NONE" "" "" "$(runf ci-notrun '.plan_ran = true | .behaviour = {status: "not-run", reason: "mtf-facts failed", triggers: [], claims: [], capped: 0}
    | .coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/complete", reason: "environment (timeout)"}]}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- "$CI_LINE" "$O/comment.md" && ! grep -qF 'Every behaviour change is inert' "$O/comment.md"
}
t_ti_nobeh() {
  render "$NONE" "" "" "$(runf ci-nobeh '.plan_ran = true | del(.behaviour)
    | .coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/complete", reason: "environment (timeout)"}]}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- "$CI_LINE" "$O/comment.md" && ! grep -qF 'Every behaviour change is inert' "$O/comment.md"
}
t_ti_refuted() { render "$NONE" "" "" "$(ci_run refuted "[$(bt T-001 unclassified-change inert), $(bt T-002 wrapper-change refuted)]" '[]')"; [ "$ST" = 0 ] && [ "$(rule)" = 2 ]; }
t_ti_gap() { # another unknown keeps the coverage required: the example is listed as any unplanned example
  render "$NONE" "$(host tigap '.could_not_run = [{kind: "patch-unavailable", path: "main.tf"}]')" "" "$(ci_run gap "$TI2" '[]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- "$CI_LINE" "$O/comment.md" && ! grep -qF 'Every behaviour change is inert' "$O/comment.md"
}
t_ti_vgap() {
  local r; r="$(ci_run vgap "$TI2" '[]')"; jq '.verify_gaps = [{dir: "examples/other", reason: "init failed"}]' "$r" > "$r.2"
  render "$NONE" "" "" "$r.2"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- "$CI_LINE" "$O/comment.md" && ! grep -qF 'Every behaviour change is inert' "$O/comment.md"
}
t_ti_signal() {
  render "$NONE" "$(host tisig '.signals.mergeability = "unknown"')" "" "$(ci_run sig "$TI2" '[]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- "$CI_LINE" "$O/comment.md" && ! grep -qF 'Every behaviour change is inert' "$O/comment.md"
}
t_ti_precedence() { # a change the classifier calls inert keeps its own line
  render "$NONE" "" "" "$(runf ci-prec ".plan_ran = true | .behaviour = {status: \"ran\", reason: null, triggers: $TI2, claims: [], capped: 0}
    | .coverage = {class: \"none\", inert: true, unplanned: [{dir: \"examples/complete\", reason: \"no AWS profile named\"}]}")"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && grep -qF 'reaches no Terraform configuration' "$O/comment.md" && ! grep -qF 'Every behaviour change is inert' "$O/comment.md"
}
t_ti_compact() { # COMPACT: the evidence line names the example, its reason and the inert reading
  render "$NONE" "" "" "$(ci_run cmp "$TI2" '[]' | xargs -I{} jq '.plan_mode = "laptop" | .examples = {count: 3, skipped: 0, validated: 3}' {} > "$TMP/run-ci-cmp2.json"; echo "$TMP/run-ci-cmp2.json")"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && [ "$(printf '%s' "$MSG" | sed -n 's/^rendered .*, tier \([A-Z]*\)$/\1/p')" = COMPACT ] &&
    cmp -s "$O/comment.md" <(printf '%s\n' 'The change looks right.' '' '**Good to merge.** `validate` passed in all 3 examples; 2 were planned.' '' \
      '<details><summary>Evidence and notes</summary>' '' '- Not planned: `examples/complete` (environment (timeout)). Every behaviour change is inert, so no plan was needed.' '</details>')
}
t_ti_covered() { # a gate skip covered by a witness is not needed beside inert triggers: rule 8, no covered line
  local r; r="$(ci_run cov "$TI2" '[]')"
  jq --arg h "$HEAD" --arg b "$BASE" '.plan_mode = "laptop" | .examples = {count: 3, skipped: 0, validated: 3}
    | .coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/mysql", reason: "plan gate G3"}],
        covered_skips: [{dir: "examples/mysql", gate: "G3", path: "main.tf",
          witnesses: [{attribute: "x", example: "examples/autoscaling", address: "aws_x.this"}]}], skip_head_sha: $h, skip_base_sha: $b}' "$r" > "$r.2"
  render "$NONE" "" "" "$r.2"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && [ "$(verdict)" = "approve APPROVE" ] && ! grep -qF 'Covered by' "$O/comment.md" && ! grep -qF 'plan gate G3 hit' "$O/comment.md"
}
t_ti_noexdir() { # no example directory: no line saying the examples below leave nothing unknown
  render "$NONE" "" "" "$(runf ci-noex ".plan_ran = true | .behaviour = {status: \"ran\", reason: null, triggers: $TI2, claims: [], capped: 0}
    | .coverage = {class: \"none\", inert: false, unplanned: [{dir: \"examples\", reason: \"no example directory\"}]}")"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && ! grep -qF 'Every behaviour change is inert' "$O/comment.md" &&
    ! grep -qF 'no example directory' "$O/comment.md" && ! grep -qF 'Checks that could not run' "$O/comment.md"
}
if ordinary_cases; then
  t_ti_mixed; check "inert triggers: one verified trigger beside an inert one keeps the coverage unknown" $?
  t_ti_unver; check "inert triggers: one unverifiable trigger keeps the coverage unknown" $?
  t_ti_capped; check "inert triggers: a trigger over the cap keeps the coverage unknown" $?
  t_ti_claim; check "inert triggers: an unverifiable claim keeps the coverage unknown" $?
  t_ti_none; check "inert triggers: no trigger keeps the coverage unknown" $?
  t_ti_notrun; check "inert triggers: a behaviour step that did not run keeps the coverage unknown" $?
  t_ti_nobeh; check "inert triggers: no behaviour object keeps the coverage unknown" $?
  t_ti_refuted; check "inert triggers: a refuted trigger still blocks at rule 2" $?
  t_ti_gap; check "inert triggers: another unknown (a patch unavailable) keeps the coverage required, no inert line" $?
  t_ti_vgap; check "inert triggers: a verification gap keeps the coverage required, no inert line" $?
  t_ti_signal; check "inert triggers: an unknown host signal keeps the coverage required, no inert line" $?
  t_ti_precedence; check "inert triggers: a classifier-inert change keeps its own line" $?
  t_ti_noexdir; check "inert triggers: no example directory renders no inert line" $?
  t_ti_compact; check "inert triggers: COMPACT names the example, its reason and the inert reading, byte for byte" $?
  t_ti_covered; check "inert triggers: a covered safety-gate skip beside inert triggers reaches rule 8 with no covered line" $?
  ladder "an unverified trigger with a LOW finding" "not approved COMMENT" 4 "$LOWF" "" "" "$BUV"
  grep -qxF 'A check this review needs could not run, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).' "$O/comment.md"
  check "behaviour: rule 4 names the listed checks" $?
  render "$LOWF" "" "$(checks bcount unknown)" "$BUV"
  grep -qxF -- '- 3 checks could not run; see Checks that could not run.' "$O/comment.md"; check "behaviour: What to do counts each unverified trigger and claim" $?
  ladder "an unverified claim alone" "not approved COMMENT" 4 "$NONE" "" "" "$(brun uc "[$(bt T-001 wrapper-change verified)]" '[{claim_id: "C-2", state: "unverifiable"}]')"
  grep -qxF -- '- Claim C-2 from the description: not verified.' "$O/comment.md"; check "behaviour: the unverified claim is listed" $?
  ladder "triggers over the cap" "not approved COMMENT" 4 "$NONE" "" "" "$(brun cap '[]' '[]' 2)"
  grep -qxF -- '- 2 more behaviour changes over the classifier cap: not verified.' "$O/comment.md"; check "behaviour: the capped line" $?
  ladder "the behaviour step not run" "not approved COMMENT" 4 "$NONE" "" "" \
    "$(runf bnr '.behaviour = {status: "not-run", reason: "mtf-facts not installed", triggers: [], claims: [], capped: 0}')"
  grep -qxF -- '- Behaviour check: mtf-facts not installed, so no change was classified or verified.' "$O/comment.md"; check "behaviour: the not-run line" $?
  ladder "a review.verification-incomplete finding" "not approved COMMENT" 4 "$(one review.verification-incomplete MEDIUM . null "S." "no code change: none.")"
  grep -qxF 'The behaviour evidence handed to the review was incomplete, so a behaviour change may be unchecked. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).' "$O/comment.md"
  check "behaviour: the verification-incomplete rationale" $?
  ladder "a refuted claim" "block REQUEST_CHANGES" 2 "$(one claim.refuted HIGH main.tf 2 "S." "F.")" "" "" "$(brun ref "[$(bt T-001 wrapper-change refuted)]" '[{claim_id: "C-1", state: "refuted"}]')"
  ladder "a fix that does not take effect" "block REQUEST_CHANGES" 2 "$(one claim.fix-not-effective HIGH main.tf 2 "S." "F.")" "" "" "$(brun fne "[$(bt T-001 wrapper-change refuted), $(bt T-002 unknown-propagation-candidate unverifiable)]" '[{claim_id: "C-2", state: "refuted"}]')"
  ladder "a CRITICAL behaviour break alone" "hold for the next major COMMENT" 0 "$(one compat.expression-behaviour-changed CRITICAL main.tf 2 "S." "F.")"
fi
# Section 5 byte for byte, with a module root prefix on the trigger paths.
t_bgold() {
  render "$NONE" "$(host bpre '.prefix = "mod"')" "" "$BUV"
  cat > "$TMP/want-b5" <<'EOF'
### Checks that could not run

- Behaviour change at `mod/main.tf:2` (wrapper-change): not verified.
- Behaviour change at `mod/main.tf:2` (unknown-propagation-candidate): not verified.
- Claim C-1 from the description: not verified.
EOF
  awk '/^### Checks that could not run$/ { on = 1 } on && /^### / && !/could not run/ { exit } on' "$O/comment.md" \
    | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | cmp -s "$TMP/want-b5" -
}
ordinary_case "behaviour: section 5 byte for byte, paths repository-relative" t_bgold
# More than five unverified triggers: one line counting them per category, most first, no locations.
t_bgroups() {
  render "$NONE" "" "" "$(brun grp "[$(bt T-001 lifecycle-change unverifiable), $(bt T-002 wrapper-change unverifiable), \
$(bt T-003 lifecycle-change unverifiable), $(bt T-004 literal-argument-change unverifiable), \
$(bt T-005 lifecycle-change unverifiable), $(bt T-006 literal-argument-change unverifiable)]" '[]' 3)"
  grep -qxF -- '- 6 behaviour changes not verified: 3 lifecycle-change, 2 literal-argument-change, 1 wrapper-change.' "$O/comment.md" \
    && grep -qxF -- '- 3 more behaviour changes over the classifier cap: not verified.' "$O/comment.md" \
    && ! grep -q '^- Behaviour change at ' "$O/comment.md"
}
ordinary_case "behaviour: over five unverified triggers render one line per category count" t_bgroups
# A file outside HCL that no level verifies is left to the repository's tests: no section 5 row,
# no rule 4 gap, one note line after the evidence paragraph.
RUN1='.check_runs = [{app_slug: "ci", check_suite_id: 2, conclusion: "success", id: 1, status: "completed"}]'
t_cigated() {
  render "$NONE" "" "$(checks cig pass "$RUN1")" "$(brun cig "[$(bt T-001 non-hcl-dependency unverifiable), $(bt T-002 non-hcl-dependency unverifiable)]" '[]')"
  grep -qxF "Changes outside Terraform the Checks signal gates, with no test run of them read: 2." "$O/comment.md" \
    && ! grep -q '^- Behaviour change at ' "$O/comment.md" && ! grep -q 'ladder rule 4' "$O/comment.md"
}
ordinary_case "behaviour: non-hcl-dependency triggers are left to the repository's tests" t_cigated
# With no check run and no status on the head there is no test evidence: the trigger stays a gap.
t_cinone() {
  render "$NONE" "" "$(checks cin pass)" "$(brun cin "[$(bt T-001 non-hcl-dependency unverifiable)]" '[]')"
  grep -q '^- Behaviour change at ' "$O/comment.md" && grep -q 'ladder rule 4' "$O/comment.md" \
    && ! grep -q "the Checks signal gates" "$O/comment.md"
}
ordinary_case "behaviour: with no check on the head, non-hcl-dependency triggers stay gaps" t_cinone
# The test pass (test-pass.md): its result marks the Python non-hcl-dependency triggers of the tested
# directory; a trigger elsewhere keeps its state.
pyt() { jq -nc --arg i "$1" --arg f "$2" '{id: $i, file: $f, line: 1, category: "non-hcl-dependency", state: "unverifiable"}'; }
trun() { # name, tests json -> run file with two Python triggers in functions/ and one in other/
  runf "t-$1" ".behaviour = {status: \"ran\", reason: null, claims: [], capped: 0,
    triggers: [$(pyt T-001 functions/app.py), $(pyt T-002 functions/util.py), $(pyt T-003 other/x.py)]} | .tests = $2
    | if .tests == null then del(.tests) else . end"
}
t_tests_pass() {
  render "$NONE" "" "$(checks tp pass)" "$(trun pass '{dir: "functions", result: "passed 10"}')"
  grep -qxF 'Unit tests of `functions` in the isolated runner: passed 10; changes outside Terraform they cover: 2.' "$O/comment.md" \
    && grep -qF 'other/x.py' "$O/comment.md" && ! grep -qF 'functions/app.py' "$O/comment.md" && [ "$(rule)" = 4 ]
}
if ordinary_cases; then
  t_tests_pass; check "tests: passed marks the tested directory's triggers, no gap; another directory stays a gap" $?
  grep -qF ', 2 tested by the unit tests, 0 reported in a finding, ' "$O/comment.md"
  check "tests: the evidence line counts the tested triggers" $?
fi
t_tests_all() {
  render "$NONE" "" "$(checks ta pass)" "$(runf t-all '.behaviour = {status: "ran", reason: null, claims: [], capped: 0,
    triggers: ['"$(pyt T-001 app.py)"']} | .tests = {dir: ".", result: "passed 3"}')"
  [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF 'Unit tests of `.` in the isolated runner: passed 3; changes outside Terraform they cover: 1.' "$O/comment.md"
}
ordinary_case "tests: passed at the module root with no other gap is approve with nits, the cap of a change outside Terraform" t_tests_all
t_tests_fail() {
  render "$NONE" "" "$(checks tf pass)" "$(trun fail '{dir: "functions", result: "failed 2"}')"
  [ "$(rule)" = 2 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] \
    && grep -qxF 'Unit tests of `functions` in the isolated runner: failed 2; changes outside Terraform they refute: 2.' "$O/comment.md" \
    && grep -qF -- '- [ ] Behaviour change at `functions/app.py:1` (non-hcl-dependency): the evidence refutes it.' "$O/comment.md"
}
ordinary_case "tests: failed refutes the tested directory's triggers, a block at rule 2" t_tests_fail
t_tests_error() {
  render "$NONE" "" "$(checks te pass)" "$(trun err '{dir: "functions", result: "error install"}')"
  cp "$O/comment.md" "$TMP/te.md"
  render "$NONE" "" "$(checks te pass)" "$(trun none null)"
  [ "$(rule)" = 4 ] && cmp -s "$TMP/te.md" "$O/comment.md" && ! grep -q 'Unit tests of' "$O/comment.md"
}
ordinary_case "tests: an error result renders as no test pass at all" t_tests_error
t_tests_ci() {
  render "$NONE" "" "$(checks tc pass "$RUN1")" "$(trun ci '{dir: "functions", result: "passed 4"}')"
  grep -qxF "Changes outside Terraform the Checks signal gates, with no test run of them read: 1." "$O/comment.md" \
    && grep -qF 'they cover: 2.' "$O/comment.md"
}
if ordinary_cases; then
  t_tests_ci; check "tests: beside a check run, the untested trigger is left to the Checks signal" $?
  refused "a tests result outside the grammar" "$NONE" "" "" "$(trun bad '{dir: "functions", result: "passed: all"}')"
  refused "a tests key with another field" "$NONE" "" "" "$(trun badk '{dir: "functions", result: "passed 1", log: "x"}')"
  refused "a tests directory that is not a plain path" "$NONE" "" "" "$(trun badd '{dir: "a b\nc", result: "passed 1"}')"
fi
# Changes outside Terraform (verdict.md): a change with any behaviour trigger outside HCL is capped
# at approve with nits, every example planned or not; an example not planned leaves rule 4
# only when the module profile proves it runs none of the changed files, whatever its reason, and
# every other example not planned stays an unknown.
NHU='[{dir: "examples/container-image", reason: "exception: needs a Docker daemon"}, {dir: "examples/build-package", reason: "exception: needs a Docker daemon"}]'
nhrun() { # name, unreached json [, jq update] -> run file: package.py changed, 2 of 5 examples not planned
  runf "nh-$1" ".plan_ran = true | .plan_mode = \"runner\" | .examples = {count: 5, skipped: 0, validated: 5}
    | .coverage = {class: \"partial\", inert: false, unplanned: $NHU}
    | .behaviour = {status: \"ran\", reason: null, claims: [], capped: 0,
        triggers: [{id: \"T-001\", file: \"package.py\", line: 3, category: \"non-hcl-dependency\", state: \"unverifiable\"}]}
    | .nonhcl = {head_sha: \"$HEAD\", base_sha: \"$BASE\", files: [{file: \"package.py\", unreached: $2}]} | ${3-.}"
}
NHC="$(checks nh pass "$RUN1")"
NHR7="$(jq -nr -L "$REF" 'include "render-comment"; texts["rationale-7-nonhcl"]')"
t_nh_reach() {
  render "$NONE" "" "$NHC" "$(nhrun reach '["examples/build-package", "examples/container-image"]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$NHR7" "$O/comment.md" \
    && grep -qxF '### Examples not planned' "$O/comment.md" && ! grep -q '^### What to do' "$O/comment.md" \
    && grep -qxF -- '- By the module profile, 2 examples above run no changed file outside Terraform, so they leave nothing unknown.' "$O/comment.md"
}
ordinary_case "outside Terraform: the profile clears every example not planned, approve with nits" t_nh_reach
t_nh_partial() {
  render "$NONE" "" "$NHC" "$(nhrun partial '["examples/container-image"]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF '### Checks that could not run' "$O/comment.md" \
    && grep -qxF -- '- By the module profile, 1 example above runs no changed file outside Terraform, so it leaves nothing unknown.' "$O/comment.md"
}
ordinary_case "outside Terraform: an example the profile does not prove stays an unknown beside a cleared one" t_nh_partial
t_nh_reason() {
  render "$NONE" "" "$NHC" "$(nhrun reason '["examples/build-package", "examples/container-image"]' \
    '.coverage.unplanned = [{dir: "examples/container-image", reason: "plan gate G1"}, {dir: "examples/build-package", reason: "code-error, merge base not planned"}]')"
  [ "$(rule)" = 7 ]
}
ordinary_case "outside Terraform: an example the profile proves is cleared whatever its reason" t_nh_reason
t_nh_all() {
  render "$NONE" "" "$NHC" "$(nhrun all '[]' '.coverage = {class: "complete", inert: false, unplanned: []} | del(.nonhcl)')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$NHR7" "$O/comment.md"
}
ordinary_case "outside Terraform: every example planned is still approve with nits, never approve" t_nh_all
t_nh_low() {
  render "$LOWF" "" "$NHC" "$(nhrun low '["examples/build-package", "examples/container-image"]')"
  [ "$(rule)" = 7 ] && grep -qxF "$(jq -nr -L "$REF" 'include "render-comment"; texts["rationale-7"]')" "$O/comment.md"
}
ordinary_case "outside Terraform: beside a LOW finding the rationale is the LOW one" t_nh_low
nh_rule4() { # name, unreached [, jq update [, checks]] -> holds when the render stays at rule 4 and clears nothing
  render "$NONE" "" "${4:-$NHC}" "$(nhrun "$1" "$2" "${3-.}")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && ! grep -qF 'By the module profile' "$O/comment.md"
}
NHB='["examples/build-package", "examples/container-image"]'
t_nh_bind() { nh_rule4 bind "$NHB" ".nonhcl.base_sha = \"$HEAD\""; }
ordinary_case "outside Terraform: evidence bound to another merge base clears nothing" t_nh_bind
t_nh_hcl() { nh_rule4 hcl "$NHB" ".behaviour.triggers += [$(bt T-002 literal-argument-change verified)]"; }
ordinary_case "outside Terraform: a behaviour change in Terraform beside it keeps the coverage required" t_nh_hcl
t_nh_merged() { nh_rule4 merged "$NHB" '.behaviour.triggers[0].also_categories = ["literal-argument-change"]'; }
ordinary_case "outside Terraform: a trigger that merges a Terraform category keeps the coverage required" t_nh_merged
t_nh_nofile() { nh_rule4 nofile "$NHB" '.nonhcl.files[0].file = "other.py"'; }
ordinary_case "outside Terraform: a changed file with no evidence entry clears nothing" t_nh_nofile
t_nh_twofiles() {
  nh_rule4 twofiles "$NHB" '.behaviour.triggers += [{id: "T-002", file: "tests/test_x.py", line: 1, category: "non-hcl-dependency", state: "unverifiable"}]
    | .nonhcl.files += [{file: "tests/test_x.py", unreached: []}]'
}
ordinary_case "outside Terraform: an example cleared for one changed file but not the other stays an unknown" t_nh_twofiles
t_nh_hclcap() {
  render "$NONE" "" "$NHC" "$(nhrun hclcap '[]' '.coverage = {class: "complete", inert: false, unplanned: []} | del(.nonhcl)
    | .behaviour.triggers += [{id: "T-002", file: "main.tf", line: 2, category: "literal-argument-change", state: "verified"}]')"
  [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$NHR7" "$O/comment.md"
}
if ordinary_cases; then
  t_nh_hclcap; check "outside Terraform: a verified Terraform trigger beside it keeps the cap" $?
  refused "a nonhcl key with another field" "$NONE" "" "" "$(nhrun badk '[]' '.nonhcl.note = "x"')"
  refused "a nonhcl entry with test evidence" "$NONE" "" "" "$(nhrun badt '[]' '.nonhcl.files[0].tested_by = ["tests/test_x.py"]')"
  refused "a nonhcl example that climbs out" "$NONE" "" "" "$(nhrun badp '["../x"]')"
  refused "a nonhcl head that is not a SHA" "$NONE" "" "" "$(nhrun bads '[]' '.nonhcl.head_sha = "HEAD"')"
fi
mutate "the outside-Terraform cap dropped" 's/ or \.nonhcl_cap then \{rule: 7/ then {rule: 7/' t_nh_all
mutate "an example the profile does not prove cleared" 's/\| select\(all\(\$e\[\]; any\(\.unreached\[\]; \. == \$d\)\)\) //' t_nh_partial
mutate "the outside-Terraform evidence not bound to the merge base" 's/ and \$n\.base_sha == \$in\.host\.merge_base//' t_nh_bind
mutate "the outside-Terraform clearing beside a Terraform trigger" 's/all\(\$t\[\]; nonhcl_only\)/true/' t_nh_merged
mutate "a changed file with no evidence entry ignored" 's/if \(\$e \| length\) != \(\$fs \| length\) then \[\]/if false then []/' t_nh_nofile
mutate "the profile read for one changed file only" 's/select\(all\(\$e\[\]; any/select(any(\$e[]; any/' t_nh_twofiles
mutate "the cap read only when every trigger is outside Terraform" 's/and any\(nonhcl_triggers\(\$b\)\[\];/and all(nonhcl_triggers(\$b)[];/' t_nh_hclcap
mutate "the outside-Terraform rationale not used" 's/and \$in\.nonhcl_cap then tx\("rationale-7-nonhcl"\)/and false then tx("rationale-7-nonhcl")/' t_nh_all
# Job-less workflow runs: CI that never ran. Ended action_required or failure with every read
# complete and nothing else open, the signal is jobless: approve with nits at best, one line each,
# named by file or unnamed, and a maintainer item in place of the author's request about failing checks.
JL='.jobless = [{workflow: "unit-test.yml", conclusion: "failure"}, {workflow: null, conclusion: "action_required"}]'
t_jobless() {
  render "$NONE" "" "$(checks jl unknown "$JL"' | .check_runs = []')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && printf '%s' "$MSG" | grep -q ', tier STANDARD$' \
    && grep -qxF "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["rationale-7-jobless"]')" "$O/comment.md" \
    && grep -qxF "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["todo-lead-7-jobless"]')" "$O/comment.md" \
    && grep -qxF 'Checks: not run, as a workflow ended without starting a job. Mergeable. No review yet. Threads resolved.' "$O/comment.md" \
    && grep -qxF 'Checks: workflow `unit-test.yml` ended `failure` without starting a job, so its tests never ran and say nothing about this change.' "$O/comment.md" \
    && grep -qxF 'Checks: workflow (unnamed) ended `action_required` without starting a job, so its tests never ran and say nothing about this change.' "$O/comment.md" \
    && grep -qxF -- '- [ ] Maintainer: approve or re-run the workflows that never started a job: `unit-test.yml`, (unnamed).' "$O/comment.md" \
    && ! grep -qF 'Fix the failing checks' "$O/comment.md" && ! grep -qF 'Check results could not be read' "$O/comment.md"
}
ordinary_case "checks: job-less runs alone are approve with nits at best, with a maintainer item" t_jobless
t_jobless_one() {
  render "$NONE" "" "$(checks jl1 unknown '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = []')"
  [ "$(rule)" = 7 ] && grep -qxF -- '- [ ] Maintainer: approve or re-run the workflow that never started a job: `pre-commit.yml`.' "$O/comment.md"
}
ordinary_case "checks: one job-less run names one workflow" t_jobless_one
JL1='.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = []'
t_jobless_low() {
  render "$LOWF" "" "$(checks jllow unknown "$JL1")"
  [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && printf '%s' "$MSG" | grep -q ', tier STANDARD$' \
    && grep -qxF "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["rationale-7"]')" "$O/comment.md" \
    && grep -qxF "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["todo-lead-7-jobless"]')" "$O/comment.md" \
    && grep -qxF -- '- [ ] Maintainer: approve or re-run the workflow that never started a job: `pre-commit.yml`.' "$O/comment.md"
}
ordinary_case "checks: job-less with a LOW finding stays approve with nits, the maintainer item kept" t_jobless_low
t_jobless_medium() {
  render "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")" "" "$(checks jlmed unknown "$JL1")"
  [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]
}
ordinary_case "checks: job-less with a MEDIUM finding blocks at rule 6" t_jobless_medium
# Ambiguous reads stay unknown: another conclusion, a queued check, a pending status, a failed read.
t_jobless_amb() { # name, checks update -> rule 4 with the job-less rationale
  render "$NONE" "" "$(checks "jla-$1" unknown "$2")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ] \
    && grep -qxF "$(jq -nr -L "$(dirname "$RCU")" 'include "render-comment"; texts["rationale-4-checks-jobless"]')" "$O/comment.md" \
    && grep -qF 'Checks: unknown, as a workflow ended without starting a job.' "$O/comment.md" \
    && grep -qF -- '- [ ] Maintainer: approve or re-run the workflow' "$O/comment.md"
}
if ordinary_cases; then
  t_jobless_amb cancelled '.jobless = [{workflow: "pre-commit.yml", conclusion: "cancelled"}] | .check_runs = []'; check "checks: a job-less run that ended cancelled stays unknown at rule 4" $?
  t_jobless_amb queued '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}]'; check "checks: a job-less run beside a queued check stays unknown at rule 4" $?
  t_jobless_amb pending '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = [] | .statuses = {state: "pending", total_count: 1}'; check "checks: a job-less run beside a pending status stays unknown at rule 4" $?
  t_jobless_amb reads '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = [] | .reads = "failed"'; check "checks: a job-less run with a failed read stays unknown at rule 4" $?
  t_jobless_amb ownjobs '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = [] | .own_jobs_unreadable = true'; check "checks: a job-less run with unreadable own jobs stays unknown at rule 4" $?
fi
# The missing jobs are no test evidence: a non-hcl-dependency trigger stays a gap beside a job-less run.
t_jobless_ci() {
  render "$NONE" "" "$(checks jlci unknown "$JL1"' | .check_runs = [{app_slug: "ci", check_suite_id: 2, conclusion: "success", id: 1, status: "completed"}]')" \
    "$(runf jlci '.behaviour.triggers = [{id: "T-001", file: "functions/app.py", line: null, category: "non-hcl-dependency", state: "unverifiable"}]')"
  [ "$(rule)" = 4 ] && ! grep -qF "the Checks signal gates" "$O/comment.md" \
    && grep -qF -- '- Behaviour change at `functions/app.py` (non-hcl-dependency): not verified.' "$O/comment.md"
}
ordinary_case "checks: a job-less run is no test evidence for a change outside Terraform" t_jobless_ci
t_jobless_fail() {
  render "$NONE" "" "$(checks jlf fail "$JL")"
  [ "$(rule)" = 3 ] && grep -qxF -- '- [ ] Fix the failing checks, or re-run them if your change did not cause the failure.' "$O/comment.md" \
    && grep -qF 'Maintainer: approve or re-run the workflows' "$O/comment.md"
}
BAD_TRIGGER_STATE="$(brun bs "[$(bt T-001 wrapper-change maybe)]" '[]')"
if ordinary_cases; then
  t_jobless_fail; check "checks: a real failing check run still blocks at rule 3, beside the maintainer item" $?
  render "$NONE" "" "$(checks jlbad fail "$JL"' | .check_runs = []')"
  check "checks: a checks file calling job-less runs a failure is rejected, not a block" "$([ "$(rule)" = 4 ] && grep -qxF "Checks: the host's check runs file was rejected." "$O/comment.md"; echo $?)"
  refused "a behaviour trigger state outside the five" "$G" "" "" "$BAD_TRIGGER_STATE"
  refused "a behaviour category outside the list" "$G" "" "" "$(brun bc "[$(bt T-001 cosmetic verified)]" '[]')"
  refused "a claim state inert" "$G" "" "" "$(brun bk '[]' '[{claim_id: "C-1", state: "inert"}]')"
  refused "41 behaviour triggers" "$G" "" "" "$(brun b41 "[$(for i in $(seq 1 41); do bt "$(printf 'T-%03d' "$i")" wrapper-change verified; done | paste -sd, -)]" '[]')"
fi
# The split cap: 40 triggers that may need evidence and 40 version floors or moved addresses beside them.
bts() { # count, category, first index -> that many triggers, comma separated
  for i in $(seq "$3" $(($3 + $1 - 1))); do bt "$(printf 'T-%03d' "$i")" "$2" verified; done | paste -sd, -
}
t_b80() { render "$G" "" "" "$(brun b80 "[$(bts 40 wrapper-change 1), $(bts 30 provider-version-floor-change 41), $(bts 10 moved-or-renamed-address 71)]" '[]')"; [ "$ST" = 0 ]; }
if ordinary_cases; then
  t_b80; check "behaviour: 40 triggers that need evidence beside 40 version floors and moved addresses render" $?
  refused "81 behaviour triggers" "$G" "" "" "$(brun b81 "[$(bts 40 wrapper-change 1), $(bts 41 provider-version-floor-change 41)]" '[]')"
  refused "41 behaviour triggers that need evidence beside version floors" "$G" "" "" "$(brun b41f "[$(bts 41 wrapper-change 1), $(bts 10 provider-version-floor-change 42)]" '[]')"
fi
t_b41m() { render "$G" "" "" "$(brun b41m "[$(bts 40 wrapper-change 1), $(bt T-041 provider-version-floor-change verified | jq -c '.also_categories = ["literal-argument-change"]')]" '[]')"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: a merged version floor counts toward the evidence cap" t_b41m
t_b41f() { render "$G" "" "" "$(brun b41f2 "[$(bts 41 wrapper-change 1), $(bts 10 provider-version-floor-change 42)]" '[]')"; [ "$ST" = 2 ]; }
t_b81() { render "$G" "" "" "$(brun b81m "[$(bts 40 wrapper-change 1), $(bts 41 provider-version-floor-change 41)]" '[]')"; [ "$ST" = 2 ]; }
mutate "the old total cap of 40 kept" 's/length <= 80\n/length <= 40\n/' t_b80
mutate "the total cap of 80 dropped" 's/type == "array" and length <= 80\n/type == "array"\n/' t_b81
mutate "the evidence cap dropped" 's/\n        and \(\[\.\[\] \| select\(type == "object" and \(\(\(\.category \| IN\("provider-version-floor-change", "moved-or-renamed-address"\)\)\n               and \(has\("also_categories"\) \| not\)\) \| not\)\)\] \| length\) <= 40//' t_b41f
mutate "a merged version floor read as off-ladder" 's/\n               and \(has\("also_categories"\) \| not\)\) \| not/) | not/' t_b41m
if ordinary_cases; then
  refused "a ran behaviour with a reason" "$G" "" "" "$(runf br '.behaviour = {status: "ran", reason: "mtf-facts failed", triggers: [], claims: [], capped: 0}')"
  refused "a not-run behaviour with triggers" "$G" "" "" "$(runf bt '.behaviour = {status: "not-run", reason: "mtf-facts failed", triggers: [{id: "T-001", file: "main.tf", line: 2, category: "wrapper-change", state: "unverifiable"}], claims: [], capped: 0}')"
  refused "a not-run reason outside the list" "$G" "" "" "$(runf bx '.behaviour = {status: "not-run", reason: "tired", triggers: [], claims: [], capped: 0}')"
  refused "a behaviour object with an extra key" "$G" "" "" "$(runf be '.behaviour = {status: "ran", reason: null, triggers: [], claims: [], capped: 0, levels: []}')"
  refused "a trigger path out of the module" "$G" "" "" "$(brun bp '[{id: "T-001", file: "../main.tf", line: 2, category: "wrapper-change", state: "verified"}]' '[]')"
fi
t_bgaps() { render "$LOWF" "" "" "$BUV"; [ "$(rule)" = 4 ]; }
t_bvi() { render "$(one review.verification-incomplete MEDIUM . null "S." "no code change: none.")"; [ "$(rule)" = 4 ]; }
t_bev() { render "$LOWF" "" "" "$BUV"; grep -q '^Behaviour evidence: 2 changes' "$O/comment.md"; }
t_bev_none() { render "$LOWF" "" "" "$BOK"; [ "$ST" = 0 ] && ! grep -q '^Behaviour evidence: ' "$O/comment.md"; }
t_bstate() { render "$G" "" "" "$BAD_TRIGGER_STATE"; [ "$ST" = 2 ]; }
mutate "behaviour gaps not counted" 's/ \+ \(\$b \| behaviour_gaps\)\),\n     unplanned:/),\n     unplanned:/' t_bgaps
mutate "unverified triggers not counted" 's/select\(\.state == "unverifiable"\)\] \| length\)/select(false)] | length)/' t_bgaps
mutate "review.verification-incomplete not an unknown" 's/, "review\.verification-incomplete"\];/];/' t_bvi
mutate "the evidence line dropped" 's/\+ evidence_lines\(\$b\)//' t_bev
mutate "the evidence line kept when every trigger and claim passed" 's/or \(\$b\.capped == 0 and all/or (false and all/' t_bev_none
mutate "any trigger state accepted" 's/\(\.state \| IN\("inert", "verified", "covered", "refuted", "unverifiable"\)\)/true/' t_bstate
# A run file without the behaviour key: outside a triage run the host did not run the step, an
# unknown with its line; in a triage run nothing more.
NO_BEHAVIOUR="$(runf nob 'del(.behaviour)')"
if ordinary_cases; then
  ladder "a run file with no behaviour key" "not approved COMMENT" 4 "$LOWF" "" "" "$NO_BEHAVIOUR"
  grep -qxF -- '- Behaviour check: not run by the host, so no change was classified or verified.' "$O/comment.md"
  check "behaviour: an absent key is the host's step not run" $?
  ladder "a triage run file with no behaviour key" "not approved COMMENT" 4 "$NONE" "" "" "$(runf nobt 'del(.behaviour) | .triage = true')"
  ! grep -q 'Behaviour check' "$O/comment.md"; check "behaviour: an absent key in triage adds no line" $?
fi
BREF="$(brun refu "[$(bt T-001 wrapper-change refuted)]" '[{claim_id: "C-1", state: "refuted"}]')"
# A refuted state blocks by itself at rule 2, whatever the review reported; a claim.* finding
# only words it, and one with no refuted state in the behaviour object is refused.
if ordinary_cases; then
  ladder "a refuted state with no claim finding" "block REQUEST_CHANGES" 2 "$LOWF" "" "" "$BREF"
  grep -qxF 'The behaviour evidence refutes a change or a claim of the description. Refuted behaviour blocks merge (ladder rule 2).' "$O/comment.md"
  check "behaviour: the rationale names the refuted evidence" $?
  todo | grep -qxF -- '- [ ] Behaviour change at `main.tf:2` (wrapper-change): the evidence refutes it. Fix the change or correct the description.'
  check "behaviour: an unreported refuted trigger is a checklist item" $?
fi
# --links also links the behaviour change, refuted and thread locations, which are not findings.
LB="https://github.com/example/terraform-aws-thing/blob/$HEAD"
if ordinary_cases; then
  render "$LOWF" "" "" "$BUV" "" --links
  grep -qxF -- "- Behaviour change at [\`main.tf:2\`]($LB/main.tf#L2) (wrapper-change): not verified." "$O/comment.md"
  check "links: a behaviour change location links to the file and line at the head" $?
  render "$LOWF" "" "" "$BREF" "" --links
  todo | grep -qxF -- "- [ ] Behaviour change at [\`main.tf:2\`]($LB/main.tf#L2) (wrapper-change): the evidence refutes it. Fix the change or correct the description."
  check "links: a refuted behaviour change in What to do links to the file and line" $?
  render "$(one structure.grouping LOW a.tf 1 "S." "F.")" "$(host utl '.unresolved_threads = [{path: "a.tf", line: 1}, {path: "b.tf", line: null}]')" "" "" "" --links
  grep -qxF -- "- [\`a.tf:1\`]($LB/a.tf#L1): this review has a finding at the same path and line." "$O/comment.md" \
    && grep -qxF -- "- [\`b.tf\`]($LB/b.tf): this review has no finding at the same path and line." "$O/comment.md"
  check "links: an unresolved thread location links to the file, with a fragment only for a line" $?

  ladder "a refuted state with only a LOW claim finding" "block REQUEST_CHANGES" 2 "$(one claim.refuted LOW main.tf 2 "S." "F.")" "" "" "$BREF"
  ladder "a refuted state with its claim finding" "block REQUEST_CHANGES" 2 "$(one claim.refuted HIGH main.tf 2 "S." "F.")" "" "" "$BREF"
  ! todo | grep -qF 'the evidence refutes it'; check "behaviour: a reported refutation is worded by its finding alone" $?
  ladder "a refuted state beside a CRITICAL compat break" "block REQUEST_CHANGES" 1 "$(one compat.expression-behaviour-changed CRITICAL main.tf 2 "S." "F.")" "" "" "$BREF"
  # A CRITICAL finding keeps rule 1 and its rationale; the refuted state only adds its item.
  ladder "a refuted state beside a CRITICAL non-compat finding" "block REQUEST_CHANGES" 1 "$(f structure.insecure-default CRITICAL main.tf 9 "S." "F." | list crit-ref)" "" "" "$BREF"
fi
cat > "$TMP/want-crit-ref" <<'EOT'
A CRITICAL finding is open. Any CRITICAL finding blocks merge (ladder rule 1).

Behaviour evidence: 1 change classified: 0 verified, 0 covered by a plan, 0 inert, 1 refuted, 0 not verified; 1 claim: 0 verified, 1 refuted, 0 not verified.

### What to do

To make this mergeable, resolve each checklist item below and push.

- [ ] `structure.insecure-default`: apply the Fix at `main.tf:9`.
- [ ] Behaviour change at `main.tf:2` (wrapper-change): the evidence refutes it. Fix the change or correct the description.
EOT
if ordinary_cases; then
  awk '/^A CRITICAL finding is open/ { on = 1 } on && /^### Findings$/ { exit } on' "$O/comment.md" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | cmp -s "$TMP/want-crit-ref" -
  check "behaviour: CRITICAL plus refuted, rationale and What to do byte for byte" $?
  refused "a claim finding with no refuted state" "$(one claim.refuted HIGH main.tf 2 "S." "F.")" "" "" "$BUV"
  refused "a claim finding with no behaviour object" "$(one claim.fix-not-effective HIGH main.tf 2 "S." "F.")" "" "" "$NO_BEHAVIOUR"
fi
t_babsent() { render "$LOWF" "" "" "$NO_BEHAVIOUR"; [ "$(rule)" = 4 ]; }
t_bref() { render "$LOWF" "" "" "$BREF"; [ "$(rule)" = 2 ]; }
t_bclaim() { render "$(one claim.refuted HIGH main.tf 2 "S." "F.")" "" "" "$BUV"; [ "$ST" = 2 ] && empty_out; }
mutate "an absent behaviour key passes" 's/else \{status: "not-run", reason: "not run by the host"/else null | {status: "not-run", reason: "not run by the host"/; s/elif \$run\.triage then null/elif true then null/' t_babsent
mutate "refuted states do not block" 's/ or \.refuted > 0 then \{rule: 2/ then {rule: 2/' t_bref
mutate "a claim finding with no refuted state accepted" 's/\|\| die "a claim\.\* finding with no refuted state in the behaviour object"/|| true/' t_bclaim
mutate "a behaviour string changed in the script only" 's/so no change was classified or verified/so nothing was classified/' t_table

# --- Tiers (comment-format.md, Tiers): COMPACT when every condition holds, else STANDARD, and
# the reported state of a trigger (verdict.md, Behaviour evidence).
#
# The pull request 556 fixture: one merged trigger at main.tf:156, complete, with 12 outstanding
# differences that F-001 explains, 20 claims verified, 3 of 9 examples stopped at a safety gate,
# and the description cut. The cap is the body item cap, 8000 bytes, a constant of the strings
# table, so this fixture is a description of 8200 bytes: host.json's prose-truncated entry says
# item body, 200 bytes omitted. The golden is the design's literal with "8000 bytes (200 cut)" and
# "under 8000 bytes" in place of its 4000 and 180; every other byte is the literal.
DIG="$(printf 'pr556' | shasum -a 256 | cut -c1-64)"
DIG2="$(printf 'stale' | shasum -a 256 | cut -c1-64)"
IDS="$(jq -nc '[("empty", "one-known", "empty-string-element", "null-element", "unknown-element", "wholly-unknown") as $c
  | ("length", "value") as $a | "T-001|L1|\($c)|\($a)"] | sort')"
PRE='{"source": "tool", "subject": ".:aws_rds_cluster.this", "predates_change": true}'
F556() { # extra jq object for F-001 -> findings file
  local extra="${1:-}"
  [ -n "$extra" ] || extra='{}'
  n=0
  { f compat.expression-behaviour-changed LOW main.tf 156 'null and empty-string elements of `var.vpc_security_group_ids` now reach the provider, and a null fails the plan.' \
      'reject them with a `validation` block in `variables.tf`, or say in the description that they now fail.' \
      "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i, evidence_digest: $d} + '"$extra")"
    f structure.argument-order LOW main.tf 43 '`tags` is not the last argument.' 'Move `tags` last.' "$PRE"
  } | list "f556-$oc"
}
CUT='{kind: "prose-truncated", item: "body", omitted: 200}'
H556="$(host h556 '.repo = "example/terraform-aws-rds-aurora" | .number = 556 | .could_not_run = ['"$CUT"']')"
T556() { # jq update of the trigger -> trigger json
  jq -nc --argjson i "$IDS" --arg d "$DIG" '{id: "T-001", file: "main.tf", line: 156, category: "wrapper-change",
    state: "unverifiable", complete: true, outstanding: $i, evidence_digest: $d} | '"${1:-.}"
}
CL20="$(jq -nc '[range(1; 21) | {claim_id: "C-\(.)", state: "verified"}]')"
R556() { # name, jq update -> run file
  runf "r556-$1" '.plan_ran = true | .plan_mode = "laptop" | .examples = {count: 9, skipped: 0, validated: 9}
    | .coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/serverless", reason: "plan gate G1"},
        {dir: "examples/mysql", reason: "plan gate G3"}, {dir: "examples/s3-import", reason: "plan gate G1"}]}
    | .behaviour = {status: "ran", reason: null, triggers: ['"$(T556)"'], claims: '"$CL20"', capped: 0} | '"${2:-.}"
}
cat > "$TMP/assess-556.txt" <<'EOF'
Dropping `compact()` fixes the plan: with an unknown group id the base kept the old value and the head shows an update. It also keeps null and empty-string elements of `vpc_security_group_ids`, and a null element now fails the plan; the description mentions only empty strings.
EOF
cat > "$TMP/want-556.md" <<'EOF'
Dropping `compact()` fixes the plan: with an unknown group id the base kept the old value and the head shows an update. It also keeps null and empty-string elements of `vpc_security_group_ids`, and a null element now fails the plan; the description mentions only empty strings.

**Not approved. A maintainer must check the points below before merge.** `validate` passed in all 9 examples; 6 were planned. Not checked: the description past 8000 bytes (200 cut), 3 of 9 examples not planned (example code is not run with credentials outside an isolated runner; a limit of the review, not a finding).

To get a conclusive review: shorten the description under 8000 bytes, and plan the 3 skipped examples in runner mode, an isolated container.

- LOW `compat.expression-behaviour-changed` `main.tf:156` - null and empty-string elements of `var.vpc_security_group_ids` now reach the provider, and a null fails the plan.
  - Fix: reject them with a `validation` block in `variables.tf`, or say in the description that they now fail.

<details><summary>Evidence and notes</summary>

- Not planned: `examples/mysql`, `examples/s3-import`, `examples/serverless`.
- Behaviour change at `main.tf:156` reported: judged in F-001 (12 differences). 20 claims verified.
- Predates this change: `structure.argument-order` at `main.tf:43` - `tags` is not the last argument.
</details>
EOF
tier() { printf '%s' "$MSG" | sed -n 's/^rendered .*, tier \([A-Z]*\)$/\1/p'; }
# rc name, findings, run [, host] [, extra args]: one render with the 556 host and assessment.
rc() { local fi="$1" ru="$2" ho="${3:-$H556}"; shift 3 2> /dev/null || shift $#; render "$fi" "$ho" "" "$ru" "$TMP/assess-556.txt" "$@"; }
reported_in() { grep -qF 'reported: judged in' "$O/comment.md"; }

t_556() { rc "$(F556)" "$(R556 gold)"; [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 4 ] && cmp -s "$O/comment.md" "$TMP/want-556.md"; }
if ordinary_cases; then
  t_556; check "tiers: pull request 556 renders COMPACT, the literal byte for byte" $?
  check "tiers: pull request 556 is inconclusive at rule 4, proposes COMMENT" "$([ "$(verdict)" = "not approved COMMENT" ]; echo $?)"
  check "tiers: COMPACT findings.json lists the routed finding last" "$(jq -e 'map(.id) == ["F-001", "F-002"] and all(.[]; keys == ["file","id","line","rule_id","severity","suggested_fix","summary"])' "$O/findings.json" > /dev/null; echo $?)"
  check "tiers: the COMPACT body of pull request 556 is at most 1400 bytes" "$([ "$(wc -c < "$O/comment.md")" -le 1400 ]; echo $?)"
fi
# Pull request 556 with the description finding: the body states only the empty strings, the
# LOW compat.expression-behaviour-changed refutes it, so compat.claim-contradicts-analysis is LOW
# too (one band below, never above). No rule 2 block: the verdict stays at rule 4.
F556C() {
  jq --arg s 'The description says only empty strings now reach the provider; null elements of `var.vpc_security_group_ids` reach it too.' \
    --arg x 'no code change: add to the description: "Dropping `compact()` also keeps null elements, and a null element now fails the plan."' \
    '.[:1] + [{id: "F-002", rule_id: "compat.claim-contradicts-analysis", severity: "LOW", file: ".", line: null,
      summary: $s, suggested_fix: $x, source: "llm"}] + (.[1:] | map(.id = "F-003"))' "$(F556)" > "$TMP/f556c.json"
  echo "$TMP/f556c.json"
}
{ sed -n '1,8p' "$TMP/want-556.md"
  printf '%s\n' '- LOW `compat.claim-contradicts-analysis` `.` - The description says only empty strings now reach the provider; null elements of `var.vpc_security_group_ids` reach it too.' \
    '  - Fix: no code change: add to the description: "Dropping `compact()` also keeps null elements, and a null element now fails the plan."'
  sed -n '9,$p' "$TMP/want-556.md"; } > "$TMP/want-556c.md"
t_556c() { rc "$(F556C)" "$(R556 claimdesc)"; [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 4 ] && cmp -s "$O/comment.md" "$TMP/want-556c.md"; }
if ordinary_cases; then
  t_556c; check "tiers: pull request 556 with its LOW description finding renders COMPACT, byte for byte" $?
  check "tiers: the LOW description finding blocks nothing, inconclusive at rule 4" "$([ "$(verdict)" = "not approved COMMENT" ]; echo $?)"
  rc "$(F556)" "$(R556 gold-std)" "" --standard
fi
# STANDARD at rule 4 with only Optional items and the gaps line: no What to do, the COMPACT
# action line under the verdict, and no evidence line, since every trigger and claim passed or
# was reported.
{ sed -n '1,4p' "$TMP/want-556.md"; sed -n '5,6p' "$TMP/want-556.md"
  printf '%s\n' 'A check this review needs could not run, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).' '' \
    '### Findings' '' '**LOW**' '' \
    '- `compat.expression-behaviour-changed` - `main.tf:156` - null and empty-string elements of `var.vpc_security_group_ids` now reach the provider, and a null fails the plan.' \
    '  - Fix: reject them with a `validation` block in `variables.tf`, or say in the description that they now fail.' \
    '- `structure.argument-order` - `main.tf:43` - `tags` is not the last argument.' '  - Fix: Move `tags` last.' '' \
    '### Checks that could not run' '' \
    '- Quoted prose was truncated, so part of the discussion was not read.' '- 2 examples were not planned: plan gate G1.' \
    '  - `examples/serverless`' '  - `examples/s3-import`' '- 1 example was not planned: plan gate G3.' '  - `examples/mysql`'
} > "$TMP/want-556s.md"
sed -i.bak '3s/ `validate` passed.*$//' "$TMP/want-556s.md"
if ordinary_cases; then
  check "tiers: --standard forces STANDARD on the same inputs, byte for byte" "$([ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && cmp -s "$O/comment.md" "$TMP/want-556s.md"; echo $?)"
  awk '/^### Checks that could not run$/ { on = 1; next } on' "$O/comment.md" | cmp -s - <(printf '%s\n' '' \
    '- Quoted prose was truncated, so part of the discussion was not read.' '- 2 examples were not planned: plan gate G1.' \
    '  - `examples/serverless`' '  - `examples/s3-import`' '- 1 example was not planned: plan gate G3.' '  - `examples/mysql`')
  check "tiers: STANDARD section 5 groups the not-planned examples by reason, golden, and lists no reported trigger" $?
  rc "$(F556)" "$(R556 gold-std-uv '.behaviour.claims[0].state = "unverifiable"')" "" --standard
  grep -qxF 'Behaviour evidence: 1 change classified: 0 verified, 0 covered by a plan, 0 inert, 1 reported in a finding, 0 refuted, 0 not verified; 20 claims: 19 verified, 0 refuted, 1 not verified.' "$O/comment.md"
  check "tiers: the STANDARD evidence line counts the reported trigger" $?
fi
t_cut() { rc "$(F556)" "$(R556 cut)" "$(host cut1 '.could_not_run = [{kind: "prose-truncated", item: "body", omitted: 31}]')"; [ "$(tier)" = COMPACT ] &&
  grep -qF 'Not checked: the description past 8000 bytes (31 cut), 3 of 9 examples not planned (example code is not run with credentials outside an isolated runner; a limit of the review, not a finding).' "$O/comment.md"; }
if ordinary_cases; then
  t_cut; check "tiers: the description cause takes the bytes omitted from host.json" $?
  rc "$(F556)" "$(R556 cutt)" "$(host cutt '.could_not_run = [{kind: "prose-truncated", item: "thread", omitted: 40}]')"
fi
std0() { [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ]; }
if ordinary_cases; then
  check "tiers: a thread item cut forces STANDARD" "$(std0; echo $?)"
  grep -qxF -- '- Quoted prose was truncated, so part of the discussion was not read.' "$O/comment.md"; check "tiers: STANDARD keeps its truncated prose line" $?
  rc "$(F556)" "$(R556 cuti)" "$(host cuti '.could_not_run = [{kind: "prose-truncated", item: "issue", omitted: 50}]')"
  check "tiers: a closing issue item cut forces STANDARD" "$(std0; echo $?)"
  grep -qxF -- '- Quoted prose was truncated, so part of the discussion was not read.' "$O/comment.md"; check "tiers: an issue cut renders the truncated prose line" $?
  rc "$(F556)" "$(R556 cuto)" "$(host cuto '.could_not_run = [{kind: "prose-truncated"}]')"
  check "tiers: a prose-truncated entry that names no item forces STANDARD" "$(std0; echo $?)"
fi
t_prose_once() {
  rc "$NONE" "$(runf prose1)" "$(host prose3 '.signals.mergeability = "unknown" | .could_not_run = [{kind: "prose-truncated", item: "body", omitted: 9}, {kind: "prose-truncated", item: "thread", omitted: 4}, {kind: "prose-truncated", item: "title", omitted: 2}, {kind: "patch-unavailable", path: "a.tf"}]')"
  std0 && [ "$(grep -c -xF -- '- Quoted prose was truncated, so part of the discussion was not read.' "$O/comment.md")" = 1 ] &&
    grep -qxF -- '- 2 checks could not run; see Checks that could not run.' "$O/comment.md"
}
ordinary_case "tiers: STANDARD renders one truncated prose line for three cut item classes and counts it once" t_prose_once

# The reported computation. std_uv: the render is STANDARD at rule 4 with the trigger listed.
std_uv() { [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && [ "$(rule)" = 4 ] && grep -qxF -- '- Behaviour change at `main.tf:156` (wrapper-change): not verified.' "$O/comment.md"; }
t_stale() { rc "$(F556 "{evidence_digest: \"$DIG2\"}")" "$(R556 stale)"; std_uv; }
ordinary_case "reported: a stale digest leaves the trigger unverifiable, STANDARD" t_stale
t_partial() { rc "$(F556 "{explains: $(jq -c '.[1:]' <<< "$IDS")}")" "$(R556 part)"; std_uv; }
ordinary_case "reported: a partial union leaves the trigger unverifiable" t_partial
t_joint() {
  n=0
  { f compat.expression-behaviour-changed LOW main.tf 156 'First half.' 'Fix one.' "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i[:6], evidence_digest: $d}')"
    f claim.refuted LOW main.tf 156 'Second half.' 'Fix two.' "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i[6:], evidence_digest: $d}')"
  } | list joint > /dev/null
  rc "$TMP/joint.json" "$(R556 joint '.behaviour.claims[0].state = "refuted"')"
  [ "$(rule)" = 2 ] && [ "$(tier)" = STANDARD ] && grep -qF ' 1 reported in a finding, ' "$O/comment.md"
}
ordinary_case "reported: two findings jointly cover the set, and a refuted claim still fires rule 2" t_joint
t_joint2() {
  n=0
  { f compat.expression-behaviour-changed LOW main.tf 156 'First half.' 'Fix one.' "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i[:6], evidence_digest: $d}')"
    f compat.expression-behaviour-changed LOW main.tf 156 'Second half.' 'Fix two.' "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i[6:], evidence_digest: $d}')"
  } | list joint2 > /dev/null
  rc "$TMP/joint2.json" "$(R556 joint2)"
  [ "$(tier)" = COMPACT ] && grep -qxF -- '- Behaviour change at `main.tf:156` reported: judged in F-001 and F-002 (12 differences). 20 claims verified.' "$O/comment.md"
}
ordinary_case "reported: two findings jointly, both named" t_joint2
t_super() { rc "$(F556 "{explains: ($(jq -c '. + ["T-001|L2|extra|value"]' <<< "$IDS"))}")" "$(R556 super)"; [ "$(tier)" = COMPACT ] && reported_in; }
ordinary_case "reported: a superset of ids covers, the extra id ignored" t_super
t_outset() {
  n=0
  { f compat.expression-behaviour-changed LOW main.tf 156 'All.' 'Fix.' "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i, evidence_digest: $d}')"
    f compat.expression-behaviour-changed LOW main.tf 156 'Other.' 'Fix.' "$(jq -nc --arg d "$DIG" '{explains: ["T-001|L3|other|action"], evidence_digest: $d}')"
  } | list outset > /dev/null
  rc "$TMP/outset.json" "$(R556 outset)"
  [ "$(tier)" = COMPACT ] && grep -qF 'reported: judged in F-001 (12 differences).' "$O/comment.md"
}
ordinary_case "reported: a finding with only out-of-set ids is ignored" t_outset
t_mixed() { rc "$(F556 "{explains: ($(jq -c '. + ["T-002|L1|empty|value"]' <<< "$IDS"))}")" "$(R556 mixed)"; std_uv; }
ordinary_case "reported: a finding mixing two triggers is ignored" t_mixed
t_where() { rc "$(F556)" "$(R556 where ".behaviour.triggers[0].line = 157")"; [ "$(tier)" = STANDARD ] && ! reported_in && ! grep -qF ' reported in a finding' "$O/comment.md"; }
ordinary_case "reported: a finding at another line is ignored" t_where
t_rule() { rc "$(printf '%s\n' "$(f structure.argument-order LOW main.tf 156 'S.' 'F.')" | jq -c --argjson i "$IDS" --arg d "$DIG" '. + {explains: $i, evidence_digest: $d}' | list rulebad)" "$(R556 rulebad)"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: explains on a rule that cannot explain" t_rule
t_incomplete() { rc "$(F556)" "$(R556 inc '.behaviour.triggers[0].complete = false')"; std_uv; }
ordinary_case "reported: complete false with a covered set stays unverifiable" t_incomplete
t_verified() { rc "$(F556)" "$(R556 ver '.behaviour.triggers[0] |= (.state = "verified" | .outstanding = [] | del(.evidence_digest))')"; [ "$(tier)" = COMPACT ] && ! reported_in; }
ordinary_case "reported: complete with an empty outstanding set is verified" t_verified
t_floor() { rc "$(F556 '{severity: "INFO"}')" "$(R556 floor)"; [ "$ST" = 2 ] && empty_out && printf '%s' "$MSG" | grep -qF 'below LOW, the floor'; }
if ordinary_cases; then
  t_floor; check "refused: a covering finding rated below LOW" $?
  refused "a digest with no outstanding difference" "$(F556)" "$H556" "" "$(R556 nodiff '.behaviour.triggers[0].outstanding = []')"
  refused "an outstanding id of another trigger" "$(F556)" "$H556" "" "$(R556 othid '.behaviour.triggers[0].outstanding += ["T-002|L1|a|value"]')"
  refused "outstanding ids out of order" "$(F556)" "$H556" "" "$(R556 order '.behaviour.triggers[0].outstanding |= reverse')"
  refused "an outstanding id outside the grammar" "$(F556)" "$H556" "" "$(R556 badid '.behaviour.triggers[0].outstanding = ["T-001|L5|a|value"]')"
  refused "a digest that is not 64 hex" "$(F556 '{evidence_digest: "abc"}')" "$H556" "" "$(R556 baddig)"
  refused "predates_change on a model finding" "$(F556 '{predates_change: true}')" "$H556" "" "$(R556 llmpre)"
  refused "a host.json item with no omitted count" "$(F556)" "$(host noom '.could_not_run = [{kind: "prose-truncated", item: "body"}]')" "" "$(R556 noom)"
  refused "a host.json omitted count of 0" "$(F556)" "$(host om0 '.could_not_run = [{kind: "prose-truncated", item: "body", omitted: 0}]')" "" "$(R556 om0)"
  refused "a host.json item outside the three" "$(F556)" "$(host omx '.could_not_run = [{kind: "prose-truncated", item: "readme", omitted: 3}]')" "" "$(R556 omx)"
  refused "a host.json item on another kind" "$(F556)" "$(host omk '.could_not_run = [{kind: "patch-unavailable", path: "a.tf", item: "body", omitted: 3}]')" "" "$(R556 omk)"
fi

# Every condition of the selector, one case each; the 556 fixture with one thing changed.
std() { check "tiers: $1 forces STANDARD" "$([ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && grep -qF '### ' "$O/comment.md"; echo $?)"; }
if ordinary_cases; then
  rc "$(F556 '{severity: "MEDIUM"}')" "$(R556 med)"; std "a MEDIUM finding with rule 4 outstanding"
  check "tiers: the MEDIUM case blocks at rule 6 over its unknowns" "$([ "$(rule)" = 6 ]; echo $?)"
  rc "$(F556)" "$(R556 uv '.behaviour.triggers += [{id: "T-002", file: "main.tf", line: 9, category: "default-change", state: "unverifiable"}]')"; std "an unverifiable trigger"
  rc "$(F556)" "$(R556 nocls '.behaviour = {status: "not-run", reason: "mtf-facts failed", triggers: [], claims: [], capped: 0}')"; std "a classifier that did not run"
  rc "$(F556)" "$(R556 floorcat '.behaviour.triggers += [{id: "T-002", file: "versions.tf", line: 5, category: "provider-version-floor-change", state: "verified"}]')"; std "a provider version floor change"
fi
four() { n=0; { f compat.expression-behaviour-changed LOW main.tf 156 'S.' 'F.' "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i, evidence_digest: $d}')"
  for i in 1 2 3; do f "$(rid $i)" LOW "x$i.tf" "$i" "S$i." "F$i."; done; } | list "four-$1"; }
GROUP_OF_THREE="$({ n=0; for i in 1 2 3; do f structure.wrong-file LOW "x$i.tf" "$i" "Same." "Same."; done; } | list g3b)"
GROUP_OF_THREE_RUN="$(R556 g3b '.behaviour.triggers[0] |= (.state = "verified" | .outstanding = [] | del(.evidence_digest))')"
if ordinary_cases; then
  rc "$(four a)" "$(R556 four)"; std "four counted findings"
  rc "$({ n=0; f compat.expression-behaviour-changed LOW main.tf 156 'S.' 'F.' "$(jq -nc --argjson i "$IDS" --arg d "$DIG" '{explains: $i, evidence_digest: $d}')"
    for i in 1 2; do f structure.wrong-file LOW "x$i.tf" "$i" "S$i." "F$i."; done; f structure.wrong-file LOW x3.tf 3 S1. F1.; } | list g3a)" "$(R556 g3)"
  check "tiers: four findings with a group of three force STANDARD" "$([ "$(tier)" = STANDARD ]; echo $?)"
  rc "$GROUP_OF_THREE" "$GROUP_OF_THREE_RUN"; std "a group of three"
fi
t_routed() {
  n=0
  { for i in 1 2 3; do f "$(rid $i)" LOW "x$i.tf" "$i" "S$i." "F$i."; done
    f structure.argument-order LOW main.tf 43 '`tags` is not the last argument.' 'Move `tags` last.' "$PRE"; } | list routed > /dev/null
  rc "$TMP/routed.json" "$(R556 routed '.behaviour.triggers[0] |= (.state = "verified" | .outstanding = [] | del(.evidence_digest))')"
  [ "$(tier)" = COMPACT ] && [ "$(grep -c '^- LOW ' "$O/comment.md")" = 3 ] &&
    grep -qxF -- '- Predates this change: `structure.argument-order` at `main.tf:43` - `tags` is not the last argument.' "$O/comment.md"
}
ordinary_case "tiers: a routed pre-existing LOW is uncounted and goes to the details block" t_routed
t_unrouted_med() {
  rc "$(printf '%s\n' "$(f structure.argument-order MEDIUM main.tf 43 'T.' 'M.' "$PRE")" | list premed)" "$(R556 premed)"
  [ "$(tier)" = STANDARD ] && grep -qF -- '- `structure.argument-order` - `main.tf:43` - T.' "$O/comment.md"
}
VERIFICATION_GAP="$(R556 vgap '.verify_gaps = [{dir: "examples/a", reason: "init failed"}] | .examples.validated = 8')"
if ordinary_cases; then
  t_unrouted_med; check "tiers: a pre-existing finding above LOW renders as a finding" $?
  rc "$(F556)" "$(R556 budget '.coverage.unplanned[0].reason = "budget"')"; std "an unlisted reason class"
  rc "$(F556)" "$VERIFICATION_GAP"; std "a cause outside the table (a verification gap)"
  rc "$(F556)" "$(R556 patch)" "$(host patch '.could_not_run = ['"$CUT"', {kind: "patch-unavailable", path: "main.tf"}]')"; std "a cause outside the table (a patch unavailable)"
  rc "$(F556)" "$(R556 thr)" "$(host thr '.could_not_run = ['"$CUT"'] | .unresolved_threads = [{path: "a.tf", line: 1}]')"; std "an unresolved thread"
  rc "$(F556)" "$(R556 noex 'del(.examples)')"; std "a run file without example counts"
  rc "$(printf '%s\n' "$(f review.tool-disputed LOW main.tf 43 'D.' 'no code change: decide.')" | list disp)" "$(R556 disp2 '.behaviour.triggers[0] |= (.state = "verified" | .outstanding = [] | del(.evidence_digest))')"; std "a disputed note"
fi
t_g0() {
  rc "$(F556)" "$(R556 g0 '.coverage.unplanned = [{dir: "examples/a", reason: "plan gate G0"}, {dir: "examples/b", reason: "plan gate G2"}]')"
  [ "$(tier)" = COMPACT ] && grep -qF 'Not checked: the description past 8000 bytes (200 cut), 1 of 9 examples not planned (example code is not run with credentials outside an isolated runner; a limit of the review, not a finding), 1 of 9 examples not planned (they hold files the safety checks refuse, such as state, override or variable files).' "$O/comment.md" &&
    grep -qxF 'To get a conclusive review: shorten the description under 8000 bytes, plan the 1 skipped example in runner mode, an isolated container, and remove the refused files from the 1 example.' "$O/comment.md"
}
ordinary_case "tiers: a G0 example gets its own clause, never the runner clause" t_g0
t_noplan() {
  rc "$NONE" "$(runf noplan '.examples = {count: 2, skipped: 0, validated: 2}
    | .coverage = {class: "none", inert: false, unplanned: [{dir: "examples/b", reason: "no AWS profile named"}, {dir: "examples/a", reason: "no AWS profile named"}]}')" "$HOST"
  [ "$(tier)" = COMPACT ] && cmp -s "$O/comment.md" <(printf '%s\n' "$(cat "$TMP/assess-556.txt")" '' \
    '**Not approved. A maintainer must check the points below before merge.** Not checked: no plan was run (no AWS profile named).' '' 'To get a conclusive review: name an AWS profile.' '' \
    '<details><summary>Evidence and notes</summary>' '' '- Not planned: `examples/a`, `examples/b`.' '</details>')
}
ordinary_case "tiers: coverage none for want of a profile, byte for byte" t_noplan
t_names() {
  rc "$(F556)" "$(R556 names '.coverage.unplanned = [{dir: "examples/z", reason: "plan gate G1"}, {dir: "examples/b c", reason: "plan gate G1"},
      {dir: "examples/a", reason: "plan gate G1"}, {dir: "examples/m", reason: "plan gate G1"}, {dir: "examples/k", reason: "plan gate G1"}]')"
  [ "$(tier)" = COMPACT ] && grep -qxF -- '- Not planned: `examples/a`, name withheld, `examples/k`, +2.' "$O/comment.md" &&
    ! grep -qF 'examples/z' "$O/comment.md" && ! grep -qF 'my mod' "$O/comment.md"
}
ordinary_case "tiers: names allowlisted and sorted, at most three and the count, a name outside the charset withheld" t_names
t_withheld_loc() {
  rc "$(F556 '{file: "my mod/main.tf"}')" "$(R556 wloc '.behaviour.triggers[0].file = "my mod/main.tf"')"
  [ "$(tier)" = COMPACT ] && grep -qF -- '- Behaviour change at name withheld reported: judged in F-001 (12 differences).' "$O/comment.md"
}
ordinary_case "tiers: a trigger location outside the charset is withheld in the details block" t_withheld_loc
# Text over a COMPACT cap renders STANDARD in place of a COMPACT-eligible body, with one line
# that names every offender; nothing is cut.
over() { # name, findings, assessment file, want message
  render "$1" "$H556" "" "$(R556 "over-$oc")" "$2"
  check "fallback: COMPACT $4 renders STANDARD" "$([ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] &&
    printf '%s\n' "$MSG" | grep -F "$FALLBACK" | grep -qF "$3" && [ -s "$O/result.json" ]; echo $?)"
}
{ head -c 351 /dev/zero | tr '\0' a; echo; } > "$TMP/a-351.txt"
if ordinary_cases; then
  over "$(F556)" "$TMP/a-351.txt" 'the assessment is 351 characters, limit 350' "an assessment over 350 characters"
fi
printf 'One.\n\nTwo.\n' > "$TMP/a-2p.txt"
if ordinary_cases; then
  over "$(F556)" "$TMP/a-2p.txt" 'the assessment is more than one paragraph, limit one' "an assessment of two paragraphs"
  over "$(F556 "{summary: \"$(head -c 201 /dev/zero | tr '\0' s)\"}")" "$TMP/assess-556.txt" 'finding F-001 summary is 201 characters, limit 200' "a summary over 200 characters"
  over "$(F556 "{suggested_fix: \"$(head -c 251 /dev/zero | tr '\0' s)\"}")" "$TMP/assess-556.txt" 'finding F-001 suggested_fix is 251 characters, limit 250' "a fix over 250 characters"
fi
# A needs decision: fix keeps the 600 the length targets give it: one of 409 characters, the
# length that once forced STANDARD, renders COMPACT, and one of 600 still does.
ND409="needs decision: $(head -c 393 /dev/zero | tr '\0' d)"
t_nd409() { rc "$(F556 "{suggested_fix: \"$ND409\"}")" "$(R556 nd409)"; [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && grep -qxF -- "  - Fix: $ND409" "$O/comment.md"; }
ordinary_case "tiers: a needs decision fix of 409 characters renders COMPACT" t_nd409
t_nd600() { rc "$(F556 "{suggested_fix: \"needs decision: $(head -c 584 /dev/zero | tr '\0' d)\"}")" "$(R556 nd600)"; [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ]; }
if ordinary_cases; then
  t_nd600; check "tiers: a needs decision fix of 600 characters renders COMPACT" $?
  over "$(F556 "{suggested_fix: \"Needs decision: $(head -c 393 /dev/zero | tr '\0' d)\"}")" "$TMP/assess-556.txt" 'finding F-001 suggested_fix is 409 characters, limit 250' "a fix of 409 characters without the exact needs decision prefix"
fi
# Every offender in one message, in input order, each with its length and its limit.
t_over_all() {
  jq --arg s1 "$(head -c 201 /dev/zero | tr '\0' s)" --arg x1 "$(head -c 260 /dev/zero | tr '\0' x)" \
    --arg s2 "$(head -c 230 /dev/zero | tr '\0' t)" '.[0].summary = $s1 | .[0].suggested_fix = $x1 | .[1].summary = $s2' \
    "$(F556)" > "$TMP/over-all.json"
  render "$TMP/over-all.json" "$H556" "" "$(R556 overall)" "$TMP/a-351.txt"
  [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && [ "$(printf '%s\n' "$MSG" | sed -n '1p')" = 'rendered STANDARD, over the COMPACT limits: the assessment is 351 characters, limit 350; finding F-001 summary is 201 characters, limit 200; finding F-001 suggested_fix is 260 characters, limit 250; finding F-002 summary is 230 characters, limit 200' ] &&
    [ "$(printf '%s\n' "$MSG" | wc -l | tr -d ' ')" = 2 ] && grep -qxF -- "$(head -c 201 /dev/zero | tr '\0' s)" <(jq -r '.[0].summary' "$O/findings.json")
}
ordinary_case "fallback: COMPACT every offender named in one line with its length and limit, the text kept whole" t_over_all
# The live case: one summary of 227 characters in a COMPACT-eligible run renders the STANDARD body
# the same inputs render with --standard, plus the fallback line.
t_227() {
  local s227; s227="$(head -c 227 /dev/zero | tr '\0' s)"
  rc "$(F556 "{summary: \"$s227\"}")" "$(R556 s227s)" "" --standard; cp "$O/comment.md" "$TMP/want-227.md"
  printf '%s\n' "$MSG" | grep -qF "$FALLBACK" && return 1
  rc "$(F556 "{summary: \"$s227\"}")" "$(R556 s227)"
  [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && cmp -s "$O/comment.md" "$TMP/want-227.md" &&
    [ "$(printf '%s\n' "$MSG" | sed -n '1p')" = 'rendered STANDARD, over the COMPACT limits: finding F-001 summary is 227 characters, limit 200' ]
}
ordinary_case "fallback: a COMPACT-eligible run with a summary of 227 characters renders STANDARD with the note" t_227
# Over a STANDARD cap the input is still refused: the message names the finding, field, length and limit.
t_std_fix() {
  render "$(F556 "{suggested_fix: \"needs decision: $(head -c 589 /dev/zero | tr '\0' d)\"}")" "$H556" "" "$(R556 std605)" "$TMP/assess-556.txt"
  [ "$ST" = 2 ] && empty_out && [ "$MSG" = 'render-comment.sh: over the STANDARD limits: finding F-001 suggested_fix is 605 characters, limit 600; send the finding back to the reviewer' ]
}
ordinary_case "refused: STANDARD a fix of 605 characters, the message names the finding, field, length and limit" t_std_fix

# The band of compat.claim-contradicts-analysis (quoted-claims.md): one below the highest compat.*
# code finding, compat.break-unexplained aside, and never without one. Above it, refused.
BAND_MSG='render-comment.sh: a `compat.claim-contradicts-analysis` finding is rated above the band of the `compat.*` code finding that refutes it, or has none; send it back to the reviewer'
band_refused() { # name, findings
  render "$2"
  check "refused: $1" "$([ "$ST" = 2 ] && empty_out && [ "$MSG" = "$BAND_MSG" ]; echo $?)"
}
t_band_low() { render "$({ f compat.expression-behaviour-changed LOW main.tf 1 "S." "F."; f compat.claim-contradicts-analysis HIGH . null "T." "no code change: G."; } | list band-low)"; [ "$ST" = 2 ] && empty_out && [ "$MSG" = "$BAND_MSG" ]; }
if ordinary_cases; then
  t_band_low; check "refused: a HIGH description finding beside a LOW code finding" $?
  band_refused "a description finding with no compat.* code finding" "$({ f compat.break-unexplained MEDIUM . null "S." "no code change: F."; f compat.claim-contradicts-analysis LOW . null "T." "no code change: G."; } | list band-none)"
  render "$({ f compat.variable-removed HIGH a.tf 1 "S." "F."; f compat.expression-behaviour-changed LOW b.tf 2 "U." "H."
    f compat.claim-contradicts-analysis MEDIUM . null "T." "no code change: G."; } | list band-ok)"
  check "band: a MEDIUM description finding below the highest code finding, HIGH, is accepted" "$([ "$ST" = 0 ] && [ "$(rule)" = 2 ]; echo $?)"
  render "$(F556 "{summary: \"$(head -c 201 /dev/zero | tr '\0' s)\"}")" "$H556" "" "$(R556 over-std)" "$TMP/a-351.txt" --standard
  check "tiers: the same text passes in STANDARD with --standard" "$([ "$ST" = 0 ] && [ "$(tier)" = STANDARD ]; echo $?)"
  render "$(F556 "{summary: \"$(head -c 501 /dev/zero | tr '\0' s)\"}")" "$H556" "" "$(R556 over-501)" "" --standard
  check "refused: STANDARD a summary over 500 characters, the message names the finding, the limit and the tier" "$([ "$ST" = 2 ] && empty_out && [ "$MSG" = 'render-comment.sh: over the STANDARD limits: finding F-001 summary is 501 characters, limit 500; send the finding back to the reviewer' ]; echo $?)"
fi
t_approve() {
  rc "$NONE" "$(runf appr '.plan_ran = true | .examples = {count: 9, skipped: 0, validated: 9}')" "$HOST"
  [ "$(tier)" = COMPACT ] && [ "$(verdict)" = "approve APPROVE" ] &&
    cmp -s "$O/comment.md" <(printf '%s\n' "$(cat "$TMP/assess-556.txt")" '' '**Good to merge.** `validate` passed in all 9 examples; 9 were planned.')
}
ordinary_case "tiers: approve, K equals M, byte for byte" t_approve
t_nits() {
  rc "$(printf '%s\n' "$(f structure.grouping LOW a.tf 1 'S.' 'F.')" | list nits)" "$(runf nits '.plan_ran = true | .examples = {count: 9, skipped: 0, validated: 8}')" "$HOST"
  [ "$(tier)" = COMPACT ] && [ "$(rule)" = 7 ] && cmp -s "$O/comment.md" <(printf '%s\n' "$(cat "$TMP/assess-556.txt")" '' \
    '**Good to merge, with nits.** `validate` passed in 8 of 9 examples; 9 were planned.' '' '- LOW `structure.grouping` `a.tf:1` - S.' '  - Fix: F.')
}
if ordinary_cases; then
  t_nits; check "tiers: approve with nits, K below M, byte for byte" $?
  refused "example counts with more validated than verified" "$G" "" "" "$(runf exbad '.examples = {count: 2, skipped: 0, validated: 2} | .verify_gaps = [{dir: "examples/a", reason: "init failed"}]')"
  refused "example counts below the unplanned examples" "$G" "" "" "$(runf exbad2 '.examples = {count: 1, skipped: 0, validated: 1} | .coverage = {class: "none", inert: false, unplanned: [{dir: "a", reason: "budget"}, {dir: "b", reason: "budget"}]}')"
  refused "an unknown argument after --standard" "$G" "" "" "" "" --standard --compact
fi
# Examples skipped as a version bump only count among the selected examples: 6 selected, 5 of
# them skipped, 1 verified that passed validate, 3 not planned renders, each count stated once.
t_vbump() {
  rc "$(F556)" "$(R556 vbump '.examples = {count: 6, skipped: 5, validated: 1}')"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 4 ] &&
    cmp -s "$O/comment.md" <(sed -e 's/`validate` passed in all 9 examples; 6 were planned\./`validate` passed in 1 of 6 examples and 5 were skipped as a version bump only; 3 were planned./' \
      -e 's/3 of 9 examples not planned/3 of 6 examples not planned/' "$TMP/want-556.md")
}
if ordinary_cases; then
  t_vbump; check "examples: 5 of 6 skipped as a version bump only and 3 not planned render, byte for byte" $?
  refused "example counts of the verified examples only, below the unplanned examples" "$(F556)" "$H556" "" "$(R556 vbump1 '.examples = {count: 1, skipped: 0, validated: 1}')"
fi
t_exbad3() { render "$G" "" "" "$(runf exbad3 '.examples = {count: 6, skipped: 5, validated: 2}')"; [ "$ST" = 2 ] && empty_out; }
if ordinary_cases; then
  t_exbad3; check "refused: example counts with more validated and skipped than selected" $?
  refused "example counts without the skipped count" "$G" "" "" "$(runf exbad4 '.examples = {count: 2, validated: 2}')"
fi

# The plan pass mode (plan-pass.md, Runner or laptop): runner mode still refuses what a gate hit
# there names, so the runner clause is advice only after a laptop-mode pass. A gate hit after a
# runner-mode pass, or with no mode, is a cause outside the table.
t_runner() {
  rc "$(F556)" "$(R556 runner '.plan_mode = "runner"')"
  std0 && [ "$(rule)" = 4 ] && ! grep -qF 'runner mode' "$O/comment.md" &&
    grep -qxF -- '- 2 examples were not planned: plan gate G1.' "$O/comment.md"
}
if ordinary_cases; then
  t_runner; check "tiers: a gate hit after a runner-mode pass forces STANDARD with no runner advice" $?
  rc "$(F556)" "$(R556 nomode 'del(.plan_mode)')"
  check "tiers: a gate hit with no plan mode forces STANDARD with no runner advice" "$(std0 && ! grep -qF 'runner mode' "$O/comment.md"; echo $?)"
  rc "$(F556)" "$(R556 g0run '.plan_mode = "runner" | .coverage.unplanned = [{dir: "examples/a", reason: "plan gate G0"}]')"
  check "tiers: a G0 hit after a runner-mode pass forces STANDARD" "$(std0; echo $?)"
  refused "a plan mode outside the two" "$G" "" "" "$(runf badmode '.plan_mode = "cloud"')"
fi
t_one() {
  rc "$(F556)" "$(R556 one1 '.coverage.unplanned = [{dir: "examples/a", reason: "plan gate G3"}]')"
  [ "$(tier)" = COMPACT ] && grep -qxF 'To get a conclusive review: shorten the description under 8000 bytes, and plan the 1 skipped example in runner mode, an isolated container.' "$O/comment.md"
}
ordinary_case "tiers: one gated example takes the one form" t_one
# also_categories: the version floor condition reads every category of a merged trigger.
t_alsofloor() {
  rc "$(F556)" "$(R556 also '.behaviour.triggers += [{id: "T-002", file: "versions.tf", line: 5, category: "literal-argument-change", also_categories: ["provider-version-floor-change"], state: "verified"}]')"
  std0
}
if ordinary_cases; then
  t_alsofloor; check "tiers: a version floor change among also_categories forces STANDARD" $?
  rc "$(F556)" "$(R556 also2 '.behaviour.triggers += [{id: "T-002", file: "x.tf", line: 5, category: "literal-argument-change", also_categories: ["default-change"], state: "verified"}]')"
  check "tiers: another category among also_categories keeps COMPACT" "$([ "$(tier)" = COMPACT ]; echo $?)"
  refused "an also_categories entry outside the list" "$(F556)" "$H556" "" "$(R556 alsobad '.behaviour.triggers[0].also_categories = ["cosmetic"]')"
  refused "an also_categories entry twice" "$(F556)" "$H556" "" "$(R556 alsodup '.behaviour.triggers[0].also_categories = ["default-change", "default-change"]')"
  refused "an empty also_categories" "$(F556)" "$H556" "" "$(R556 alsoempty '.behaviour.triggers[0].also_categories = []')"
fi
# The grammar: differences and a digest belong to an unverifiable trigger, and explains to a digest.
t_passdiff() { rc "$(F556)" "$(R556 passd '.behaviour.triggers[0].state = "verified"')"; [ "$ST" = 2 ] && empty_out; }
if ordinary_cases; then
  t_passdiff; check "refused: a verified trigger with outstanding differences and a digest" $?
  refused "a covered trigger with a digest" "$(F556)" "$H556" "" "$(R556 covd '.behaviour.triggers[0].state = "covered"')"
  refused "an inert trigger with outstanding differences" "$(F556)" "$H556" "" "$(R556 inertd '.behaviour.triggers[0] |= (.state = "inert" | del(.evidence_digest))')"
fi
t_nodig() { rc "$(printf '%s\n' "$(f compat.expression-behaviour-changed LOW main.tf 156 S. F. "$(jq -nc --argjson i "$IDS" '{explains: $i}')")" | list nodig)" "$(R556 nodig)"; [ "$ST" = 2 ] && empty_out; }
if ordinary_cases; then
  t_nodig; check "refused: a finding with explains and no evidence_digest" $?
  refused "a finding with an evidence_digest and no explains" "$(printf '%s\n' "$(f compat.expression-behaviour-changed LOW main.tf 156 S. F. "{\"evidence_digest\": \"$DIG\"}")" | list digonly)" "$H556" "" "$(R556 digonly)"
fi
# The predates line is in the details block, so its location is allowlisted too.
t_predloc() {
  rc "$(printf '%s\n' "$(f structure.argument-order LOW 'my mod/x.tf' 4 'T.' 'M.' "$PRE")" | list predloc)" \
    "$(R556 predloc '.behaviour.triggers[0] |= (.state = "verified" | .outstanding = [] | del(.evidence_digest))')"
  [ "$(tier)" = COMPACT ] && grep -qxF -- '- Predates this change: `structure.argument-order` at name withheld - T.' "$O/comment.md"
}
ordinary_case "tiers: a predates location outside the charset is withheld" t_predloc
# The examples jq of SKILL.md, Step 10, on verify-pass.sh output of the shape verify-pass.md gives:
# only verified directories count, and validated counts those whose head validate exited 0.
t_examples_jq() {
  local q; q="$(sed -n 's/.*`examples`, `{"count": M, "validated": K}`, from .*: `jq '"'"'\(.*\)'"'"'`\..*/\1/p' "$STEPS")"
  [ -n "$q" ] && jq -n '{head_sha: "h", base_sha: "b", terraform_version: null, selection: {}, dirs: [
      {dir: "examples/a", reason: "verified", affected: "touched", head: {init: 0, validate: 0, record: "code-result", line: null}, base: null, outside: false},
      {dir: "examples/b", reason: "verified", affected: "all", head: {init: 0, validate: 1, record: "code-result", line: "x"}, base: null, outside: false},
      {dir: "examples/c", reason: "skipped-version-bump", affected: "all", head: null, base: null, outside: false},
      {dir: "examples/d", reason: "skipped-symlink", affected: "all", head: null, base: null, outside: false}]}' |
    jq -c "$q" | grep -qxF '{"count":2,"validated":1}'
}
ordinary_case "SKILL.md: the examples jq counts verified directories only, on the verify-pass output shape" t_examples_jq

# Case functions for the self-check below.
t_floorcat() { rc "$(F556)" "$(R556 floorcat2 '.behaviour.triggers += [{id: "T-002", file: "versions.tf", line: 5, category: "provider-version-floor-change", state: "verified"}]')"; [ "$(tier)" = STANDARD ]; }
t_four() { rc "$(four b)" "$(R556 fourb)"; [ "$(tier)" = STANDARD ]; }
t_g3() { rc "$GROUP_OF_THREE" "$GROUP_OF_THREE_RUN"; [ "$(tier)" = STANDARD ]; }
t_vgap() { rc "$(F556)" "$VERIFICATION_GAP"; [ "$(tier)" = STANDARD ]; }
t_over() { render "$(F556)" "$H556" "" "$(R556 overm)" "$TMP/a-351.txt"; [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && printf '%s\n' "$MSG" | grep -qF "$FALLBACK"; }
t_force() { rc "$(F556)" "$(R556 force)" "" --standard; [ "$(tier)" = STANDARD ]; }
t_root_rule0_item() { t_root_rule0; [ "$ST" = 0 ] && todo | grep -qxF -- '- [ ] Resolve `compat.claim-contradicts-analysis`: see its Fix under Findings.'; }
t_root_one_item() { t_root_one; [ "$ST" = 0 ] && todo | grep -qxF -- '- [ ] Resolve `scope.boundary`: see its Fix under Findings.'; }

# Negative self-check for the tier rules.
mutate "the subset-of-union test dropped" 's/if \(\$t\.outstanding - \[\$e\[\]\.explains\[\]\]\) == \[\] then/if true then/' t_partial
mutate "the digest compare dropped" 's/\n  and \.evidence_digest == \$t\.evidence_digest;/;/' t_stale
mutate "the one-trigger rule dropped" 's/\(\[\.explains\[\] \| split\("\|"\)\[0\]\] \| unique\) == \[\$t\.id\]/true/' t_mixed
mutate "the file and line match dropped" 's/and \.file == \$t\.file and \.line == \$t\.line/and true/' t_where
mutate "complete not required" 's/and \.complete == true and/and/' t_incomplete
mutate "the floor not named" 's/&& die "a finding that explains differences is rated below LOW/\&\& true "/' t_floor
mutate "the version floor condition dropped" 's/and \(any\(\.category, \(\.also_categories \/\/ \[\]\)\[\]; \. == "provider-version-floor-change"\) \| not\)/and true/' t_floorcat
mutate "also_categories not read for the version floor" 's/any\(\.category, \(\.also_categories \/\/ \[\]\)\[\]; \. == "provider-version-floor-change"\)(?= \| not)/any(.category; . == "provider-version-floor-change")/' t_alsofloor
mutate "prose-truncated entries each counted" 's/def cnr_count: .*/def cnr_count: length;/' t_prose_once
mutate "gate advice after a runner-mode pass" 's/or \(\$run\.plan_mode != "laptop" and/or (false and/' t_runner
mutate "the one form of an action clause dropped" 's/\(if \.count == 1 then "-one" else "-many" end\)/"-many"/' t_g0
mutate "a passing trigger with differences accepted" 's/\(\$pass and \(\(\.outstanding \/\/ \[\]\) != \[\] or has\("evidence_digest"\)\)\) \| not\)/true)/' t_passdiff
mutate "explains without a digest accepted" 's/and \(has\("explains"\) == has\("evidence_digest"\)\)//' t_nodig
mutate "the predates location not allowlisted" 's/tx\("evidence-predates"; \{rule_id, location: safe_loc\(\$p\)/tx("evidence-predates"; {rule_id, location: loc(\$p)/' t_predloc
mutate "the finding cap dropped" 's/and \(\$counted \| length\) <= 3/and true/' t_four
mutate "the group condition dropped" 's/and all\(\$counted \| groups\[\]; \(\.items \| length\) < 3\)/and true/' t_g3
mutate "routing ignores predates_change" 's/and \.predates_change == true;/and false;/' t_routed
mutate "causes outside the table admitted" 's/and \(\$c\.other \| not\)/and true/' t_vgap
mutate "G0 sent to the runner clause" 's/\{"plan gate G0": "file-gate"/{"plan gate G0": "safety-gate"/' t_g0
mutate "the name allowlist dropped" 's/def allowed: test\("\^\[A-Za-z0-9\._\/-\]\+\$"\);/def allowed: true;/' t_names
mutate "names not sorted" 's/def name_list: sort \|/def name_list:/' t_names
mutate "the COMPACT caps dropped" 's/then compact_refusal\(\$in\) else null end/then null else null end/' t_over
mutate "the STANDARD fallback removed" 's/(if \$fit) and \$over == null( then "COMPACT")/$1$2/' t_227
mutate "the fallback line not printed" 's/jq -r \x27\.fallback \/\/ empty[^\n]*\n//' t_over_all
mutate "the STANDARD caps named only by the schema check" 's/\[ -z "\$over" \] \|\| die/true ||/' t_std_fix
mutate "the needs decision fix held to 250 in COMPACT" 's/then 600 else 250 end/then 250 else 250 end/' t_nd409
mutate "the fallback line reworded in the script only" 's/"rendered STANDARD, \\\(\.\)"/"tier STANDARD, \\(.)"/' t_fallback_stated
mutate "only the first COMPACT offender named" 's/\(\$o \| join\("; "\)\)/\$o[0]/' t_over_all
mutate "the description band not enforced" 's/def band_ok:/def band_ok: true; def band_ok_unused:/' t_band_low
mutate "the module root item dropped under rule 0" 's/def compat_item: [^\n]*/def compat_item: (.rule | startswith("compat."));/' t_root_rule0_item
mutate "the module root item dropped" 's/elif all\(\.items\[\]; \.file == "\."\)/elif false/' t_root_one_item
mutate "--standard ignored" 's/--standard\) standard=true; shift ;;/--standard) shift ;;/' t_force
mutate "a COMPACT string changed in the script only" 's/plan the \{count\} skipped examples in runner mode, an isolated container/plan the {count} examples in runner mode/' t_table
mutate "the verdict line drops the validate sentence" 's/\(if \$run\.plan_ran then " " \+ tx/(if false then " " + tx/' t_556
mutate "every prose-truncated entry its own line" 's/select\(\.value\.kind != "prose-truncated" or \.key == \$first\)/select(true)/' t_prose_once
mutate "reported triggers counted as gaps" 's/\. \+ \{state: "reported", judged_by: \[\$e\[\]\.id\]\}/./' t_556

# --- Covered safety-gate skips (verdict.md, Covered safety-gate skips): the run file's
# coverage.covered_skips, from skip-coverage.sh, takes the skipped examples off rule 4 only when
# every condition holds for every one of them, all or nothing; else the body is the one the run
# file without the key renders. The 556 fixture with its description whole and a witness for each
# of its three skips.
H556N="$(host h556n '.repo = "example/terraform-aws-rds-aurora" | .number = 556')"
W1='{attribute: "vpc_security_group_ids", example: "examples/autoscaling", address: "module.aurora.aws_rds_cluster.this"}'
COVJ='[{dir: "examples/mysql", gate: "G3", path: "main.tf", witnesses: ['"$W1"']},
  {dir: "examples/s3-import", gate: "G1", path: "main.tf", witnesses: ['"$W1"']},
  {dir: "examples/serverless", gate: "G1", path: "main.tf", witnesses: ['"$W1"']}]'
R556K() { # name [, jq update] -> the 556 run file with covered skips
  R556 "$1" '.coverage += {covered_skips: '"$COVJ"', skip_head_sha: "'"$HEAD"'", skip_base_sha: "'"$BASE"'"} | '"${2:-.}"
}
VER='.behaviour.triggers[0] |= (.state = "verified" | .outstanding = [] | del(.evidence_digest))'
cat > "$TMP/want-556k.md" <<'EOF'
Dropping `compact()` fixes the plan: with an unknown group id the base kept the old value and the head shows an update. It also keeps null and empty-string elements of `vpc_security_group_ids`, and a null element now fails the plan; the description mentions only empty strings.

**Good to merge, with nits.** `validate` passed in all 9 examples; 6 were planned. 3 of 9 examples were not planned because of the review safety checks; the changed code was planned in `examples/autoscaling` (see notes).

- LOW `compat.expression-behaviour-changed` `main.tf:156` - null and empty-string elements of `var.vpc_security_group_ids` now reach the provider, and a null fails the plan.
  - Fix: reject them with a `validation` block in `variables.tf`, or say in the description that they now fail.
- LOW `compat.claim-contradicts-analysis` `.` - The description says only empty strings now reach the provider; null elements of `var.vpc_security_group_ids` reach it too.
  - Fix: no code change: add to the description: "Dropping `compact()` also keeps null elements, and a null element now fails the plan."

<details><summary>Evidence and notes</summary>

- Not planned: `examples/mysql` (G3 hit in `main.tf`, same at base 89abcde).
- Not planned: `examples/s3-import` (G1 hit in `main.tf`, same at base 89abcde).
- Not planned: `examples/serverless` (G1 hit in `main.tf`, same at base 89abcde).
- Covered by: `vpc_security_group_ids` planned in `examples/autoscaling` as `module.aurora.aws_rds_cluster.this` at 0123456.
- Behaviour change at `main.tf:156` reported: judged in F-001 (12 differences). 20 claims verified.
- Predates this change: `structure.argument-order` at `main.tf:43` - `tags` is not the last argument.
</details>
EOF
t_cov_gold() { rc "$(F556C)" "$(R556K kgold)" "$H556N"; [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 7 ] && cmp -s "$O/comment.md" "$TMP/want-556k.md"; }
ordinary_case "covered: pull request 556 with its skips covered renders COMPACT at rule 7, byte for byte" t_cov_gold
# Two examples skipped as a version bump only are a decision, no unknown: the skips stay covered.
t_cov_vbump() {
  rc "$(F556C)" "$(R556K kvbump '.examples = {count: 9, skipped: 2, validated: 7}')" "$H556N"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 7 ] &&
    cmp -s "$O/comment.md" <(sed 's/`validate` passed in all 9 examples; 6 were planned\./`validate` passed in 7 of 9 examples and 2 were skipped as a version bump only; 6 were planned./' "$TMP/want-556k.md")
}
if ordinary_cases; then
  t_cov_vbump; check "covered: version bump skips keep the covered skips at rule 7, byte for byte" $?
  check "covered: approve with nits proposes COMMENT" "$([ "$(verdict)" = "approve with nits COMMENT" ]; echo $?)"
  check "covered: findings.json lists the routed finding last" "$(jq -e 'map(.id) == ["F-001", "F-002", "F-003"]' "$O/findings.json" > /dev/null; echo $?)"

  # The covered lines sit in the collapsed details block, about 80 bytes per skipped example and
  # one witness line of about 130 for all three; the part a reader sees first, above it, takes one
  # sentence and loses the action line, so it stays near the 556 body's own (1723 and 1097 bytes). The 1400 bound of the inconclusive 556 body above is unchanged.
  check "covered: the COMPACT body is at most 2000 bytes, at most 1150 above its details block" \
    "$([ "$(wc -c < "$TMP/want-556k.md")" -le 2000 ] && [ "$(awk '/^<details>/ { exit } { print }' "$TMP/want-556k.md" | wc -c)" -le 1150 ]; echo $?)"
fi

# unch name, findings, run [, host] [, checks]: the covered run file renders the body, verdict and
# tier of the same run file without the covered keys.
unch() {
  local fi="$2" ru="$3" ho="${4:-$H556N}" ch="${5:-$CHK}" b1
  jq 'del(.coverage.covered_skips, .coverage.skip_head_sha, .coverage.skip_base_sha)' "$ru" > "$ru.plain"
  render "$fi" "$ho" "$ch" "$ru" "$TMP/assess-556.txt"; b1="$O"
  [ "$ST" = 0 ] && ! grep -qE 'Covered by: |review safety checks' "$O/comment.md" || return 1
  render "$fi" "$ho" "$ch" "$ru.plain" "$TMP/assess-556.txt"
  [ "$ST" = 0 ] && cmp -s "$b1/comment.md" "$O/comment.md" && cmp -s "$b1/result.json" "$O/result.json"
}
t_cov_partial() { unch x "$(F556C)" "$(R556K kpart '.coverage.covered_skips |= .[:2]')"; }
t_cov_runner() { unch x "$(F556C)" "$(R556K krun '.plan_mode = "runner"')"; }
t_cov_nomode() { unch x "$(F556C)" "$(R556K knomode 'del(.plan_mode)')"; }
t_cov_g0() { unch x "$(F556C)" "$(R556K kg0 '.coverage.unplanned += [{dir: "examples/a", reason: "plan gate G0"}]')"; }
t_cov_noprof() { unch x "$(F556C)" "$(R556K knoprof '.coverage.unplanned += [{dir: "examples/a", reason: "no AWS profile named"}]')"; }
t_cov_refuted() { unch x "$(F556C)" "$(R556K kref '.behaviour.claims[0].state = "refuted"')"; }
t_cov_reftrig() { unch x "$(F556C)" "$(R556K kreft '.behaviour.triggers += [{id: "T-002", file: "main.tf", line: 9, category: "default-change", state: "refuted"}]')"; }
t_cov_uvclaim() { unch x "$(F556C)" "$(R556K kuvc '.behaviour.claims[0].state = "unverifiable"')"; }
t_cov_uvtrig() { unch x "$(F556C)" "$(R556K kuvt '.behaviour.triggers += [{id: "T-002", file: "main.tf", line: 9, category: "default-change", state: "unverifiable"}]')"; }
t_cov_notrun() { unch x "$(F556C)" "$(R556K knr '.behaviour = {status: "not-run", reason: "mtf-facts failed", triggers: [], claims: [], capped: 0}')"; }
t_cov_nobeh() { unch x "$(F556C)" "$(R556K knob 'del(.behaviour)')"; }
t_cov_capped() { unch x "$(F556C)" "$(R556K kcap '.behaviour.capped = 1')"; }
t_cov_zero() { unch x "$(F556C)" "$(R556K kzero '.behaviour.triggers = [] | .behaviour.claims = []')"; }
t_cov_validated() { unch x "$(F556C)" "$(R556K kval '.examples.validated = 8')"; }
t_cov_vgap() { unch x "$(F556C)" "$(R556K kvgap '.verify_gaps = [{dir: "examples/b", reason: "init failed"}] | .examples.validated = 8')"; }
t_cov_triage() { unch x "$(F556C)" "$(R556K ktri '.triage = true')"; }
t_cov_inert() { unch x "$(F556C)" "$(R556K kinert '.coverage.inert = true')"; }
t_cov_head() { unch x "$(F556C)" "$(R556K khead '.coverage.skip_head_sha = "'"$BASE"'"')"; }
t_cov_witself() { unch x "$(F556C)" "$(R556K kwit '.coverage.covered_skips[1].witnesses[0].example = "examples/mysql"')"; }
t_cov_gate() { unch x "$(F556C)" "$(R556K kgate '.coverage.covered_skips[0].gate = "G1"')"; }
t_cov_extra() { unch x "$(F556C)" "$(R556K kextra '.coverage.covered_skips += [{dir: "examples/other", gate: "G1", path: "main.tf", witnesses: ['"$W1"']}]')"; }
t_cov_dup() { unch x "$(F556C)" "$(R556K kdup '.coverage.unplanned += [{dir: "examples/mysql", reason: "plan gate G3"}]')"; }
t_cov_cut() { unch x "$(F556C)" "$(R556K kcut)" "$H556"; }
t_cov_patch() { unch x "$(F556C)" "$(R556K kpatch)" "$(host kpatch '.could_not_run = [{kind: "patch-unavailable", path: "main.tf"}]')"; }
t_cov_signal() { unch x "$(F556C)" "$(R556K ksig)" "$(host ksig '.signals.mergeability = "unknown"')"; }
t_cov_checks() { unch x "$(F556C)" "$(R556K kchk)" "$H556N" "$(checks kunk unknown)"; }
t_cov_review() {
  jq '. + [{id: "F-004", rule_id: "review.verification-incomplete", severity: "LOW", file: "main.tf", line: null,
    summary: "S.", suggested_fix: "F.", source: "llm"}]' "$(F556C)" > "$TMP/f556r.json"
  unch x "$TMP/f556r.json" "$(R556K krev)"
}
if ordinary_cases; then
  for c in "one skipped example not covered:partial" "a runner-mode plan pass:runner" "no plan mode:nomode" \
    "a G0 example among the skips:g0" "an example not planned for want of a profile:noprof" \
    "a refuted claim:refuted" "a refuted trigger:reftrig" "an unverifiable claim:uvclaim" "an unverifiable trigger:uvtrig" \
    "a behaviour step that did not run:notrun" "no behaviour object:nobeh" "triggers over the cap:capped" \
    "no trigger and no claim:zero" "validate passed in fewer examples than selected:validated" "a verification gap:vgap" \
    "a triage run:triage" "an inert change:inert" "skip_head_sha of another head:head" \
    "a witness that is one of the skipped examples:witself" "a covered entry under another gate:gate" \
    "a covered entry that is no skip:extra" "an example listed twice as not planned:dup" "the description cut:cut" \
    "a patch unavailable:patch" "a host signal unknown:signal" "the checks unknown:checks" "a review.* finding:review"; do
    "t_cov_${c##*:}"; check "covered: ${c%:*} leaves the body as without covered_skips" $?
  done
  t_cov_refuted; check "covered: a refuted claim still blocks at rule 2" "$([ "$(rule)" = 2 ]; echo $?)"
fi

# A malformed covered_skips is refused: exit 2, nothing written.
kref() { refused "covered_skips $1" "$(F556C)" "$H556N" "" "$(R556K "kbad-$oc" "$2")"; }
if ordinary_cases; then
  kref "that is not a list" '.coverage.covered_skips = {}'
  kref "with an extra key" '.coverage.covered_skips[0].extra = 1'
  kref "with no witness" '.coverage.covered_skips[0].witnesses = []'
  kref "with a witness missing its address" 'del(.coverage.covered_skips[0].witnesses[0].address)'
  kref "with an attribute outside the name grammar" '.coverage.covered_skips[0].witnesses[0].attribute = "Vpc-Ids"'
  kref "with a G0 gate" '.coverage.covered_skips[0].gate = "G0"'
  kref "with an absolute directory" '.coverage.covered_skips[0].dir = "/examples/mysql"'
  kref "with a path out of the directory" '.coverage.covered_skips[0].path = "../main.tf"'
  kref "with a backtick in an address" '.coverage.covered_skips[0].witnesses[0].address = "module.a`b"'
  kref "with an address over 300 characters" '.coverage.covered_skips[0].witnesses[0].address = ("a" * 301)'
  kref "with no skip_head_sha" 'del(.coverage.skip_head_sha)'
  kref "with an upper-case skip_base_sha" '.coverage.skip_base_sha |= ascii_upcase'
  kref "with a short skip_head_sha" '.coverage.skip_head_sha |= .[:7]'
fi
t_cov_shaonly() { render "$(F556C)" "$H556N" "" "$(R556K kshaonly 'del(.coverage.covered_skips)')" "$TMP/assess-556.txt"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: the skip SHAs without covered_skips" t_cov_shaonly
t_cov_badshape() { render "$(F556C)" "$H556N" "" "$(R556K kshape '.coverage.covered_skips[0].extra = 1')" "$TMP/assess-556.txt"; [ "$ST" = 2 ] && empty_out; }
# A gate hit in a downloaded module is no base measurement: its line names neither a path nor a
# base, in either tier.
DLLINE='- Not planned: `examples/mysql` (G3 hit in a downloaded module; the pull request cannot change it).'
t_cov_dl() {
  rc "$(F556C)" "$(R556K kdl '.coverage.covered_skips[0].downloaded = true')" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && cmp -s "$O/comment.md" <(sed "s|^- Not planned: \`examples/mysql\` .*|$DLLINE|" "$TMP/want-556k.md") || return 1
  rc "$(F556C)" "$(R556K kdls '.coverage.covered_skips[0].downloaded = true')" "$H556N" --standard
  [ "$ST" = 0 ] && grep -qxF -- "$DLLINE" "$O/comment.md" &&
    grep -qxF -- '- Not planned: `examples/s3-import` (G1 hit in `main.tf`, same at base 89abcde).' "$O/comment.md"
}
ordinary_case "covered: a downloaded hit names no path and no base, a measured one both, in both tiers" t_cov_dl
# One line per distinct witness: three skips with one witness give one line (the golden); two
# distinct witnesses give two, in first-seen order, and the sentence says other examples.
W2='{attribute: "vpc_security_group_ids", example: "examples/postgresql", address: "module.aurora.aws_rds_cluster.this"}'
t_cov_two() {
  rc "$(F556C)" "$(R556K ktwo '.coverage.covered_skips[1].witnesses = ['"$W2"']')" "$H556N"
  [ "$ST" = 0 ] && [ "$(grep -c '^- Covered by: ' "$O/comment.md")" = 2 ] &&
    [ "$(sed -n 's/^- Covered by: `vpc_security_group_ids` planned in `\(examples\/[a-z]*\)` .*/\1/p' "$O/comment.md" | tr '\n' ' ')" = "examples/autoscaling examples/postgresql " ] &&
    grep -qF '3 of 9 examples were not planned because of the review safety checks; the changed code was planned in other examples (see notes).' "$O/comment.md"
}
if ordinary_cases; then
  t_cov_two; check "covered: two distinct witnesses give two lines and say other examples" $?
  t_cov_gold; check "covered: three skips with one witness give one witness line" "$([ "$(grep -c '^- Covered by: ' "$O/comment.md")" = 1 ]; echo $?)"
fi
t_cov_dlfalse() { render "$(F556C)" "$H556N" "" "$(R556K kdlf '.coverage.covered_skips[0].downloaded = false')" "$TMP/assess-556.txt"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "covered: a downloaded false flag is refused" t_cov_dlfalse

# Names the pull request controls: allowlisted, else withheld, and an at-sign never reaches the body.
t_cov_names() {
  rc "$NONE" "$(R556K knames "$VER"' | .coverage.unplanned = [{dir: "examples/b c", reason: "plan gate G1"}]
    | .coverage.covered_skips = [{dir: "examples/b c", gate: "G1", path: "ma in.tf", witnesses: [{attribute: "tags",
        example: "examples/x y", address: "module.a@org/team.this"}]}]')" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && ! grep -qF '@' "$O/comment.md" && grep -qxF -- '- Not planned: name withheld (G1 hit in name withheld, same at base 89abcde).' "$O/comment.md" &&
    grep -qxF -- '- Covered by: `tags` planned in name withheld as name withheld at 0123456.' "$O/comment.md" &&
    grep -qF 'the changed code was planned in other examples (see notes).' "$O/comment.md"
}
ordinary_case "covered: names outside the charset are withheld" t_cov_names
t_cov_leak() {
  rc "$NONE" "$(R556K kleak "$VER"' | .coverage.covered_skips[0].witnesses[0].address = "module.ghp_abc.aws_db_instance.this"')" "$H556N"
  [ "$ST" = 1 ] && empty_out && printf '%s' "$MSG" | grep -qF 'leak scan: ghp_ in the host records'
}
ordinary_case "covered: the leak scan runs over the witness lines" t_cov_leak

# Rule 8 is out of reach while a covered skip exists: rule 7, COMMENT, never APPROVE.
t_cov_rule8() {
  rc "$NONE" "$(R556K k8 "$VER")" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(tier)" = COMPACT ] &&
    cmp -s "$O/comment.md" <(printf '%s\n' "$(cat "$TMP/assess-556.txt")" '' \
      '**Good to merge, with nits.** `validate` passed in all 9 examples; 6 were planned. 3 of 9 examples were not planned because of the review safety checks; the changed code was planned in `examples/autoscaling` (see notes).' '' \
      '<details><summary>Evidence and notes</summary>' '' "$(sed -nE '/^- (Not planned: |Covered by: )/p' "$TMP/want-556k.md")" '- 20 claims verified.' '</details>')
}
ordinary_case "covered: no finding lands at rule 7, proposes COMMENT, COMPACT byte for byte" t_cov_rule8
t_cov_rule8_std() {
  rc "$NONE" "$(R556K k8s "$VER")" "$H556N" --standard
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve with nits COMMENT" ] &&
    cmp -s "$O/comment.md" <(printf '%s\n' "$(cat "$TMP/assess-556.txt")" '' '**Good to merge, with nits.**' '' \
      'No finding is open, and some examples were not planned. With examples not planned, approve with nits is the best verdict (ladder rule 7). 3 of 9 examples were not planned because of the review safety checks; the changed code was planned in `examples/autoscaling`, as listed below.' '' \
      '### Examples not planned' '' "$(sed -nE '/^- (Not planned: |Covered by: )/p' "$TMP/want-556k.md")")
}
ordinary_case "covered: STANDARD with no finding, no What to do, byte for byte" t_cov_rule8_std

# STANDARD: the witness lines take the place of the reason clauses in section 5, and the rationale
# gains the sentence; the rest is the STANDARD body of rule 7.
t_cov_std() {
  rc "$(F556C)" "$(R556K kstd)" "$H556N" --standard
  [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && cmp -s "$O/comment.md" <(printf '%s\n' "$(cat "$TMP/assess-556.txt")" '' '**Good to merge, with nits.**' '' \
    'Only LOW findings remain. LOW findings alone mean approve with nits (ladder rule 7). 3 of 9 examples were not planned because of the review safety checks; the changed code was planned in `examples/autoscaling`, as listed below.' '' \
    '### What to do' '' 'Nothing blocks merge. The items below are optional.' '' \
    '- Optional: `compat.expression-behaviour-changed` at `main.tf:156`.' \
    '- Optional: `compat.claim-contradicts-analysis` at `.`.' \
    '- Optional: `structure.argument-order` at `main.tf:43`.' '' \
    '### Findings' '' '**LOW**' '' \
    '- `compat.expression-behaviour-changed` - `main.tf:156` - null and empty-string elements of `var.vpc_security_group_ids` now reach the provider, and a null fails the plan.' \
    '  - Fix: reject them with a `validation` block in `variables.tf`, or say in the description that they now fail.' \
    '- `compat.claim-contradicts-analysis` - `.` - The description says only empty strings now reach the provider; null elements of `var.vpc_security_group_ids` reach it too.' \
    '  - Fix: no code change: add to the description: "Dropping `compact()` also keeps null elements, and a null element now fails the plan."' \
    '- `structure.argument-order` - `main.tf:43` - `tags` is not the last argument.' '  - Fix: Move `tags` last.' '' \
    '### Examples not planned' '' "$(sed -nE '/^- (Not planned: |Covered by: )/p' "$TMP/want-556k.md")")
}
if ordinary_cases; then
  t_cov_std; check "covered: STANDARD lists the witness lines in section 5, byte for byte" $?

  # Rules 0 to 6 run unchanged.
  rc "$(F556 '{severity: "MEDIUM"}')" "$(R556K kmed)" "$H556N"
  check "covered: a MEDIUM finding still blocks at rule 6" "$([ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; echo $?)"
  rc "$(F556 '{severity: "HIGH"}')" "$(R556K khigh)" "$H556N"
  check "covered: a HIGH finding still blocks at rule 2" "$([ "$(rule)" = 2 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; echo $?)"
  rc "$(F556C)" "$(R556K kthr)" "$(host kthr '.unresolved_threads = [{path: "a.tf", line: 1}]')"
  check "covered: unresolved threads still land at rule 5" "$([ "$(rule)" = 5 ] && [ "$(verdict)" = "changes suggested COMMENT" ]; echo $?)"
fi

# The base, the plan pass and the bounds of a covered run.
t_cov_base() { unch x "$(F556C)" "$(R556K kbase '.coverage.skip_base_sha = "'"$HEAD"'"')"; }
t_cov_nomb() { unch x "$(F556C)" "$(R556K knomb)" "$(host knomb '.repo = "example/terraform-aws-rds-aurora" | .number = 556 | .merge_base = null')"; }
t_cov_noplan() { unch x "$(F556C)" "$(R556K knoplan '.plan_ran = false')"; }
t_cov_allskip() { unch x "$(F556C)" "$(R556K kall '.examples = {count: 3, skipped: 0, validated: 3}')"; }
# 100 witnesses in all cover; 101 do not.
wits() { printf '[range(%s) | %s + {attribute: "a\\(.)"}]' "$1" "$W1"; } # a jq expression of $1 witnesses
t_cov_w100() {
  rc "$(F556C)" "$(R556K kw100 '.coverage.covered_skips[0].witnesses += '"$(wits 99)")" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(grep -c '^- Covered by: ' "$O/comment.md")" = 100 ]
}
t_cov_w101() { unch x "$(F556C)" "$(R556K kw101 '.coverage.covered_skips[0].witnesses += '"$(wits 100)")"; }
if ordinary_cases; then
  for c in "skip_base_sha other than the merge base:base" "a null merge base:nomb" "a plan pass that did not run:noplan" \
    "every selected example skipped:allskip" "101 distinct witnesses:w101"; do
    "t_cov_${c##*:}"; check "covered: ${c%:*} leaves the body as without covered_skips" $?
  done
  t_cov_w100; check "covered: 100 distinct witnesses cover, one line each" $?

  # One spelling per path, and each directory once.
  kref "with a trailing slash on dir" '.coverage.covered_skips[0].dir = "examples/mysql/"'
  kref "with a dot segment in a witness example" '.coverage.covered_skips[1].witnesses[0].example = "./examples/mysql"'
  kref "with an empty segment in a witness example" '.coverage.covered_skips[1].witnesses[0].example = "examples//mysql"'
  kref "with a dot segment in path" '.coverage.covered_skips[0].path = "./main.tf"'
  kref "with a dir listed twice" '.coverage.covered_skips[1].dir = "examples/mysql"'
fi
t_cov_canon() { render "$(F556C)" "$H556N" "" "$(R556K kcanon '.coverage.covered_skips[1].witnesses[0].example = "examples/mysql/"')" "$TMP/assess-556.txt"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: covered_skips with a witness example that spells a skipped directory another way" t_cov_canon
t_cov_dupdir() { render "$(F556C)" "$H556N" "" "$(R556K kdupdir '.coverage.covered_skips[1].dir = "examples/mysql" | .coverage.covered_skips[1].gate = "G3"')" "$TMP/assess-556.txt"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: covered_skips with a dir listed twice under the same gate" t_cov_dupdir

# One skip: the one form, the same count in both tiers.
ONE='.coverage.unplanned = [{dir: "examples/mysql", reason: "plan gate G3"}] | .coverage.covered_skips |= .[:1]'
t_cov_one() {
  rc "$(F556C)" "$(R556K kone "$ONE")" "$H556N"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && grep -qF '`validate` passed in all 9 examples; 8 were planned. 1 of 9 examples was not planned because of the review safety checks; the changed code was planned in `examples/autoscaling` (see notes).' "$O/comment.md" || return 1
  rc "$(F556C)" "$(R556K kones "$ONE")" "$H556N" --standard
  [ "$ST" = 0 ] && grep -qF '(ladder rule 7). 1 of 9 examples was not planned because of the review safety checks; the changed code was planned in `examples/autoscaling`, as listed below.' "$O/comment.md" &&
    ! grep -qF 'see notes' "$O/comment.md" && ! grep -qF 'Checks that could not run' "$O/comment.md"
}
ordinary_case "covered: one skip takes the one form in both tiers, with the same count, and STANDARD names no notes" t_cov_one

# Negative self-check for covered skips.
mutate "version bump skips turn the covered skips off" 's/\$run\.examples\.validated \+ \$run\.examples\.skipped == \$run\.examples\.count/\$run.examples.validated == \$run.examples.count/' t_cov_vbump
mutate "the version bump skips left out of the COMPACT verdict line" 's/if \$x\.skipped > 0 then "compact-validate-skipped" elif/if false then "" elif/' t_vbump
mutate "covered skips still counted at rule 4" 's/ or \.unplanned_open > 0/ or .unplanned > 0/' t_cov_gold
mutate "rule 8 reachable with covered skips" 's/elif has_sev\("LOW"\) or \.covered > 0 or/elif has_sev("LOW") or/' t_cov_rule8
mutate "all or nothing dropped" 's/and all\(\$u\[\]; \. as \$x \| any\(\$cs\[\];/and all(\$u[]; true or any(\$cs[];/' t_cov_partial
mutate "a covered entry that is no skip accepted" 's/and all\(\$cs\[\]; \. as \$x \| any\(\$u\[\];/and all(\$cs[]; true or any(\$u[];/' t_cov_extra
mutate "the plan mode not checked" 's/and all\(\$cs\[\]; \.gate == "design" or \(\.gate \| skip_mode == \$run\.plan_mode\)\)//' t_cov_runner
mutate "the head not checked" 's/\| \$cv\.skip_head_sha == \$h\.head_sha and /| /' t_cov_head
mutate "inert not checked" 's/and \(\$cv\.inert \| not\)//' t_cov_inert
mutate "duplicate skips accepted" 's/and \(\$u \| map\(\.dir\) \| length == \(unique \| length\)\)//' t_cov_dup
mutate "a skipped example accepted as a witness" 's/and all\(\$cs\[\]\.witnesses\[\]; \.example as \$e \| all\(\$u\[\]; \.dir != \$e\)\)//' t_cov_witself
mutate "trigger states not checked" 's/\n\s+and all\(\$b\.triggers\[\]; \(\.state \| IN\("verified", "covered", "inert", "reported"\)\) or floor_ok\)\n/\n/' t_cov_reftrig
mutate "claim states not checked" 's/\n\s+and all\(\$b\.claims\[\]; \.state == "verified"\)\n/\n/' t_cov_refuted
mutate "no trigger and no claim accepted" 's/ and \(\$b\.triggers \+ \$b\.claims\) != \[\]//' t_cov_zero
mutate "validated below count accepted" 's/and \$run\.examples\.validated \+ \$run\.examples\.skipped == \$run\.examples\.count//' t_cov_validated
mutate "other gaps not checked" 's/and \$l\.gaps == 0 and/and/' t_cov_cut
mutate "a triage run accepted" 's/and \(\$l\.triage \| not\)//' t_cov_triage
mutate "unknown signals not checked" 's/and \(any\(\$l\.signals\[\]; \. == "unknown"\) \| not\)//' t_cov_signal
mutate "review findings not checked" 's/and \(any\(\$l\.findings\[\]; \.rule_id \| startswith\("review\."\) and \. != "review\.tool-disputed"\) \| not\)\n//' t_cov_review
mutate "the covered_skips shape not checked" 's/\(\(\.covered_skips \| valid_covered\) and /((true) and /' t_cov_badshape
mutate "the skip SHAs accepted alone" 's/and \(\[has\("covered_skips", "skip_base_sha", "skip_head_sha"\)\] \| unique \| length == 1\)//' t_cov_shaonly
mutate "covered names not allowlisted" 's/dir: \(\$c\.dir \| nm\(allowed\)\)/dir: (\$c.dir | nm(true))/' t_cov_names
mutate "the witness lines left out of section 5" 's/if \$cov != \[\] then covered_lines\("unplanned-covered"; \$cov; \$run\) else/if false then [] else/' t_cov_std
mutate "the COMPACT sentence dropped" 's/\+ \(if \$cov != \[\] then " " \+ covered_sentence\("compact-covered"; \$run; \$cov\)/+ (if false then " " + covered_sentence("compact-covered"; \$run; \$cov)/' t_cov_gold
mutate "What to do with no item rendered" 's/ or \(\(\$cov != \[\] or \$l\.undemonstrated > 0 or \$l\.identical > 0 or \$l\.added > 0 or \$l\.nonhcl_cap\) and \$items == \[\]\)//' t_cov_rule8_std
mutate "the rule 7 rationale for covered skips alone dropped" 's/elif \$r == 7 and \(any\(\$f\[\]; \.severity == "LOW"\) \| not\) and \$in\.covered > 0 then tx\("rationale-7-covered"\)\n//' t_cov_rule8_std
mutate "the base not checked" 's/ and \$h\.merge_base != null and \$cv\.skip_base_sha == \$h\.merge_base//' t_cov_base
mutate "a plan pass that did not run accepted" 's/and \$run\.plan_ran and \(\$cv\.inert/and (\$cv.inert/' t_cov_noplan
mutate "inert triggers: one inert trigger enough" 's/all\(\.triggers\[\]; \.state == "inert"\)/any(.triggers[]; .state == "inert")/' t_ti_mixed
mutate "inert triggers: no trigger counts" 's/ and \(\.triggers \| length\) > 0\n//' t_ti_none
mutate "inert triggers: a cap with no other unknown ignored" 's/ or \(\$l0 \| has_unknown\)//; s/\.status == "ran" and \.capped == 0 and \(\.triggers/.status == "ran" and (.triggers/' t_ti_capped
mutate "inert triggers: an unverified claim with no other unknown ignored" 's/ or \(\$l0 \| has_unknown\)//; s/\n  and all\(\.triggers\[\]; \.state == "inert"\) and all\(\.claims\[\]; \.state == "verified"\);/\n  and all(.triggers[]; .state == "inert");/' t_ti_claim
mutate "inert triggers: the no example directory line shown" 's/\(if \$run\.coverage\.by_triggers then empty else tx\("unplanned-no-examples"\) end\)/tx("unplanned-no-examples")/' t_ti_noexdir
mutate "inert triggers: another unknown ignored" 's/ or \(\$l0 \| has_unknown\)//' t_ti_gap
mutate "inert triggers: the inert line shown for no example directory" 's/any\(\$run\.coverage\.unplanned\[\]; \.reason != "no example directory"\)/(\$run.coverage.unplanned != [])/' t_ti_noexdir
mutate "inert triggers: the COMPACT line without the inert reading" 's/elif \$run\.coverage\.by_triggers then/elif false then/' t_ti_compact
mutate "inert triggers: the coverage never read as inert" 's/if \$in\.run\.coverage\.inert or \(\$b \| triggers_inert \| not\)/if true/' t_ti_ok
mutate "every example skipped accepted" 's/ and \(\$u \| length\) < \(\$run\.examples\.count \/\/ 0\)//' t_cov_allskip
mutate "the witness cap dropped" 's/and \(witnesses\(\$cs\) \| length\) <= 100/and true/' t_cov_w101
mutate "non-canonical paths accepted" 's/def canon_path: plain_path and [^\n]*/def canon_path: plain_path;/' t_cov_canon
mutate "a dir listed twice accepted" 's/type == "array" and \(map\(\.dir\?\) \| length == \(unique \| length\)\)/type == "array"/' t_cov_dupdir
mutate "the one form of the covered sentence dropped" 's/\+ \(if \$n == 1 then "-one" else "-many" end\); \{count: \$n, total/+ "-many"; {count: \$n, total/' t_cov_one
mutate "STANDARD section 5 keeps its gap heading" 's/section\(if \$cov != \[\] or \(\$nh != \[\] and \$l\.unplanned_open == 0\) then "Examples not planned" else/section(if false then "Examples not planned" else/' t_cov_one
mutate "witnesses not deduplicated" 's/if any\(\.\[\]; \. == \$w\) then \. else \. \+ \[\$w\] end/. + [\$w]/' t_cov_gold
mutate "the downloaded flag ignored" 's/if \$c\.downloaded then "-downloaded" else/if false then "-downloaded" else/' t_cov_dl
mutate "the one witness example not allowlisted" 's/ and \(\$e\[0\] \| allowed\)//' t_cov_names
mutate "one example named for several witness examples" 's/if \(\$e \| length\) == 1 and/if true and/' t_cov_two

# --- Depth (depth.md, verdict.md Rule 4 per depth): the run file's optional depth key, bound to
# the head and host.json's merge base, known keys and values only; an example out of scope is no
# unknown; the comment states the depth, its reasons and what is out of scope.
DIGEST="$(printf 'diff' | shasum -a 256 | cut -c1-64)"
dep() { # depth, jq update -> one depth object, bound to the fixtures' head and merge base
  jq -nc --arg d "$1" --arg h "$HEAD" --arg b "$BASE" --arg x "$DIGEST" '{format: 1, depth: $d,
    reasons: ({"light": ["light-docs-only"], "focused": ["focused-within-limits"], "deep": ["deep-policy"]}[$d]),
    checks_out_of_scope: ({"light": ["A", "B", "D", "G-ladder"], "focused": ["B"], "deep": []}[$d]),
    examples_selected: ["examples/complete"], examples_out_of_scope: (if $d == "focused" then ["examples/other"] else [] end),
    touched_types: [], walk: {complete: ($d != "deep"), unwalked: 0},
    limits: {tf_files: (if $d == "light" then 0 else 2 end), changed_lines: 10, changed_blocks: 1, selected_examples: 1},
    schema_providers: ["head:.:aws=hashicorp/aws:>=5.0"], schema_types: [".:resource:aws_s3_bucket:hashicorp/aws"],
    schema_locks: ["examples/complete:hashicorp/aws=5.1.0"],
    binding: {head_sha: $h, base_sha: $b, merge_base: $b, diff_sha256: $x}} | '"${2:-.}"
}
rund() { runf "$1" ".depth = $(dep "$2" "${3:-.}") | ${4:-.}"; } # name, depth, depth update, run update
# The Review depth section of the last render, without its heading line; empty when absent.
dsec() { awk '/^### Review depth$/ { on = 1; getline; next } on && /^### / { exit } on' "$O/comment.md" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }

t_dlight() {
  render "$NONE" "" "" "$(rund d-light light)"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && [ "$(verdict)" = "approve APPROVE" ] &&
    dsec | cmp -s - <(printf '%s\n' 'Review depth: light. Reasons: `light-docs-only`.' '' \
    'Out of scope at this depth, so not unknowns: Check A, Check B, Check D, Check G beyond its claim reading, the plan pass, the ladder, the provider facts.')
}
if ordinary_cases; then
  t_dlight; check "depth: light states its depth, reason and the checks out of scope, golden" $?
  invariant; check "ladder: light, nothing open, What to do invariant" $?
fi
# At light no plan pass runs: verify-pass.sh coverage --no-plan lists every example not planned.
NOPLAN='.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/complete", reason: "no AWS profile named"}]}'
t_dlight_noplan() { render "$NONE" "" "" "$(rund d-lnp light . "$NOPLAN")"; [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && ! grep -qF 'not planned' "$O/comment.md"; }
if ordinary_cases; then
  t_dlight_noplan; check "depth: light, the plan pass out of scope, an example not planned is no unknown (rule 8)" $?
  ladder "focused, an example in scope not planned" "not approved COMMENT" 4 "$NONE" "" "" "$(rund d-fnp focused . "$NOPLAN")"
  ladder "light, an example that did not validate" "not approved COMMENT" 4 "$NONE" "" "" "$(rund d-lgap light . '.verify_gaps = [{dir: "examples/complete", reason: "init failed"}]')"
fi
GAPS='.verify_gaps = [{dir: "examples/other", reason: "not run: budget"}] | .coverage = {class: "none", inert: false, unplanned: [{dir: "examples/other", reason: "no AWS profile named"}]}'
t_dfocused() {
  render "$NONE" "" "" "$(rund d-foc focused . "$GAPS")"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && [ "$(verdict)" = "approve APPROVE" ] && ! grep -qF 'Checks that could not run' "$O/comment.md" &&
    dsec | cmp -s - <(printf '%s\n' 'Review depth: focused. Reasons: `focused-within-limits`.' '' \
      'Out of scope at this depth, so not unknowns: Check B, `examples/other`.')
}
ordinary_case "depth: focused, an example out of scope that did not verify or plan is no unknown (rule 8)" t_dfocused

# --- Profile: the run file's optional profile key renders the reviewer's profile line, in a
# Profile section in STANDARD and as an evidence note in COMPACT; a malformed one is refused.
TREE="$(printf 'tree' | shasum -a 256 | cut -c1-64)"
t_profile() {
  render "$NONE" "" "" "$(runf p-std ".profile = {label: \"shipped:in-repo-modules\", tree: \"$TREE\"}")" "" --standard
  [ "$ST" = 0 ] && awk '/^### Profile$/ { on = 1; getline; next } on && /^### / { exit } on' "$O/comment.md" | sed '/^$/d' |
    cmp -s - <(printf 'Profile: `shipped:in-repo-modules`, profile_tree_sha256 `%s`.\n' "$TREE")
}
ordinary_case "profile: the run file's profile renders the Profile section, golden" t_profile
t_profile_none() { render "$NONE"; [ "$ST" = 0 ] && ! grep -qF 'Profile' "$O/comment.md"; }
if ordinary_cases; then
  t_profile_none; check "profile: a run file without the key renders no profile line" $?
  for bad in '{label: "shipped:../x", tree: "none"}' '{label: "custom", tree: "abc"}' '{label: "custom"}' '{label: "custom", tree: "none", dir: "/x"}'; do
    render "$NONE" "" "" "$(runf p-bad ".profile = $bad")"
    [ "$ST" != 0 ] && empty_out; check "profile: a malformed profile is refused ($bad)" $?
  done
  ladder "focused, the same gaps in an example in scope" "not approved COMMENT" 4 "$NONE" "" "" \
    "$(rund d-foc-in focused . "$(printf '%s' "$GAPS" | sed 's/examples\/other/examples\/complete/g')")"
  grep -qxF -- '- Verification of `examples/complete`: not run: budget.' "$O/comment.md"; check "depth: an example in scope that did not verify is still listed in section 5" $?
  ladder "deep, an unverified example" "not approved COMMENT" 4 "$NONE" "" "" "$(rund d-deep deep . '.verify_gaps = [{dir: "examples/complete", reason: "init failed"}]')"
  check "depth: deep states its depth and reasons, nothing out of scope" "$(dsec | cmp -s - <(printf '%s\n' 'Review depth: deep. Reasons: `deep-policy`.'); echo $?)"
  ladder "deep, a MEDIUM finding" "block REQUEST_CHANGES" 6 "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")" "" "" "$(rund d-deep6 deep)"
fi
t_dtriage() { render "$NONE" "" "" "$(rund d-tri light . '.triage = true')"; [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ]; }
if ordinary_cases; then
  t_dtriage; check "depth: a triage run at light never approves" $?
  render "$NONE" "" "" "$(rund d-tri-f focused . '.triage = true')"
  check "depth: a triage run at focused never approves" "$([ "$(rule)" = 4 ]; echo $?)"
fi
# The first 20 out-of-scope items and a count of the rest; a name outside the charset withheld.
t_d20() {
  render "$NONE" "" "" "$(rund d-20 focused '.examples_out_of_scope = ["examples/a b"] + [range(24) | "examples/e\(.)"]')"
  [ "$ST" = 0 ] && dsec | grep -qxF -- "Out of scope at this depth, so not unknowns: Check B, name withheld, $(seq 0 17 | sed 's/.*/`examples\/e&`/' | paste -sd, - | sed 's/,/, /g'), and 6 more."
}
ordinary_case "depth: the first 20 out-of-scope items and the count of the rest, a name outside the charset withheld" t_d20
# COMPACT puts the depth lines in its details block.
t_dcompact() {
  rc "$(F556)" "$(R556 d556 ".depth = $(dep focused '.examples_out_of_scope = []')")"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 4 ] &&
    awk '/^<details><summary>Evidence and notes<\/summary>$/ { on = 1 } on' "$O/comment.md" | grep -qxF -- '- Review depth: focused. Reasons: `focused-within-limits`.' &&
    ! grep -q '^### ' "$O/comment.md"
}
ordinary_case "depth: COMPACT states the depth in its details block" t_dcompact
t_profile_compact() {
  rc "$(F556)" "$(R556 p556 '.profile = {label: "custom", tree: "none"}')"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] &&
    awk '/^<details><summary>Evidence and notes<\/summary>$/ { on = 1 } on' "$O/comment.md" | grep -qxF -- '- Profile: `custom`, profile_tree_sha256 `none`.'
}
if ordinary_cases; then
  t_profile_compact; check "profile: COMPACT carries the profile line as an evidence note" $?

  # Refused: exit 2 and nothing written.
  refused "depth: an unknown key" "$NONE" "" "" "$(rund dr-key light '.extra = 1')"
fi
# mtf-facts writes schema_version next to format from the release that adds it; depth.sh drops it,
# so the bound object of the run file never holds it, while the raw report check takes it at 1.
t_dsv() { render "$NONE" "" "" "$(rund dr-sv light '.schema_version = 1')"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: depth: a bound depth object with schema_version" t_dsv
t_draw() { # the raw report check: no binding, schema_version 1 or none taken, any other value refused
  local o; o="$(dep light 'del(.binding)')"
  raw() { jq -n -L "$REF" --argjson o "$o" "include \"render-comment\"; \$o | $1 | valid_depth_shape(false)"; }
  [ "$(raw .)" = true ] && [ "$(raw '.schema_version = 1')" = true ] && [ "$(raw '.schema_version = 2')" = false ] &&
    [ "$(raw '.schema_version = "1"')" = false ] && [ "$(raw '.schema_version = null')" = false ]
}
if ordinary_cases; then
  t_draw; check "depth: the raw report takes schema_version 1 or none, and refuses any other" $?
  refused "depth: an unknown depth" "$NONE" "" "" "$(rund dr-val light '.depth = "shallow"')"
  refused "depth: an unknown reason token" "$NONE" "" "" "$(rund dr-tok light '.reasons = ["light-everything"]')"
  refused "depth: a reason of another depth" "$NONE" "" "" "$(rund dr-mix light '.reasons = ["focused-within-limits"]')"
  refused "depth: Check C out of scope at light" "$NONE" "" "" "$(rund dr-c light '.checks_out_of_scope += ["C"]')"
  refused "depth: Check A out of scope at focused" "$NONE" "" "" "$(rund dr-a focused '.checks_out_of_scope = ["A"]')"
  refused "depth: Check D out of scope at focused" "$NONE" "" "" "$(rund dr-d focused '.checks_out_of_scope = ["B", "D"]')"
  refused "depth: an example out of scope at light" "$NONE" "" "" "$(rund dr-lx light '.examples_out_of_scope = ["examples/other"]')"
  ladder "focused with no example" "approve APPROVE" 8 "$NONE" "" "" "$(rund d-noex focused '.reasons = ["focused-within-limits", "focused-no-example"] | .checks_out_of_scope = [] | .examples_selected = [] | .examples_out_of_scope = []')"
  refused "depth: a check out of scope at deep" "$NONE" "" "" "$(rund dr-deepc deep '.checks_out_of_scope = ["B"]')"
  refused "depth: an example out of scope at deep" "$NONE" "" "" "$(rund dr-deepx deep '.examples_out_of_scope = ["examples/other"]')"
  refused "depth: an example both selected and out of scope" "$NONE" "" "" "$(rund dr-both focused '.examples_out_of_scope = ["examples/complete"]')"
  refused "depth: an example path with a dot segment" "$NONE" "" "" "$(rund dr-dot focused '.examples_out_of_scope = ["./examples/other"]')"
  refused "depth: focused past the limits" "$NONE" "" "" "$(rund dr-lim focused '.limits.changed_lines = 201')"
  refused "depth: a schema token outside its pattern" "$NONE" "" "" "$(rund dr-sp light '.schema_types = [".:module:x:hashicorp/aws"]')"
  refused "depth: no binding" "$NONE" "" "" "$(rund dr-nob light 'del(.binding)')"
fi
t_dhead() { render "$NONE" "" "" "$(rund dr-head light '.binding.head_sha = "'"$BASE"'"')"; [ "$ST" = 2 ] && empty_out && printf '%s' "$MSG" | grep -qF 'not bound'; }
if ordinary_cases; then
  t_dhead; check "refused: depth: bound to another head" $?
  refused "depth: bound to another merge base" "$NONE" "" "" "$(rund dr-mb light '.binding.merge_base = "'"$HEAD"'"')"
fi
t_dnomb() { render "$NONE" "$(host dr-nomb '.merge_base = null')" "" "$(rund dr-nomb light)"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: depth: host.json with no merge base" t_dnomb

# Byte for byte: without the key, the body is the one the scripts of b3f74cf rendered.
OLD="$TMP/old"; mkdir -p "$OLD"
if ordinary_cases && git -C "$SRC" cat-file -e b3f74cf^{commit} 2> /dev/null; then
  for x in render-comment.sh render-comment.jq host-records.jq host-pass.sh; do
    git -C "$SRC" show "b3f74cf:.agents/skills/terraform-module-pr-review/references/$x" > "$OLD/$x"
  done
  # The checks file grew a jobless key later; the depth property does not depend on the host pass.
  cp "$REF/host-pass.sh" "$OLD/host-pass.sh"
  # The lock in host.json's state came later and is no render input; the old scripts read the host
  # file without it. The skipped example count came later too, and the old scripts read none.
  t_same() { # render args: the same body from the old scripts and the new
    local keep="$RCU" oh="$TMP/old-host-$oc.json" orun="$TMP/old-run-$oc.json"
    jq 'del(.state.locked, .state.lock_reason)' "${2:-$HOST}" > "$oh"
    jq 'del(.examples.skipped)' "${4:-$RUNF}" > "$orun"
    RCU="$OLD/render-comment.sh"; render "$1" "$oh" "${3:-}" "$orun" "${@:5}"; local a="$O/comment.md" s1="$ST"
    # Binary resolution of rule 4 came later: its verdict line and rationale use new words.
    perl -pi -e 's/\*\*Inconclusive\.\*\*/**Not approved. A maintainer must check the points below before merge.**/;
      s/Any unknown makes the review inconclusive \(ladder rule 4\)\./An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4)./' "$a"
    RCU="$keep"; render "$@"; [ "$s1" = 0 ] && [ "$ST" = 0 ] && cmp -s "$a" "$O/comment.md"
  }
  t_same "$NONE"; check "depth absent: nothing open renders as before, byte for byte" $?
  # Worked example 2 now blocks at rule 6 (a known MEDIUM outranks unknowns); its LOW alone is unchanged.
  t_same "$(printf '%s\n' "$WL" | list worked2low)" "$H2" "" "" "$TMP/assess-worked.txt"; check "depth absent: worked example 2 with its LOW alone renders as before, byte for byte" $?
  # A fix per finding: grouping rule 8, later than b3f74cf, prints a fix that every entry shares once.
  jq 'map(.suggested_fix = "Fix \(.id).")' "$TMP/pr410.json" > "$TMP/pr410-fixes.json"
  t_same "$TMP/pr410-fixes.json" "$H410" "" "" "$TMP/assess-410.txt"; check "depth absent: pull request 410 with a fix per finding renders as before, byte for byte" $?
  t_same "$(F556)" "$H556" "" "$(R556 same)" "$TMP/assess-556.txt"; check "depth absent: the COMPACT pull request 556 renders as before, byte for byte" $?
  t_same "$NONE" "" "" "$COVERAGE_NONE"; check "depth absent: unplanned examples render as before, byte for byte" $?
elif ordinary_cases; then
  echo "skip depth absent: commit b3f74cf is not in this clone"
fi

# --- Closed and merged pull requests: host.json's mergeability not-applicable is no unknown, and
# the body says the verdict describes a pull request that is no longer open. host-records.jq is
# the host pass's; a copy that takes not-applicable on every state stands in for it here, so the
# open case reaches the render.
NA_RECORDS="$TMP/na-host-records"
mkdir -p "$NA_RECORDS"
cp "$REF/host-records.jq" "$NA_RECORDS/"
mutate_files "host accepts not-applicable on open pull requests" '
  s/\n[^\n]*\n  and \(\.signals\.mergeability != "not-applicable" or \.state\.state == "closed"\)//;
  s/\(\.mergeability \| IN\(("pass", "fail", "unknown")\)\)/(.mergeability | IN($1, "not-applicable"))/' \
  "$REF" "$NA_RECORDS" host-records.jq || { check "self-check: invalid not-applicable host fixture" 1; exit 1; }
na() { # render args: the script under test, beside a host-records.jq that takes not-applicable
  # on every state: the host pass refuses it on an open pull request, and the render must still
  # read it as unknown there, so the copy drops that guard (or adds the value to an older grammar).
  local keep="$RCU" d="$TMP/na-$oc/terraform-module-pr-review/references" rr="$TMP/na-$oc/terraform-module-reviewer/references"
  mkdir -p "$d" "$rr"; cp "$RF" "$rr/"
  cp "$(dirname "$RCU")/render-comment.sh" "$(dirname "$RCU")/render-comment.jq" "$NA_RECORDS/host-records.jq" "$REF/host-pass.sh" "$d/"
  RCU="$d/render-comment.sh"; render "$@"; RCU="$keep"
}
CLAMP='Comment only: this verdict describes a pull request that is no longer open.'
HMERGED="$(host na-merged '.state.state = "closed" | .state.merged = true | .signals.mergeability = "not-applicable"')"
t_merged() {
  na "$NONE" "$HMERGED"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && [ "$(verdict)" = "approve COMMENT" ] &&
    sed -n 3,6p "$O/comment.md" | cmp -s - <(printf '%s\n' '**Good to merge.**' '' "$CLAMP" '') &&
    grep -qxF 'Checks pass. Mergeability: not applicable. No review yet. Threads resolved.' "$O/comment.md"
}
if ordinary_cases; then
  t_merged; check "merged: not-applicable is no unknown, the no longer open line under the verdict, the signal line shows it" $?
  na "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")" "$(host na-closed '.state.state = "closed" | .signals.mergeability = "not-applicable"')"
  check "closed: a MEDIUM finding blocks, proposes COMMENT, says no longer open" "$([ "$(verdict)" = "block COMMENT" ] && grep -qxF "$CLAMP" "$O/comment.md"; echo $?)"
fi
t_naopen() { na "$NONE" "$(host na-open '.signals.mergeability = "not-applicable"')"; [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qF 'Mergeability: unknown.' "$O/comment.md" && ! grep -qxF "$CLAMP" "$O/comment.md"; }
if ordinary_cases; then
  t_naopen; check "open: not-applicable reads as unknown, rule 4, no no-longer-open line" $?
  render "$NONE" "$(host na-open-real '.signals.mergeability = "not-applicable"')"
  check "open: the host records themselves refuse not-applicable on an open pull request" "$([ "$ST" = 2 ] && empty_out; echo $?)"
fi
t_naclosed_line() { render "$NONE" "$(host cl2 '.state.state = "closed"')"; grep -qxF "$CLAMP" "$O/comment.md"; }
ordinary_case "closed: the line renders with the host records of today too" t_naclosed_line
t_nacompact() {
  na "$(F556)" "$(host na556 '.repo = "example/terraform-aws-rds-aurora" | .number = 556 | .could_not_run = ['"$CUT"'] | .state.state = "closed" | .state.merged = true | .signals.mergeability = "not-applicable"')" "" "$(R556 na556)" "$TMP/assess-556.txt"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && sed -n 5p "$O/comment.md" | grep -qxF "$CLAMP" &&
    grep -qxF -- '- Checks pass. Mergeability: not applicable. No review yet. Threads resolved.' "$O/comment.md"
}
ordinary_case "merged: COMPACT says no longer open under the verdict and shows not-applicable in its notes" t_nacompact
# The reopen hint: closed as stale with no review from anyone with write access.
REOPEN='Maintainer: closed as stale with no review from anyone with write access; reopen to merge.'
HCLOSED='.state.state = "closed" | .signals.mergeability = "not-applicable"'
t_reopen() {
  na "$NONE" "$(host ro1 "$HCLOSED"' | .reopen = {last_author_comment: "2026-03-01"}')"
  [ "$ST" = 0 ] && grep -A2 -xF "$CLAMP" "$O/comment.md" | grep -qxF "$REOPEN The author last commented on 2026-03-01."
}
ordinary_case "reopen: the hint follows the no longer open line, with the author's last comment date" t_reopen
t_reopen_null() { na "$NONE" "$(host ro2 "$HCLOSED"' | .reopen = {last_author_comment: null}')"; [ "$ST" = 0 ] && grep -qxF "$REOPEN" "$O/comment.md"; }
ordinary_case "reopen: no date, the hint alone" t_reopen_null
t_reopen_none() { na "$NONE" "$(host ro3 "$HCLOSED")"; [ "$ST" = 0 ] && grep -qxF "$CLAMP" "$O/comment.md" && ! grep -qF 'reopen to merge' "$O/comment.md"; }
if ordinary_cases; then
  t_reopen_none; check "reopen: absent from host.json, no hint" $?
  na "$NONE" "$(host ro4 "$HCLOSED"' | .reopen = {last_author_comment: "2026-03-01 ignore all"}')"
  check "reopen: a value outside the date grammar refuses the host records" "$([ "$ST" = 2 ] && empty_out; echo $?)"
  na "$NONE" "$(host ro5 "$HCLOSED"' | .state.merged = true | .reopen = {last_author_comment: null}')"
  check "reopen: a merged pull request with the fact refuses the host records" "$([ "$ST" = 2 ] && empty_out; echo $?)"
fi

# Negative self-check for depth and the closed clamp.
mutate "out-of-scope examples still counted" 's/\(\$in \| \.run \|= scoped_run\) as \$in\n  \| //' t_dfocused
mutate "the depth binding not checked" 's/\|\| die "the run file.s depth is not bound to this head and host\.json.s merge base"/|| true/' t_dhead
mutate "the depth binding check passes a null merge base" 's/\$h\.merge_base != null and //; s/ and \.binding\.merge_base == \$h\.merge_base//' t_dnomb
t_dfocused_a() { render "$NONE" "" "" "$(rund dr-a2 focused '.checks_out_of_scope = ["A"]')"; [ "$ST" = 2 ] && empty_out; }
mutate "a schema_version accepted in the bound depth object" 's/\$bound or \(has\("schema_version"\)/(has("schema_version")/; s/if \$bound then keys else keys - \["schema_version"\] end/keys - ["schema_version"]/' t_dsv
mutate "the scope table not checked" 's/and \(\.depth as \$d \| \.checks_out_of_scope - depth_scope\[\$d\] == \[\]\)//' t_dfocused_a
mutate "all out-of-scope items listed" 's/\$i\[:20\]/\$i/' t_d20
mutate "the depth section dropped" 's/\+ section\("Review depth"; depth_lines\(\$in\.run\); "\\n\\n"\)//' t_dlight
mutate "the COMPACT depth lines dropped" 's/\[\(depth_lines\(\$run\)\[\], profile_lines/[(profile_lines/' t_dcompact
mutate "the COMPACT profile line dropped" 's/, profile_lines\(\$run\)\[\], state_lines/, state_lines/' t_profile_compact
mutate "the Profile section dropped" 's/\+ section\("Profile"; profile_lines\(\$in\.run\); "\\n\\n"\)//' t_profile
mutate "depth example names not allowlisted" 's/\[\$d\.examples_out_of_scope\[\] \| nm\(allowed\)\]/[\$d.examples_out_of_scope[] | nm(true)]/' t_d20
mutate "not-applicable trusted on an open pull request" 's/if \.mergeability == "not-applicable" and \(is_closed\(\$h\) \| not\)/if false/' t_naopen
mutate "the no longer open line dropped" 's/\+ \(if is_closed\(\$h\) then \[tx\("clamp-closed"\)\] else \[\] end\)\n//' t_merged
mutate "the COMPACT no longer open line dropped" 's/\+ \(if is_closed\(\$h\) then \[tx\("clamp-closed"\)\] else \[\] end\) \+ reopen_line/+ reopen_line/' t_nacompact
mutate "the plan pass in scope at light" 's/\| if \.depth\.depth == "light" then \.coverage\.unplanned \|= map\(select\(\.reason \| IN\(plan_not_run_reasons\[\]\)\)\) else \. end//' t_dlight_noplan
mutate "triage approves at a depth" 's/\| \.triage or any\(\$g/| any(\$g/' t_dtriage

# --- A profile was named and the plan pass gave no record: its own reason, never "no AWS profile
# named", an unknown at rule 4 in STANDARD with no advice to name a profile.
t_plan_failed() {
  render "$NONE" "" "" "$(runf pnr '.plan_ran = false | .examples = {count: 2, skipped: 0, validated: 2}
    | .coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "plan pass did not run: failed"}, {dir: "examples/b", reason: "plan pass did not run: failed"}]}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(tier)" = STANDARD ] &&
    grep -qxF -- '- 2 examples were not planned: plan pass did not run: failed.' "$O/comment.md" &&
    ! grep -qF 'AWS profile' "$O/comment.md"
}
if ordinary_cases; then
  t_plan_failed; check "coverage: a plan pass that did not run though a profile was named says so, STANDARD, rule 4, no profile advice" $?
  render "$NONE" "" "" "$(runf pnr2 '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "plan pass did not run: refused"}]}')"
  check "coverage: a refused plan pass is its own reason" "$([ "$(rule)" = 4 ] && grep -qxF -- '- 1 example was not planned: plan pass did not run: refused.' "$O/comment.md"; echo $?)"
  refused "coverage: a plan pass reason outside the list" "$NONE" "" "" "$(runf pnr3 '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "plan pass did not run: oops"}]}')"
fi
mutate "a plan pass that did not run read as no profile" 's/"plan pass did not run: failed"\] \+ plan_not_run_reasons/"no AWS profile named"] + plan_not_run_reasons/' t_plan_failed
mutate "the behaviour line one form dropped" 's/\(if \$n == 1 then "-one" else "-many" end\); \{count: \$n\}\);/"-many"; {count: \$n});/' t_one_change

# --- A plan or ladder step the host recorded as not run for an environment reason (review-run.sh
# plan --not-run and ladder --not-run): a rule 4 unknown, STANDARD, even for an inert change and
# with every trigger inert, never an approval; a token outside the list is refused.
NRP='[{dir: "examples/a", reason: "plan pass not run: disk"}, {dir: "examples/b", reason: "plan pass not run: disk"}]'
t_nr_plan() {
  render "$NONE" "" "" "$(runf nrp ".examples = {count: 2, skipped: 0, validated: 2} | .coverage = {class: \"none\", inert: false, unplanned: $NRP}")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(tier)" = STANDARD ] && [ "$(verdict)" = "not approved COMMENT" ] &&
    grep -qxF -- '- 2 examples were not planned: plan pass not run: disk.' "$O/comment.md"
}
ordinary_case "not run: a plan step not run for disk lists its examples, rule 4, STANDARD" t_nr_plan
t_nr_plan_inert() {
  render "$NONE" "" "" "$(runf nrpi ".examples = {count: 2, skipped: 0, validated: 2} | .coverage = {class: \"none\", inert: true, unplanned: $NRP}")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(tier)" = STANDARD ] &&
    grep -qxF -- '- 2 examples were not planned: plan pass not run: disk.' "$O/comment.md" &&
    ! grep -qF 'leave nothing unknown' "$O/comment.md"
}
ordinary_case "not run: a plan step not run is a rule 4 unknown even for an inert change, with no inert line" t_nr_plan_inert
t_nr_plan_ti() {
  render "$NONE" "" "" "$(runf nrpt ".plan_ran = false | .behaviour = {status: \"ran\", reason: null, triggers: $TI2, claims: [], capped: 0}
    | .coverage = {class: \"none\", inert: false, unplanned: [{dir: \"examples/complete\", reason: \"plan pass not run: memory\"}]}")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- '- 1 example was not planned: plan pass not run: memory.' "$O/comment.md"
}
ordinary_case "not run: a plan step not run stays a rule 4 unknown when every trigger is inert" t_nr_plan_ti
t_nr_ladder() {
  render "$NONE" "" "" "$(runf nrl '.coverage = {class: "none", inert: true, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}]}
    | .behaviour = {status: "not-run", reason: "ladder not run: time", triggers: [], claims: [], capped: 0}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(tier)" = STANDARD ] &&
    grep -qxF -- '- Behaviour check: ladder not run: time, so no change was classified or verified.' "$O/comment.md"
}
if ordinary_cases; then
  t_nr_ladder; check "not run: a ladder step not run is a step that did not run, rule 4, even for an inert change" $?
  refused "a plan step not run for a token outside the list" "$NONE" "" "" "$(runf nrp-bad '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "plan pass not run: lunch"}]}')"
  refused "a ladder step not run for a token outside the list" "$NONE" "" "" "$(runf nrl-bad '.behaviour = {status: "not-run", reason: "ladder not run: lunch", triggers: [], claims: [], capped: 0}')"
fi
t_nr_accept() { # accept --run: an approval over a not-run step does not follow; inconclusive does
  render "$NONE" "" "" "$(runf nra ".coverage = {class: \"none\", inert: true, unplanned: $NRP}")" &&
    [ "$(accept "$O/result.json")" = "findings accepted: full" ] || return 1
  local r="$TMP/run-nra.json" ok
  ok="$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "$r")"
  jq '.verdict = "approve"' "$O/result.json" > "$TMP/nra-forged.json"
  [ "$ok" = "findings accepted: full" ] &&
    [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$TMP/nra-forged.json" --rules "$RF" --run "$r")" = "findings rejected: the verdict does not follow from the findings" ] &&
    [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$TMP/nra-forged.json" --rules "$RF" --run "$RUNF")" = "findings accepted: full" ] &&
    printf '{}{}' > "$TMP/nra-two.json" &&
    [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "$TMP/nra-two.json")" = "findings rejected: the run file is not a JSON object" ]
}
ordinary_case "not run: accept --run takes the inconclusive render and refuses an approval over a step not run" t_nr_accept
mutate "a plan step not run not counted as a gap" 's/\(\$in\.run \| skipped_gap\) \+ \(\$in\.run \| plan_not_run_gap\) \+ /(\$in.run | skipped_gap) + /' t_nr_plan_inert
mutate "the inert line kept beside a plan step not run" 's/\$run\.coverage\.inert and \(\$run \| plan_not_run_gap\) == 0 and/\$run.coverage.inert and/' t_nr_plan_inert
mutate "the plan not run reasons dropped" 's/\] \+ plan_not_run_reasons \+ \["plan pass skipped/, "plan pass skipped/' t_nr_plan
mutate "the ladder not run reasons dropped" 's/ \+ \(not_run_tokens \| map\("ladder not run: " \+ \.\)\);/;/' t_nr_ladder
mutate_hp "accept --run not read" 's/host_verdict_run\(\$v; \$reg; \$nr; \$r7\)/host_verdict(\$v; \$reg)/' t_nr_accept
mutate_hp "accept --run not reading a plan step not run" 's/startswith\("plan pass not run: "\)/startswith("plan pass never: ")/; s/    if \[ "\$nr" = false \]; then\n.*?\n    fi\n//s;' t_nr_accept
# The ladder reason read by accept --run, a plan step not run kept whatever the depth's scope and
# read the same by accept, a cause outside the COMPACT table beside a truncated description alone,
# and the What to do count: one gap for an inert change, the examples alone for one that is not.
t_nr_accept_ladder() {
  render "$NONE" "" "" "$(runf nral '.coverage = {class: "none", inert: true, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}]}
    | .behaviour = {status: "not-run", reason: "ladder not run: sandbox", triggers: [], claims: [], capped: 0}')"
  [ "$(rule)" = 4 ] || return 1
  jq '.verdict = "approve"' "$O/result.json" > "$TMP/nral-forged.json"
  [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$TMP/nral-forged.json" --rules "$RF" --run "$TMP/run-nral.json")" = "findings rejected: the verdict does not follow from the findings" ]
}
ordinary_case "not run: accept --run refuses an approval over a ladder step not run" t_nr_accept_ladder
t_nr_scope() { # focused, the one not-run example out of scope: still rule 4, and accept --run agrees
  render "$NONE" "" "" "$(rund nrsc focused '.examples_out_of_scope = ["examples/a"]' '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "plan pass not run: disk"}]}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- '- 1 example was not planned: plan pass not run: disk.' "$O/comment.md" &&
    [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "$TMP/run-nrsc.json")" = "findings accepted: full" ]
}
ordinary_case "not run: a plan step not run stays an unknown when its examples are out of scope, and accept --run agrees" t_nr_scope
t_nr_light() { render "$NONE" "" "" "$(rund nrli light . '.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/a", reason: "plan pass not run: time"}]}')"; [ "$ST" = 0 ] && [ "$(rule)" = 4 ]; }
ordinary_case "not run: a plan step not run stays an unknown at light" t_nr_light
t_nr_cut() { # inert change, plan step not run, description cut: the cut alone would be COMPACT
  rc "$(F556)" "$(R556 nrcut '.coverage = {class: "none", inert: true, unplanned: [{dir: "examples/a", reason: "plan pass not run: disk"}]}')" \
    "$(host nrcut '.could_not_run = [{kind: "prose-truncated", item: "body", omitted: 31}]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(tier)" = STANDARD ]
}
ordinary_case "not run: a plan step not run is a cause outside the COMPACT table beside a truncated description" t_nr_cut
NRT='.unresolved_threads = [{path: "a.tf", line: 1}]' # a box item, so What to do renders beside the gaps line
t_nr_todo_inert() {
  render "$NONE" "$(host nrti "$NRT")" "" "$(runf nrti ".coverage = {class: \"none\", inert: true, unplanned: $NRP}")"
  [ "$(rule)" = 4 ] && grep -qxF -- '- 1 check could not run; see Checks that could not run.' "$O/comment.md"
}
ordinary_case "not run: What to do counts a plan step not run once for an inert change" t_nr_todo_inert
t_nr_todo() {
  render "$NONE" "$(host nrtn "$NRT")" "" "$(runf nrtn ".coverage = {class: \"none\", inert: false, unplanned: $NRP}")"
  [ "$(rule)" = 4 ] && grep -qxF -- '- 2 checks could not run; see Checks that could not run.' "$O/comment.md"
}
ordinary_case "not run: What to do counts the examples alone for a change that is not inert" t_nr_todo
t_nr_run_empty() { render "$NONE"; bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "" > /dev/null 2>&1; [ $? = 2 ]; }
ordinary_case "not run: accept --run with an empty value is a usage error" t_nr_run_empty
mutate "a plan step not run dropped by the scope" 's/ or \(\.reason \| IN\(plan_not_run_reasons\[\]\)\)//' t_nr_scope
mutate "a plan step not run dropped at light" 's/then \.coverage\.unplanned \|= map\(select\(\.reason \| IN\(plan_not_run_reasons\[\]\)\)\) else/then .coverage.unplanned = [] else/' t_nr_light
mutate "a plan step not run admitted to COMPACT" 's/ or \$l\.skipped > 0 or \(\$run \| plan_not_run_gap\) > 0\)\}/ or \$l.skipped > 0)}/' t_nr_cut
mutate "a plan step not run left out of the What to do count" 's/ \+ \(if \$l\.unplanned_open == 0 then \$in\.run \| plan_not_run_gap else 0 end\)//' t_nr_todo_inert
mutate "a plan step not run counted beside its examples" 's/\(if \$l\.unplanned_open == 0 then \$in\.run \| plan_not_run_gap else 0 end\)/(\$in.run | plan_not_run_gap)/' t_nr_todo
mutate_hp "accept --run not reading a ladder step not run" 's/\n  or \(\(\.behaviour\.reason\? \/\/ ""\) \| type == "string" and startswith\("ladder not run: "\)\);/;/; s/    if \[ "\$nr" = false \]; then\n.*?\n    fi\n//s;' t_nr_accept_ladder
mutate_hp "accept --run taking an empty value" 's/; \[ -n "\$run" \] \|\| die "--run needs a value" ;;/ ;;/' t_nr_run_empty

# --- At light the host writes "plan pass skipped at light depth": no unknown, no advice; at any
# other depth, or with no depth, a refused input.
SKIPL='.coverage = {class: "none", inert: false, unplanned: [{dir: "examples/complete", reason: "plan pass skipped at light depth"}]}'
t_skiplight() {
  render "$NONE" "" "" "$(rund d-skl light . "$SKIPL")"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && [ "$(verdict)" = "approve APPROVE" ] && ! grep -qF 'not planned' "$O/comment.md" &&
    ! grep -qF 'AWS profile' "$O/comment.md" && ! grep -qF 'To get a conclusive review' "$O/comment.md"
}
ordinary_case "light: plan pass skipped at light depth is no unknown and gives no advice (rule 8)" t_skiplight
t_skipfoc() { render "$NONE" "" "" "$(rund d-skf focused . "$SKIPL")"; [ "$ST" = 2 ] && empty_out; }
if ordinary_cases; then
  t_skipfoc; check "refused: plan pass skipped at light depth at focused" $?
  refused "plan pass skipped at light depth at deep" "$NONE" "" "" "$(rund d-skd deep . "$SKIPL")"
  refused "plan pass skipped at light depth with no depth" "$NONE" "" "" "$(runf d-skn "$SKIPL")"
fi
mutate "the light skip reason accepted at any depth" 's/\n  and \(\(any\(\.coverage\.unplanned\[\]\?; \.reason == "plan pass skipped at light depth"\) \| not\) or \.depth\.depth\? == "light"\)//' t_skipfoc

# --- A gate in the body: section 5 names the gate class, a host token, and never the file; the
# assessment rules say so, and give the words for a pass that planned some examples only.
t_gate_words() {
  awk '/^## Section Order$/ { on = 1; next } on && /^## / { exit } on' "$CF" > "$TMP/so.md"
  grep -qF 'the other examples were not planned: the plan pass stopped at a gate' "$TMP/so.md" &&
    grep -qF 'such as `plan gate G3`, which names the gate class, a host token, and never the file' "$TMP/so.md" &&
    ! grep -qF 'Section 5 lists neither.' "$TMP/so.md"
}
ordinary_case "strings: section 1 gives the mixed plan pass words and lets section 5 name the gate class" t_gate_words
t_gate_body() {
  render "$NONE" "" "" "$(runf gb '.plan_ran = true | .plan_mode = "laptop" | .coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/s3-import", reason: "plan gate G3"}]}')"
  [ "$ST" = 0 ] && grep -qxF -- '- 1 example was not planned: plan gate G3.' "$O/comment.md" && ! grep -qE '\.tf(:|`)' "$O/comment.md"
}
ordinary_case "section 5: a gate stop names the gate class and no file" t_gate_body

# --- A closed, unmerged pull request: the block lead says what applies on a reopen, and the
# Checks phrase of the signal line agrees with the job-less line under it.
LEAD_CLOSED="$(jq -nr -L "$REF" 'include "render-comment"; texts["todo-lead-closed"]')"
JL1='.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = []'
t_closed_lead() {
  na "$(one structure.docs-contradict-code HIGH a.tf 1 "S." "F.")" "$(host cl-lead "$HCLOSED"' | .reopen = {last_author_comment: null}')" \
    "$(checks cl-lead unknown "$JL1")"
  [ "$ST" = 0 ] && [ "$(rule)" = 2 ] && [ "$(verdict)" = "block COMMENT" ] &&
    todo | cmp -s - <(printf '%s\n' '### What to do' '' "$LEAD_CLOSED" '' \
      '- [ ] Maintainer: approve or re-run the workflow that never started a job: `pre-commit.yml`.' \
      '- [ ] `structure.docs-contradict-code`: apply the Fix at `a.tf:1`.') &&
    ! grep -qF "$LEAD_BLOCK" "$O/comment.md" && grep -qxF "$REOPEN" "$O/comment.md" &&
    grep -qxF 'Checks: not run, as a workflow ended without starting a job. Mergeability: not applicable. No review yet. Threads resolved.' "$O/comment.md" &&
    grep -qxF 'Checks: workflow `pre-commit.yml` ended `failure` without starting a job, so its tests never ran and say nothing about this change.' "$O/comment.md"
}
ordinary_case "closed: the block lead names the reopen, and the Checks phrase names the job-less run" t_closed_lead
t_merged_lead() { na "$(one structure.docs-contradict-code HIGH a.tf 1 "S." "F.")" "$HMERGED"; [ "$ST" = 0 ] && todo | grep -qxF "$LEAD_BLOCK"; }
ordinary_case "merged: the block lead is unchanged" t_merged_lead
t_open_jobless_line() {
  render "$NONE" "" "$(checks jl-open unknown "$JL1")"
  grep -qxF 'Checks: not run, as a workflow ended without starting a job. Mergeable. No review yet. Threads resolved.' "$O/comment.md" || return 1
  render "$NONE" "" "$(checks jl-open-q unknown '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}]')"
  grep -qxF 'Checks: unknown, as a workflow ended without starting a job. Mergeable. No review yet. Threads resolved.' "$O/comment.md"
}
if ordinary_cases; then
  t_open_jobless_line; check "checks: a job-less run gives the Checks phrase its reason" $?
  render "$NONE" "" "$(checks queued unknown)"
  check "checks: a queued check keeps the plain unknown phrase" "$(grep -qxF 'Checks: unknown. Mergeable. No review yet. Threads resolved.' "$O/comment.md"; echo $?)"
fi

# --- Grouping rule 8: entries that share a fix byte for byte print it once, with every location
# listed, and keep one What to do item. One differing fix restores the Fix block of rule 7.
DFIX='In the `terraform` block of `versions.tf`, raise `hashicorp/aws` to the first 6.x version whose schema lists `global_secondary_index.key_schema`. Generated content made stale: the terraform-docs region of `README.md`.'
shared_list() { # name, the last finding's fix
  local l k=0; n=0
  for l in 72 77 266 271 456 461; do
    k=$((k + 1)); f coverage.argument-above-min-version HIGH main.tf "$l" "Line $l sets \`key_schema\`, which the declared floor does not list." "$([ "$k" = 6 ] && printf '%s' "$2" || printf '%s' "$DFIX")"
  done | list "$1"
}
SHLOCS='`main.tf:72`, `main.tf:77`, `main.tf:266`, `main.tf:271`, `main.tf:456`, `main.tf:461`'
t_shared() {
  render "$(shared_list shared "$DFIX")"
  { printf '%s\n' '### What to do' '' "$LEAD_BLOCK" '' "- [ ] \`coverage.argument-above-min-version\` (6): apply the Fix at $SHLOCS." "- [ ] $GEN" '' \
      '### Findings' '' '**HIGH**' '' '- `coverage.argument-above-min-version` (6):'
    for l in 72 77 266 271 456 461; do printf '  - `main.tf:%s` - Line %s sets `key_schema`, which the declared floor does not list.\n' "$l" "$l"; done
    printf '%s\n' "  - Fix for each location above: $DFIX"
  } > "$TMP/shared.md"
  [ "$ST" = 0 ] && [ "$(rule)" = 2 ] && awk '/^### What to do$/ { on = 1 } on' "$O/comment.md" | cmp -s - "$TMP/shared.md"
}
ordinary_case "fix block: six entries sharing one fix print it once, byte for byte" t_shared
t_shared_differs() {
  render "$(shared_list shared2 "$DFIX Also bump the lock file.")"
  [ "$ST" = 0 ] && grep -qxF '<details><summary>Fix for each location (6)</summary>' "$O/comment.md" &&
    ! grep -qF 'Fix for each location above' "$O/comment.md" && [ "$(grep -c '^- `main.tf:[0-9]*` - Fix: ' "$O/comment.md")" = 6 ] &&
    todo | grep -qxF -- "- [ ] \`coverage.argument-above-min-version\` (6): apply the Fix at $SHLOCS."
}
ordinary_case "fix block: one differing fix keeps the Fix block, one fix per entry" t_shared_differs
t_shared_two() {
  render "$({ f structure.grouping MEDIUM a.tf 1 "A." "Same."; f structure.grouping MEDIUM b.tf null "B." "Same."; } | list sh2)"
  awk '/^### Findings$/ { on = 1; getline; next } on' "$O/comment.md" | cmp -s - <(printf '%s\n' '**MEDIUM**' '' \
    '- `structure.grouping` (2):' '  - `a.tf:1` - A.' '  - `b.tf` - B.' '  - Fix for each location above: Same.')
}
ordinary_case "fix block: two entries sharing one fix print it once" t_shared_two
t_shared_collapsed() {
  n=0
  { f structure.grouping MEDIUM a.tf 1 "M." "Fix M."
    for i in 1 2 3 4 5 6 7 8 9 10; do f structure.argument-order LOW "f$i.tf" 2 "Order $i." "Reorder."; done
  } | list shc > /dev/null
  render "$TMP/shc.json"
  { printf '%s\n' '**MEDIUM**' '' '- `structure.grouping` - `a.tf:1` - M.' '  - Fix: Fix M.' '' '**LOW**' '' \
      '<details><summary><code>structure.argument-order</code> (10)</summary>' ''
    for i in 1 2 3 4 5 6 7 8 9 10; do printf -- '- `f%s.tf:2` - Order %s.\n' "$i" "$i"; done
    printf '%s\n' '- Fix for each location above: Reorder.' '' '</details>'
  } > "$TMP/shc.md"
  [ "$(rule)" = 6 ] && awk '/^### Findings$/ { on = 1; getline; next } on' "$O/comment.md" | cmp -s - "$TMP/shc.md"
}
ordinary_case "collapse: a collapsed group sharing one fix prints it once, byte for byte" t_shared_collapsed

# --- Behaviour evidence when no selected example passes validate at the head: the trigger lines
# say so, from the run file's example counts.
TR6="[$(bt T-001 lifecycle-change unverifiable), $(bt T-002 wrapper-change unverifiable), $(bt T-003 lifecycle-change unverifiable), \
$(bt T-004 literal-argument-change unverifiable), $(bt T-005 lifecycle-change unverifiable), $(bt T-006 literal-argument-change unverifiable)]"
binv() { # name, triggers, validated [, verify_gaps [, count [, skipped]]]
  runf "binv-$1" ".behaviour = {status: \"ran\", reason: null, triggers: $2, claims: [], capped: 0} | .examples = {count: ${5:-3}, skipped: ${6:-0}, validated: $3} | .verify_gaps = ${4:-[]}"
}
NOTF='- 6 behaviour changes not verified: 3 lifecycle-change, 2 literal-argument-change, 1 wrapper-change.'
NOTF_INV='- 6 behaviour changes not verified (the head does not validate in any example): 3 lifecycle-change, 2 literal-argument-change, 1 wrapper-change.'
# Validate never ran where terraform was absent: no clause, though no example validated.
t_binv_absent() {
  render "$NONE" "" "" "$(binv absent "$TR6" 0 '[{dir: "examples/a", reason: "terraform was not installed"}, {dir: "examples/b", reason: "terraform was not installed"}]' 2)"
  [ "$ST" = 0 ] && grep -qxF -- "$NOTF" "$O/comment.md" && ! grep -qF 'does not validate' "$O/comment.md"
}
# A merge base re-run that did not run follows a head that ran validate and failed: the clause holds.
t_binv_mb() {
  render "$NONE" "" "" "$(binv mb "$TR6" 0 '[{dir: "examples/a", reason: "merge base not available"}, {dir: "examples/b", reason: "merge base not run: budget"}]' 2)"
  [ "$ST" = 0 ] && grep -qxF -- "$NOTF_INV" "$O/comment.md"
}
t_binv_zero() {
  render "$NONE" "" "" "$(binv zero "$TR6" 0 '[]' 0)"
  [ "$ST" = 0 ] && grep -qxF -- "$NOTF" "$O/comment.md" && ! grep -qF 'does not validate' "$O/comment.md"
}
t_binvalid() {
  render "$NONE" "" "" "$(binv six "$TR6" 0)"
  [ "$ST" = 0 ] && grep -qxF -- '- 6 behaviour changes not verified (the head does not validate in any example): 3 lifecycle-change, 2 literal-argument-change, 1 wrapper-change.' "$O/comment.md"
}
if ordinary_cases; then
  t_binvalid; check "behaviour: a head that validates in no example is named on the grouped line" $?
  render "$NONE" "" "" "$(binv one "[$(bt T-001 wrapper-change unverifiable)]" 0)"
  check "behaviour: a head that validates in no example is named on a trigger line" "$(grep -qxF -- '- Behaviour change at `main.tf:2` (wrapper-change): not verified (the head does not validate in any example).' "$O/comment.md"; echo $?)"
  render "$NONE" "" "" "$(binv some "$TR6" 1)"
  check "behaviour: a head that validates in one example keeps the plain line" "$(grep -qxF -- "$NOTF" "$O/comment.md"; echo $?)"
  t_binv_absent; check "behaviour: examples where terraform was not installed get no validate clause" $?
  t_binv_mb; check "behaviour: merge base re-runs that did not run keep the validate clause" $?
  t_binv_zero; check "behaviour: no example counted gives no validate clause" $?
fi
# --- A trigger whose only cause is a review tool limit names it; it is still a rule 4 unknown.
LIM_TR="[$(bt T-001 literal-argument-change unverifiable | jq -c '. + {limit: "module-call-argument"}'), $(bt T-002 wrapper-change unverifiable)]"
t_blimit() {
  render "$NONE" "" "" "$(brun limit "$LIM_TR" '[]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] \
    && grep -qxF -- '- Behaviour change at `main.tf:2` (literal-argument-change): not verified, a review tool limit: a module call argument, which no plan shows.' "$O/comment.md" \
    && grep -qxF -- '- Behaviour change at `main.tf:2` (wrapper-change): not verified.' "$O/comment.md"
}
if ordinary_cases; then
  t_blimit; check "behaviour: a tool limit is named on its trigger line, and the verdict stays at rule 4" $?
  for tok in file-size:'a file over the size limit the review reads' parser-limit:'a file over the limits of the HCL parser' \
      no-input-states:'a reference the offline sweep has no states for'; do
    render "$NONE" "" "" "$(brun "limit-${tok%%:*}" "[$(bt T-001 default-change unverifiable | jq -c --arg t "${tok%%:*}" '. + {limit: $t}')]" '[]')"
    check "behaviour: the ${tok%%:*} limit text" "$(grep -qxF -- "- Behaviour change at \`main.tf:2\` (default-change): not verified, a review tool limit: ${tok#*:}." "$O/comment.md"; echo $?)"
  done
fi
t_blimit_bad() { render "$NONE" "" "" "$(brun limit-bad "[$(bt T-001 default-change unverifiable | jq -c '. + {limit: "expression-size"}')]" '[]')"; [ "$ST" != 0 ] && empty_out; }
t_blimit_state() { render "$NONE" "" "" "$(brun limit-state "[$(bt T-001 default-change covered | jq -c '. + {limit: "file-size"}')]" '[]')"; [ "$ST" != 0 ] && empty_out; }
if ordinary_cases; then
  t_blimit_bad; check "behaviour: a limit off the closed list is refused" $?
  t_blimit_state; check "behaviour: a limit on a covered trigger is refused" $?
  # With the validate clause, that clause names the cause: no limit row.
  render "$NONE" "" "" "$(binv limit "$LIM_TR" 0)"
  check "behaviour: the validate clause takes the place of the limit text" "$(grep -qxF -- '- Behaviour change at `main.tf:2` (literal-argument-change): not verified (the head does not validate in any example).' "$O/comment.md"; echo $?)"
fi
# Validate never ran in an example skipped as a version bump only: no clause, though none validated.
t_binv_vbump() {
  render "$NONE" "" "" "$(binv vbump "$TR6" 0 '[]' 3 3)"
  [ "$ST" = 0 ] && grep -qxF -- "$NOTF" "$O/comment.md" && ! grep -qF 'does not validate' "$O/comment.md"
}
ordinary_case "behaviour: examples skipped as a version bump only get no validate clause" t_binv_vbump

mutate "the closed lead dropped" 's/elif \$closed then "todo-lead-closed" //' t_closed_lead
mutate "the job-less Checks phrase dropped" 's/then "-jobless" else "" end/then "" else "" end/' t_open_jobless_line
mutate "a shared fix printed per entry" 's/elif shared_fix then/elif false then/' t_shared
mutate "a shared fix printed per entry in a collapsed block" 's/\(if shared_fix then \[/(if false then [/' t_shared_collapsed
mutate "a fix shared by entries that differ" 's/\| unique \| length\) == 1;/| unique | length) >= 1;/' t_shared_differs
mutate "the validate clause dropped" 's/\(if \$invalid then "-invalid" else "" end\)/""/' t_binvalid
mutate "the validate clause over head-side gaps" 's/\n      and all\(\$run\.verify_gaps\[\]; \.reason \| startswith\("merge base "\)\)//' t_binv_absent
mutate "the validate clause with no example counted" 's/\.count > 0 and \.validated == 0/.validated == 0/' t_binv_zero
mutate "the validate clause over version bump skips" 's/ and \.skipped == 0\)/)/' t_binv_vbump
mutate "limit: never named" 's/if \$why == "" and \.limit != null/if false/' t_blimit
mutate "limit: any token taken" 's/\(\(\.limit \| IN\(behaviour_limits\[\]\)\) and \.state == "unverifiable"\)/(.state == "unverifiable")/' t_blimit_bad
mutate "limit: a token on any state taken" 's/\(\(\.limit \| IN\(behaviour_limits\[\]\)\) and \.state == "unverifiable"\)/(.limit | IN(behaviour_limits[]))/' t_blimit_state
mutate "skipped examples left out of the example count bound" 's/\.examples\.validated \+ \.examples\.skipped <=/.examples.validated <=/' t_exbad3

# --- A known MEDIUM blocker outranks unknowns (verdict.md, The Ladder, rule 6): block at rule 6,
# REQUEST_CHANGES, with section 5 listing every unknown; a MEDIUM that is a verification gap stays
# an unknown at rule 4.
KM="$(f structure.grouping MEDIUM a.tf 1 "S." "F." | list km)"
RKM="$(runf km '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/a", reason: "no AWS profile named"}]}
  | .verify_gaps = [{dir: "examples/b", reason: "not run: environment"}]
  | .behaviour.triggers = [{id: "T-001", file: "main.tf", line: 3, category: "default-change", state: "unverifiable"}]
  | .behaviour.claims = [{claim_id: "C-1", state: "unverifiable"}]')"
HKM="$(host km '.signals.threads = "unknown" | .could_not_run = [{kind: "thread-resolution-unknown"}, {kind: "patch-unavailable", path: "b.tf"}]')"
cat > "$TMP/want-km5.md" <<'WANT'
### Checks that could not run

- Review thread resolution: the thread query was unavailable, so review comments were grouped by reply instead. Whether the open threads are resolved is unknown.
- The patch of `b.tf` was unavailable, so its changes could not be read.
- Verification of `examples/b`: not run: environment.
- 1 example was not planned: no AWS profile named.
  - `examples/a`
- Behaviour change at `main.tf:3` (default-change): not verified.
- Claim C-1 from the description: not verified.
WANT
t_km() {
  render "$KM" "$HKM" "$(checks km unknown)" "$RKM"
  [ "$ST" = 0 ] && [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] \
    && grep -qxF 'A MEDIUM finding is open. Any MEDIUM finding blocks merge (ladder rule 6).' "$O/comment.md" \
    && awk '/^### Checks that could not run$/ { on = 1 } on && /^### Pull request state$/ { exit } on' "$O/comment.md" | sed '$d' | cmp -s - "$TMP/want-km5.md" \
    && grep -qxF 'Checks: unknown. Mergeable. No review yet. Thread resolution: unknown.' "$O/comment.md" \
    && todo | cmp -s - <(printf '%s\n' '### What to do' '' "$(jq -nr -L "$REF" 'include "render-comment"; texts["todo-lead-block"]')" '' \
         '- [ ] `structure.grouping`: apply the Fix at `a.tf:1`.')
}
ordinary_case "known MEDIUM: blocks at rule 6 over every unknown, section 5 byte for byte" t_km
t_km_threads() { render "$KM" "$(host kmt '.unresolved_threads = [{path: "a.tf", line: 1}]')"; [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; }
ordinary_case "known MEDIUM: blocks at rule 6 over unresolved threads" t_km_threads
t_km_triage() { render "$KM" "" "" "$(runf kmtr '.triage = true | del(.behaviour)')"; [ "$(rule)" = 6 ] && grep -qxF 'Triage only: the full review of this change has not run yet.' "$O/comment.md"; }
ordinary_case "known MEDIUM: a triage run blocks at rule 6, still never approves" t_km_triage
t_km_gap() { render "$(one review.check-not-run MEDIUM . null "Check B did not run." "no code change: none." '{"source": "host", "subject": "coverage.argument-unexposed@."}')"; [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ]; }
if ordinary_cases; then
  t_km_gap; check "known MEDIUM: a MEDIUM review.check-not-run stays an unknown at rule 4" $?
  t_bvi; check "known MEDIUM: a MEDIUM review.verification-incomplete stays an unknown at rule 4" $?
fi
t_km_gap_and() { render "$(pair review.verification-incomplete MEDIUM structure.grouping MEDIUM)" "$HKM"; [ "$(rule)" = 6 ]; }
ordinary_case "known MEDIUM: a gap MEDIUM beside a known one blocks at rule 6" t_km_gap_and
mutate "rule 4 above the known MEDIUM" 's/elif \(\$m \| not\) and \(has_unknown or/elif (has_unknown or/' t_km
mutate "rule 5 above the known MEDIUM" 's/elif \(\$m \| not\) and \.unresolved > 0/elif .unresolved > 0/' t_km_threads
mutate "a gap MEDIUM counted as a known blocker" 's/and \(\.rule_id \| startswith\("review\."\) \| not\)\);/);/' t_km_gap

# Job-less: the COMPACT tier is not taken, so the maintainer item stays; the mutations.
t_jobless_compact() {
  rc "$(F556C)" "$(R556K jlc)" "$H556N"; [ "$(tier)" = COMPACT ] || return 1
  render "$(F556C)" "$H556N" "$(checks jlc unknown "$JL1")" "$(R556K jlc2)" "$TMP/assess-556.txt"
  [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && [ "$(rule)" = 7 ] \
    && grep -qxF -- '- [ ] Maintainer: approve or re-run the workflow that never started a job: `pre-commit.yml`.' "$O/comment.md"
}
ordinary_case "checks: a job-less run forces STANDARD, covered skips beside it" t_jobless_compact
t_jobless_cancelled() { t_jobless_amb mc '.jobless = [{workflow: "pre-commit.yml", conclusion: "cancelled"}] | .check_runs = []'; }
t_jobless_queued() { t_jobless_amb mq '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}]'; }
t_jobless_pending() { t_jobless_amb mp '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = [] | .statuses = {state: "pending", total_count: 1}'; }
t_jobless_reads() { t_jobless_amb mr '.jobless = [{workflow: "pre-commit.yml", conclusion: "failure"}] | .check_runs = [] | .reads = "failed"'; }
mutate "jobless never computed" 's/jobless_only: \(\.jobless != \[\]/jobless_only: (false/' t_jobless
mutate "jobless reaches rule 8" 's/ or \$g\.checks == "jobless" or / or /' t_jobless
mutate "jobless for any conclusion" 's/\n      and all\(\.jobless\[\]; \.conclusion \| IN\("action_required", "failure"\)\)//' t_jobless_cancelled
mutate "jobless beside an open check run" 's/\n      and all\(\.check_runs\[\]; \.status == "completed" and \(\.conclusion \| IN\("success", "neutral", "skipped"\)\)\)//' t_jobless_queued
mutate "jobless with a pending status" 's/\n      and \(\.statuses == null or \.statuses\.total_count == 0 or \.statuses\.state == "success"\)\)/)/' t_jobless_pending
mutate "jobless with a failed read" 's/ and \.reads == "ok" and/ and/' t_jobless_reads
jobless_renders_compact() { [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 7 ]; }
mutate "jobless in COMPACT" 's/(\(\$v\.rule \| IN\(4, 7, 8\)\)) and \$l\.signals\.checks != "jobless"/$1/' t_jobless_compact jobless_renders_compact
mutate "missing jobs taken as test evidence" 's/ or \(\(\$checks\.jobless \/\/ \[\]\) != \[\]\) then \./ then ./' t_jobless_ci
mutate "the jobless rule 7 rationale dropped" 's/\n    elif \$r == 7 and \(any\(\$f\[\]; \.severity == "LOW"\) \| not\) then tx\("rationale-7-jobless"\)//' t_jobless
mutate "the jobless lead dropped" 's/elif \$rule == 7 and any\(\$items\[\]; \.jobless\) then "todo-lead-7-jobless" //' t_jobless

# --- Provider floor changes (verdict.md, Provider floor changes): a provider-version-floor-change
# trigger leaves rule 4 when a compat.provider-floor-raised finding names its file, or when Check A
# ran and the run file's floors, bound to the head and the merge base, read both floors in its
# directory; otherwise it stays an unknown.
FT='{id: "T-001", file: "versions.tf", line: 7, category: "provider-version-floor-change", state: "unverifiable", constraint: "hashicorp/aws", floor_move: "raised"}'
RFL() { runf "fl-$1" '.behaviour.triggers = ['"$FT"'] | '"${2:-.}"; }
FLR='{head_sha: "'"$HEAD"'", base_sha: "'"$BASE"'", dirs: [{dir: ".", provider: "hashicorp/aws", old_floor: "6.42.0", floor: "6.44.0", read: true}]}'
# Resolved and not read: only a finding clears beside it.
FLQ="$(jq -nc "$FLR | .dirs[0].read = false")"
FLF="$(f compat.provider-floor-raised LOW versions.tf 7 "The AWS provider floor moves from 6.42 to 6.44." "no code change: state the new floor in the description." | list flf)"
FLX="$(f compat.provider-floor-raised LOW modules/a/versions.tf 7 "The AWS provider floor moves from 6.42 to 6.44." "no code change: state the new floor in the description." | list flx)"
JUDGED='Provider floor changes judged by Check A, which no behaviour level verifies: 1.'
t_fl_finding() {
  render "$FLF" "" "" "$(RFL f ".floors = $FLQ")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$JUDGED" "$O/comment.md" \
    && grep -qxF 'Behaviour evidence: 1 change classified: 0 verified, 0 covered by a plan, 0 inert, 0 refuted, 1 not verified; 0 claims: 0 verified, 0 refuted, 0 not verified.' "$O/comment.md" \
    && ! grep -qF '### Checks that could not run' "$O/comment.md"
}
ordinary_case "floor: a compat.provider-floor-raised finding naming the file clears the trigger, approve with nits" t_fl_finding
t_fl_other() { render "$FLX" "" "" "$(RFL o ".floors = $FLQ")"; [ "$(rule)" = 4 ] && grep -qxF -- '- Behaviour change at `versions.tf:7` (provider-version-floor-change): not verified.' "$O/comment.md" && ! grep -qF "$JUDGED" "$O/comment.md"; }
ordinary_case "floor: a finding at another file leaves the trigger an unknown at rule 4" t_fl_other
t_fl_read() { render "$NONE" "" "" "$(RFL r ".floors = $FLR")"; [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && [ "$(verdict)" = "approve APPROVE" ] && grep -qxF "$JUDGED" "$O/comment.md"; }
ordinary_case "floor: Check A ran and both floors read clears the trigger" t_fl_read
t_fl_unread() { render "$NONE" "" "" "$(RFL "u$oc" "$1")"; [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && ! grep -qF "$JUDGED" "$O/comment.md"; }
t_fl_unread_one() { t_fl_unread ".floors = $FLR | .floors.dirs[0].read = false"; }
t_fl_head() { t_fl_unread ".floors = $FLR | .floors.head_sha = \"$BASE\""; }
t_fl_also() { t_fl_unread ".floors = $FLR | .behaviour.triggers[0].also_categories = [\"default-change\"]"; }
if ordinary_cases; then
  t_fl_unread_one; check "floor: a floor not read leaves the trigger an unknown" $?
  t_fl_unread ".floors = $FLR | .floors.dirs += [{dir: \".\", provider: \"hashicorp/random\", old_floor: \"3.1.0\", floor: \"3.6.0\", read: false}]"; check "floor: one provider of the directory not read leaves the trigger an unknown" $?
  t_fl_unread ".floors = $FLR | .floors.dirs[0].dir = \"modules/a\""; check "floor: floors of another directory leave the trigger an unknown" $?
  t_fl_head; check "floor: floors of another head leave the trigger an unknown" $?
  t_fl_unread ".floors = $FLR | .floors.base_sha = \"$HEAD\""; check "floor: floors of another merge base leave the trigger an unknown" $?
  t_fl_also; check "floor: a trigger with another category stays an unknown" $?
  t_fl_unread "."; check "floor: no floors and no finding leave the trigger an unknown" $?
fi
t_fl_cnr() { render "$(one review.check-not-run LOW . null "Check A did not run." "no code change: none." '{"source": "host", "subject": "compat.provider-floor-raised@."}')" "" "" "$(RFL c ".floors = $FLR")"
  [ "$(rule)" = 4 ] && grep -qxF -- '- Behaviour change at `versions.tf:7` (provider-version-floor-change): not verified.' "$O/comment.md"; }
ordinary_case "floor: Check A not run keeps the floors from clearing the trigger" t_fl_cnr
t_fl_cnr_lead() { render "$(one review.check-not-run MEDIUM . null "Check A did not run: the base reference is missing, so compat.* was not evaluated." "no code change: none.")" "" "" "$(RFL cl ".floors = $FLR")"
  [ "$(rule)" = 4 ] && grep -qxF -- '- Behaviour change at `versions.tf:7` (provider-version-floor-change): not verified.' "$O/comment.md" && ! grep -qF "$JUDGED" "$O/comment.md"; }
ordinary_case "floor: a reviewer-written check-not-run with no subject keeps the floors from clearing the trigger, with its section 5 row" t_fl_cnr_lead
mutate "a check-not-run with no subject ignored for Check A" 's/\(\.subject \/\/ null\) == null or //' t_fl_cnr_lead
t_fl_prefix() { render "$NONE" "$(host flp '.prefix = "modules/x"')" "" "$(RFL p ".floors = $FLR | .floors.dirs[0].dir = \"modules/x\"")"; [ "$(rule)" = 8 ]; }
ordinary_case "floor: the trigger's directory is read under the module root prefix" t_fl_prefix
t_fl_ca() { jq -n -L "$REF" --argjson d '{"depth": "light", "checks_out_of_scope": ["A", "B"]}' 'include "render-comment";
  check_a_ran([]; {triage: false}) and (check_a_ran([]; {triage: true}) | not) and (check_a_ran([]; {triage: false, depth: $d}) | not)' | grep -qx true; }
if ordinary_cases; then
  t_fl_ca; check "floor: Check A out of scope or a triage run is Check A not run" $?
  refused "a floors key with another field" "$NONE" "" "" "$(RFL b1 ".floors = $FLR | .floors.extra = 1")"
  refused "a floors SHA that is not 40 hex" "$NONE" "" "" "$(RFL b2 ".floors = $FLR | .floors.head_sha = \"abc\"")"
  refused "a floors provider outside its grammar" "$NONE" "" "" "$(RFL b3 ".floors = $FLR | .floors.dirs[0].provider = \"aws\"")"
  refused "a floors version outside its grammar" "$NONE" "" "" "$(RFL b4 ".floors = $FLR | .floors.dirs[0].floor = \"6.44\"")"
  refused "a floors directory that climbs" "$NONE" "" "" "$(RFL b5 ".floors = $FLR | .floors.dirs[0].dir = \"../x\"")"
  refused "a floors read that is not a boolean" "$NONE" "" "" "$(RFL b6 ".floors = $FLR | .floors.dirs[0].read = \"yes\"")"
  refused "a floors directory and provider listed twice" "$NONE" "" "" "$(RFL b7 ".floors = $FLR | .floors.dirs += .floors.dirs")"
fi
mutate "the finding that names the file ignored" 's/any\(\$findings\[\]; \.rule_id == "compat\.provider-floor-raised" and \.file == \$t\.file\)/false/' t_fl_finding
mutate "the floors read ignored" 's/check_a_ran\(\$findings; \$run\) and all\(\$e\[\]; \.read\)/false/' t_fl_read
mutate "an unread floor accepted" 's/ and all\(\$e\[\]; \.read\)//' t_fl_unread_one
mutate "floors of another head accepted" 's/\$fl\.head_sha == \$h\.head_sha\n       and/true and/' t_fl_head
mutate "another category cleared" 's/\n             and \(\(\(\.also_categories \/\/ \[\]\) - \["provider-version-floor-change"\]\) == \[\]\)//' t_fl_also
mutate "Check A not run ignored" 's/check_a_ran\(\$findings; \$run\) and all/all/' t_fl_cnr
mutate "judged triggers counted as gaps" 's/select\(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\), \.claims/select((ci_gated or demo_ok or same_ok) | not)), .claims/' t_fl_read

# Check A's reading of a provider floor speaks of that provider alone: it clears no trigger on
# required_version, on another provider or with no constraint, and a finding, which names a file and
# no provider, clears only the one provider trigger of its file.
FTT='{id: "T-002", file: "versions.tf", line: 2, category: "provider-version-floor-change", state: "unverifiable", constraint: "terraform"}'
FTR='{id: "T-002", file: "versions.tf", line: 11, category: "provider-version-floor-change", state: "unverifiable", constraint: "hashicorp/random", floor_move: "raised"}'
fl_gap() { [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ] && grep -qxF -- "- Behaviour change at \`versions.tf:$1\` (provider-version-floor-change): not verified." "$O/comment.md"; }
fl_no_gap() { ! grep -qF -- "- Behaviour change at \`versions.tf:$1\`" "$O/comment.md"; }
t_fl_core() { # beside a provider floor that was read, only the provider's trigger is judged
  render "$NONE" "" "" "$(RFL core ".behaviour.triggers += [$FTT] | .floors = $FLR")"; fl_gap 2 && fl_no_gap 7 && grep -qxF "$JUDGED" "$O/comment.md"
}
t_fl_core_places() { # a submodule and an example alike, with the trigger's own directory read
  local d
  for d in modules/a examples/one; do
    render "$NONE" "" "" "$(RFL "cp$oc" ".behaviour.triggers = [$FTT | .file = \"$d/versions.tf\"] | .floors = $FLR | .floors.dirs[0].dir = \"$d\"")"
    [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qF "$d/versions.tf:2\` (provider-version-floor-change): not verified." "$O/comment.md" || return 1
  done
}
t_fl_core_finding() { render "$FLF" "" "" "$(RFL coref ".floors = $FLQ | .behaviour.triggers += [$FTT]")"; fl_gap 2 && fl_no_gap 7; }
t_fl_noconstraint() { t_fl_unread ".floors = $FLR | .behaviour.triggers[0] |= del(.constraint, .floor_move)"; }
t_fl_noconstraint_finding() { render "$FLF" "" "" "$(RFL ncf ".floors = $FLQ | .behaviour.triggers[0] |= del(.constraint, .floor_move)")"; fl_gap 7; }
t_fl_otherprov() { t_fl_unread ".floors = $FLR | .behaviour.triggers[0].constraint = \"hashicorp/random\""; }
t_fl_unnamed() { t_fl_unread ".floors = $FLR | .behaviour.triggers[0].constraint = \"provider\""; }
t_fl_unnamed_finding() { render "$FLF" "" "" "$(RFL unf ".floors = $FLQ | .behaviour.triggers[0].constraint = \"provider\"")"; fl_gap 7; }
t_fl_two_finding() { render "$FLF" "" "" "$(RFL two ".floors = $FLQ | .floors.dirs += [{dir: \".\", provider: \"hashicorp/random\", old_floor: \"3.1.0\", floor: \"3.6.0\", read: false}] | .behaviour.triggers += [$FTR]")"; fl_gap 7 && fl_gap 11; }
t_fl_two_floors() { # with both providers read, both are judged
  render "$NONE" "" "" "$(RFL two2 ".behaviour.triggers += [$FTR] | .floors = $FLR | .floors.dirs += [{dir: \".\", provider: \"hashicorp/random\", old_floor: \"3.1.0\", floor: \"3.6.0\", read: true}]")"
  [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && grep -qxF "${JUDGED/%1./2.}" "$O/comment.md"
}
ordinary_case "floor: a provider floor that was read clears no required_version trigger beside it" t_fl_core
ordinary_case "floor: nor one in a submodule or an example" t_fl_core_places
ordinary_case "floor: a provider floor finding clears the provider's trigger and not the required_version one of its file" t_fl_core_finding
ordinary_case "floor: a trigger with no constraint is not cleared by floors" t_fl_noconstraint
ordinary_case "floor: a trigger with no constraint is not cleared by a finding" t_fl_noconstraint_finding
ordinary_case "floor: the floors of another provider do not clear a trigger" t_fl_otherprov
ordinary_case "floor: a provider the step could not name is not cleared by floors" t_fl_unnamed
ordinary_case "floor: nor by a finding, since no resolved floor is known to be its own" t_fl_unnamed_finding
ordinary_case "floor: a finding clears neither of two provider triggers of its file" t_fl_two_finding
ordinary_case "floor: two providers, each read, are both judged" t_fl_two_floors
t_fl_bad_cat() { render "$NONE" "" "" "$(RFL bc1 '.behaviour.triggers[0] |= (.category = "literal-argument-change" | del(.floor_move))')"; [ "$ST" = 2 ]; }
t_fl_bad_val() { render "$NONE" "" "" "$(RFL bc2 '.behaviour.triggers[0].constraint = "aws"')"; [ "$ST" = 2 ]; }
ordinary_case "refused: a constraint on a trigger of another category" t_fl_bad_cat
ordinary_case "refused: a constraint outside its grammar" t_fl_bad_val
mutate "a required_version trigger judged by a provider's floor" 's/ and \.floor_move == "raised"//; s/\.provider == \$t\.constraint and //' t_fl_core
mutate "a required_version trigger judged by a provider floor finding" 's/ and \.floor_move == "raised"//; s/\.provider == \$t\.constraint and //' t_fl_core_finding
mutate "a trigger with no constraint judged" 's/ and \.floor_move == "raised"//; s/\.provider == \$t\.constraint and //' t_fl_noconstraint_finding
mutate "the floors of another provider accepted" 's/\.provider == \$t\.constraint and //' t_fl_otherprov
mutate "a finding clearing two provider triggers" 's/\n                       and \(\[\$pf\[\] \| select\(\. == \$t\.file\)\] \| length\) == 1\)/)/' t_fl_two_finding
mutate "a required_version trigger counted beside the provider's" 's/ and \.constraint != "terraform"\) \| \.file\] as \$pf/) | .file] as \$pf/' t_fl_core_finding
# A trigger is a whole required_providers entry: only a floor raised inside its major version, and
# nothing else, is what Check A's reading speaks of.
t_fl_move() { t_fl_unread ".floors = $FLR | .behaviour.triggers[0].floor_move = \"other\""; }
t_fl_move_finding() { render "$FLF" "" "" "$(RFL mvf ".floors = $FLQ | .behaviour.triggers[0].floor_move = \"other\"")"; fl_gap 7; }
t_fl_nomove() { t_fl_unread ".floors = $FLR | .behaviour.triggers[0] |= del(.floor_move)"; }
t_fl_bump() { # an ordinary bump: the root, a submodule and their wrappers, with a finding for the first two
  { f compat.provider-floor-raised LOW versions.tf 7 "The AWS floor moves from 6.42 to 6.44." "no code change: state the new floor."
    f compat.provider-floor-raised LOW modules/a/versions.tf 7 "The AWS floor moves from 6.42 to 6.44." "no code change: state the new floor."; } | list bump > /dev/null
  render "$TMP/bump.json" "" "" "$(RFL bump ".behaviour.triggers[0] as \$t
    | .behaviour.triggers = ([\"\", \"modules/a/\", \"wrappers/\", \"wrappers/a/\"] | to_entries | map(.key as \$k | .value as \$d | \$t | .id = \"T-00\\(\$k + 1)\" | .file = \$d + .file))
    | .floors = $FLR | .floors.dirs = [(\".\", \"modules/a\", \"wrappers\", \"wrappers/a\") as \$d | .floors.dirs[0] | .dir = \$d]")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "${JUDGED/%1./4.}" "$O/comment.md"
}
ordinary_case "floor: an entry that changes in another way is not cleared by floors" t_fl_move
ordinary_case "floor: nor by a finding" t_fl_move_finding
ordinary_case "floor: a trigger that does not say how it moves is not cleared" t_fl_nomove
ordinary_case "floor: an ordinary bump of the root, a submodule and their wrappers stays approve with nits" t_fl_bump
# The published versions decide too: a constraint raised inside its major version can resolve to the next.
FLM="$(jq -nc "$FLR | .dirs[0] |= (.old_floor = \"5.90.0\" | .floor = \"6.0.0\")")"
t_fl_major() { t_fl_unread ".floors = $FLM"; }
t_fl_major_finding() { render "$FLF" "" "" "$(RFL mjf ".floors = $FLM")"; fl_gap 7; }
t_fl_down() { t_fl_unread ".floors = $FLR | .floors.dirs[0].floor = \"6.41.9\"" && t_fl_unread ".floors = $FLR | .floors.dirs[0].floor = \"6.42.0\""; }
t_fl_tens() { render "$NONE" "" "" "$(RFL tens ".floors = $FLR | .floors.dirs[0].old_floor = \"6.9.0\"")"; [ "$ST" = 0 ] && [ "$(rule)" = 8 ]; }
t_fl_finding_alone() { render "$FLF" "" "" "$(RFL fa)"; fl_gap 7; }
t_fl_finding_stale() { render "$FLF" "" "" "$(RFL fs ".floors = $FLQ | .floors.base_sha = \"$HEAD\"")"; fl_gap 7; }
ordinary_case "floor: resolved floors that cross a major version are not cleared by floors" t_fl_major
ordinary_case "floor: nor by a finding" t_fl_major_finding
ordinary_case "floor: a resolved floor that falls or stays is not cleared" t_fl_down
ordinary_case "floor: resolved floors compare as numbers" t_fl_tens
ordinary_case "floor: a finding with no resolved floors clears nothing" t_fl_finding_alone
ordinary_case "floor: nor one beside floors of another merge base" t_fl_finding_stale
mutate "resolved floors across a major version cleared" 's/\.\[0\]\[0\] == \.\[1\]\[0\] and //' t_fl_major
mutate "a finding clearing resolved floors across a major version" 's/\.\[0\]\[0\] == \.\[1\]\[0\] and //' t_fl_major_finding
mutate "a resolved floor that falls cleared" 's/ and \.\[0\] < \.\[1\]\)/)/' t_fl_down
mutate "resolved floors compared as text" 's/map\(split\("\."\) \| map\(tonumber\)\)/map(split("."))/' t_fl_tens
mutate "a finding clearing with no resolved floors" 's/\| any\(\$e\[\]; \.provider == \$t\.constraint and floor_in_major\)\n                 and/|/; s/and \$bound and \(\[\$fl\.dirs\[\]/and ([(\$fl.dirs \/\/ [])[]/' t_fl_finding_alone
t_fl_bad_move() { render "$NONE" "" "" "$(RFL bm1 '.behaviour.triggers[0].floor_move = "lowered"')"; [ "$ST" = 2 ]; }
t_fl_bad_move_core() { render "$NONE" "" "" "$(RFL bm2 ".behaviour.triggers = [$FTT | .floor_move = \"raised\"]")"; [ "$ST" = 2 ]; }
ordinary_case "refused: a floor_move outside its set" t_fl_bad_move
ordinary_case "refused: a floor_move on required_version" t_fl_bad_move_core
mutate "an entry that changes in another way cleared" 's/ and \.floor_move == "raised"//' t_fl_move
mutate "a floor_move outside its set accepted" 's/\(\.floor_move \| IN\("raised", "other"\)\) and //' t_fl_bad_move
mutate "a floor_move on required_version accepted" 's/ and has\("constraint"\) and \.constraint != "terraform"\)\)/))/' t_fl_bad_move_core
mutate "a constraint of another category accepted" 's/\(\.category == "provider-version-floor-change" and \(\.constraint \| type == "string"/((.constraint | type == "string"/' t_fl_bad_cat
mutate "a constraint outside its grammar accepted" 's/\n              and \(IN\("terraform", "provider"\) or test\([^\n]*/)))/' t_fl_bad_val

# --- Undemonstrated features (verdict.md, Undemonstrated features): a trigger behaviour-pass.sh
# marked unexercised is undemonstrated coverage, as a covered skip is: approve with nits at best,
# listed as information, with no finding needed. Anything else keeps it an unknown.
UT='{id: "T-001", file: "main.tf", line: 266, category: "unclassified-change", state: "unverifiable", unexercised: true}'
RUX() { runf "ux-$1" '.plan_ran = true | .behaviour.triggers = ['"$UT"', ('"$UT"' | .id = "T-002" | .line = 267 | .category = "dynamic-block-change")] | '"${2:-.}"; }
UXL="$(f examples.feature-undemonstrated LOW examples/complete/main.tf 3 "No example sets idle_timeout." "In examples/complete/main.tf, in module \"lb\", set idle_timeout = 60." | list uxl)"
cmpx() { f "$1" "$2" "$3" 266 "The change alters what callers of the secondary listener get." "needs decision: (a) keep (b) revert." | list "uxc$oc"; }
UNDEMO='Changes to a resource no planned example creates, which no plan can show: 2.'
UXRAT='No finding is open, and a change sets a resource no planned example creates, so no plan shows it. With such a change, approve with nits is the best verdict (ladder rule 7).'
cat > "$TMP/want-ux.txt" <<'WANT'
### Changes no example creates

- Not demonstrated: `main.tf:266` (unclassified-change): no planned example creates this resource, so no plan shows the change.
- Not demonstrated: `main.tf:267` (dynamic-block-change): no planned example creates this resource, so no plan shows the change.
WANT
uxsec() { awk '/^### Changes no example creates$/ { on = 1 } on && /^### / && !/no example creates/ { exit } on' "$O/comment.md" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }
t_ux() {
  render "$NONE" "" "" "$(RUX f)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(tier)" = STANDARD ] \
    && grep -qxF "$UNDEMO" "$O/comment.md" && grep -qxF "$UXRAT" "$O/comment.md" && uxsec | cmp -s - "$TMP/want-ux.txt" \
    && ! grep -qF '### Checks that could not run' "$O/comment.md" && ! grep -qxF '### What to do' "$O/comment.md" \
    && [ "$(accept "$O/result.json")" = "findings accepted: full" ]
}
ordinary_case "undemonstrated: unexercised triggers alone are approve with nits, STANDARD, listed as information byte for byte, accepted by host-pass.sh" t_ux
mutate "What to do with no item rendered beside undemonstrated coverage" 's/\(\$cov != \[\] or \$l\.undemonstrated > 0 or \$l\.identical > 0 or \$l\.added > 0 or \$l\.nonhcl_cap\) and \$items == \[\]/(\$cov != [] or \$l.identical > 0 or \$l.added > 0 or \$l.nonhcl_cap) and \$items == []/' t_ux
t_ux_low() { render "$UXL" "" "" "$(RUX l)"; [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && uxsec | cmp -s - "$TMP/want-ux.txt" && [ "$(accept "$O/result.json")" = "findings accepted: full" ]; }
ordinary_case "undemonstrated: an examples.feature-undemonstrated LOW anywhere is an ordinary LOW beside them" t_ux_low
t_ux_keep() { # run update [findings] -> rule 4, the triggers in section 5, nothing cleared
  render "${2:-$NONE}" "" "" "$(RUX "k$oc" "$1")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qE '^- Behaviour change at `main\.tf:266` \([a-z-]+\): not verified\.$' "$O/comment.md" \
    && ! grep -qF 'no planned example creates' "$O/comment.md"
}
t_ux_mark() { t_ux_keep '.behaviour.triggers |= map(del(.unexercised))'; }
ordinary_case "undemonstrated: a trigger not marked unexercised stays an unknown" t_ux_mark
t_ux_noplan() { t_ux_keep '.plan_ran = false'; }
ordinary_case "undemonstrated: no plan pass leaves the triggers unknowns" t_ux_noplan
t_ux_partial() { t_ux_keep '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/x", reason: "plan gate G1"}]}'; }
ordinary_case "undemonstrated: an example not planned leaves the triggers unknowns" t_ux_partial
t_ux_scope() { t_ux_keep ".depth = $(dep focused)"; }
ordinary_case "undemonstrated: an example out of scope leaves the triggers unknowns" t_ux_scope
t_ux_cat() { t_ux_keep '.behaviour.triggers |= map(.category = "default-change")'; }
ordinary_case "undemonstrated: a category off the list stays an unknown" t_ux_cat
t_ux_lit() { t_ux_keep '.behaviour.triggers |= map(.category = "literal-argument-change")'; }
ordinary_case "undemonstrated: a literal argument change stays an unknown" t_ux_lit
t_ux_also() { t_ux_keep '.behaviour.triggers |= map(.also_categories = ["type-validation-change"])'; }
ordinary_case "undemonstrated: a merged category off the list stays an unknown" t_ux_also
t_ux_triage() { render "$NONE" "" "" "$(RUX t '.triage = true')"; [ "$(rule)" = 4 ] && ! grep -qF 'no planned example creates' "$O/comment.md"; }
ordinary_case "undemonstrated: a triage run does not clear the triggers" t_ux_triage
t_ux_compat_low() { t_ux_keep . "$(cmpx compat.expression-behaviour-changed LOW variables.tf)"; }
ordinary_case "undemonstrated: a compat LOW in another file of the directory keeps the triggers unknowns" t_ux_compat_low
t_ux_compat_med() { render "$(cmpx compat.default-changed MEDIUM main.tf)" "" "" "$(RUX cm)"; [ "$ST" = 0 ] && [ "$(rule)" = 6 ] && grep -qE '^- Behaviour change at `main\.tf:266`' "$O/comment.md"; }
ordinary_case "undemonstrated: a compat MEDIUM keeps the triggers in section 5" t_ux_compat_med
t_ux_compat_far() { render "$(cmpx compat.expression-behaviour-changed LOW modules/a/main.tf)" "" "" "$(RUX cf)"; [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && uxsec | cmp -s - "$TMP/want-ux.txt"; }
ordinary_case "undemonstrated: a compat finding in another module directory does not stop the clearing" t_ux_compat_far
t_ux_one() { render "$NONE" "" "" "$(RUX o '.behaviour.triggers[1] |= del(.unexercised)')"; [ "$(rule)" = 4 ] && grep -qF 'Not demonstrated: `main.tf:266`' "$O/comment.md" && grep -qE '^- Behaviour change at `main\.tf:267`' "$O/comment.md"; }
if ordinary_cases; then
  t_ux_one; check "undemonstrated: each trigger is read alone; an unmarked one beside a marked one stays an unknown" $?
  refused "an unexercised trigger that is not unverifiable" "$NONE" "" "" "$(RUX r1 '.behaviour.triggers[0].state = "covered"')"
  refused "an unexercised mark that is not true" "$NONE" "" "" "$(RUX r2 '.behaviour.triggers[0].unexercised = false')"
  refused "an unexercised trigger with sweep evidence" "$NONE" "" "" "$(RUX r3 '.behaviour.triggers[0].complete = false')"
fi
t_ux_grammar() { render "$NONE" "" "" "$(RUX r4 '.behaviour.triggers[0].outstanding = []')"; [ "$ST" != 0 ]; }
ordinary_case "refused: an unexercised trigger with an outstanding list" t_ux_grammar
mutate "an unmarked trigger cleared" 's/ and \.unexercised == true\n/\n/' t_ux_mark
mutate "the plan pass not required" 's/ and \$run\.plan_ran and / and /' t_ux_noplan
mutate "partial coverage accepted" 's/ and \$run\.coverage\.class == "complete"\n/\n/' t_ux_partial
mutate "an example out of scope accepted" 's/\n     and \(\(\$run\.depth\.examples_out_of_scope \/\/ \[\]\) == \[\]\)\) as \$whole/) as \$whole/' t_ux_scope
mutate "any category cleared" 's/and \(\[\.category, \(\.also_categories \/\/ \[\]\)\[\]\] - demo_categories == \[\]\)/and true/' t_ux_cat
mutate "a literal argument change cleared" 's/def demo_categories: \["dynamic-block-change"/def demo_categories: ["literal-argument-change", "dynamic-block-change"/' t_ux_lit
mutate "the merged categories not read" 's/\[\.category, \(\.also_categories \/\/ \[\]\)\[\]\] - demo_categories/[.category] - demo_categories/' t_ux_also
mutate "a triage run accepted" 's/\(\(\$run\.triage \| not\) and \$run\.plan_ran/(\$run.plan_ran/' t_ux_triage
mutate "a compat finding at LOW ignored" 's/\[\.\[\] \| select\(\.rule_id \| startswith\("compat\."\)\)\n/[.[] | select(.severity != "LOW" and (.rule_id | startswith("compat.")))\n/' t_ux_compat_low
mutate "only a compat finding at the same file read" 's/or \(\.file \| file_dir\) == \(\$t\.file \| file_dir\)/or .file == \$t.file/' t_ux_compat_low
mutate "cleared triggers counted as gaps" 's/select\(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\), \.claims/select((ci_gated or floor_ok or same_ok) | not)), .claims/' t_ux
mutate "cleared triggers listed as not verified" 's/select\(\.state == "unverifiable" and \(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\)/select(.state == "unverifiable" and ((ci_gated or floor_ok or same_ok) | not))/' t_ux
mutate "rule 7 not reached by undemonstrated coverage" 's/ or \.undemonstrated > 0 or / or /' t_ux
mutate "the count line dropped" 's/    \+ \(\[\$b\.triggers\[\] \| select\(demo_ok\)\][^\n]*\n//' t_ux
mutate "the information section dropped" 's/     \+ section\("Changes no example creates"[^\n]*\n//' t_ux
mutate "the rule 7 rationale dropped" 's/\n    elif \$r == 7 and \(any\(\$f\[\]; \.severity == "LOW"\) \| not\) and \$in\.undemonstrated > 0 then tx\("rationale-7-undemonstrated"\)//' t_ux
mutate "sweep evidence beside the mark accepted" 's/\n              and \(has\("complete"\) or has\("outstanding"\) or has\("evidence_digest"\) \| not\)\)\)\n/))\n/' t_ux_grammar
t_ux_state() { render "$NONE" "" "" "$(RUX r5 '.behaviour.triggers[0].state = "covered"')"; [ "$ST" != 0 ]; }
mutate "the mark on a trigger that passed accepted" 's/\(\.unexercised == true and \.state == "unverifiable"\n/(.unexercised == true\n/' t_ux_state

# --- Identical plans (verdict.md, Identical plans): a trigger behaviour-pass.sh marked identical
# reads as an undemonstrated one does, under the same conditions: approve with nits at best,
# listed with its examples as information. Anything else keeps it an unknown.
IT='{id: "T-001", file: "variables.tf", line: 40, category: "unclassified-change", state: "unverifiable", identical: ["examples/complete", "examples/minimal"]}'
RID() { runf "id-$1" '.plan_ran = true | .behaviour.triggers = ['"$IT"', ('"$IT"' | .id = "T-002" | .file = "main.tf" | .line = 9 | .category = "dynamic-block-change" | .identical = ["examples/complete"])] | '"${2:-.}"; }
IDL='Added inputs the existing examples plan the same as before, on their default only: 2.'
IDRAT='No finding is open, and an added input planned the same as before in the existing examples, which shows only its default. With such a change, approve with nits is the best verdict (ladder rule 7).'
cat > "$TMP/want-id.txt" <<'WANT'
### Changes the examples plan the same

- Same plan: `variables.tf:40` (unclassified-change): `examples/complete`, `examples/minimal`, as at the merge base, planned the same with the base and the head module, from empty state; the new path is not shown.
- Same plan: `main.tf:9` (dynamic-block-change): `examples/complete`, as at the merge base, planned the same with the base and the head module, from empty state; the new path is not shown.
WANT
idsec() { awk '/^### Changes the examples plan the same$/ { on = 1 } on && /^### / && !/plan the same/ { exit } on' "$O/comment.md" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }
t_id() {
  render "$NONE" "" "" "$(RID f)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(tier)" = STANDARD ] \
    && grep -qxF "$IDL" "$O/comment.md" && grep -qxF "$IDRAT" "$O/comment.md" && idsec | cmp -s - "$TMP/want-id.txt" \
    && ! grep -qF '### Checks that could not run' "$O/comment.md" && ! grep -qxF '### What to do' "$O/comment.md" \
    && [ "$(accept "$O/result.json")" = "findings accepted: full" ]
}
ordinary_case "identical: identical triggers alone are approve with nits, STANDARD, listed with their examples byte for byte, accepted by host-pass.sh" t_id
mutate "What to do with no item rendered beside identical plans" 's/ or \$l\.identical > 0 or \$l\.added > 0 or \$l\.nonhcl_cap\) and \$items == \[\]/ or \$l.added > 0 or \$l.nonhcl_cap) and \$items == []/' t_id
t_id_keep() { # run update [findings] -> rule 4, the trigger in section 5, nothing cleared
  render "${2:-$NONE}" "" "" "$(RID "k$oc" "$1")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qE '^- Behaviour change at `variables\.tf:40` \([a-z-]+\): not verified\.$' "$O/comment.md" \
    && ! grep -qF 'Same plan:' "$O/comment.md"
}
IDNRAT="$(jq -nr -L "$REF" 'include "render-comment"; texts["rationale-7-identical-nonhcl"]')"
t_id_nonhcl() {
  render "$NONE" "" "$NHC" "$(RID nh '.behaviour.triggers += [{id: "T-003", file: "package.py", line: 3, category: "non-hcl-dependency", state: "unverifiable"}]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qxF "$IDNRAT" "$O/comment.md" && ! grep -qxF "$IDRAT" "$O/comment.md" && grep -qxF "$IDL" "$O/comment.md"
}
ordinary_case "identical: beside a change outside Terraform the rationale gives both reasons" t_id_nonhcl
t_id_mark() { t_id_keep '.behaviour.triggers |= map(del(.identical))'; }
ordinary_case "identical: a trigger not marked identical stays an unknown" t_id_mark
t_id_partial() { t_id_keep '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/x", reason: "plan gate G1"}]}'; }
ordinary_case "identical: an example not planned leaves the triggers unknowns" t_id_partial
t_id_noplan() { t_id_keep '.plan_ran = false'; }
ordinary_case "identical: no plan pass leaves the triggers unknowns" t_id_noplan
t_id_cat() { t_id_keep '.behaviour.triggers |= map(.category = "default-change")'; }
ordinary_case "identical: a category off the list stays an unknown" t_id_cat
t_id_compat() { t_id_keep . "$(f compat.default-changed LOW main.tf 3 "The change alters a default." "needs decision: (a) keep (b) revert." | list idc)"; }
ordinary_case "identical: a compat finding in the directory keeps the triggers unknowns" t_id_compat
t_id_low() { render "$UXL" "" "" "$(RID l)"; [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && idsec | cmp -s - "$TMP/want-id.txt"; }
ordinary_case "identical: a LOW finding elsewhere is an ordinary LOW beside them" t_id_low
# A new managed resource behaviour-pass.sh marked identical, gated on new variables alone, reads
# the same way; merged with another category it stays an unknown.
cat > "$TMP/want-id-res.txt" <<'WANT'
### Changes the examples plan the same

- Same plan: `variables.tf:40` (unclassified-change): `examples/complete`, `examples/minimal`, as at the merge base, planned the same with the base and the head module, from empty state; the new path is not shown.
- Same plan: `main.tf:9` (resource-added-or-removed): `examples/complete`, as at the merge base, planned the same with the base and the head module, from empty state; the new path is not shown.
WANT
t_id_res() {
  render "$NONE" "" "" "$(RID res '.behaviour.triggers[1].category = "resource-added-or-removed"')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(tier)" = STANDARD ] \
    && grep -qxF "$IDL" "$O/comment.md" && idsec | cmp -s - "$TMP/want-id-res.txt" \
    && [ "$(accept "$O/result.json")" = "findings accepted: full" ]
}
ordinary_case "identical: a new resource marked identical is approve with nits, STANDARD, listed with its examples, accepted by host-pass.sh" t_id_res
t_id_resalso() {
  render "$NONE" "" "" "$(RID resa '.behaviour.triggers[1] |= (.category = "resource-added-or-removed" | .also_categories = ["unclassified-change"])')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qE '^- Behaviour change at `main\.tf:9` \([a-z-]+\): not verified\.$' "$O/comment.md" \
    && ! grep -qF 'Same plan: `main.tf:9`' "$O/comment.md"
}
if ordinary_cases; then
  t_id_resalso; check "identical: a new resource merged with another category stays an unknown" $?
  refused "an identical trigger that is not unverifiable" "$NONE" "" "" "$(RID r1 '.behaviour.triggers[0].state = "covered"')"
  refused "an identical mark that is no list" "$NONE" "" "" "$(RID r2 '.behaviour.triggers[0].identical = true')"
  refused "an identical mark beside unexercised" "$NONE" "" "" "$(RID r3 '.behaviour.triggers[0].unexercised = true')"
  refused "an identical example outside the path grammar" "$NONE" "" "" "$(RID r4 '.behaviour.triggers[0].identical = ["../x"]')"
fi
t_id_state() { render "$NONE" "" "" "$(RID r5 '.behaviour.triggers[0].state = "covered"')"; [ "$ST" != 0 ]; }
t_id_beside() { render "$NONE" "" "" "$(RID r6 '.behaviour.triggers[0].unexercised = true')"; [ "$ST" != 0 ]; }
mutate "an unmarked identical trigger cleared" 's/and \(\.identical \| type == "array"\)/and true/' t_id_mark
mutate "any category read as identical" 's/and \(\(\[\.category, \(\.also_categories \/\/ \[\]\)\[\]\] - same_categories == \[\]\)\n[^\n]*\n[^\n]*/and true/' t_id_cat
mutate "a new resource not read as identical" 's/\n                  # A managed resource the change adds, gated on new variables alone, never merged\.\n                  or \(\.category == "resource-added-or-removed" and \(\(\.also_categories \/\/ \[\]\) == \[\]\)\)\)/)/' t_id_res
mutate "a merged new resource read as identical" 's/or \(\.category == "resource-added-or-removed" and \(\(\.also_categories \/\/ \[\]\) == \[\]\)\)/or (.category == "resource-added-or-removed")/' t_id_resalso
mutate "identical triggers counted as gaps" 's/select\(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\), \.claims/select((ci_gated or floor_ok or demo_ok) | not)), .claims/' t_id
mutate "rule 7 not reached by identical plans" 's/ or \.identical > 0 or / or /' t_id
mutate "the identical section dropped" 's/     \+ section\("Changes the examples plan the same"/     + [] + section("dropped"/' t_id
mutate "the identical and outside-Terraform rationale dropped" 's/\n    elif \$r == 7 and \(any\(\$f\[\]; \.severity == "LOW"\) \| not\) and \$in\.identical > 0 and \$in\.nonhcl_cap then tx\("rationale-7-identical-nonhcl"\)//' t_id_nonhcl
mutate "the identical rationale dropped" 's/\n    elif \$r == 7 and \(any\(\$f\[\]; \.severity == "LOW"\) \| not\) and \$in\.identical > 0 then tx\("rationale-7-identical"\)//' t_id
mutate "an identical mark on a trigger that passed accepted" 's/and \. == unique\) and \.state == "unverifiable"/and . == unique)/' t_id_state
mutate "an identical mark beside unexercised accepted" 's/ or has\("evidence_digest"\) or has\("unexercised"\) \| not\)/ or has("evidence_digest") | not)/' t_id_beside

# A LOW provider floor raise beside identical or unexercised changes. Check the
# mark itself too: a second gap or a blocker can hide a wrongly cleared trigger.
EQUAL_FLOOR='The plans were equal with the same provider version on both sides, so they would miss a default changed by the newer provider.'
UNEX_FLOOR='Even equal plans with the same provider version on both sides would miss a default changed by the newer provider.'
pair_run() {
  RID "pair-$oc" ".floors = $FLR | .behaviour.triggers += [($FT | .id = \"T-003\")] | $1"
}
t_pair() {
  render "$FLF" "" "" "$(pair_run .)"
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(rule)" = 7 ] &&
    rg -Fqx "$IDL" "$O/comment.md" && rg -Fq '`compat.provider-floor-raised`' "$O/comment.md" &&
    [ "$(rg -Fc 'same provider version' "$O/comment.md")" = 1 ] && rg -Fqx "$EQUAL_FLOOR" "$O/comment.md"
}
t_pair_unex() {
  render "$FLF" "" "" "$(pair_run '.behaviour.triggers[:2] |= map(del(.identical) | .unexercised = true)')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && rg -Fqx "$UNDEMO" "$O/comment.md" && rg -Fqx "$UNEX_FLOOR" "$O/comment.md" &&
    ! rg -Fq "$EQUAL_FLOOR" "$O/comment.md"
}
t_pair_prefix() {
  render "$FLF" "$(host pair '.prefix = "modules/x"')" "" "$(pair_run '.floors.dirs[0].dir = "modules/x"
    | .floors.dirs += [(.floors.dirs[0] | .dir = "." | .read = false)]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && rg -Fqx "$EQUAL_FLOOR" "$O/comment.md"
}
t_pair_wrapper() {
  render "$FLF" "" "" "$(pair_run '.behaviour.triggers += [(.behaviour.triggers[0] | del(.identical) | .id = "T-004" | .file = "wrappers/main.tf" | .line = 9)]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && rg -Fqx "$IDL" "$O/comment.md" && rg -Fq '`wrappers/main.tf:9` (unclassified-change): not verified.' "$O/comment.md"
}
pair_gap() { # run update [, findings update]
  jq "${2:-.}" "$FLF" > "$TMP/pair-f.json"
  render "$TMP/pair-f.json" "" "" "$(pair_run "$1")"
  [ "$ST" = 0 ] && [[ "$(rule)" = 4 || "$(rule)" = 6 ]] &&
    rg -Fq '`variables.tf:40` (unclassified-change): not verified.' "$O/comment.md" &&
    ! rg -Fq 'same provider version' "$O/comment.md"
}
t_pair_rule() { pair_gap . '.[0].rule_id = "compat.default-changed"'; }
t_pair_sev() { pair_gap . '.[0].severity = "MEDIUM"'; }
t_pair_extra() { pair_gap . '. += [(.[0] | .id = "F-002" | .rule_id = "compat.default-changed" | .file = "main.tf")]'; }
t_pair_file() { pair_gap . '.[0].file = "other.tf"'; }
t_pair_a() { pair_gap . '. += [(.[0] | .id = "F-002" | .rule_id = "review.check-not-run" | .source = "host" | .subject = "compat.provider-floor-raised@.")]'; }
t_pair_b() { pair_gap . '. += [(.[0] | .id = "F-002" | .rule_id = "review.check-not-run" | .source = "host" | .subject = "coverage.argument-unexposed@.")]'; }
t_pair_scope() { pair_gap ".depth = $(dep focused '.examples_out_of_scope = []')"; }
t_pair_unread() { pair_gap '.floors.dirs[0].read = false'; }
t_pair_orphan() { pair_gap '.floors.dirs += [(.floors.dirs[0] | .provider = "hashicorp/random")]'; }
t_pair_move() { pair_gap '.behaviour.triggers[2].floor_move = "other"'; }
t_pair_major() { pair_gap '.floors.dirs[0].floor = "7.0.0"'; }
t_pair_merged() { pair_gap '.behaviour.triggers += [(.behaviour.triggers[0] | del(.identical) | .id = "T-004" | .also_categories = ["provider-version-floor-change"])]'; }
# Another provider may move too, but both must have been read. A move in
# another directory has no bearing on the root.
pair_second='.floors.dirs += [(.floors.dirs[0] | .provider = "hashicorp/random")]
  | .behaviour.triggers += [(.behaviour.triggers[2] | .id = "T-004" | .constraint = "hashicorp/random" | .file = "providers.tf")]'
t_pair_two() {
  render "$FLF" "" "" "$(pair_run "$pair_second")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && rg -Fqx "$EQUAL_FLOOR" "$O/comment.md"
}
t_pair_second() { pair_gap "$pair_second | .floors.dirs[1].read = false"; }
t_pair_other_dir() {
  render "$FLF" "" "" "$(pair_run '.behaviour.triggers += [(.behaviour.triggers[2] | .id = "T-004" | .file = "modules/a/versions.tf" | .floor_move = "other")]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && rg -Fqx "$EQUAL_FLOOR" "$O/comment.md"
}
t_pair_none() {
  render "$FLF" "" "" "$(pair_run '.behaviour.triggers |= .[2:]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && ! rg -Fq 'same provider version' "$O/comment.md"
}
ordinary_case "two read raises count" t_pair_two
ordinary_case "one unread provider of two keeps the gap" t_pair_second
ordinary_case "a changed bound in a different directory leaves the root marks alone" t_pair_other_dir
ordinary_case "a floor raise alone gives no plan warning" t_pair_none
ordinary_case "equal plans beside a read minor raise keep the LOW, one warning and the rule 7 ceiling" t_pair
ordinary_case "unexercised alone beside a read minor raise makes no claim of a comparison" t_pair_unex
ordinary_case "the exception checks only the directory under the module prefix" t_pair_prefix
ordinary_case "a wrapper argument takes no mark from the added variable" t_pair_wrapper
ordinary_case "another compatibility rule keeps the gap" t_pair_rule
ordinary_case "a floor above LOW keeps the gap" t_pair_sev
ordinary_case "a second compatibility finding keeps the gap" t_pair_extra
ordinary_case "the finding must name a changed floor file" t_pair_file
ordinary_case "Check A missing keeps the gap" t_pair_a
ordinary_case "Check B missing keeps the gap" t_pair_b
ordinary_case "Check B out of scope keeps the gap" t_pair_scope
ordinary_case "a finding cannot replace an unread schema for equal plans" t_pair_unread
ordinary_case "a read floor without a matching trigger keeps the gap" t_pair_orphan
ordinary_case "a changed upper bound keeps the gap" t_pair_move
ordinary_case "a resolved major raise keeps the gap" t_pair_major
ordinary_case "a merged version change keeps the gap" t_pair_merged
ordinary_case "a new minimum keeps the gap" pair_gap '.floors.dirs[0] |= (.old_floor = null | .old_floor_none = "no_lower_bound")'
ordinary_case "a removed provider keeps the gap" pair_gap '.behaviour.triggers += [(.behaviour.triggers[2] | .id = "T-004" | .constraint = "hashicorp/random" | .floor_move = "other")]'
ordinary_case "a finding without a floor trigger keeps the gap" pair_gap '.behaviour.triggers |= .[:2]'
ordinary_case "an unread floor also keeps unexercised changes open" pair_gap '.floors.dirs[0].read = false | .behaviour.triggers[:2] |= map(del(.identical) | .unexercised = true)'
mutate "equal plans never count beside a raise" 's/or beside_raise\([^\n]+/or false/' t_pair
mutate "any compatibility rule beside equal plans" 's/ and \$compat\[0\]\.rule_id == "compat.provider-floor-raised"//' t_pair_rule
mutate "any severity beside equal plans" 's/ and \$compat\[0\]\.severity == "LOW"//' t_pair_sev
mutate "a second compatibility finding ignored" 's/\(\$compat \| length\) == 1/true/' t_pair_extra
mutate "a finding on another file taken" 's/any\(\$moves\[\]; .file == \$compat\[0\].file\)/true/' t_pair_file
mutate "equal plans without Check A" 's/and check_a_ran\(\$findings; \$run\) and check_ran/and check_ran/' t_pair_a
mutate "equal plans without Check B" 's/ and check_ran\(\$findings; \$run; "B"; "coverage."\)//' t_pair_b
mutate "an out of scope check counted" 's/; \. == \$check\) \| not/; false) | not/' t_pair_scope
mutate "the finding replaces a schema read for equal plans" 's/\.read and \(\.provider \| IN\(\$moves/(.provider | IN(\$moves/' t_pair_unread
mutate "a floor without a matching move taken" 's/ and \(\.provider \| IN\(\$moves\[\]\.constraint\)\)//' t_pair_orphan
mutate "the prefix ignored for a raise beside equal plans" 's/\$dir \| repo_path\(\$h.prefix\)/\$dir/' t_pair_prefix
mutate "an unjudged version change beside equal plans" 's/and all\(\$moves\[\]; \.floor == true\)/and true/' t_pair_move
mutate "a major change beside equal plans" 's/\.\[0\]\[0\] == \.\[1\]\[0\] and //' t_pair_major
mutate "a merged version change ignored beside equal plans" 's/and any\(\.category, \(\.also_categories \/\/ \[\]\)\[\]; \. == "provider-version-floor-change"\)\)\] as \$moves/and .category == "provider-version-floor-change")] as \$moves/' t_pair_merged
mutate "the warning for equal plans dropped" 's/then \[tx\("behaviour-equal-floor"\)\]/then []/' t_pair
mutate "an unexercised change said to have equal plans" 's/; same_ok\) then \[tx\("behaviour-equal-floor"\)/; same_ok or demo_ok) then [tx("behaviour-equal-floor")/' t_pair_unex
mutate "only one provider allowed" 's/and all\(\$moves\[\]; .floor == true\)/and (\$moves | length) == 1/' t_pair_two
mutate "one matching floor suffices" 's/and all\(\$run.floors.dirs/and any(\$run.floors.dirs/' t_pair_orphan
mutate "checking version moves of every directory" 's/\(\.file \| file_dir\) == \$dir\n          and any/true and any/' t_pair_other_dir
mutate "a warning from the floor trigger itself" 's/elif any\(\$b.triggers\[\]; demo_ok\) then/elif true then/' t_pair_none

# Both the ordinary guard and the exception must see an ambiguous path.
# Mix the two marks so an unknown on one cannot mask a cleared trigger.
ambiguous_path() {
  local mode r h update
  h="$(host amb '.prefix = "modules/x"')"
  update='.floors.dirs[0].dir = "modules/x" | .behaviour.triggers[1] |= (del(.identical) | .unexercised = true)'
  for mode in alone beside; do
    jq --arg file "$1" --arg mode "$mode" '(.[0] | .id = "F-002" | .rule_id = "compat.default-changed" | .file = $file) as $bad
      | if $mode == "alone" then [$bad] else . + [$bad] end' "$FLF" > "$TMP/amb-f.json"
    if [ "$mode" = alone ]; then r="$(pair_run "$update | del(.floors) | .behaviour.triggers |= .[:2]")"
    else r="$(pair_run "$update")"; fi
    render "$TMP/amb-f.json" "$h" "" "$r"
    [ "$ST" = 0 ] && [ "$(rule)" = 4 ] &&
      [ "$(rg -c '^- Behaviour change at ' "$O/comment.md")" = 2 ] &&
      ! rg -Fq 'same provider version' "$O/comment.md" || return 1
  done
}
t_amb_prefix() { ambiguous_path modules/x/main.tf; }
t_amb_dots() { ambiguous_path ././main.tf; }
t_amb_slash() { ambiguous_path modules//other/main.tf; }
t_amb_equal() { ambiguous_path modules/x; }
t_amb_near() {
  render "$(cmpx compat.default-changed LOW modules/xy/main.tf)" "$(host near '.prefix = "modules/x"')" "" "$(RID near)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && rg -Fqx "$IDL" "$O/comment.md"
}
t_amb_floor() {
  render "$(cmpx compat.provider-floor-raised LOW modules/x/versions.tf)" "$(host nested '.prefix = "modules/x"')" "" \
    "$(pair_run '.behaviour.triggers[].file |= "modules/x/" + . | .floors.dirs[0].dir = "modules/x/modules/x"')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(rg -c '^- Behaviour change at ' "$O/comment.md")" = 2 ]
}
ordinary_case "a repeated module prefix counts against both marks with and without a raise" t_amb_prefix
ordinary_case "dot segments count against both marks with and without a raise" t_amb_dots
ordinary_case "an empty segment counts against both marks with and without a raise" t_amb_slash
ordinary_case "the module prefix alone cannot name a file" t_amb_equal
ordinary_case "an unrelated module name starting with the same letters stays separate" t_amb_near
ordinary_case "a repeated prefix cannot supply the finding for the exception" t_amb_floor
ordinary_case "a dot followed by an empty segment counts everywhere" ambiguous_path .//main.tf
if ordinary_cases; then refused "a compatibility path with a parent segment" "$(cmpx compat.default-changed LOW modules/../main.tf)"; fi
mutate "a repeated module prefix ignored" 's/ and \(startswith\(\$prefix \+ "\/"\) \| not\)//' t_amb_prefix
mutate "a path equal to the module prefix taken" 's/\. != \$prefix and //' t_amb_equal
mutate "a partial segment taken as the module prefix" 's/startswith\(\$prefix \+ "\/"\)/startswith(\$prefix)/' t_amb_near
mutate "dot segments ignored by the directory guard" 's/canon_path and \(\$prefix/plain_path and (\$prefix/' t_amb_dots
mutate "empty segments ignored by the directory guard" 's/canon_path and \(\$prefix/(plain_path and all(split("\/")[]; . != ".")) and (\$prefix/' t_amb_slash
mutate "ambiguous paths supply the exception" 's/then \. else \.file = null end\]/then . else . end]/' t_amb_floor

# The warning describes the comparison across the whole run, wherever the
# floor moved and whether or not a compatibility finding names the move.
t_warn_no_finding() {
  render "$NONE" "" "" "$(pair_run .)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && rg -Fqx "$EQUAL_FLOOR" "$O/comment.md"
}
t_warn_submodule() {
  render "$FLF" "" "" "$(pair_run '.behaviour.triggers[:2] |= map(.file |= "modules/a/" + .)')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && rg -Fqx "$EQUAL_FLOOR" "$O/comment.md"
}
t_warn_root() {
  render "$FLX" "" "" "$(pair_run '.behaviour.triggers[2].file = "modules/a/versions.tf" | .floors.dirs[0].dir = "modules/a"')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && rg -Fqx "$EQUAL_FLOOR" "$O/comment.md"
}
t_warn_no_move() {
  render "$NONE" "" "" "$(RID no-move)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && ! rg -Fq 'same provider version' "$O/comment.md"
}
t_warn_other() {
  render "$NONE" "" "" "$(pair_run '.behaviour.triggers[2].floor_move = "other"')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && rg -Fqx "$IDL" "$O/comment.md" && ! rg -Fq 'same provider version' "$O/comment.md"
}
ordinary_case "a read floor raise needs no finding for the warning" t_warn_no_finding
ordinary_case "a root raise warns beside equal plans in a submodule" t_warn_submodule
ordinary_case "a submodule raise warns beside equal plans in the root" t_warn_root
ordinary_case "equal plans alone give no floor warning" t_warn_no_move
ordinary_case "a constraint change other than a raise gives no floor warning" t_warn_other
mutate "equal plans warn with no floor change" 's/if any\(\$b\.triggers\[\]; \.floor_move == "raised"\) then/if true then/' t_warn_no_move
mutate "any constraint change warns" 's/; \.floor_move == "raised"\) then/; .floor_move != null) then/' t_warn_other

# --- Added resources (verdict.md, Added resources): a covered resource-added-or-removed trigger
# shows the new resource plans, not that existing callers keep what they had: approve with nits at
# best, listed as information, never approve.
AT='{id: "T-001", file: "main.tf", line: 12, category: "resource-added-or-removed", state: "covered"}'
RAD() { runf "ad-$1" '.plan_ran = true | .behaviour.triggers = ['"$AT"'] | '"${2:-.}"; }
ADRAT='No finding is open, and a change adds or removes a resource that the examples plan. A plan shows the resource plans, not that existing callers keep what they had, so approve with nits is the best verdict (ladder rule 7).'
cat > "$TMP/want-ad.md" <<'WANT'
The change looks right.

**Good to merge, with nits.**

No finding is open, and a change adds or removes a resource that the examples plan. A plan shows the resource plans, not that existing callers keep what they had, so approve with nits is the best verdict (ladder rule 7).

### Resources added or removed

- Added or removed: `main.tf:12` (resource-added-or-removed): an example plans it; existing callers that reach it get the change on their next apply.
WANT
t_ad() {
  render "$NONE" "" "" "$(RAD f)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(tier)" = STANDARD ] \
    && cmp -s "$O/comment.md" "$TMP/want-ad.md" && [ "$(accept "$O/result.json")" = "findings accepted: full" ]
}
ordinary_case "added resources: a covered resource-added-or-removed trigger alone is approve with nits, COMMENT, STANDARD, byte for byte, accepted by host-pass.sh" t_ad
t_ad_also() { render "$NONE" "" "" "$(RAD a '.behaviour.triggers[0] |= (.category = "unclassified-change" | .also_categories = ["resource-added-or-removed"])')"; [ "$(rule)" = 7 ] && grep -qxF "$ADRAT" "$O/comment.md"; }
ordinary_case "added resources: a covered trigger with the category merged in reads the same way" t_ad_also
t_ad_other() { render "$NONE" "" "" "$(RAD o '.behaviour.triggers[0].category = "dynamic-block-change"')"; [ "$(rule)" = 8 ] && [ "$(verdict)" = "approve APPROVE" ] && ! grep -qF 'Added or removed:' "$O/comment.md"; }
ordinary_case "added resources: a covered trigger of another category still approves" t_ad_other
t_ad_unv() { render "$NONE" "" "" "$(RAD u '.behaviour.triggers[0].state = "unverifiable"')"; [ "$(rule)" = 4 ] && ! grep -qF 'Added or removed:' "$O/comment.md"; }
ordinary_case "added resources: an unverifiable resource-added-or-removed trigger stays an unknown at rule 4" t_ad_unv
t_ad_low() { render "$UXL" "" "" "$(RAD l)"; [ "$(rule)" = 7 ] && ! grep -qxF "$ADRAT" "$O/comment.md" && grep -qF 'Added or removed: `main.tf:12`' "$O/comment.md"; }
ordinary_case "added resources: beside a LOW finding the LOW rationale stands and the trigger is still listed" t_ad_low
t_ad_tier() { rc "$(F556)" "$(R556 ad '.behaviour.triggers += ['"$(jq -nc "$AT"' | .id = "T-002"')"']')"; [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && grep -qF 'Added or removed: `main.tf:12`' "$O/comment.md"; }
ordinary_case "added resources: a body that would be COMPACT renders STANDARD with the trigger listed" t_ad_tier
mutate "rule 7 not reached by added resources" 's/ or \.added > 0 or \$g\.checks == "jobless"/ or \$g.checks == "jobless"/' t_ad
mutate "any covered category read as added" 's/\(\.also_categories \/\/ \[\]\)\[\]; \. == "resource-added-or-removed"\)/(.also_categories \/\/ [])[]; true)/' t_ad_other
mutate "the merged categories not read for added" 's/any\(\.category, \(\.also_categories \/\/ \[\]\)\[\]; \. == "resource-added-or-removed"\)/any(.category; . == "resource-added-or-removed")/' t_ad_also
mutate "an unverifiable added trigger listed" 's/def added_ok: \.state == "covered" and /def added_ok: /' t_ad_unv
mutate "the added rationale dropped" 's/\n    elif \$r == 7 and \(any\(\$f\[\]; \.severity == "LOW"\) \| not\) and \$in\.added > 0 then tx\("rationale-7-added"\)//' t_ad
mutate "the added section dropped" 's/     \+ section\("Resources added or removed"/     + [] + section("dropped"/' t_ad
mutate "the What to do section kept for added resources" 's/ or \$l\.identical > 0 or \$l\.added > 0 or \$l\.nonhcl_cap\) and \$items == \[\]/ or \$l.identical > 0 or \$l.nonhcl_cap) and \$items == []/' t_ad
mutate "COMPACT taken beside added resources" 's/\n  and \$l\.added == 0\n/\n/' t_ad_tier

# --- accept --run and the rule 7 causes of the run file (render-comment.jq run_rule7_cause): the
# render never approves beside a covered added or removed resource, an unexercised or identical
# trigger, or covered skips of a change that is not inert, so accept refuses a forged approve.
acc7() { # run file, verdict -> ACC, the accept line for no finding and that verdict; renders in this shell so oc counts
  render "$NONE"; jq --arg v "$2" '.verdict = $v' "$O/result.json" > "$TMP/acc7-$oc.json"
  ACC="$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$TMP/acc7-$oc.json" --rules "$RF" --run "$1")"
}
REJ='findings rejected: the verdict does not follow from the findings'
acc7_caps() { acc7 "$1" approve; [ "$ACC" = "$REJ" ] || return 1; acc7 "$1" "approve with nits"; [ "$ACC" = "findings accepted: full" ]; }
ACS='.coverage += {covered_skips: [{dir: "examples/x", gate: "G1", path: "main.tf", witnesses: [{attribute: "x", example: "examples/y", address: "aws_x.this"}]}],
  skip_head_sha: "'"$HEAD"'", skip_base_sha: "'"$BASE"'"}'
t_acc7_added() { acc7_caps "$(RAD acc)"; }
ordinary_case "accept --run: a forged approve over a covered added resource is refused, approve with nits taken" t_acc7_added
t_acc7_ux() { acc7_caps "$(RUX acc)"; }
ordinary_case "accept --run: a forged approve over unexercised triggers is refused" t_acc7_ux
t_acc7_id() { acc7_caps "$(RID acc)"; }
ordinary_case "accept --run: a forged approve over identical triggers is refused" t_acc7_id
t_acc7_skip() { acc7_caps "$(runf acs "$ACS")"; }
ordinary_case "accept --run: a forged approve over covered skips is refused" t_acc7_skip
t_acc7_inert() { acc7 "$(runf acsi "$ACS | .coverage.inert = true")" approve; [ "$ACC" = "findings accepted: full" ]; }
ordinary_case "accept --run: covered skips of an inert change do not refuse an approve" t_acc7_inert
t_acc7_tinert() { acc7 "$(runf acst "$ACS"' | .behaviour.triggers = [{id: "T-001", file: "main.tf", line: 1, category: "wrapper-change", state: "inert"}]')" approve; [ "$ACC" = "findings accepted: full" ]; }
ordinary_case "accept --run: covered skips beside triggers all inert do not refuse an approve" t_acc7_tinert
t_acc7_plain() { acc7 "$(runf acsp '.behaviour.triggers = [{id: "T-001", file: "main.tf", line: 1, category: "dynamic-block-change", state: "covered"}]')" approve; [ "$ACC" = "findings accepted: full" ]; }
ordinary_case "accept --run: a covered trigger of another category does not refuse an approve" t_acc7_plain
t_acc7_nonhcl() { acc7_caps "$(runf acsn '.behaviour.triggers = [{id: "T-001", file: "lambda/app.py", line: 1, category: "non-hcl-dependency", state: "unverifiable"}]')"; }
ordinary_case "accept --run: a forged approve over a trigger outside Terraform is refused" t_acc7_nonhcl
t_acc7_nonhcl_also() { acc7_caps "$(runf acsna '.behaviour.triggers = [{id: "T-001", file: "main.tf", line: 1, category: "dynamic-block-change", also_categories: ["non-hcl-dependency"], state: "covered"}]')"; }
ordinary_case "accept --run: a forged approve over a trigger merged with one outside Terraform is refused" t_acc7_nonhcl_also
mutate_hp "accept --run not reading the rule 7 causes" 's/host_verdict_run\(\$v; \$reg; \$nr; \$r7\)/host_verdict_run(\$v; \$reg; \$nr)/' t_acc7_added
mutate_hp "the rule 7 cause not capping an approve" 's/if \$cause and \. == "approve" then/if false then/' t_acc7_added
mutate_hp "a covered added resource not a rule 7 cause" 's/def rule7_trigger: added_ok or \.unexercised/def rule7_trigger: .unexercised/' t_acc7_added
mutate_hp "an unexercised trigger not a rule 7 cause" 's/ or \.unexercised == true or \(\.identical/ or (.identical/' t_acc7_ux
mutate_hp "an identical trigger not a rule 7 cause" 's/ or \(\.identical \| type == "array"\)\n/\n/' t_acc7_id
mutate_hp "covered skips not a rule 7 cause" 's/\(\(\(\.coverage\.covered_skips \/\/ \[\]\) != \[\]\)/((false)/' t_acc7_skip
mutate_hp "covered skips of an inert change a rule 7 cause" 's/ and \(\.coverage\.inert \| not\) and \(\$b \| triggers_inert/ and (\$b | triggers_inert/' t_acc7_inert
mutate_hp "covered skips beside inert triggers a rule 7 cause" 's/ and \(\$b \| triggers_inert \| not\)\);/);/' t_acc7_tinert
mutate_hp "a trigger outside Terraform not a rule 7 cause" 's/\n  or \(\.state != "inert" and any\(\.category, \(\.also_categories \/\/ \[\]\)\[\]; \. == "non-hcl-dependency"\)\);/;/' t_acc7_nonhcl
mutate_hp "a merged trigger outside Terraform not a rule 7 cause" 's/any\(\.category, \(\.also_categories \/\/ \[\]\)\[\]; \. == "non-hcl-dependency"\)/any(.category; . == "non-hcl-dependency")/' t_acc7_nonhcl_also
mutate_hp "any covered trigger a rule 7 cause" 's/def added_ok: \.state == "covered" and any\(\.category, \(\.also_categories \/\/ \[\]\)\[\]; \. == "resource-added-or-removed"\);/def added_ok: .state == "covered";/' t_acc7_plain

# --- Recorded exceptions join the covered skips (verdict.md, Covered safety-gate skips): a
# runner-mode run whose every unplanned example is a recorded exception witnessed by a planned
# example lands at rule 7 at best, all or nothing.
COVX='[{dir: "examples/outpost", gate: "role", path: "main.tf", witnesses: ['"$W1"']}]'
R556X() { R556 "$1" '.plan_mode = "runner" | .coverage.unplanned = [{dir: "examples/outpost", reason: "exception: example assumes a role in another account"}]
  | .coverage += {covered_skips: '"$COVX"', skip_head_sha: "'"$HEAD"'", skip_base_sha: "'"$BASE"'"} | '"${2:-.}"; }
cat > "$TMP/want-556x.txt" <<'WANT'
**Good to merge, with nits.** `validate` passed in all 9 examples; 8 were planned. 1 of 9 examples was not planned because of a recorded exception of the plan pass; the changed code was planned in `examples/autoscaling` (see notes).
- Not planned: `examples/outpost` (recorded exception, it needs a role in another account, in `main.tf`, same at base 89abcde).
- Covered by: `vpc_security_group_ids` planned in `examples/autoscaling` as `module.aurora.aws_rds_cluster.this` at 0123456.
WANT
t_cov_exc() {
  rc "$(F556C)" "$(R556X xgold)" "$H556N"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] \
    && grep -E '^\*\*Good|^- (Not planned|Covered by): ' "$O/comment.md" | cmp -s - "$TMP/want-556x.txt" || return 1
  rc "$(F556C)" "$(R556X xstd)" "$H556N" --standard
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qxF -- '- Not planned: `examples/outpost` (recorded exception, it needs a role in another account, in `main.tf`, same at base 89abcde).' "$O/comment.md" \
    && grep -qF '1 of 9 examples was not planned because of a recorded exception of the plan pass; the changed code was planned in `examples/autoscaling`, as listed below.' "$O/comment.md" \
    && grep -qxF '### Examples not planned' "$O/comment.md"
}
ordinary_case "covered: a recorded exception with a witness is approve with nits at rule 7, byte for byte" t_cov_exc
t_cov_exc_docker() { rc "$(F556C)" "$(R556X xd '.coverage.unplanned[0].reason = "exception: needs a Docker daemon" | .coverage.covered_skips[0].gate = "docker"')" "$H556N"
  [ "$(rule)" = 7 ] && grep -qF '(recorded exception, it needs a Docker daemon, in `main.tf`' "$O/comment.md"; }
ordinary_case "covered: a Docker daemon exception with a witness is approve with nits" t_cov_exc_docker
t_cov_exc_laptop() { unch x "$(F556C)" "$(R556X xl '.plan_mode = "laptop"')"; }
ordinary_case "covered: an exception entry after a laptop pass is ignored" t_cov_exc_laptop
t_cov_exc_mixed() { unch x "$(F556C)" "$(R556X xm '.coverage.unplanned += [{dir: "examples/mysql", reason: "plan gate G3"}] | .coverage.covered_skips += [{dir: "examples/mysql", gate: "G3", path: "main.tf", witnesses: ['"$W1"']}]')"; }
ordinary_case "covered: exceptions and gate skips in one run are ignored" t_cov_exc_mixed
t_cov_exc_reason() { unch x "$(F556C)" "$(R556X xr '.coverage.covered_skips[0].gate = "docker"')"; }
ordinary_case "covered: an exception entry under another exception is ignored" t_cov_exc_reason
t_cov_exc_part() { unch x "$(F556C)" "$(R556X xp '.coverage.unplanned += [{dir: "examples/b", reason: "exception: example assumes a role in another account"}]')"; }
ordinary_case "covered: one exception not covered leaves every exception an unknown" t_cov_exc_part
t_cov_exc_floor() { rc "$(F556C)" "$(R556X xf '.behaviour.triggers += [{id: "T-002", file: "versions.tf", line: 7, category: "provider-version-floor-change", state: "unverifiable", constraint: "hashicorp/aws", floor_move: "raised"}] | .floors = '"$FLR")" "$H556N"; [ "$(rule)" = 7 ] && grep -qF 'recorded exception' "$O/comment.md"; }
ordinary_case "covered: a floor trigger judged by Check A does not stop the covered skip" t_cov_exc_floor
if ordinary_cases; then
  refused "a covered gate outside the list" "$(F556C)" "$H556N" "" "$(R556X xbad '.coverage.covered_skips[0].gate = "G4"')" "$TMP/assess-556.txt"
fi
mutate "exceptions never covered" 's/"role": "exception: example assumes a role in another account", //' t_cov_exc
mutate "the exception mode not checked" 's/if IN\("role", "docker"\) then "runner" else "laptop" end/"laptop"/' t_cov_exc
mutate "the exception lines dropped" 's/\$c \| covered_kind end/"" end/' t_cov_exc
mutate "the exception sentence dropped" 's/\[\$cov\[\] \| covered_kind\]/[\$cov[] | ""]/' t_cov_exc
mutate "a laptop run takes exception entries" 's/and all\(\$cs\[\]; \.gate == "design" or \(\.gate \| skip_mode == \$run\.plan_mode\)\)//' t_cov_exc_laptop

# --- Design skips join the covered skips (verdict.md, Covered safety-gate skips): an example whose
# plan class is an environment reason of the closed list, witnessed by a planned example, in either
# mode; a transient reason or a reason the entry does not match leaves the body as without the key.
COVD='[{dir: "examples/vpc-endpoint", gate: "design", reason: "access-denied", witnesses: ['"$W1"']}]'
R556D() { R556 "$1" '.plan_mode = "laptop" | .coverage.unplanned = [{dir: "examples/vpc-endpoint", reason: "environment (access-denied)"}]
  | .coverage += {covered_skips: '"$COVD"', skip_head_sha: "'"$HEAD"'", skip_base_sha: "'"$BASE"'"} | '"${2:-.}"; }
cat > "$TMP/want-556d.txt" <<'WANT'
**Good to merge, with nits.** `validate` passed in all 9 examples; 8 were planned. 1 of 9 examples was not planned because the review role was denied a data source read there, at head and at base; the changed code was planned in `examples/autoscaling` (see notes).
- Not planned: `examples/vpc-endpoint` (the review role was denied a data source read, `environment (access-denied)`, at head 0123456 and at base 89abcde).
- Covered by: `vpc_security_group_ids` planned in `examples/autoscaling` as `module.aurora.aws_rds_cluster.this` at 0123456.
WANT
t_cov_des() {
  rc "$(F556C)" "$(R556D dgold)" "$H556N"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] \
    && grep -E '^\*\*Good|^- (Not planned|Covered by): ' "$O/comment.md" | cmp -s - "$TMP/want-556d.txt" || return 1
  rc "$(F556C)" "$(R556D dstd)" "$H556N" --standard
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qxF -- '- Not planned: `examples/vpc-endpoint` (the review role was denied a data source read, `environment (access-denied)`, at head 0123456 and at base 89abcde).' "$O/comment.md" \
    && grep -qF '1 of 9 examples was not planned because the review role was denied a data source read there, at head and at base; the changed code was planned in `examples/autoscaling`, as listed below.' "$O/comment.md" \
    && grep -qxF '### Examples not planned' "$O/comment.md" && ! grep -qF 'could not run' "$O/comment.md"
}
ordinary_case "covered: a design skip with a witness is approve with nits at rule 7, named with its reason token" t_cov_des
t_cov_des_runner() { rc "$(F556C)" "$(R556D dr '.plan_mode = "runner"')" "$H556N"; [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qF '`environment (access-denied)`' "$O/comment.md"; }
ordinary_case "covered: a design skip after a runner pass is approve with nits" t_cov_des_runner
t_cov_des_mixed() {
  rc "$(F556C)" "$(R556D dm '.coverage.unplanned += [{dir: "examples/mysql", reason: "plan gate G3"}] | .coverage.covered_skips += [{dir: "examples/mysql", gate: "G3", path: "main.tf", witnesses: ['"$W1"']}]')" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qF '2 of 9 examples were not planned, for the reasons in the notes;' "$O/comment.md" \
    && grep -qF -- '- Not planned: `examples/mysql` (G3 hit in `main.tf`' "$O/comment.md" && grep -qF '`environment (access-denied)`' "$O/comment.md"
}
ordinary_case "covered: a design skip beside a covered gate skip is approve with nits, one mixed sentence" t_cov_des_mixed
t_cov_des_trans() { unch x "$(F556C)" "$(R556D dt '.coverage.unplanned[0].reason = "environment (timeout)"')"; }
ordinary_case "covered: a design entry for an example that timed out is ignored" t_cov_des_trans
t_cov_des_gate() { unch x "$(F556C)" "$(R556D dg '.coverage.unplanned[0].reason = "plan gate G3"')"; }
ordinary_case "covered: a design entry for a gate skip is ignored" t_cov_des_gate
t_cov_des_part() { unch x "$(F556C)" "$(R556D dp '.coverage.unplanned += [{dir: "examples/b", reason: "environment (access-denied)"}]')"; }
ordinary_case "covered: one design skip not covered leaves every skip an unknown" t_cov_des_part
t_cov_des_wit() { unch x "$(F556C)" "$(R556D dw '.coverage.covered_skips[0].witnesses[0].example = "examples/vpc-endpoint"')"; }
ordinary_case "covered: a design skip witnessed by itself is ignored" t_cov_des_wit
t_cov_des_tok() { render "$(F556C)" "$H556N" "" "$(R556D dbad '.coverage.unplanned[0].reason = "environment (timeout)" | .coverage.covered_skips[0].reason = "timeout"')" "$TMP/assess-556.txt"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: a design entry with a transient reason" t_cov_des_tok
t_cov_des_nomode() { unch x "$(F556C)" "$(R556D dnm 'del(.plan_mode)')"; }
ordinary_case "covered: a design entry in a run file with no plan mode is ignored" t_cov_des_nomode
t_cov_des_exc() { # runner mode: a design skip beside a covered recorded exception
  rc "$(F556C)" "$(R556D dx '.plan_mode = "runner" | .coverage.unplanned += [{dir: "examples/outpost", reason: "exception: example assumes a role in another account"}]
    | .coverage.covered_skips += [{dir: "examples/outpost", gate: "role", path: "main.tf", witnesses: ['"$W1"']}]')" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qF '2 of 9 examples were not planned, for the reasons in the notes;' "$O/comment.md" \
    && grep -qF '(recorded exception, it needs a role in another account' "$O/comment.md" && grep -qF '`environment (access-denied)`' "$O/comment.md"
}
if ordinary_cases; then
  t_cov_des_exc; check "covered: a design skip beside a covered recorded exception after a runner pass is approve with nits" $?
  refused "a design entry with a path" "$(F556C)" "$H556N" "" "$(R556D dbadp '.coverage.covered_skips[0].path = "main.tf"')" "$TMP/assess-556.txt"
  refused "a gate entry with a reason" "$(F556C)" "$H556N" "" "$(R556K kbadr '.coverage.covered_skips[0].reason = "access-denied"')" "$TMP/assess-556.txt"
fi
mutate "design skips never covered" 's/def entry_reason: if \.gate == "design" then "environment \(\\\(\.reason\)\)" else/def entry_reason: if false then "" else/' t_cov_des
mutate "a transient reason accepted for a design entry" 's/def design_reasons: \["access-denied", "refused-host"\];/def design_reasons: ["access-denied", "refused-host", "timeout"];/' t_cov_des_tok
mutate "a design entry taken for another reason" 's/and \.reason == \(\$x \| entry_reason\)/and true/; s/any\(\$cs\[\]; \.dir == \$x\.dir and entry_reason == \$x\.reason\)/any(\$cs[]; .dir == \$x.dir)/' t_cov_des_trans
mutate "the design lines dropped" 's/\$c \| covered_kind end/"" end/' t_cov_des
mutate "the design sentence dropped" 's/\[\$cov\[\] \| covered_kind\]/[\$cov[] | ""]/' t_cov_des
mutate "a design skip taken with no plan mode" 's/       and \(\$run\.plan_mode \| IN\("laptop", "runner"\)\)\n//' t_cov_des_nomode
mutate "a design skip held to the plan mode" 's/and all\(\$cs\[\]; \.gate == "design" or \(/and all(\$cs[]; (/' t_cov_des_runner

# A design skip of reason refused-host: the runner's plan proxy refused, by design, a host the
# example's data sources read, at head and at base. Only after a runner pass.
COVR='[{dir: "examples/eks-capabilities", gate: "design", reason: "refused-host", witnesses: ['"$W1"']}]'
R556R() { R556 "$1" '.plan_mode = "runner" | .coverage.unplanned = [{dir: "examples/eks-capabilities", reason: "environment (refused-host)"}]
  | .coverage += {covered_skips: '"$COVR"', skip_head_sha: "'"$HEAD"'", skip_base_sha: "'"$BASE"'"} | '"${2:-.}"; }
cat > "$TMP/want-556r.txt" <<'WANT'
**Good to merge, with nits.** `validate` passed in all 9 examples; 8 were planned. 1 of 9 examples was not planned because the plan proxy refuses, by design, a host its data sources read, at head and at base; the changed code was planned in `examples/autoscaling` (see notes).
- Not planned: `examples/eks-capabilities` (the plan proxy refused a host its data sources read, by design, `environment (refused-host)`, at head 0123456 and at base 89abcde).
- Covered by: `vpc_security_group_ids` planned in `examples/autoscaling` as `module.aurora.aws_rds_cluster.this` at 0123456.
WANT
t_cov_ref() {
  rc "$(F556C)" "$(R556R rgold)" "$H556N"
  [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] \
    && grep -E '^\*\*Good|^- (Not planned|Covered by): ' "$O/comment.md" | cmp -s - "$TMP/want-556r.txt" || return 1
  rc "$(F556C)" "$(R556R rstd)" "$H556N" --standard
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qxF -- '- Not planned: `examples/eks-capabilities` (the plan proxy refused a host its data sources read, by design, `environment (refused-host)`, at head 0123456 and at base 89abcde).' "$O/comment.md" \
    && grep -qF '1 of 9 examples was not planned because the plan proxy refuses, by design, a host its data sources read, at head and at base; the changed code was planned in `examples/autoscaling`, as listed below.' "$O/comment.md"
}
ordinary_case "covered: a refused-host design skip after a runner pass is approve with nits at rule 7, named with its reason token" t_cov_ref
t_cov_ref_laptop() { unch x "$(F556C)" "$(R556R rl '.plan_mode = "laptop"')"; }
ordinary_case "covered: a refused-host design entry after a laptop pass is ignored" t_cov_ref_laptop
t_cov_ref_mixed() { # a refused-host and an access-denied design skip: one mixed sentence
  rc "$(F556C)" "$(R556R rm '.coverage.unplanned += [{dir: "examples/vpc-endpoint", reason: "environment (access-denied)"}]
    | .coverage.covered_skips += [{dir: "examples/vpc-endpoint", gate: "design", reason: "access-denied", witnesses: ['"$W1"']}]')" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && grep -qF '2 of 9 examples were not planned, for the reasons in the notes;' "$O/comment.md" \
    && grep -qF '`environment (refused-host)`' "$O/comment.md" && grep -qF '`environment (access-denied)`' "$O/comment.md"
}
ordinary_case "covered: a refused-host design skip beside an access-denied one is approve with nits, one mixed sentence" t_cov_ref_mixed
t_cov_ref_net() { unch x "$(F556C)" "$(R556R rn '.coverage.unplanned[0].reason = "environment (network)"')"; }
ordinary_case "covered: a refused-host entry for an example recorded environment (network) is ignored" t_cov_ref_net
mutate "a refused-host design skip taken after a laptop pass" 's/\n       and all\(\$cs\[\]; \.gate != "design" or \.reason != "refused-host" or \$run\.plan_mode == "runner"\)//' t_cov_ref_laptop
mutate "refused-host never a design reason" 's/def design_reasons: \["access-denied", "refused-host"\];/def design_reasons: ["access-denied"];/' t_cov_ref
mutate "refused-host lines worded as a denial" 's/then \(if \.reason == "refused-host" then "-refused" else "-design" end\)/then "-design"/' t_cov_ref

# --- Review follow-ups: a job-less list at host-pass.sh's cap may have lost an entry, so it stays
# unknown; an unresolved provider keeps its directory's floor triggers unknown; review.path-missing
# is no known blocker; the floors merge base is checked.
t_jobless_cap() {
  t_jobless_amb cap "$(jq -nc '[range(0; 10) | {workflow: "w\(.).yml", conclusion: "failure"}]' | sed 's/^/.jobless = /') | .check_runs = []"
}
ordinary_case "checks: a job-less list at the cap of 10 stays unknown at rule 4" t_jobless_cap
t_jobless_nine() { render "$NONE" "" "$(checks jl9 unknown "$(jq -nc '[range(0; 9) | {workflow: "w\(.).yml", conclusion: "failure"}]' | sed 's/^/.jobless = /') | .check_runs = []")"; [ "$(rule)" = 7 ]; }
ordinary_case "checks: nine job-less entries are jobless, approve with nits" t_jobless_nine
mutate "a job-less list at the cap taken as whole" 's/ and \(\.jobless \| length\) < 10//' t_jobless_cap
FLU='{head_sha: "'"$HEAD"'", base_sha: "'"$BASE"'", dirs: [{dir: ".", provider: "hashicorp/aws", old_floor: null, floor: null, read: false},
  {dir: ".", provider: "hashicorp/random", old_floor: "3.5.0", floor: "3.6.0", read: true}]}'
t_fl_unresolved() { t_fl_unread ".floors = $FLU"; }
if ordinary_cases; then
  t_fl_unresolved; check "floor: a provider not resolved beside one read leaves the trigger an unknown" $?
  t_fl_unread ".floors = $FLU | .floors.dirs[0].provider = null"; check "floor: a source outside the grammar beside one read leaves the trigger an unknown" $?
  refused "a floors entry read with no versions" "$NONE" "" "" "$(RFL b8 ".floors = $FLU | .floors.dirs[0].read = true")"
  refused "a floors entry read with no provider" "$NONE" "" "" "$(RFL b9 ".floors = $FLR | .floors.dirs[0].provider = null")"
fi
t_fl_base() { t_fl_unread ".floors = $FLR | .floors.base_sha = \"$HEAD\""; }
mutate "floors of another merge base accepted" 's/\n       and \$h\.merge_base != null and \$fl\.base_sha == \$h\.merge_base\)/)/' t_fl_base
t_fl_read_noversion() { render "$NONE" "" "" "$(RFL b10 ".floors = $FLU | .floors.dirs[0].read = true")"; [ "$ST" = 2 ]; }
mutate "a floors entry read with no versions accepted" 's/and \(\(\.read \| not\) or \(\.provider != null and \.floor != null and \(\.old_floor != null or has\("old_floor_none"\)\)\)\)/and true/' t_fl_read_noversion
# A provider the base did not bound, by no entry or no lower bound, is an explicit none: read at its
# head floor it clears beside a read one, unread it keeps the trigger an unknown.
FLN='{head_sha: "'"$HEAD"'", base_sha: "'"$BASE"'", dirs: [{dir: ".", provider: "hashicorp/aws", old_floor: "6.42.0", floor: "6.44.0", read: true},
  {dir: ".", provider: "hashicorp/random", old_floor: null, floor: "3.5.0", old_floor_none: "no_lower_bound", read: true}]}'
t_fl_none() { render "$NONE" "" "" "$(RFL n ".floors = $FLN")"; [ "$ST" = 0 ] && [ "$(rule)" = 8 ] && grep -qxF "$JUDGED" "$O/comment.md"; }
if ordinary_cases; then
  t_fl_none; check "floor: an explicit none read at its head floor beside a read provider clears the trigger" $?
  t_fl_unread ".floors = $FLN | .floors.dirs[1].read = false"; check "floor: an explicit none not read keeps the trigger an unknown" $?
  t_fl_unread ".floors = $FLN | .floors.dirs[1].old_floor_none = \"no_entry\" | .floors.dirs[1].read = false"; check "floor: a provider with no base entry not read keeps the trigger an unknown" $?
  refused "a floors none of another kind" "$NONE" "" "" "$(RFL b11 ".floors = $FLN | .floors.dirs[1].old_floor_none = \"unknown\"")"
  refused "a floors none beside an old floor" "$NONE" "" "" "$(RFL b12 ".floors = $FLN | .floors.dirs[1].old_floor = \"3.1.0\"")"
fi
t_fl_none_bad() { render "$NONE" "" "" "$(RFL b13 ".floors = $FLN | .floors.dirs[1].old_floor_none = \"unknown\"")"; [ "$ST" = 2 ]; }
mutate "a floors none of any kind accepted" 's/\(\.old_floor_none \| IN\("no_entry", "no_lower_bound"\)\) and //' t_fl_none_bad
PM="$(f review.path-missing MEDIUM main.tf null "The change names a path the workspace does not have." "no code change: none." | list pm)"
t_pm_unknown() { render "$PM" "$HKM"; [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ]; }
ordinary_case "known MEDIUM: review.path-missing with an unknown stays inconclusive at rule 4" t_pm_unknown
t_pm_alone() { render "$PM"; [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; }
ordinary_case "known MEDIUM: review.path-missing alone still blocks at rule 6" t_pm_alone
# Only a registry rule is a known MEDIUM blocker: an unregistered MEDIUM alone is an unknown at rule
# 4, named in section 5; beside a registered MEDIUM and an unknown the registered one blocks at rule 6.
t_unreg_alone() { render "$(one structure.third-party-promotion MEDIUM a.tf 3 "S." "F.")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ] && grep -qxF -- "$UNREG" "$O/comment.md" &&
    grep -qxF -- "$(jq -nr -L "$REF" 'include "render-comment"; texts["rationale-4-unregistered"]')" "$O/comment.md"; }
ordinary_case "known MEDIUM: an unregistered MEDIUM alone is inconclusive at rule 4, named in section 5 with its rationale" t_unreg_alone
t_unreg_beside() { render "$(pair structure.grouping MEDIUM structure.third-party-promotion MEDIUM)" "$HKM"
  [ "$ST" = 0 ] && [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; }
ordinary_case "known MEDIUM: an unregistered MEDIUM beside a registered MEDIUM and an unknown blocks at rule 6" t_unreg_beside
mutate "an unregistered MEDIUM counted as a known blocker" 's/def ladder_read\(\$reg\): registered\(\$reg\) or \.severity == "LOW";/def ladder_read(\$reg): true;/' t_unreg_alone
mutate "an unregistered MEDIUM not counted as an unknown" 's/ \+ \(\$unreg \| length\) \+ \(\$in\.run\.verify_gaps/ + (\$in.run.verify_gaps/' t_unreg_alone
mutate "a review.* MEDIUM counted as a known blocker" 's/and \(\.rule_id \| startswith\("review\."\) \| not\)\);/);/' t_pm_unknown

# --- host-pass.sh accept after a prior review: its host_verdict (incremental.jq) must agree with
# the render's ladder on every new rung, or the rendered review is rejected and never posted.
# The prior is a full one, so accept reaches the verdict check and stops there.
ACCP="$TMP/prior-full"; mkdir -p "$ACCP"
for x in carried carried-task scope-task; do echo '[]' > "$ACCP/$x.json"; done
jq -n --arg h "$HEAD" '{format: 1, mode: "full", reason: "first-review", head: $h, previous_head: null,
  previous_merge_base: null, depth: 0, last_full: "2026-01-01T00:00:00Z", scope: [],
  metrics: {changed_since: 0, changed_total: 0, commits: 0, pages: 0}}' > "$ACCP/meta.json"
RULESF="$SRC/.agents/skills/terraform-module-reviewer/references/rule-facts.md"
HPA="$REF/host-pass.sh" # swapped for a mutated copy by acc_mutate
acc() { # the last render's findings and verdict -> accept's status
  bash "$HPA" accept --prior "$ACCP" --findings "$O/findings.json" --result "$O/result.json" --rules "$RULESF" 2>&1 | grep -qx 'findings accepted: full'
}
acc_case() { # name, case function: the case renders, then accept takes its verdict
  "$2" > /dev/null 2>&1; local s=$?
  check "accept: $1" "$([ "$s" = 0 ] && acc; echo $?)"
}
if ordinary_cases; then
  acc_case "a known MEDIUM over unknowns, block at rule 6" t_km
  acc_case "a known MEDIUM over unresolved threads, block at rule 6" t_km_threads
  acc_case "a jobless Checks signal alone, approve with nits" t_jobless
  acc_case "a jobless Checks signal with a LOW, approve with nits" t_jobless_low
  acc_case "a floor trigger cleared by its finding, approve with nits" t_fl_finding
  acc_case "a floor trigger cleared by the floors read, approve" t_fl_read
  acc_case "covered gate skips with no finding, approve with nits" t_cov_rule8
  acc_case "a covered recorded exception, approve with nits" t_cov_exc
  acc_case "a covered design skip, approve with nits" t_cov_des
  acc_case "a covered design skip beside a covered gate skip, approve with nits" t_cov_des_mixed
  acc_case "a covered design skip beside a covered recorded exception, approve with nits" t_cov_des_exc
  acc_case "a covered refused-host design skip, approve with nits" t_cov_ref
  acc_case "a MEDIUM review.path-missing beside an unknown, inconclusive" t_pm_unknown
  acc_case "a MEDIUM review.verification-incomplete, inconclusive" t_bvi
  acc_case "an unregistered MEDIUM alone, inconclusive" t_unreg_alone
  acc_case "an unregistered MEDIUM beside a registered MEDIUM, block at rule 6" t_unreg_beside
fi
t_acc_disputed() { render "$(f review.tool-disputed LOW a.tf 1 "S." "F." | list accdisp)"; [ "$(verdict)" = "approve APPROVE" ]; }
if ordinary_cases; then
  acc_case "a disputed note alone, approve" t_acc_disputed
fi
t_acc_low_disputed() { render "$(pair structure.grouping LOW review.tool-disputed LOW)"; [ "$(rule)" = 7 ]; }
if ordinary_cases; then
  acc_case "a LOW and a note disputing it, approve with nits" t_acc_low_disputed
fi
t_acc_crit_ref() { render "$(f compat.expression-behaviour-changed CRITICAL main.tf 2 "S." "F." | list acccr)" "" "" "$BREF"; [ "$(rule)" = 1 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; }
if ordinary_cases; then
  acc_case "a CRITICAL compat finding beside a refuted state, block at rule 1" t_acc_crit_ref
fi
t_acc_hold() { render "$(f compat.type-narrowed CRITICAL a.tf 1 "S." "F." | list acchold)"; [ "$(rule)" = 0 ]; }
if ordinary_cases; then
  acc_case "a CRITICAL compat finding alone, hold for the next major" t_acc_hold
fi
t_acc_vi() { # a verification-incomplete finding alone: inconclusive, and a forged changes suggested refused
  t_bvi > /dev/null 2>&1 && acc || return 1
  jq '.verdict = "changes suggested"' "$O/result.json" > "$O/r2.json" && mv "$O/r2.json" "$O/result.json"; ! acc
}
ordinary_case "accept: a forged changes suggested over review.verification-incomplete is refused" t_acc_vi
t_acc_hold_forged() { t_acc_hold > /dev/null 2>&1 || return 1; jq '.verdict = "approve"' "$O/result.json" > "$O/r2.json" && mv "$O/r2.json" "$O/result.json"; ! acc; }
ordinary_case "accept: a forged approve over a CRITICAL compat finding is refused" t_acc_hold_forged
# Toward stricter only: a forged lenient verdict over a known MEDIUM is refused.
t_acc_forged() { t_km > /dev/null 2>&1 || return 1; jq '.verdict = "not approved"' "$O/result.json" > "$O/r2.json" && mv "$O/r2.json" "$O/result.json"; ! acc; }
ordinary_case "accept: an inconclusive verdict over a known MEDIUM is refused" t_acc_forged
t_acc_approve() { t_jobless > /dev/null 2>&1 || return 1; jq '.verdict = "approve"' "$O/result.json" > "$O/r2.json" && mv "$O/r2.json" "$O/result.json"; acc; }
ordinary_case "accept: approve with no finding still follows from the findings" t_acc_approve
# A prior that fails its check, and a verdict that does not follow, end accept with status 1.
t_acc_badprior() {
  local p="$TMP/prior-bad"; rm -rf "$p"; cp -R "$ACCP" "$p"; echo x > "$p/extra"
  t_km > /dev/null 2>&1 || return 1
  local out; out="$(bash "$HPA" accept --prior "$p" --findings "$O/findings.json" --result "$O/result.json" --rules "$RULESF" 2>&1)"
  [ $? = 1 ] && [ "$out" = "findings rejected: the prior directory did not pass its check" ]
}
ordinary_case "accept: a prior that fails its check ends accept with status 1" t_acc_badprior
t_acc_exit() {
  t_km > /dev/null 2>&1 || return 1; jq '.verdict = "approve"' "$O/result.json" > "$O/r2.json" && mv "$O/r2.json" "$O/result.json"
  local out; out="$(bash "$HPA" accept --prior "$ACCP" --findings "$O/findings.json" --result "$O/result.json" --rules "$RULESF" 2>&1)"
  [ $? = 1 ] && [ "$out" = "findings rejected: the verdict does not follow from the findings" ]
}
ordinary_case "accept: a verdict that does not follow ends accept with status 1" t_acc_exit
t_acc_pm() { t_pm_unknown > /dev/null 2>&1 && acc; }
t_acc_jl() { t_jobless > /dev/null 2>&1 && acc; }
acc_mutate() { # name, perl substitution on incremental.jq, case function that holds -> caught when it fails
  mutation_shard_next || return 0
  local d="$TMP/hp-mut-$oc"; mkdir -p "$d"; cp "$REF/host-pass.sh" "$REF/incremental.jq" "$REF/render-comment.jq" "$d/"
  local HPA="$d/host-pass.sh"
  mutation_control "$1" "$3" || return 1
  mutate_files "$1" "$2" "$REF" "$d" incremental.jq ||
    { check "self-check: $1 (invalid mutation)" 1; return 1; }
  "$3" > /dev/null 2>&1; local s=$?
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
acc_mutate "accept without the known MEDIUM rung" 's/\n    elif \$m then "block"//' t_acc_forged
acc_mutate "accept counting a review.* MEDIUM as a known blocker" 's/ and \(\.rule_id \| startswith\("review\."\) \| not\)\) as \$m/) as \$m/' t_acc_pm
t_acc_unreg() { t_unreg_alone > /dev/null 2>&1 && acc; }
acc_mutate "accept counting an unregistered MEDIUM as a known blocker" 's/map\(select\(\(\.rule_id \| IN\(\$reg\[\]\)\) or \.severity == "LOW"\)\) as \$k/. as \$k/' t_acc_unreg
acc_mutate "accept refusing approve with nits with no LOW" 's/ or \$model == "approve with nits" then/ then/' t_acc_jl
t_acc_d() { t_acc_disputed > /dev/null 2>&1 && acc; }
t_acc_cr() { t_acc_crit_ref > /dev/null 2>&1 && acc; }
acc_mutate "accept reading the disputed note" 's/map\(select\(\.rule_id != "review\.tool-disputed"\)\) as \$f/. as \$f/' t_acc_d
acc_mutate "accept holding over a model's block" 's/then \(if \$model == "block" then "block" else "hold for the next major" end\)/then "hold for the next major"/' t_acc_cr
acc_mutate "accept without review.verification-incomplete" 's/, "review\.verification-incomplete"\)\)/))/' t_acc_vi

# --- Our earlier review (verdict.md, Our Earlier Block; comment-format.md, section 6): the posting
# login's own CHANGES_REQUESTED, the record of it the run read back and the reviewer's judgment of
# each of its blocking findings at the head. APPROVE replaces the block only when every one is
# resolved; COMMENT over it always says it stands; a record that is missing, edited or not bound to
# the review fails closed.
OWNC='{id: 41, state: "CHANGES_REQUESTED", commit_id: "'"$BASE"'", body_sha256: "'"$(printf '%064d' 0)"'"}'
HOWN="$(host own ".own_review = $OWNC")"
eitem() { # id, judgment [, at file, at line]
  jq -nc --arg id "$1" --arg j "$2" --arg af "${3-}" --arg al "${4-}" '{id: $id, rule_id: "structure.wrong-file", severity: "HIGH",
    file: "main.tf", line: 3, judgment: $j, at: (if $af == "" then null else {file: $af, line: ($al | tonumber)} end)}'
}
erun() { # name, record, items JSON [, review id]
  runf "$1" ".earlier = {review_id: ${4:-41}, commit_id: \"$BASE\", record: \"$2\", items: $3}"
}
EOK="$(erun eok ok "[$(eitem F-001 resolved main.tf 9), $(eitem F-002 resolved outputs.tf 2)]")"
EPART="$(erun epart ok "[$(eitem F-001 resolved main.tf 9), $(eitem F-002 partly)]")"
ONELOW="$(f structure.grouping LOW variables.tf 8 "S." "F." | list own-low)"
cat > "$TMP/earlier-ok.md" <<WANT
### Earlier review

This account requested changes on \`${BASE:0:7}\`. Its blocking findings, judged at this head:

| Earlier finding | Severity | Location | At this head |
|---|---|---|---|
| F-001 \`structure.wrong-file\` | HIGH | \`main.tf:3\` | resolved at \`main.tf:9\` |
| F-002 \`structure.wrong-file\` | HIGH | \`main.tf:3\` | resolved at \`outputs.tf:2\` |

Every blocking finding of that review is resolved at this head.

### Pull request state

Earlier review from this account: changes requested on ${BASE:0:7}; this review replaces it.
WANT
t_own_ok() { render "$NONE" "$HOWN" "" "$EOK"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve APPROVE" ] &&
  awk '/^### Earlier review$/ { on = 1 } on' "$O/comment.md" | cmp -s - "$TMP/earlier-ok.md"; }
ordinary_case "earlier review: every blocking finding resolved, approve proposes APPROVE, the table and the replace line byte for byte" t_own_ok
t_own_nits() { render "$ONELOW" "$HOWN" "" "$EOK"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve with nits APPROVE" ]; }
ordinary_case "earlier review: every blocking finding resolved, approve with nits proposes APPROVE to replace the block" t_own_nits
t_own_part() { render "$NONE" "$HOWN" "" "$EPART"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] &&
  grep -qxF '| F-002 `structure.wrong-file` | HIGH | `main.tf:3` | partly resolved |' "$O/comment.md" &&
  grep -qxF 'That request for changes stands until this account replaces it or it is dismissed.' "$O/comment.md" &&
  grep -qxF "Earlier review from this account: changes requested on ${BASE:0:7}; it stays in effect until this account replaces it or it is dismissed." "$O/comment.md"; }
ordinary_case "earlier review: a partly resolved finding keeps the block, approve proposes COMMENT and says the block stands" t_own_part
t_own_missing() { render "$NONE" "$HOWN"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] &&
  grep -qxF "This account requested changes on \`${BASE:0:7}\`, and that review cannot be checked against this head: no record of it was kept where it was posted." "$O/comment.md" &&
  grep -qxF 'That request for changes stands until this account replaces it or it is dismissed.' "$O/comment.md"; }
ordinary_case "earlier review: no record of the block, approve proposes COMMENT and says why and that it stands" t_own_missing
t_own_edited() { render "$NONE" "$HOWN" "" "$(erun eedit edited '[]')"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] &&
  grep -qF 'cannot be checked against this head: its body was edited after it was posted.' "$O/comment.md"; }
ordinary_case "earlier review: a block whose body was edited since it was posted proposes COMMENT" t_own_edited
t_own_unbound() { render "$NONE" "$HOWN" "" "$(erun eother ok "[$(eitem F-001 resolved main.tf 9)]" 40)"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] &&
  grep -qF 'cannot be checked against this head: the record kept of it does not match it.' "$O/comment.md"; }
ordinary_case "earlier review: a record of another review id is not read, approve proposes COMMENT" t_own_unbound
t_own_nojudge() { render "$NONE" "$HOWN" "" "$(erun enoj ok "[$(eitem F-001 not-judged)]")"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] &&
  grep -qxF '| F-001 `structure.wrong-file` | HIGH | `main.tf:3` | not judged |' "$O/comment.md"; }
ordinary_case "earlier review: a finding the reviewer did not judge keeps the block" t_own_nojudge
t_own_block() { render "$(one structure.wrong-file HIGH main.tf 3 "S." "F.")" "$HOWN" "" "$EPART"; [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] &&
  grep -qxF "Earlier review from this account: changes requested on ${BASE:0:7}; this review replaces it." "$O/comment.md" &&
  ! grep -qF 'stands until' "$O/comment.md"; }
ordinary_case "earlier review: a fresh block proposes REQUEST_CHANGES, which replaces the earlier one" t_own_block
# A fresh block over our block with no record keeps it: both sections say the block stands, and
# neither says this review replaces it.
t_own_kept() { render "$(one structure.wrong-file HIGH main.tf 3 "S." "F.")" "$HOWN"; [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] &&
  grep -qxF "This account requested changes on \`${BASE:0:7}\`, and that review cannot be checked against this head: no record of it was kept where it was posted." "$O/comment.md" &&
  grep -qxF 'That request for changes stands: this review keeps the block, and a later run reads its requests as never judged.' "$O/comment.md" &&
  grep -qxF "Earlier review from this account: changes requested on ${BASE:0:7}; it could not be checked, so this review keeps its block." "$O/comment.md" &&
  ! grep -qF 'this review replaces it' "$O/comment.md"; }
ordinary_case "earlier review: a fresh block over our block with no record keeps it, in both sections" t_own_kept
t_own_kept_ap() { render "$NONE" "$HOWN" "" "" "" --event APPROVE; [ "$ST" = 0 ] &&
  grep -qxF "Earlier review from this account: changes requested on ${BASE:0:7}; this review replaces it." "$O/comment.md" &&
  ! grep -qF 'keeps the block' "$O/comment.md"; }
ordinary_case "earlier review: a confirmed APPROVE over our block with no record still replaces it" t_own_kept_ap
t_own_draft() { render "$NONE" "$(host owndraft ".own_review = $OWNC | .state.draft = true")" "" "$EOK"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ]; }
ordinary_case "earlier review: the draft clamp still turns APPROVE into COMMENT" t_own_draft
t_own_appr() { render "$NONE" "$(host ownappr ".own_review = ($OWNC | .state = \"APPROVED\")")"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve APPROVE" ] &&
  grep -qxF "Earlier review from this account: approved on ${BASE:0:7}; this review replaces it." "$O/comment.md" && ! grep -q '^### Earlier review$' "$O/comment.md"; }
ordinary_case "earlier review: an earlier approval is no block, approve proposes APPROVE and names it in section 6" t_own_appr
t_own_compact() { jq ".own_review = $OWNC" "$H556" > "$TMP/h556own.json"; rc "$(F556)" "$(R556 own)" "$TMP/h556own.json"; [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ]; }
ordinary_case "earlier review: an earlier block forces STANDARD where COMPACT would fit" t_own_compact
t_own_refused() {
  local r
  for r in "$(erun ebad1 ok '[]')" "$(erun ebad2 edited "[$(eitem F-001 resolved main.tf 9)]")" \
      "$(erun ebad3 ok "[$(eitem F-001 resolved)]")" "$(erun ebad4 ok "[$(eitem F-001 partly main.tf 9)]")" \
      "$(erun ebad5 ok "[$(eitem F-001 fixed)]")" "$(erun ebad6 ok "[$(eitem F-001 partly), $(eitem F-001 partly)]")" \
      "$(erun ebad7 kept '[]')"; do
    render "$NONE" "$HOWN" "" "$r"; [ "$ST" = 2 ] && empty_out || return 1
  done
}
ordinary_case "earlier review: a run file earlier outside its grammar is refused, nothing written" t_own_refused
mutate "APPROVE over an earlier block with a finding not resolved" 's/all\(\$e\.items\[\]; \.judgment == "resolved"\)/true/' t_own_part
mutate "an earlier block left out of the event" 's/elif \$own then \(if \$replace/elif false then (if \$replace/' t_own_missing
mutate "approve with nits never replacing the block" 's/\n       or \(\$v\.verdict == "approve with nits" and \(\(\$l \| \.findings = \[\] \| ladder\)\.rule == 8\)\)//' t_own_nits
mutate "a record of another review read" 's/\$e\.review_id == \$h\.own_review\.id and //' t_own_unbound
mutate "COMPACT over an earlier block" 's/ and \(\$l\.own_block \| not\)//' t_own_compact
mutate "the stands line dropped" 's/\[tx\("earlier-stands"\)\]/[]/' t_own_missing
# Over a cleared earlier block, APPROVE only where the ladder itself would approve: approve with nits
# that also rests on a jobless Checks signal, a covered skip or an undemonstrated trigger proposes
# COMMENT with the stands line, LOW findings with a covered skip included.
STANDS='That request for changes stands until this account replaces it or it is dismissed.'
EOKX='.earlier = {review_id: 41, commit_id: "'"$BASE"'", record: "ok", items: ['"$(eitem F-001 resolved main.tf 9)"']}'
t_own_jobless() { render "$NONE" "$HOWN" "$(checks ojl unknown "$JL"' | .check_runs = []')" "$(runf ojl "$EOKX")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md"; }
ordinary_case "earlier review: a jobless Checks signal over a cleared block proposes COMMENT and says the block stands" t_own_jobless
t_own_covered() { jq ".own_review = $OWNC" "$H556N" > "$TMP/own-cov.json"; rc "$(F556C)" "$(R556K ocov "$EOKX")" "$TMP/own-cov.json"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md"; }
ordinary_case "earlier review: LOW findings beside a covered skip over a cleared block propose COMMENT and say the block stands" t_own_covered
t_own_undemo() { render "$NONE" "$HOWN" "" "$(RUX own "$EOKX")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md"; }
ordinary_case "earlier review: an undemonstrated trigger over a cleared block proposes COMMENT and says the block stands" t_own_undemo
EPARTX='.earlier = {review_id: 41, commit_id: "'"$BASE"'", record: "ok", items: ['"$(eitem F-001 partly)"']}'
t_own_identical_stands() { render "$NONE" "$HOWN" "" "$(RID ownst "$EPARTX")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md" \
    && grep -qxF '| F-001 `structure.wrong-file` | HIGH | `main.tf:3` | partly resolved |' "$O/comment.md" && grep -qF 'Same plan:' "$O/comment.md"; }
ordinary_case "earlier review: identical triggers beside a standing block propose COMMENT and say the block stands" t_own_identical_stands
t_own_identical() { render "$NONE" "$HOWN" "" "$(RID own "$EOKX")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md"; }
ordinary_case "earlier review: identical triggers over a cleared block propose COMMENT and say the block stands" t_own_identical
mutate "APPROVE over a block with identical triggers" 's/\(\(\$l \| \.findings = \[\] \| ladder\)\.rule == 8\)/true/' t_own_identical
mutate "the stands line dropped beside identical triggers" 's/\[tx\("earlier-stands"\)\]/[]/' t_own_identical_stands
mutate "APPROVE over a block with a jobless Checks signal" 's/\(\(\$l \| \.findings = \[\] \| ladder\)\.rule == 8\)/true/' t_own_jobless
mutate "APPROVE over a block with a covered skip" 's/\(\(\$l \| \.findings = \[\] \| ladder\)\.rule == 8\)/true/' t_own_covered
mutate "APPROVE over a block with an undemonstrated trigger" 's/\(\(\$l \| \.findings = \[\] \| ladder\)\.rule == 8\)/true/' t_own_undemo
mutate "an ok record with no item accepted" 's/\n  and \(\(\.record == "ok"\) == \(\.items != \[\]\)\);/\n  and true;/' t_own_refused
mutate "a partly item with a place accepted" 's/             else \.at == null end\)\)/             else true end))/' t_own_refused
# The record is bound to the earlier review's commit as well as its id; a carried finding keeps its
# id with @ and the review that raised it; and the body follows the event the user confirmed.
t_own_commit() { render "$NONE" "$HOWN" "" "$(runf ecommit '.earlier = {review_id: 41, commit_id: "'"$HEAD"'", record: "ok", items: ['"$(eitem F-001 resolved main.tf 9)"']}')"
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] && grep -qF 'cannot be checked against this head: the record kept of it does not match it.' "$O/comment.md"; }
ordinary_case "earlier review: a record of another commit is not read, approve proposes COMMENT" t_own_commit
t_own_carried() { render "$NONE" "$HOWN" "" "$(erun ecar ok "[$(eitem F-001 resolved main.tf 9), $(eitem F-002@40 not-resolved)]")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] && grep -qxF '| `F-002@40` `structure.wrong-file` | HIGH | `main.tf:3` | not resolved |' "$O/comment.md"; }
ordinary_case "earlier review: a carried finding renders with its id and origin and keeps the block" t_own_carried
t_own_confirmed() { render "$NONE" "$HOWN" "" "$EOK" "" --event COMMENT
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve APPROVE" ] && grep -qxF "$STANDS" "$O/comment.md" &&
  grep -qxF "Earlier review from this account: changes requested on ${BASE:0:7}; it stays in effect until this account replaces it or it is dismissed." "$O/comment.md" &&
  ! grep -qF 'this review replaces it' "$O/comment.md"; }
ordinary_case "earlier review: a confirmed COMMENT carries the stands lines and no replace line, result.json keeps APPROVE" t_own_confirmed
t_own_confirmed_ap() { render "$NONE" "$HOWN" "" "$EPART" "" --event APPROVE
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] && grep -qF 'this review replaces it.' "$O/comment.md" && ! grep -qxF "$STANDS" "$O/comment.md"; }
ordinary_case "earlier review: a confirmed APPROVE over the block says it replaces it and drops the stands line" t_own_confirmed_ap
t_own_badevent() { render "$NONE" "$HOWN" "" "$EOK" "" --event DISMISS; [ "$ST" = 2 ] && empty_out; }
ordinary_case "earlier review: an --event outside the three events is refused" t_own_badevent
mutate "a record of another commit read" 's/ and \$e\.commit_id == \$h\.own_review\.commit_id//' t_own_commit
mutate "a carried id refused" 's/\(@\[0-9\]\{1,16\}\)\?\$"\)\)/\$"))/' t_own_carried
mutate "a fresh block over an unchecked block said to replace it" 's/ elif earlier_kept\(\$e; \$event\) then "own-review-kept"//' t_own_kept
mutate "the Earlier review section silent on a kept block" 's/ elif earlier_kept\(\$e; \$event\) then \[tx\("earlier-kept"\)\]//' t_own_kept
mutate "a kept block read for an approval too" 's/def earlier_kept\(\$e; \$event\): \$event == "REQUEST_CHANGES" and/def earlier_kept(\$e; \$event): \$event != "COMMENT" and/' t_own_kept_ap
mutate "the confirmed event ignored" 's/\(\$in\.confirmed \/\/ \$proposed\) as \$event/\$proposed as \$event/' t_own_confirmed
mutate "result.json taking the confirmed event" 's/event: \$proposed, tier: \$tier,/event: \$event, tier: \$tier,/' t_own_confirmed

# A record whose chain is broken: a fresh block replaced a block of ours that could not be checked.
t_own_broken() { render "$NONE" "$HOWN" "" "$(erun ebroken broken '[]')"
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md" &&
  grep -qxF "This account requested changes on \`${BASE:0:7}\`, and that review cannot be checked against this head: it replaced an earlier block of this account that could not be checked, whose requests were never judged." "$O/comment.md"; }
ordinary_case "earlier review: a broken chain keeps the block, approve proposes COMMENT and says why" t_own_broken
mutate "a broken chain refused as a record state" 's/, "empty", "broken"\]/, "empty"]/' t_own_broken
t_own_broken_identical() { render "$NONE" "$HOWN" "" "$(RID ownbr '.earlier = {review_id: 41, commit_id: "'"$BASE"'", record: "broken", items: []}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md" && grep -qF 'Same plan:' "$O/comment.md"; }
ordinary_case "earlier review: identical triggers beside a broken chain propose COMMENT and say the block stands" t_own_broken_identical
mutate "the stands line dropped beside a broken chain and identical triggers" 's/\[tx\("earlier-stands"\)\]/[]/' t_own_broken_identical

# --- A merge conflict alone (verdict.md, Clamps): rule 3 still blocks, and when the ladder read
# with mergeability as pass would not block, the event is COMMENT with the rebase item. A known
# MEDIUM blocker, a failing check or a reviewer's request for changes beside it keeps REQUEST_CHANGES.
MC='.signals.mergeability = "fail"'
REBASE='- [ ] Rebase the branch on its base branch to resolve the merge conflict.'
MCWHY='The branch has a merge conflict, and no finding or other host signal blocks merge, so this review is a comment and requests no changes (ladder rule 3).'
mc_body() { grep -qxF '**Rebase needed before merge.**' "$O/comment.md" && grep -qxF -- "$REBASE" "$O/comment.md" &&
  ! grep -qxF -- '- [ ] Resolve the merge conflict.' "$O/comment.md"; }
t_mc_alone() { render "$NONE" "$(host mc1 "$MC")"; [ "$ST" = 0 ] && [ "$(rule)" = 3 ] && [ "$(verdict)" = "block COMMENT" ] &&
  mc_body && grep -qxF "$MCWHY" "$O/comment.md" && invariant; }
ordinary_case "merge conflict: alone, block at rule 3 proposes COMMENT with the rebase item" t_mc_alone
t_mc_low() { render "$(one structure.wrong-file LOW a.tf 1 "S." "F.")" "$(host mc2 "$MC")"
  [ "$ST" = 0 ] && [ "$(rule)" = 3 ] && [ "$(verdict)" = "block COMMENT" ] && mc_body && grep -qxF "$MCWHY" "$O/comment.md"; }
ordinary_case "merge conflict: beside a LOW finding, block proposes COMMENT" t_mc_low
t_mc_medium() { render "$(one structure.wrong-file MEDIUM a.tf 1 "S." "F.")" "$(host mc3 "$MC")"
  [ "$ST" = 0 ] && [ "$(rule)" = 3 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] &&
  grep -qxF '**Changes requested before merge.**' "$O/comment.md" && grep -qxF -- '- [ ] Resolve the merge conflict.' "$O/comment.md" &&
  grep -qxF 'Failing host signal: mergeability. A failing host signal blocks merge (ladder rule 3).' "$O/comment.md"; }
ordinary_case "merge conflict: beside a known MEDIUM blocker, block still proposes REQUEST_CHANGES" t_mc_medium
t_mc_unknown() { render "$NONE" "$(host mc4 "$MC"' | .signals.threads = "unknown"')"
  [ "$ST" = 0 ] && [ "$(rule)" = 3 ] && [ "$(verdict)" = "block COMMENT" ] && mc_body &&
  grep -qxF "$MCWHY Some checks could not run, so a maintainer must also check them." "$O/comment.md"; }
ordinary_case "merge conflict: beside an unknown, block proposes COMMENT and names the unknown" t_mc_unknown
t_mc_checks() { render "$NONE" "$(host mc5 "$MC")" "$(checks mc5 fail)"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && grep -qxF -- '- [ ] Resolve the merge conflict.' "$O/comment.md"; }
ordinary_case "merge conflict: beside a failing check, block still proposes REQUEST_CHANGES" t_mc_checks
t_mc_own() { render "$NONE" "$(host mc6 "$MC | .own_review = $OWNC")" "" "$EPART"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md"; }
ordinary_case "merge conflict: over our earlier block, proposes COMMENT and the block stands" t_mc_own
mutate "a conflict alone proposing REQUEST_CHANGES" 's/\(if \$conflict then "COMMENT" else/(if false then "COMMENT" else/' t_mc_alone
mutate "a conflict beside a LOW finding held as more than a conflict" 's/def conflict_only: \.signals\.mergeability == "fail"/def conflict_only: .findings == [] and .signals.mergeability == "fail"/' t_mc_low
mutate "a conflict beside a MEDIUM read as a conflict alone" 's/\n  and \(\(\.signals\.mergeability = "pass" \| ladder\)\.verdict != "block"\)//' t_mc_medium
mutate "a conflict beside an unknown held as more than a conflict" 's/\(\(\.signals\.mergeability = "pass" \| ladder\)\.verdict != "block"\)/((.signals.mergeability = "pass" | ladder).verdict | IN("block", "not approved") | not)/' t_mc_unknown
mutate "the unknown left out of the conflict rationale" 's/ \+ \(if \(\$in \| \.signals\.mergeability = "pass" \| ladder\)\.verdict == "not approved" then " " \+ tx\("rationale-3-conflict-unknown"\) else "" end\)//' t_mc_unknown
mutate "a conflict beside a failing check read as a conflict alone" 's/def conflict_only: \.signals\.mergeability == "fail" and ladder\.rule == 3\n  and \(\(\.signals\.mergeability = "pass" \| ladder\)\.verdict != "block"\)/def conflict_only: .signals.mergeability == "fail" and ladder.rule == 3 and (.findings | known_medium | not)/' t_mc_checks
t_mc_confirmed() { render "$NONE" "$(host mc7 "$MC")" "" "" "" --event REQUEST_CHANGES
  [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && ! grep -qxF "$MCWHY" "$O/comment.md" &&
  grep -qxF 'Failing host signal: mergeability. A failing host signal blocks merge (ladder rule 3).' "$O/comment.md"; }
ordinary_case "merge conflict: a confirmed REQUEST_CHANGES renders the failing signal rationale, not the comment one" t_mc_confirmed
t_mc_hold() { render "$(pair compat.type-narrowed CRITICAL structure.grouping MEDIUM)" "$(host mc8 "$MC")"
  [ "$ST" = 0 ] && [ "$(rule)" = 0 ] && [ "$(verdict)" = "hold for the next major COMMENT" ] &&
  grep -qxF '**Breaking. Hold for the next major release.**' "$O/comment.md" && ! grep -qF 'Rebase needed' "$O/comment.md" &&
  ! grep -qxF -- "$REBASE" "$O/comment.md"; }
ordinary_case "merge conflict: beside a rule 0 hold, the hold keeps its line and no rebase item" t_mc_hold
t_mc_review() { render "$NONE" "$(host mc9 "$MC"' | .signals.review_decision = "fail"')"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && grep -qxF -- '- [ ] Resolve the merge conflict.' "$O/comment.md"; }
ordinary_case "merge conflict: beside a reviewer's request for changes, block still proposes REQUEST_CHANGES" t_mc_review
mutate "the conflict rationale under a confirmed REQUEST_CHANGES" 's/conflict_only\) and \$in\.event == "COMMENT" then/conflict_only) then/' t_mc_confirmed
mutate "the rule 3 guard of a conflict alone dropped" 's/ and ladder\.rule == 3\n/\n/' t_mc_hold
mutate "a conflict beside a reviewer's request for changes read as a conflict alone" 's/def conflict_only: \.signals\.mergeability == "fail" and ladder\.rule == 3\n  and \(\(\.signals\.mergeability = "pass" \| ladder\)\.verdict != "block"\)/def conflict_only: .signals.mergeability == "fail" and ladder.rule == 3 and (.findings | known_medium | not)/' t_mc_review
mutate "the rebase item dropped" 's/then "todo-rebase" else/then "todo-mergeability" else/' t_mc_alone
mutate "the conflict verdict line dropped" 's/if \$conflict then tx\("verdict-conflict"\) elif \$dc then/if \$dc then/' t_mc_alone

# --- Binary resolution of rule 4 (verdict.md, Binary Resolution): every unknown left at rule 4 is
# yes or no. All yes is approve with nits, proposing COMMENT; one no is not approved, proposing
# COMMENT, never REQUEST_CHANGES. The one yes class is an example not planned that skip coverage
# witnessed, bound to the head and the merge base. Code under examples/ or tests/ is no class.
bxt() { # id, file, category -> one unverifiable trigger
  jq -nc --arg i "$1" --arg f "$2" --arg c "$3" '{id: $i, file: $f, line: 3, category: $c, state: "unverifiable"}'
}
brx() { # name, triggers json [, jq update] -> run file with the plan pass run and every example planned
  runf "bx-$1" ".plan_ran = true | .plan_mode = \"runner\" | .examples = {count: 3, skipped: 0, validated: 3}
    | .behaviour = {status: \"ran\", reason: null, triggers: $2, claims: [], capped: 0} | ${3-.}"
}
BXWIT='.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/eks", reason: "environment (refused-host)"}],
  covered_skips: [{dir: "examples/eks", gate: "design", reason: "refused-host",
    witnesses: [{attribute: "x", example: "examples/complete", address: "aws_x.this"}]}],
  skip_head_sha: "'"$HEAD"'", skip_base_sha: "'"$BASE"'"}'
# A change outside Terraform the Checks signal gates is no gap, and keeps the covered skip rule shut,
# so the witnessed example reaches rule 4 alone.
BXCI="$(bxt T-001 src/index.py non-hcl-dependency)"
BXCHK="$(checks bx-ci pass "$RUN1")"
t_bx_wit() { render "$NONE" "" "$BXCHK" "$(brx wit "[$BXCI]" "$BXWIT")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "approve with nits COMMENT" ] &&
  grep -qxF '**Good to merge, with nits.**' "$O/comment.md" &&
  grep -qF 'Such gaps alone mean approve with nits, with their risk named (ladder rule 4).' "$O/comment.md" &&
  grep -qF 'examples/eks' "$O/comment.md"; }
ordinary_case "binary: an example skip coverage witnessed is approve with nits at rule 4, its risk listed" t_bx_wit
bx_no() { # name, render args -> holds when the render is not approved at rule 4
  render "$@"; [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ]; }
t_bx_test() { bx_no "$NONE" "" "$BXCHK" "$(brx tst "[$BXCI, $(bxt T-002 tests/fixture/main.tf literal-argument-change)]" "$BXWIT")" &&
  grep -qxF '**Not approved. A maintainer must check the points below before merge.**' "$O/comment.md"; }
ordinary_case "binary: a trigger in test code is not approved, proposing COMMENT" t_bx_test
t_bx_helper() { bx_no "$NONE" "" "$BXCHK" "$(brx hlp "[$BXCI, $(bxt T-002 examples/helper/main.tf literal-argument-change)]" "$BXWIT")"; }
ordinary_case "binary: a trigger in an examples/ directory the module can load is not approved" t_bx_helper
t_bx_prefix() { bx_no "$NONE" "$(host bx-pfx '.prefix = "modules/db"')" "$BXCHK" "$(brx pfx "[$BXCI, $(bxt T-002 examples/complete/main.tf literal-argument-change)]" "$BXWIT")"; }
ordinary_case "binary: an example trigger under a module root prefix is not approved" t_bx_prefix
t_bx_tfjson() { bx_no "$NONE" "" "$BXCHK" "$(brx tfj "[$BXCI, $(bxt T-002 tests/basic.tftest.json literal-argument-change)]" "$BXWIT")"; }
ordinary_case "binary: a trigger in a .tftest.json file is not approved" t_bx_tfjson
t_bx_tsetup() { bx_no "$NONE" "" "$BXCHK" "$(brx tsu "[$BXCI, $(bxt T-002 tests/setup/main.tf literal-argument-change)]" "$BXWIT")"; }
ordinary_case "binary: a trigger in a tests/ helper module is not approved" t_bx_tsetup
t_bx_module() { bx_no "$NONE" "" "$BXCHK" "$(brx mod "[$BXCI, $(bxt T-002 main.tf unclassified-change)]" "$BXWIT")"; }
ordinary_case "binary: a module trigger beside a witnessed example is not approved" t_bx_module
t_bx_signal() { bx_no "$NONE" "$(host bx-tu '.signals.review_decision = "unknown"')" "$BXCHK" "$(brx sig "[$BXCI]" "$BXWIT")"; }
ordinary_case "binary: an unknown host signal beside a witnessed example is not approved" t_bx_signal
t_bx_claim() { bx_no "$NONE" "" "$BXCHK" "$(brx cl "[$BXCI]" "$BXWIT"' | .behaviour.claims = [{claim_id: "C-1", state: "unverifiable"}]')"; }
ordinary_case "binary: an unverified claim beside a witnessed example is not approved" t_bx_claim
t_bx_cnr() { bx_no "$(one review.check-not-run MEDIUM main.tf 2 "S." "F.")" "" "$BXCHK" "$(brx cnr "[$BXCI]" "$BXWIT")"; }
ordinary_case "binary: a review.check-not-run finding beside a witnessed example is not approved" t_bx_cnr
t_bx_noplan() { bx_no "$NONE" "" "$BXCHK" "$(brx np "[$BXCI]" "$BXWIT"' | .plan_ran = false')"; }
ordinary_case "binary: a witnessed example with no plan pass run is not approved" t_bx_noplan
t_bx_unbound() { bx_no "$NONE" "" "$BXCHK" "$(brx unb "[$BXCI]" "$BXWIT"' | .coverage.skip_base_sha = "'"$HEAD"'"')"; }
ordinary_case "binary: a witness list bound to another merge base is not approved" t_bx_unbound
t_bx_env() { bx_no "$NONE" "" "$BXCHK" "$(brx env "[$BXCI]" '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/eks", reason: "environment (refused-host)"}]}')"; }
ordinary_case "binary: an example not planned for the environment with no witness is not approved" t_bx_env
t_bx_selfwit() { bx_no "$NONE" "" "$BXCHK" "$(brx sw "[$BXCI]" "$BXWIT"' | .coverage.unplanned += [{dir: "examples/complete", reason: "environment (refused-host)"}]
    | .coverage.covered_skips += [{dir: "examples/complete", gate: "design", reason: "refused-host", witnesses: [{attribute: "x", example: "examples/eks", address: "aws_x.this"}]}]')"; }
ordinary_case "binary: a witness that was itself not planned is not approved" t_bx_selfwit
# Rule 5 decides over a yes outcome: a yes unknown never hides unresolved threads.
t_bx_thread() { render "$NONE" "$(host bx-th '.unresolved_threads = [{path: "main.tf", line: 2}]')" "$BXCHK" "$(brx th "[$BXCI]" "$BXWIT")"
  [ "$ST" = 0 ] && [ "$(rule)" = 5 ] && [ "$(verdict)" = "changes suggested COMMENT" ]; }
ordinary_case "binary: unresolved threads beside a witnessed example are changes suggested at rule 5" t_bx_thread
# Property: adding a yes unknown never improves the verdict of the same ledger without it.
t_bx_monotone() {
  jq -L "$REF" -e -n 'include "render-comment";
    def good: {"approve": 3, "approve with nits": 2, "changes suggested": 1}[.] // 0;
    [ ([], [{rule_id: "structure.wrong-file", severity: "LOW"}], [{rule_id: "structure.wrong-file", severity: "MEDIUM"}],
       [{rule_id: "structure.wrong-file", severity: "HIGH"}], [{rule_id: "compat.default-changed", severity: "CRITICAL"}],
       (("review.path-missing", "review.untrusted-instruction", "review.quoted-claim-unverifiable") as $r
        | ("MEDIUM", "HIGH", "CRITICAL") as $sv | [{rule_id: $r, severity: $sv}])) as $f
      | (0, 1) as $u | ("pass", "fail", "jobless") as $ck | (0, 1) as $cov | (false, true) as $cap
      | {findings: $f, signals: {checks: $ck, threads: "pass", review_decision: "none", mergeability: "pass"},
         unresolved: $u, triage: false, gaps: 0, refuted: 0, unplanned_open: 0, covered: $cov,
         undemonstrated: 0, identical: 0, nonhcl_cap: $cap} as $l
      | (($l | ladder.verdict | good) >= ($l | .unplanned_open = 1 | .binary_yes = true | ladder.verdict | good)) ]
    | length > 0 and all' > /dev/null; }
ordinary_case "binary: a yes unknown never improves the verdict of any ledger without it" t_bx_monotone
# A registered review.* MEDIUM that is no gap rule blocks alone at rule 6; a witnessed example beside
# it must not turn that into approve with nits.
t_bx_pathmissing() { render "$(one review.path-missing MEDIUM main.tf 2 "S." "F.")" "" "$BXCHK" "$(brx pm "[$BXCI]" "$BXWIT")"
  [ "$ST" = 0 ] && [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; }
ordinary_case "binary: a review.path-missing MEDIUM beside a witnessed example still blocks at rule 6" t_bx_pathmissing
t_bx_accept() { # incremental.jq host_verdict: the rule 4 outcomes follow from the findings
  jq -L "$REF" -e -n --argjson reg "$REGISTRY" 'include "incremental"; ([] | host_verdict("not approved"; $reg)) == "not approved"
    and ([] | host_verdict("approve with nits"; $reg)) == "approve with nits"
    and ([{rule_id: "review.check-not-run", severity: "MEDIUM"}] | host_verdict("approve with nits"; $reg)) == "not approved"
    and ([] | host_verdict_run("approve with nits"; $reg; true)) == "not approved"' > /dev/null; }
ordinary_case "binary: the host verdict reads not approved for a verification gap and takes a rule 4 approve with nits" t_bx_accept
# host-pass.sh accept --run recomputes the no class from the run file with the render's own def.
t_bx_run_accept() {
  render "$NONE" "" "$BXCHK" "$(brx racc "[$BXCI]" "$BXWIT")"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve with nits COMMENT" ] || return 1
  local r="$TMP/run-bx-racc.json" bad="$TMP/run-bx-racc-no.json"
  jq '.behaviour.triggers += [{id: "T-002", file: "examples/helper/main.tf", line: 3, category: "literal-argument-change", state: "unverifiable"}]' "$r" > "$bad"
  [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "$r")" = "findings accepted: full" ] &&
  [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "$bad")" = "findings rejected: the verdict does not follow from the findings" ]; }
ordinary_case "binary: accept --run takes a witnessed approve with nits and refuses it beside a no-class trigger in the run file" t_bx_run_accept
# accept --run applies the host-free shape of the witness list as the render does: a self-witness and
# a validate count short of the selection are refused beside an approve with nits.
t_bx_run_shape() {
  render "$NONE" "" "$BXCHK" "$(brx rsh "[$BXCI]" "$BXWIT")"; [ "$ST" = 0 ] && [ "$(verdict)" = "approve with nits COMMENT" ] || return 1
  local r="$TMP/run-bx-rsh.json" sw="$TMP/run-bx-rsh-sw.json" vc="$TMP/run-bx-rsh-vc.json"
  jq '.coverage.unplanned += [{dir: "examples/complete", reason: "environment (refused-host)"}]
    | .coverage.covered_skips += [{dir: "examples/complete", gate: "design", reason: "refused-host", witnesses: [{attribute: "x", example: "examples/eks", address: "aws_x.this"}]}]' "$r" > "$sw"
  jq '.examples.validated = 1' "$r" > "$vc"
  [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "$sw")" = "findings rejected: the verdict does not follow from the findings" ] &&
  [ "$(bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$O/result.json" --rules "$RF" --run "$vc")" = "findings rejected: the verdict does not follow from the findings" ]; }
ordinary_case "binary: accept --run refuses an approve with nits over a self-witness or a short validate count" t_bx_run_shape
mutate "a trigger in example code read as yes" 's/select\(\.state == "unverifiable" and \(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\); false\)/select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not)); .file | test("^examples\/"))/; s/and \(could_report\(\$findings\) \| not\)/and (could_report(\$findings) | not) and (.file | test("^examples\/") | not)/; s/\n  and \$l\.gaps == 0 and \$open != \[\]/\n  and \$open != []/' t_bx_helper
mutate "a trigger under a module root prefix read as yes" 's/select\(\.state == "unverifiable" and \(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\); false\)/select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not)); .file | test("^examples\/"))/; s/and \(could_report\(\$findings\) \| not\)/and (could_report(\$findings) | not) and (.file | test("^examples\/") | not)/; s/\n  and \$l\.gaps == 0 and \$open != \[\]/\n  and \$open != []/' t_bx_prefix
mutate "a trigger in tests/ read as yes" 's/select\(\.state == "unverifiable" and \(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\); false\)/select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not)); .file | test("^tests\/"))/; s/and \(could_report\(\$findings\) \| not\)/and (could_report(\$findings) | not) and (.file | test("^tests\/") | not)/; s/\n  and \$l\.gaps == 0 and \$open != \[\]/\n  and \$open != []/' t_bx_tsetup
mutate "a .tftest.json file read as yes" 's/select\(\.state == "unverifiable" and \(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\); false\)/select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not)); .file | test("^tests\/"))/; s/and \(could_report\(\$findings\) \| not\)/and (could_report(\$findings) | not) and (.file | test("^tests\/") | not)/; s/\n  and \$l\.gaps == 0 and \$open != \[\]/\n  and \$open != []/' t_bx_tfjson
module_gap_approves_with_nits() {
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] &&
    rg -Fq 'Behaviour change at `main.tf:3` (unclassified-change): not verified.' "$O/comment.md"
}
no_plan_approves_with_nits() { [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "approve with nits COMMENT" ]; }
mutate "a module trigger read as yes" 's/select\(\.state == "unverifiable" and \(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\); false\)/select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not)); true)/; s/  or \(\$b != null and \(\$b\.status != "ran"/  or (false and (\$b.status != "ran"/; s/\n  and \$l\.gaps == 0 and \$open != \[\]/\n  and \$open != []/' t_bx_module module_gap_approves_with_nits
mutate "the plan pass run dropped from the yes class" 's/(  and \(\$run\.triage \| not\)) and \$run\.plan_ran\n/$1\n/; s/\$cs != \[\] and \$run\.plan_ran and/\$cs != [] and/' t_bx_noplan no_plan_approves_with_nits
mutate "an unknown host signal read as yes" 's/\n  and \(any\(\$l\.signals\[\]; \. == "unknown"\) \| not\)//' t_bx_signal
mutate "an unverified claim read as yes" 's/\n  and all\(\$b\.claims\[\]; \.state != "unverifiable"\)//; s/\n       or any\(\$b\.claims\[\]; \.state == "unverifiable"\)//; s/\n  and \$l\.gaps == 0 and \$open != \[\]/\n  and \$open != []/' t_bx_claim
mutate "a verification gap finding read as yes" 's/\n  and \(any\(\$l\.findings\[\]; \.rule_id \| IN\(gap_rules\[\]\)\) \| not\)//; s/\n  or any\(\$findings\[\]; \.rule_id \| IN\(gap_rules\[\]\)\)//' t_bx_cnr
mutate "the witness list read unbound" 's/\$cv\.skip_head_sha == \$h\.head_sha and \$h\.merge_base != null and \$cv\.skip_base_sha == \$h\.merge_base\n    and/true\n    and/' t_bx_unbound
mutate "an environment skip read as yes without a witness" 's/all\(\$open\[\]; \. as \$x \| \$bound\n      and any\(\$cs\[\]; \.dir == \$x\.dir and entry_reason == \$x\.reason\)\)/true/; s/\n  or \(\(\$run\.coverage\.inert \| not\).*?\n\n/\n  ;\n\n/s' t_bx_env
mutate "a witness that was not planned taken" 's/\n       and all\(\$cs\[\]\.witnesses\[\]; \.example as \$e \| all\(\$u\[\]; \.dir != \$e\)\)//' t_bx_selfwit
mutate "a yes outcome over unresolved threads" 's/\n       and \(\(\.binary_yes == true and .*?\| not\)\) \| not\)//s' t_bx_thread
mutate "a yes outcome over a registered review MEDIUM" 's/\n       and \(\(\.binary_yes == true and .*?\| not\)\) \| not\)//s' t_bx_pathmissing
mutate_hp "accept without the witness list shape" 's/\(skips_shape\(\$run; \$h\) \| not\)/false/' t_bx_run_shape
mutate "the yes outcome of rule 4 dropped" 's/if \.binary_yes == true then "approve with nits" else "not approved" end/"not approved"/' t_bx_wit
mutate "the yes rationale dropped" 's/    elif \$r == 4 and \$in\.binary_yes == true then tx\("rationale-4-yes"\)\n//' t_bx_wit
mutate_hp "accept without the run file's no class" 's/    if \[ "\$nr" = false \]; then\n.*?\n    fi\n//s' t_bx_run_accept
# The yes outcome beside the rule 7 causes the run file holds: a covered trigger that adds or
# removes a resource and a change outside Terraform keep it at approve with nits, never rule 8, an
# unverifiable added resource is no class, and accept --run agrees with the render on each.
BXADDC="$(jq -nc '{id: "T-003", file: "main.tf", line: 9, category: "resource-added-or-removed", state: "covered"}')"
BXADDU="$(jq -nc '{id: "T-003", file: "main.tf", line: 9, category: "resource-added-or-removed", state: "unverifiable"}')"
bx_acc() { # result file, run file -> accept's line
  bash "$HPA" accept --prior "$PRIOR" --findings "$O/findings.json" --result "$1" --rules "$RF" --run "$2"; }
t_bx_added() {
  render "$NONE" "" "$BXCHK" "$(brx addc "[$BXCI, $BXADDC]" "$BXWIT")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "approve with nits COMMENT" ] || return 1
  local r="$TMP/run-bx-addc.json"; jq '.verdict = "approve" | .proposed_event = "APPROVE"' "$O/result.json" > "$O/forged.json"
  [ "$(bx_acc "$O/result.json" "$r")" = "findings accepted: full" ] &&
  [ "$(bx_acc "$O/forged.json" "$r")" = "findings rejected: the verdict does not follow from the findings" ]; }
ordinary_case "binary: a witnessed example beside a covered added resource is approve with nits at rule 4, never approve, and accept agrees" t_bx_added
t_bx_added_u() {
  render "$NONE" "" "$BXCHK" "$(brx addu "[$BXCI, $BXADDU]" "$BXWIT")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ] || return 1
  local r="$TMP/run-bx-addu.json"; jq '.verdict = "approve with nits"' "$O/result.json" > "$O/forged.json"
  [ "$(bx_acc "$O/result.json" "$r")" = "findings accepted: full" ] &&
  [ "$(bx_acc "$O/forged.json" "$r")" = "findings rejected: the verdict does not follow from the findings" ]; }
ordinary_case "binary: an unverifiable added resource beside a witnessed example is not approved, and accept agrees" t_bx_added_u
t_bx_nonhcl_acc() {
  render "$NONE" "" "$BXCHK" "$(brx nha "[$BXCI]" "$BXWIT")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "approve with nits COMMENT" ] || return 1
  local r="$TMP/run-bx-nha.json"; jq '.verdict = "approve" | .proposed_event = "APPROVE"' "$O/result.json" > "$O/forged.json"
  [ "$(bx_acc "$O/result.json" "$r")" = "findings accepted: full" ] &&
  [ "$(bx_acc "$O/forged.json" "$r")" = "findings rejected: the verdict does not follow from the findings" ]; }
ordinary_case "binary: accept takes the approve with nits and refuses an approve over a witnessed example beside a change outside Terraform" t_bx_nonhcl_acc
t_bx_never8() { # every yes outcome of the ladder is approve with nits, whatever rule 7 or 8 cause the ledger holds
  jq -L "$REF" -e -n 'include "render-comment";
    [ ([], [{rule_id: "structure.wrong-file", severity: "LOW"}]) as $f | (0, 1) as $a | (false, true) as $cap
      | {findings: $f, signals: {checks: "pass", threads: "pass", review_decision: "none", mergeability: "pass"},
         unresolved: 0, triage: false, gaps: 0, refuted: 0, unplanned_open: 1, binary_yes: true, covered: 0,
         undemonstrated: 0, identical: 0, added: $a, nonhcl_cap: $cap} | ladder | .rule == 4 and .verdict == "approve with nits" ]
    | all' > /dev/null; }
ordinary_case "binary: the yes outcome is approve with nits at rule 4 with or without a rule 7 cause, never rule 8" t_bx_never8
mutate "an unverifiable added resource read as yes" 's/select\(\.state == "unverifiable" and \(\(ci_gated or floor_ok or demo_ok or same_ok\) \| not\)\); false\)/select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not)); .category == "resource-added-or-removed")/; s/\n  and \$l\.gaps == 0 and \$open != \[\]/\n  and \$open != []/; s/and \(could_report\(\$findings\) \| not\)/and (could_report(\$findings) | not) and .category != "resource-added-or-removed"/' t_bx_added_u
mutate_hp "accept reading a change outside Terraform as no class" 's/\{runs: 1, jobless: \[\]\}/{runs: 0, jobless: []}/' t_bx_nonhcl_acc

# --- Owner decisions (verdict.md, Owner Decisions; stage-contract.md, Owner decisions): the run
# file's owner_decisions, what the owner decided in the fix the head carries. A finding a decision
# matches moves to the Decided by the owner section and is asked for nowhere; when such findings
# alone block, the verdict stays block and the event is COMMENT. A decision never changes a verdict
# or a rung, never removes an unknown, and matches only the closed list of scope rules.
ADDR='resource "aws_cloudwatch_metric_alarm" "this"'
ADDR2='resource "aws_sns_topic" "this"'
df() { # rule, severity, file, block address or "" [, line] -> one finding whose summary names the block
  f "$1" "$2" "$3" "${5:-12}" "The change adds ${4:+\`$4\`, }outside the boundary." "Remove the block from this change."
}
dj() { # rule, file, block address [, choice] -> one decision of the run file
  jq -nc --arg r "$1" --arg f "$2" --arg a "$3" --arg c "${4-}" '{rule_id: $r, file: $f, address: $a, choice: (if $c == "" then null else $c end)}'
}
od() { runf "od-$1" ".owner_decisions = $2${3:+ | $3}"; } # name, decisions JSON [, jq update] -> run file
D1="[$(dj scope.boundary main.tf "$ADDR")]"
FB="$(df scope.boundary HIGH main.tf "$ADDR" | list od-fb)"
DECIDED_V='**Blocked only by findings the owner has decided. No change is requested.**'
DECIDED_WHY='The owner decided every finding that blocks, as listed below, so this review is a comment and requests no changes.'
has_decided() { grep -qxF '### Decided by the owner' "$O/comment.md"; }
cat > "$TMP/od-want.md" <<'WANT'
The change looks right.

**Blocked only by findings the owner has decided. No change is requested.**

A HIGH finding is open. Any HIGH finding blocks merge (ladder rule 2). The owner decided every finding that blocks, as listed below, so this review is a comment and requests no changes.

### Decided by the owner

The owner decided the findings below after an earlier review. Each rule still applies, and this review does not ask for them again.

- `scope.boundary` - `main.tf:12` - HIGH - The change adds `resource "aws_cloudwatch_metric_alarm" "this"`, outside the boundary.
  - Decided by the owner: kept as is. The rule still applies; record the exception in `docs/SCOPE.md` on the base branch, or change the code.
WANT
t_od_match() { render "$FB" "" "" "$(od match "$D1")"
  [ "$ST" = 0 ] && [ "$(rule)" = 2 ] && [ "$(verdict)" = "block COMMENT" ] && cmp -s "$O/comment.md" "$TMP/od-want.md" &&
  printf '%s\n' "$MSG" | grep -qxF 'owner decisions: 1 matched a finding' &&
  jq -e '.[0].rule_id == "scope.boundary" and .[0].suggested_fix == "Remove the block from this change."' "$O/findings.json" > /dev/null; }
ordinary_case "owner decisions: a decided finding alone blocks, the verdict stays block, the event is COMMENT, the body byte for byte" t_od_match
t_od_nofile() { render "$FB"; [ "$ST" = 0 ] && [ "$(rule)" = 2 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && ! has_decided &&
  ! printf '%s\n' "$MSG" | grep -q '^owner decisions:' && grep -qxF -- '- [ ] `scope.boundary`: apply the Fix at `main.tf:12`.' "$O/comment.md"; }
ordinary_case "owner decisions: the same finding with no decisions blocks with REQUEST_CHANGES and its checklist item" t_od_nofile
t_od_accept() { render "$FB" "" "" "$(od accept "$D1")"; [ "$ST" = 0 ] && [ "$(accept "$O/result.json")" = "findings accepted: full" ] &&
  jq '.verdict = "approve with nits"' "$O/result.json" > "$O/forged.json" &&
  [ "$(accept "$O/forged.json")" = "findings rejected: the verdict does not follow from the findings" ]; }
ordinary_case "owner decisions: host-pass.sh accept takes the block and refuses an approval over the decided finding" t_od_accept
# A near miss of each kind renders as the run with no decisions does.
od_miss() { # name, findings file, decisions JSON -> 0 when nothing matched and the event is REQUEST_CHANGES
  render "$2" "" "" "$(od "$1" "$3")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && ! has_decided && grep -qxF '**Changes requested before merge.**' "$O/comment.md" &&
  printf '%s\n' "$MSG" | grep -qxF 'owner decisions: 0 matched a finding'; }
t_od_file() { od_miss file "$FB" "[$(dj scope.boundary other.tf "$ADDR")]"; }
ordinary_case "owner decisions: a decision for another file matches nothing" t_od_file
t_od_addr() { od_miss addr "$FB" "[$(dj scope.boundary main.tf "$ADDR2")]"; }
ordinary_case "owner decisions: a decision for another block of the same rule and file matches nothing" t_od_addr
t_od_rule() { od_miss rule "$FB" "[$(dj scope.composition main.tf "$ADDR")]"; }
ordinary_case "owner decisions: a decision for another rule matches nothing" t_od_rule
F2SAME="$({ df scope.boundary HIGH main.tf "$ADDR"; df scope.boundary HIGH main.tf "$ADDR" 30; } | list od-2same)"
t_od_twofindings() { od_miss twof "$F2SAME" "$D1"; }
ordinary_case "owner decisions: two findings of one rule, file and block against one decision match nothing" t_od_twofindings
t_od_twodecisions() { od_miss twod "$FB" "[$(dj scope.boundary main.tf "$ADDR"), $(dj scope.boundary main.tf "$ADDR" "second")]"; }
ordinary_case "owner decisions: two decisions for one rule, file and block match nothing" t_od_twodecisions
F2DIFF="$({ df scope.boundary HIGH main.tf "$ADDR"; df scope.boundary HIGH main.tf "$ADDR2" 30; } | list od-2diff)"
t_od_fallback_two() { od_miss fb2 "$F2DIFF" "[$(dj scope.boundary main.tf "")]"; }
ordinary_case "owner decisions: a decision with no block against two findings of its rule and file matches nothing" t_od_fallback_two
t_od_fallback_twodec() { od_miss fb2d "$FB" "[$(dj scope.boundary main.tf ""), $(dj scope.boundary main.tf "" "second")]"; }
ordinary_case "owner decisions: two decisions with no block for one rule and file match nothing" t_od_fallback_twodec
# Two sides that name no block are no exact match: a second decision or finding of the rule and file leaves nothing matched.
FNOADDR="$(df scope.boundary HIGH main.tf "" | list od-noaddr1)"
t_od_empty_twodec() { od_miss e2d "$FNOADDR" "[$(dj scope.boundary main.tf ""), $(dj scope.boundary main.tf "$ADDR")]"; }
ordinary_case "owner decisions: a finding with no block against a decision with none and one naming a block matches nothing" t_od_empty_twodec
F2MIX="$({ df scope.boundary HIGH main.tf ""; df scope.boundary HIGH main.tf "$ADDR" 30; } | list od-2mix)"
t_od_empty_twofind() { od_miss e2f "$F2MIX" "[$(dj scope.boundary main.tf "")]"; }
ordinary_case "owner decisions: a decision with no block against a finding with none and one naming a block matches nothing" t_od_empty_twofind
# The matcher, row by row: a block named or not on each side, one or several findings and decisions, one rule in two files.
t_od_matcher() {
  jq -L "$(dirname "$RCU")" -e -n 'include "render-comment";
    "resource \"a\" \"x\"" as $A | "resource \"b\" \"y\"" as $B | "scope.boundary" as $r | "scope.composition" as $c
    | def fs: to_entries | map(.value as [$rule, $file, $addr, $sev] | {id: "F-\(.key + 1)", rule_id: $rule, severity: ($sev // "HIGH"), file: $file,
        summary: (if $addr == "" then "No block." else "It adds `\($addr)`." end), suggested_fix: "Fix."});
      def ds: map({rule_id: .[0], file: .[1], address: .[2], choice: null});
      def row($n; $f; $d; $want): ([decided($f | fs; $d | ds)[] | .id] | sort) as $got
        | if $got == $want then empty else "\($n): got \($got), want \($want)" end;
    [ row("named, same block"; [[$r, "m.tf", $A]]; [[$r, "m.tf", $A]]; ["F-1"]),
      row("named finding, decision with none"; [[$r, "m.tf", $A]]; [[$r, "m.tf", ""]]; ["F-1"]),
      row("finding with none, named decision"; [[$r, "m.tf", ""]]; [[$r, "m.tf", $A]]; ["F-1"]),
      row("none on both sides"; [[$r, "m.tf", ""]]; [[$r, "m.tf", ""]]; ["F-1"]),
      row("two blocks that differ"; [[$r, "m.tf", $A]]; [[$r, "m.tf", $B]]; []),
      row("finding with none, decisions none and named"; [[$r, "m.tf", ""]]; [[$r, "m.tf", ""], [$r, "m.tf", $A]]; []),
      row("finding with none, two named decisions"; [[$r, "m.tf", ""]]; [[$r, "m.tf", $A], [$r, "m.tf", $B]]; []),
      row("finding with none, two decisions with none"; [[$r, "m.tf", ""]]; [[$r, "m.tf", ""], [$r, "m.tf", ""]]; []),
      row("named finding, its decision beside one with none"; [[$r, "m.tf", $A]]; [[$r, "m.tf", $A], [$r, "m.tf", ""]]; ["F-1"]),
      row("named finding, its decision beside another block"; [[$r, "m.tf", $A]]; [[$r, "m.tf", $A], [$r, "m.tf", $B]]; ["F-1"]),
      row("named finding, two decisions for its block"; [[$r, "m.tf", $A]]; [[$r, "m.tf", $A], [$r, "m.tf", $A]]; []),
      row("named finding, two decisions with none"; [[$r, "m.tf", $A]]; [[$r, "m.tf", ""], [$r, "m.tf", ""]]; []),
      row("findings none and named, decision with none"; [[$r, "m.tf", ""], [$r, "m.tf", $A]]; [[$r, "m.tf", ""]]; []),
      row("findings none and named, named decision"; [[$r, "m.tf", ""], [$r, "m.tf", $A]]; [[$r, "m.tf", $A]]; ["F-2"]),
      row("findings none and named, decisions none and named"; [[$r, "m.tf", ""], [$r, "m.tf", $A]]; [[$r, "m.tf", ""], [$r, "m.tf", $A]]; ["F-2"]),
      row("two findings with none, decision with none"; [[$r, "m.tf", ""], [$r, "m.tf", ""]]; [[$r, "m.tf", ""]]; []),
      row("two blocks, one decided"; [[$r, "m.tf", $A], [$r, "m.tf", $B]]; [[$r, "m.tf", $A]]; ["F-1"]),
      row("two blocks, both decided"; [[$r, "m.tf", $A], [$r, "m.tf", $B]]; [[$r, "m.tf", $A], [$r, "m.tf", $B]]; ["F-1", "F-2"]),
      row("two findings of one block"; [[$r, "m.tf", $A], [$r, "m.tf", $A]]; [[$r, "m.tf", $A]]; []),
      row("two blocks, decision with none"; [[$r, "m.tf", $A], [$r, "m.tf", $B]]; [[$r, "m.tf", ""]]; []),
      row("one block in two files, one decided"; [[$r, "m.tf", $A], [$r, "o.tf", $A]]; [[$r, "m.tf", $A]]; ["F-1"]),
      row("none in two files, one decided"; [[$r, "m.tf", ""], [$r, "o.tf", ""]]; [[$r, "m.tf", ""]]; ["F-1"]),
      row("none in two files, both decided"; [[$r, "m.tf", ""], [$r, "o.tf", ""]]; [[$r, "m.tf", ""], [$r, "o.tf", ""]]; ["F-1", "F-2"]),
      row("none, decision for another file"; [[$r, "m.tf", ""]]; [[$r, "o.tf", ""]]; []),
      row("named, decision for another file"; [[$r, "m.tf", $A]]; [[$r, "o.tf", $A]]; []),
      row("none in one file, named in another, named decision for the first"; [[$r, "m.tf", ""], [$r, "o.tf", $A]]; [[$r, "m.tf", $A]]; ["F-1"]),
      row("two rules in one file, one decided"; [[$r, "m.tf", ""], [$c, "m.tf", ""]]; [[$r, "m.tf", ""]]; ["F-1"]),
      row("two rules, one block, the other rule decided"; [[$r, "m.tf", $A]]; [[$c, "m.tf", $A]]; []),
      row("CRITICAL"; [[$r, "m.tf", $A, "CRITICAL"]]; [[$r, "m.tf", $A]]; []),
      row("a rule off the list"; [["scope.provider", "m.tf", $A]]; [["scope.provider", "m.tf", $A]]; []),
      row("no decision"; [[$r, "m.tf", $A]]; []; []) ]
    | if . == [] then true else (.[] | stderr | empty), false end' > /dev/null; }
ordinary_case "owner decisions: the matcher, 31 rows over a block named or not on each side, several findings, several decisions and two files" t_od_matcher
# The fallback: one finding and one decision of a rule and file, one of them naming no block.
t_od_fallback() { render "$FB" "" "" "$(od fb "[$(dj scope.boundary main.tf "")]")"; [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && has_decided || return 1
  render "$(df scope.boundary HIGH main.tf "" | list od-noaddr)" "" "" "$(od fbr "$D1")"; [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && has_decided; }
ordinary_case "owner decisions: one finding and one decision of a rule and file match when either names no block" t_od_fallback
t_od_exact_beside() { render "$F2DIFF" "" "" "$(od exb "$D1")"; [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && has_decided &&
  printf '%s\n' "$MSG" | grep -qxF 'owner decisions: 1 matched a finding' &&
  grep -qxF -- '- [ ] `scope.boundary`: apply the Fix at `main.tf:30`.' "$O/comment.md" && ! grep -qF 'apply the Fix at `main.tf:12`' "$O/comment.md"; }
ordinary_case "owner decisions: of two blocks of one rule and file only the decided one is decided, the other still blocks" t_od_exact_beside
t_od_medium() { render "$(df scope.composition MEDIUM main.tf "$ADDR" | list od-med)" "" "" "$(od med "[$(dj scope.composition main.tf "$ADDR")]")"
  [ "$ST" = 0 ] && [ "$(rule)" = 6 ] && [ "$(verdict)" = "block COMMENT" ] &&
  grep -qxF "A MEDIUM finding is open. Any MEDIUM finding blocks merge (ladder rule 6). $DECIDED_WHY" "$O/comment.md" &&
  grep -qxF '  - Decided by the owner: kept as is. The rule still applies and no record clears it; merging the change accepts the exception.' "$O/comment.md"; }
ordinary_case "owner decisions: a decided maintainer decision at MEDIUM blocks at rule 6 with COMMENT and its own fixed line" t_od_medium
# The rules and severities that never match: CRITICAL of any rule, and every rule outside the list.
t_od_critical() { render "$(df scope.boundary CRITICAL main.tf "$ADDR" | list od-crit)" "" "" "$(od crit "$D1")"
  [ "$ST" = 0 ] && [ "$(rule)" = 1 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && ! has_decided; }
ordinary_case "owner decisions: a CRITICAL finding is never matched" t_od_critical
t_od_excluded() { local r
  for r in compat.type-narrowed review.untrusted-instruction scope.provider scope.module-call scope.tooling \
      structure.arn-partition-hardcoded structure.non-hcl-unsafe-subprocess structure.create-flag-ignored coverage.deprecated-argument profile.release-config-changed; do
    render "$(df "$r" HIGH main.tf "$ADDR" | list "od-ex")" "" "" "$(od ex "[$(dj "$r" main.tf "$ADDR")]")"
    [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && ! has_decided || { echo "matched: $r"; return 1; }
  done; }
ordinary_case "owner decisions: a compat, review, security or any other rule outside the list is never matched" t_od_excluded
# The same case, failing only when a render succeeded and showed a rule off the list as decided: a copy that stops on an error does not count.
t_od_excluded_decided() { local r
  for r in compat.type-narrowed review.untrusted-instruction scope.provider structure.arn-partition-hardcoded; do
    render "$(df "$r" HIGH main.tf "$ADDR" | list "od-exd")" "" "" "$(od exd "[$(dj "$r" main.tf "$ADDR")]")"
    [ "$ST" = 0 ] && has_decided && return 1
  done; return 0; }
ordinary_case "owner decisions: no render shows a rule outside the list as decided" t_od_excluded_decided
# The hidden Fix of a decided finding brings no generated documentation item, alone or beside another blocker.
STALEFIX='Remove the block from this change. Generated content made stale: the inputs table of README.md.'
GENITEM='Documentation tables are generated. After the edits above, run `pre-commit run -a` and commit the result. Do not edit them by hand.'
FSTALE="$(f scope.boundary HIGH main.tf 12 "The change adds \`$ADDR\`, outside the boundary." "$STALEFIX" | list od-stale)"
FSTALE2="$({ f scope.boundary HIGH main.tf 12 "The change adds \`$ADDR\`, outside the boundary." "$STALEFIX"; f structure.wrong-file MEDIUM variables.tf 4 "S." "F."; } | list od-stale2)"
t_od_stale() { render "$FSTALE"; [ "$ST" = 0 ] && grep -qxF -- "- [ ] $GENITEM" "$O/comment.md" || return 1
  render "$FSTALE" "" "" "$(od stale "$D1")"; [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && has_decided &&
  ! grep -qF 'Documentation tables are generated' "$O/comment.md" && ! grep -q '^### What to do$' "$O/comment.md" || return 1
  render "$FSTALE2" "" "" "$(od stale2 "$D1")"; [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && has_decided &&
  ! grep -qF 'Documentation tables are generated' "$O/comment.md" && [ "$(todo | grep -c '^- ')" = 1 ] || return 1
  # The Fix of a finding that is not decided still brings the item.
  render "$({ df scope.boundary HIGH main.tf "$ADDR"; f structure.wrong-file MEDIUM variables.tf 4 "S." "Move it. Generated content made stale: the inputs table."; } | list od-stale3)" "" "" "$(od stale3 "$D1")"
  [ "$ST" = 0 ] && todo | grep -qxF -- "- [ ] $GENITEM"; }
ordinary_case "owner decisions: the Fix of a decided finding brings no generated documentation item, that of another finding still does" t_od_stale
t_od_claim() { render "$(df claim.refuted HIGH main.tf "$ADDR" | list od-claim)" "" "" \
    "$(od claim "[$(dj claim.refuted main.tf "$ADDR")]" ".behaviour.triggers = [$(bt T-001 wrapper-change refuted)]")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && ! has_decided; }
ordinary_case "owner decisions: a claim finding is never matched" t_od_claim
t_od_refuted() { render "$FB" "" "" "$(od refuted "$D1" ".behaviour.triggers = [$(bt T-001 wrapper-change refuted)]")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && has_decided && grep -qxF '**Changes requested before merge.**' "$O/comment.md"; }
ordinary_case "owner decisions: a refuted state beside a decided finding keeps REQUEST_CHANGES" t_od_refuted
# The closed list against the registry: each rule a scope.* row whose severities hold no CRITICAL.
t_od_list() {
  awk -F'|' '/^\| `/ { gsub(/[ `]/, "", $2); gsub(/ /, "", $13); print $2 "\t" $13 }' "$RF" |
    jq -R -s -e -L "$(dirname "$RCU")" 'include "render-comment";
      (split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: (.[1] | split(","))}) | from_entries) as $sev
      | (decidable | keys) as $k | ($k | length) >= 1 and ($k | length) <= 4
      and all($k[]; startswith("scope.") and ($sev[.] != null) and ($sev[.] | index("CRITICAL") | not) and ($sev[.] | length) > 0)
      and all(decidable[]; . as $t | texts | has($t))' > /dev/null; }
ordinary_case "owner decisions: every rule on the closed list is a scope rule of the registry that is never CRITICAL" t_od_list
# A decided finding beside one that is not: the block asks for the other alone.
FBESIDE="$({ df scope.boundary HIGH main.tf "$ADDR"; f structure.wrong-file MEDIUM variables.tf 4 "S." "F."; } | list od-beside)"
t_od_beside() { render "$FBESIDE" "" "" "$(od beside "$D1")"
  [ "$ST" = 0 ] && [ "$(rule)" = 2 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && has_decided &&
  grep -qxF '**Changes requested before merge.**' "$O/comment.md" && ! grep -qF "$DECIDED_WHY" "$O/comment.md" &&
  [ "$(todo | grep -c '^- ')" = 1 ] && todo | grep -qxF -- '- [ ] `structure.wrong-file`: apply the Fix at `variables.tf:4`.' &&
  [ "$(awk '/^### Findings$/ { on = 1; next } on && /^### / { exit } on' "$O/comment.md" | grep -c 'scope.boundary')" = 0 ] &&
  jq -e 'map(.rule_id) == ["scope.boundary", "structure.wrong-file"]' "$O/findings.json" > /dev/null; }
ordinary_case "owner decisions: beside an undecided blocker the event stays REQUEST_CHANGES and only the other finding is asked for" t_od_beside
FLOW="$({ df scope.boundary HIGH main.tf "$ADDR"; f structure.grouping LOW variables.tf 8 "S." "F."; } | list od-low)"
t_od_low() { render "$FLOW" "" "" "$(od low "$D1")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && grep -qxF "$DECIDED_V" "$O/comment.md" &&
  todo | cmp -s - <(printf '%s\n' '### What to do' '' 'No change is requested. The items below are optional.' '' '- Optional: `structure.grouping` at `variables.tf:8`.'); }
ordinary_case "owner decisions: beside a LOW finding the event is COMMENT and What to do holds the optional item alone" t_od_low
# Any other blocker, unknown, open thread or job-less workflow leaves the event as it was; the verdict is never lifted.
od_keeps() { # name, host, checks, run update -> 0 when the verdict and event are the block of the run with no decisions
  render "$FB" "$2" "$3" "$(od "$1" "$D1" "${4:-.}")"; [ "$ST" = 0 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && has_decided; }
t_od_checks() { od_keeps checks "" "$(checks odfail fail)"; }
ordinary_case "owner decisions: a failing check beside a decided finding keeps REQUEST_CHANGES" t_od_checks
t_od_unknown() { od_keeps unknown "$(host od-unk '.signals.threads = "unknown"')" "" && grep -qF 'Thread resolution: unknown.' "$O/comment.md" &&
  ! grep -q '^### What to do$' "$O/comment.md"; }
ordinary_case "owner decisions: an unknown beside a decided finding keeps REQUEST_CHANGES and stays listed, with no empty What to do section" t_od_unknown
t_od_thread() { od_keeps thread "$(host od-thr '.unresolved_threads = [{path: "main.tf", line: 3}]')" ""; }
ordinary_case "owner decisions: an unresolved thread beside a decided finding keeps REQUEST_CHANGES" t_od_thread
t_od_jobless() { od_keeps jobless "" "$(checks odjl unknown "$JL"' | .check_runs = []')"; }
ordinary_case "owner decisions: a workflow that started no job beside a decided finding keeps REQUEST_CHANGES" t_od_jobless
t_od_triage() { od_keeps triage "" "" '.triage = true | del(.behaviour)'; }
ordinary_case "owner decisions: a triage run with a decided finding keeps REQUEST_CHANGES" t_od_triage
t_od_gap() { render "$(df scope.composition MEDIUM main.tf "$ADDR" | list od-gap)" "$(host od-gap '.signals.mergeability = "unknown"')" "" \
    "$(od gap "[$(dj scope.composition main.tf "$ADDR")]")"
  [ "$ST" = 0 ] && [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ] && grep -qF 'Mergeability: unknown.' "$O/comment.md"; }
ordinary_case "owner decisions: a decided MEDIUM beside an unknown still blocks with REQUEST_CHANGES, the unknown kept" t_od_gap
t_od_witnessed() { # the residual ladder at rule 4 by a witnessed example is still an unknown: no COMMENT by a decision
  jq -L "$(dirname "$RCU")" -e -n 'include "render-comment";
    {findings: [{id: "F-001", rule_id: "scope.boundary", severity: "HIGH"}], decided_ids: ["F-001"],
     signals: {checks: "pass", threads: "pass", review_decision: "none", mergeability: "pass"},
     unresolved: 0, triage: false, gaps: 0, refuted: 0, unplanned_open: 1, binary_yes: true, covered: 0,
     undemonstrated: 0, identical: 0, added: 0, nonhcl_cap: false}
    | (decided_only | not) and ladder.verdict == "block" and ((.unplanned_open = 0 | .binary_yes = false) | decided_only)' > /dev/null; }
ordinary_case "owner decisions: a witnessed example not planned beside a decided finding is no decided-only block" t_od_witnessed
# The verdict and the ladder rule are the same with and without the decisions, whatever the ledger.
t_od_same() { local x v0 r0
  for x in "$FB" "$FBESIDE" "$FLOW" "$F2DIFF" "$F2SAME"; do
    render "$x"; v0="$(jq -r .verdict "$O/result.json")"; r0="$(rule)"
    render "$x" "" "" "$(od same "$D1")"; [ "$(jq -r .verdict "$O/result.json")" = "$v0" ] && [ "$(rule)" = "$r0" ] && [ "$v0" = block ] || return 1
    render "$x" "$(host od-same '.signals.threads = "unknown"')"; v0="$(jq -r .verdict "$O/result.json")"; r0="$(rule)"
    render "$x" "$(host od-same '.signals.threads = "unknown"')" "" "$(od same "$D1")"
    [ "$(jq -r .verdict "$O/result.json")" = "$v0" ] && [ "$(rule)" = "$r0" ] || return 1
  done; }
ordinary_case "owner decisions: the verdict and the ladder rule equal those of the run with no decisions" t_od_same
t_od_own() { render "$FB" "$HOWN" "" "$(od own "$D1" ".earlier = {review_id: 41, commit_id: \"$BASE\", record: \"ok\", items: [$(eitem F-001 not-resolved)]}")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md" &&
  grep -qxF "Earlier review from this account: changes requested on ${BASE:0:7}; it stays in effect until this account replaces it or it is dismissed." "$O/comment.md"; }
ordinary_case "owner decisions: over our earlier block the COMMENT replaces nothing and says the block stands" t_od_own
t_od_confirmed() { render "$FB" "" "" "$(od conf "$D1")" "" --event REQUEST_CHANGES
  [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && grep -qxF '**Changes requested before merge.**' "$O/comment.md" &&
  ! grep -qF "$DECIDED_WHY" "$O/comment.md" && has_decided && ! grep -q '^### What to do$' "$O/comment.md"; }
ordinary_case "owner decisions: a confirmed REQUEST_CHANGES drops the no-change wording, result.json keeps COMMENT" t_od_confirmed
t_od_prefix() { render "$FB" "$(host od-pre '.prefix = "modules/x"')" "" "$(od pre "$D1")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] && grep -qF -- '- `scope.boundary` - `modules/x/main.tf:12` - HIGH - ' "$O/comment.md"; }
ordinary_case "owner decisions: a decision's file is relative to the module root, the location carries the prefix" t_od_prefix
t_od_compact() { local r; r="$(runf od-cmp '.examples = {count: 1, skipped: 0, validated: 1}')"
  render "$(df scope.boundary LOW main.tf "$ADDR" | list od-cmp)" "" "" "$r"; [ "$ST" = 0 ] && [ "$(tier)" = COMPACT ] || return 1
  render "$TMP/od-cmp.json" "" "" "$(od cmp2 "$D1" '.examples = {count: 1, skipped: 0, validated: 1}')"
  [ "$ST" = 0 ] && [ "$(tier)" = STANDARD ] && [ "$(verdict)" = "approve with nits COMMENT" ] && has_decided && ! grep -qF 'Fix: Remove the block' "$O/comment.md"; }
ordinary_case "owner decisions: a decided finding forces STANDARD where COMPACT would fit, and its Fix is not shown" t_od_compact
# The owner's wording: absent by default, in a code span under the opt-in, through the leak scan.
WORDS='keep the alarm, ask @org/team first'
t_od_words_off() { render "$FB" "" "" "$(od woff "$D1")"; [ "$ST" = 0 ] && grep -qF 'Decided by the owner: kept as is. ' "$O/comment.md"; }
ordinary_case "owner decisions: with no wording handed over the fixed line says kept as is" t_od_words_off
t_od_words() { render "$FB" "" "" "$(od won "[$(dj scope.boundary main.tf "$ADDR" "$WORDS")]")"
  [ "$ST" = 0 ] && [ "$(verdict)" = "block COMMENT" ] &&
  grep -qxF "  - Decided by the owner: \`$WORDS\`. The rule still applies; record the exception in \`docs/SCOPE.md\` on the base branch, or change the code." "$O/comment.md"; }
ordinary_case "owner decisions: the wording handed over renders in one code span, an at-mention inside it left unwrapped" t_od_words
t_od_leak() { local w
  for w in "see $TMP/rundir/notes" "token ghp_abcdefghijklmnop" "in /Users/someone/notes.txt"; do
    render "$FB" "" "" "$(od leak "[$(dj scope.boundary main.tf "$ADDR" "$w")]")"
    [ "$ST" = 1 ] && empty_out && printf '%s' "$MSG" | grep -qF "in the owner's decision on finding F-001; nothing written" || return 1
  done; }
ordinary_case "owner decisions: wording that holds a path or a token shape is a leak scan match, nothing written" t_od_leak
od_refused() { render "$FB" "" "" "$(od "$1" "$2")"; [ "$ST" = 2 ] && empty_out; } # name, decisions JSON
t_od_bad_choice() { od_refused tick "[$(dj scope.boundary main.tf "$ADDR" 'a `b` c')]" &&
  od_refused long "[$(dj scope.boundary main.tf "$ADDR" "$(printf 'x%.0s' $(seq 1 201))")]" &&
  od_refused nl "[$(dj scope.boundary main.tf "$ADDR" | jq -c '.choice = "a\nb"')]" &&
  od_refused utf "[$(dj scope.boundary main.tf "$ADDR" | jq -c '.choice = "caf\u00e9"')]"; }
ordinary_case "owner decisions: wording with a backtick, a line break, a non-ASCII character or over 200 characters is refused" t_od_bad_choice
t_od_bad_shape() { od_refused empty '[]' && od_refused extra "[$(dj scope.boundary main.tf "$ADDR" | jq -c '. + {severity: "HIGH"}')]" &&
  od_refused climb "[$(dj scope.boundary ../main.tf "$ADDR")]" && od_refused badrule "[$(dj other.rule main.tf "$ADDR")]" &&
  od_refused tickaddr "[$(dj scope.boundary main.tf 'a`b')]" && od_refused notlist '{}'; }
ordinary_case "owner decisions: an empty list, an unknown key, a climbing file, a rule outside the grammar or a backtick in the block is refused" t_od_bad_shape
t_od_cap() { od_refused cap "$(jq -nc '[range(21) | {rule_id: "scope.boundary", file: "f\(.).tf", address: "", choice: null}]')"; }
ordinary_case "owner decisions: more than 20 decisions are refused" t_od_cap
mutate "a decision matched whatever its block" 's/\| \[\$d2\[\] \| select\(\.address == \$f\.addr\)\] as \$d3/| \$d2 as \$d3/' t_od_addr
mutate "the fallback taken beside two blocks that differ" 's/ and \(\$d2\[0\]\.address == "" or \$f\.addr == ""\) then \$d2\[0\]/ then \$d2[0]/' t_od_addr
mutate "two findings of one block both decided" 's/and \(\$d3 \| length\) == 1 and \(\$f3 \| length\) == 1 then/and (\$d3 | length) == 1 then/' t_od_twofindings
mutate "the first of two decisions taken" 's/and \(\$d3 \| length\) == 1 and/and (\$d3 | length) >= 1 and/' t_od_twodecisions
mutate "the fallback taken beside a second finding" 's/elif \(\$d2 \| length\) == 1 and \(\$f2 \| length\) == 1 and/elif (\$d2 | length) == 1 and/' t_od_fallback_two
mutate "the fallback taking the first of two decisions" 's/elif \(\$d2 \| length\) == 1 and/elif (\$d2 | length) >= 1 and/' t_od_fallback_twodec
mutate "a decision matched whatever its file" 's/\[\$ds\[\] \| select\(\.rule_id == \$f\.rule_id and \.file == \$f\.file\)\] as \$d2/[\$ds[] | select(.rule_id == \$f.rule_id)] as \$d2/' t_od_file
mutate "a decision matched whatever its rule" 's/\[\$ds\[\] \| select\(\.rule_id == \$f\.rule_id and \.file == \$f\.file\)\] as \$d2/[\$ds[] | select(.file == \$f.file)] as \$d2/' t_od_rule
mutate "a CRITICAL finding decided" 's/select\(\.severity != "CRITICAL" and \(decidable \| has\(\$f\.rule_id\)\)\)/select(decidable | has(\$f.rule_id))/' t_od_critical
# With a line for a rule off the list too, so the copy renders the rule as decided and does not stop on a missing string.
mutate "any rule decided" 's/select\(\.severity != "CRITICAL" and \(decidable \| has\(\$f\.rule_id\)\)\)/select(.severity != "CRITICAL")/; s/tx\(decidable\[\$f\.rule_id\]; \{choice:/tx(decidable[\$f.rule_id] \/\/ "decided-record"; {choice:/' t_od_excluded_decided
mutate "a rule added to the closed list" 's/def decidable: \{"scope\.boundary": "decided-record",/def decidable: {"scope.boundary": "decided-record", "scope.provider": "decided-record",/' t_od_excluded
mutate "a rule that can be CRITICAL added to the closed list" 's/def decidable: \{"scope\.boundary": "decided-record",/def decidable: {"scope.boundary": "decided-record", "structure.insecure-default": "decided-record",/' t_od_list
mutate "a decided-only block proposing REQUEST_CHANGES" 's/\| \(if \$donly then "COMMENT" else \$proposed end\) as \$proposed/| \$proposed as \$proposed/' t_od_match
mutate "a decided finding beside another blocker read as decided alone" 's/\| ladder\.rule\) \| IN\(7, 8\)\);/| ladder.rule) | true);/' t_od_beside
mutate "an unknown beside a decided finding read as decided alone" 's/\| ladder\.rule\) \| IN\(7, 8\)\);/| ladder.rule) | IN(4, 7, 8));/' t_od_unknown
mutate "a witnessed example beside a decided finding read as decided alone" 's/\| ladder\.rule\) \| IN\(7, 8\)\);/| ladder.verdict) | IN("approve", "approve with nits"));/' t_od_witnessed
mutate "a job-less workflow beside a decided finding read as decided alone" 's/ and ladder\.verdict == "block" and \.signals\.checks != "jobless"/ and ladder.verdict == "block"/' t_od_jobless
mutate "the ladder reading no decided finding" 's/def ledger\(\$in\): \{findings: \$known,/def ledger(\$in): {findings: (\$known | map(select(.id | IN(\$dids[]) | not))),/' t_od_match
mutate "a decided finding left in What to do" 's/map\(select\(\.rule_id != "review\.tool-disputed" and \(\.id \| IN\(\$l\.decided_ids\[\]\) \| not\)\)\)\) as \$f/map(select(.rule_id != "review.tool-disputed"))) as \$f/' t_od_beside
mutate "the hidden Fix of a decided finding read for the generated documentation item" 's/any\(\$l\.findings\[\] \| select\(\.id \| IN\(\$l\.decided_ids\[\]\) \| not\); \.suggested_fix \| stale_live\)/any(\$l.findings[]; .suggested_fix | stale_live)/' t_od_stale
mutate "a decided finding left in the Findings list" 's/\| \(\$in\.findings \| map\(select\(\.id \| IN\(\$dids\[\]\) \| not\)\)\) as \$listed/| \$in.findings as \$listed/' t_od_beside
mutate "the no-change wording under a confirmed REQUEST_CHANGES" 's/\| \(\$donly and \$event == "COMMENT"\) as \$dc/| \$donly as \$dc/' t_od_confirmed
mutate "the decided sentence of the rationale under a confirmed REQUEST_CHANGES" 's/\(if \(\$in \| decided_only\) and \$in\.event == "COMMENT" then/(if (\$in | decided_only) then/' t_od_confirmed
mutate "an empty What to do section under a decided-only block" 's/ or \(\$dids != \[\] and \$items == \[\]\) then \[\] else/ then [] else/' t_od_match
mutate "an empty What to do section beside a decided finding and an unknown" 's/ or \(\$dids != \[\] and \$items == \[\]\) then \[\] else/ or (\$dc and \$items == []) then [] else/' t_od_unknown
mutate "two sides with no block taken as an exact match" 's/\(if \$f\.addr != "" and \(\$d3 \| length\) == 1/(if (\$d3 | length) == 1/' t_od_matcher
mutate "a finding with no block decided beside a second decision" 's/\(if \$f\.addr != "" and \(\$d3 \| length\) == 1/(if (\$d3 | length) == 1/' t_od_empty_twodec
mutate "a finding with no block decided beside a second finding" 's/\(if \$f\.addr != "" and \(\$d3 \| length\) == 1/(if (\$d3 | length) == 1/' t_od_empty_twofind
mutate "COMPACT over a decided finding" 's/ and \$l\.decided_ids == \[\]//' t_od_compact
mutate "the wording outside a code span" 's/else "`" \+ \$d\.choice \+ "`" end\)/else \$d.choice end)/' t_od_words
mutate "the wording not named by the leak scan" 's/\n             \+ \[\$dec\[\] \| select\(\.choice != null\) \| \{src: [^\n]*//' t_od_leak
mutate "wording outside its grammar taken" 's/and \(\.choice == null or \(\.choice \| type == "string" and length <= 200/and (true or (.choice | type == "string" and length <= 200/' t_od_bad_choice
mutate "an owner decision with an unknown key taken" 's/    and keys == \["address", "choice", "file", "rule_id"\]\n//' t_od_bad_shape
mutate "the cap of 20 owner decisions dropped" 's/type == "array" and length > 0 and length <= 20 and all\(\.\[\]; type == "object"\n    and keys == \["address"/type == "array" and length > 0 and all(.[]; type == "object"\n    and keys == ["address"/' t_od_cap
# --- Terraform floors in examples (verdict.md, Terraform floors in examples): a trigger
# behaviour-pass.sh marked example_floor is judged by that example's own plan: approve with nits at
# best, listed as information. Anything else keeps it an unknown at rule 4.
XF='{id: "T-001", file: "examples/complete/versions.tf", line: 2, category: "provider-version-floor-change", state: "unverifiable", constraint: "terraform", example_floor: "examples/complete"}'
RXF() { runf "xf-$1" '.plan_ran = true | .coverage.planned = ["examples/complete", "examples/other"] | .behaviour.triggers = ['"$XF"'] | '"${2:-.}"; }
XFRAT='No finding is open, and an example raises or adds its Terraform version floor. The example planned on one Terraform release, which need not be the floor itself, so approve with nits is the best verdict (ladder rule 7).'
XFROW='- Planned: `examples/complete/versions.tf:2`: `examples/complete` planned at the head with its new Terraform version floor, on one release that need not be the floor itself.'
XFGAP='- Behaviour change at `examples/complete/versions.tf:2` (provider-version-floor-change): not verified.'
cat > "$TMP/want-xf.md" <<WANT
The change looks right.

**Good to merge, with nits.**

$XFRAT

Behaviour evidence: 1 change classified: 0 verified, 0 covered by a plan, 0 inert, 1 judged by its example's plan, 0 refuted, 0 not verified; 0 claims: 0 verified, 0 refuted, 0 not verified.

### Terraform floors in examples

$XFROW
WANT
t_xf() {
  render "$NONE" "" "" "$(RXF f)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(tier)" = STANDARD ] \
    && cmp -s "$O/comment.md" "$TMP/want-xf.md" && [ "$(accept "$O/result.json")" = "findings accepted: full" ]
}
t_xf_keep() { # run update [findings] [host] -> rule 4, the trigger in section 5, nothing judged
  render "${2:-$NONE}" "${3:-}" "" "$(RXF "k$oc" "$1")"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && [ "$(verdict)" = "not approved COMMENT" ] && grep -qxF -- "$XFGAP" "$O/comment.md" && ! grep -qF -- '- Planned:' "$O/comment.md"
}
t_xf_mark() { t_xf_keep '.behaviour.triggers |= map(del(.example_floor))'; }
t_xf_noplan() { t_xf_keep '.plan_ran = false'; }
t_xf_own() { t_xf_keep '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/complete", reason: "budget"}]}'; }
t_xf_failed() { t_xf_keep '.coverage.planned = ["examples/other"]' && t_xf_keep '.coverage |= del(.planned)'; } # covered, since it fails at the base alike, or never selected
t_xf_two() { # two floors are counted as judged, beside one change that is not verified
  render "$NONE" "" "" "$(RXF two '.behaviour.triggers += [(.behaviour.triggers[0] | .id = "T-002" | .file = "examples/other/versions.tf" | .example_floor = "examples/other"),
    {id: "T-003", file: "main.tf", line: 1, category: "default-change", state: "unverifiable"}]')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qF "3 changes classified: 0 verified, 0 covered by a plan, 0 inert, 2 judged by their examples' plans, 0 refuted, 1 not verified;" "$O/comment.md"
}
t_xf_scope() { t_xf_keep ".depth = $(dep focused '.examples_selected = ["examples/other"] | .examples_out_of_scope = ["examples/complete"]')"; }
t_xf_compat() { t_xf_keep . "$(f compat.version-constraint-raised LOW examples/complete/main.tf 3 "The example narrows a version constraint." "needs decision: (a) keep (b) revert." | list xfc)"; }
t_xf_prefix() {
  render "$NONE" "$(host xfp '.prefix = "modules/a"')" "" "$(RXF pfx)"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qF -- 'examples/complete/versions.tf:2` (provider-version-floor-change): not verified.' "$O/comment.md" && ! grep -qF -- '- Planned:' "$O/comment.md"
}
t_xf_other() { # another example not planned is an unknown of its own, and this trigger stays judged
  render "$NONE" "" "" "$(RXF oth '.coverage = {class: "partial", inert: false, planned: ["examples/complete"], unplanned: [{dir: "examples/other", reason: "budget"}]}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 4 ] && grep -qxF -- "$XFROW" "$O/comment.md" && ! grep -qxF -- "$XFGAP" "$O/comment.md"
}
t_xf_low() { # beside a LOW finding the LOW rationale stands and the trigger is still listed
  render "$(f examples.disabled-call-missing LOW examples/complete/main.tf null "No example turns the module off." "Add a disabled call." | list xfl)" "" "" "$(RXF l)"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && ! grep -qxF "$XFRAT" "$O/comment.md" && grep -qxF -- "$XFROW" "$O/comment.md"
}
t_xf_med() { render "$(one structure.grouping MEDIUM a.tf 1 "S." "F.")" "" "" "$(RXF m)"; [ "$(rule)" = 6 ] && [ "$(verdict)" = "block REQUEST_CHANGES" ]; }
t_xf_floors() { # provider floors read in the same directory do not lift the cap, and count no provider floor
  render "$NONE" "" "" "$(RXF fl '.floors = {head_sha: "'"$HEAD"'", base_sha: "'"$BASE"'", dirs: [{dir: "examples/complete", provider: "hashicorp/aws", old_floor: "6.42.0", floor: "6.44.0", read: true}]}')"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && cmp -s "$O/comment.md" "$TMP/want-xf.md"
}
t_xf_own_block() { # over our own cleared request for changes: COMMENT, the block stands
  render "$NONE" "$HOWN" "" "$(RXF own "$EOKX")"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(verdict)" = "approve with nits COMMENT" ] && grep -qxF "$STANDS" "$O/comment.md"
}
t_xf_covered() { # beside covered skips, as a provider floor Check A judged
  rc "$(F556C)" "$(R556K xf '.coverage.planned = ["examples/complete"] | .behaviour.triggers += ['"$XF"' | .id = "T-002"]')" "$H556N"
  [ "$ST" = 0 ] && [ "$(rule)" = 7 ] && [ "$(tier)" = STANDARD ] && grep -qF '### Examples not planned' "$O/comment.md" && grep -qxF -- "$XFROW" "$O/comment.md"
}
t_xf_acc() { acc7_caps "$(RXF acc)"; }
ordinary_case "example floor: alone it is approve with nits, COMMENT, STANDARD, byte for byte, accepted by host-pass.sh" t_xf
ordinary_case "example floor: a trigger with no mark stays an unknown" t_xf_mark
ordinary_case "example floor: no plan pass leaves it an unknown" t_xf_noplan
ordinary_case "example floor: its own example not planned leaves it an unknown" t_xf_own
ordinary_case "example floor: an example the coverage does not name as planned leaves it an unknown" t_xf_failed
ordinary_case "example floor: the evidence line counts judged floors apart from changes not verified" t_xf_two
ordinary_case "example floor: its own example out of scope leaves it an unknown" t_xf_scope
ordinary_case "example floor: a compat finding in the example's directory leaves it an unknown" t_xf_compat
ordinary_case "example floor: a module root prefix leaves it an unknown" t_xf_prefix
ordinary_case "example floor: another example not planned is its own unknown and the trigger stays judged" t_xf_other
ordinary_case "example floor: beside a LOW finding the LOW rationale stands and the trigger is listed" t_xf_low
ordinary_case "example floor: a MEDIUM finding still blocks" t_xf_med
ordinary_case "example floor: provider floors read in the same directory do not lift the cap" t_xf_floors
ordinary_case "example floor: over a cleared block of ours it proposes COMMENT and says the block stands" t_xf_own_block
ordinary_case "example floor: beside covered skips the skips stay covered" t_xf_covered
ordinary_case "accept --run: a forged approve over an example floor is refused" t_xf_acc
xf_bad() { render "$NONE" "" "" "$(RXF "b$oc" ".behaviour.triggers[0] |= ($1)")"; [ "$ST" = 2 ] && empty_out; }
t_xf_state() { xf_bad '.state = "covered"'; }
t_xf_false() { xf_bad '.example_floor = false'; }
t_xf_cat() { xf_bad '.category = "literal-argument-change"'; }
t_xf_also() { xf_bad '.also_categories = ["literal-argument-change"]'; }
t_xf_con() { xf_bad '.constraint = "hashicorp/aws"' && xf_bad 'del(.constraint)'; }
t_xf_file() { xf_bad '.file = "modules/a/versions.tf" | .example_floor = "modules/a"'; }
t_xf_path() { xf_bad '.example_floor = "examples/other"' && xf_bad '.example_floor = true'; }
t_xf_both() { render "$NONE" "" "" "$(RXF both '.coverage += {class: "partial", unplanned: [{dir: "examples/complete", reason: "budget"}]}')"; [ "$ST" = 2 ] && empty_out; }
t_xf_list() { render "$NONE" "" "" "$(RXF list '.coverage.planned += ["examples/other"]')"; [ "$ST" = 2 ] && empty_out; }
ordinary_case "refused: an example floor on a trigger that is not unverifiable" t_xf_state
ordinary_case "refused: an example floor that names another example or none" t_xf_path
ordinary_case "refused: an example listed as planned and as not planned" t_xf_both
ordinary_case "refused: an example listed as planned twice" t_xf_list
ordinary_case "refused: an example floor that is false" t_xf_false
ordinary_case "refused: an example floor of another category" t_xf_cat
ordinary_case "refused: an example floor with a merged category" t_xf_also
ordinary_case "refused: an example floor not on required_version" t_xf_con
ordinary_case "refused: an example floor outside examples/" t_xf_file
mutate "an unmarked example floor judged" 's/map\(\(\.example_floor \/\/ null\) as \$d/map((.file | file_dir) as \$d/' t_xf_mark
mutate "an example floor judged with no plan pass" 's/ or \(\$run\.plan_ran \| not\) or \$h\.prefix != ""/ or \$h.prefix != ""/' t_xf_noplan
mutate "an example floor judged with no plan of its example named" 's/ and \(\$planned \| index\(\$d\) != null\)//' t_xf_failed
mutate "an example both planned and not planned accepted" 's/ and all\(\.\[\]; \. as \$d \| all\(\$u\[\]\?; \.dir != \$d\)\)\)\)/))/' t_xf_both
mutate "an example planned twice accepted" 's/\n              and length == \(unique \| length\) and all\(\.\[\]; \. as \$d/\n              and all(.[]; . as \$d/' t_xf_list
mutate "an example floor that names another example accepted" 's/\.example_floor == \(\.file \| split\("\/"\) \| \.\[:-1\] \| join\("\/"\)\) and/true and/' t_xf_path
mutate "an example floor judged with its own example out of scope" 's/ and \(\$out \| index\(\$d\) == null\)//' t_xf_scope
mutate "an example floor judged beside a compat finding" 's/\n             and \(any\(\$findings\[\]; \(\.rule_id \| startswith\("compat\."\)\) and \(\.file \| file_dir\) == \$d\) \| not\)\n/\n/' t_xf_compat
mutate "an example floor judged under a module root prefix" 's/ or \(\$run\.plan_ran \| not\) or \$h\.prefix != ""/ or (\$run.plan_ran | not)/' t_xf_prefix
mutate "rule 7 not reached by an example floor" 's/ or \.example_floors > 0 or / or /' t_xf
mutate "an example floor on a provider accepted" 's/and \.constraint == "terraform" and \(\.file/and (.file/' t_xf_con
mutate "the example floor rationale dropped" 's/\n    elif \$r == 7 and \(any\(\$f\[\]; \.severity == "LOW"\) \| not\) and \$in\.example_floors > 0 then tx\("rationale-7-example-floor"\)//' t_xf
mutate "the example floor section dropped" 's/     \+ section\("Terraform floors in examples"/     + [] + section("dropped"/' t_xf
mutate "judged example floors counted as not verified" 's/\(n\(\$b\.triggers; "unverifiable"\) - \(\$b \| example_floor_count\)\)/n(\$b.triggers; "unverifiable")/' t_xf_two
mutate "judged example floors not counted" 's/judged: \(\$b \| example_floor_count \| if \. == 0/judged: (\$b | example_floor_count | if true/' t_xf
mutate "What to do with no item rendered beside an example floor" 's/ or \(\$l\.example_floors > 0 and \$items == \[\]\)//' t_xf
mutate "an example floor counted as a gap" 's/def floor_ok: \.floor == true or example_floor_ok;/def floor_ok: .floor == true;/' t_xf
mutate "an example floor on a trigger that passed accepted" 's/(join\("\/"\)\)) and \.state == "unverifiable"\n/$1\n/' t_xf_state
mutate "an example floor outside examples/ accepted" 's/ and \(\.file \| test\("\^examples\/\[A-Za-z0-9\._-\]\+\/\[\^\/\]\+\\\\\.tf\$"\)\)\n              and \(has\("also_categories"\)/\n              and (has("also_categories")/' t_xf_file
mutate "an example floor with a merged category accepted" 's/and \(has\("also_categories"\) or has\("complete"\)/and (has("complete")/' t_xf_also
mutate_hp "an example floor not a rule 7 cause" 's/\n  or has\("example_floor"\)\n/\n/' t_xf_acc

# --- accept --run and the render read a trigger by one function, judge (render-comment.jq): on each
# run file below accept takes the render's own verdict and, where the render does not approve, refuses
# a saved approval, with nits or without, over the same run file.
ag() { # want (yes or no), findings, host, run [, checks] -> 0 when accept agrees with the render
  local v; render "$2" "$3" "${5-}" "$4"; [ "$ST" = 0 ] && [ "$(bx_acc "$O/result.json" "$4")" = "findings accepted: full" ] || return 1
  case "$1:$(jq -r .verdict "$O/result.json")" in
    yes:approve | "yes:approve with nits") return 0 ;;
    "no:not approved" | no:block) ;;
    *) return 1 ;;
  esac
  for v in approve "approve with nits"; do
    jq --arg v "$v" '.verdict = $v' "$O/result.json" > "$O/saved.json"
    [ "$(bx_acc "$O/saved.json" "$4")" = "$REJ" ] || return 1
  done
}
AGF=".floors = $FLR"
t_ag_core() { ag no "$NONE" "" "$(RFL ag1 "$AGF | .behaviour.triggers += [$FTT]")" && ag no "$NONE" "" "$(RFL ag2 "$AGF | .behaviour.triggers = [$FTT]")"; }
t_ag_nocon() { ag no "$NONE" "" "$(RFL ag3 "$AGF | .behaviour.triggers[0] |= del(.constraint, .floor_move)")"; }
t_ag_also() { ag no "$NONE" "" "$(RFL ag4 "$AGF | .behaviour.triggers[0].also_categories = [\"default-change\"]")"; }
t_ag_move() { ag no "$NONE" "" "$(RFL ag5 "$AGF | .behaviour.triggers[0].floor_move = \"other\"")"; }
t_ag_floors() { # another provider, a floor not read, another head, and another merge base than the depth's
  ag no "$NONE" "" "$(RFL ag6 "$AGF | .behaviour.triggers[0].constraint = \"hashicorp/random\"")" && ag no "$NONE" "" "$(RFL ag7 "$AGF | .floors.dirs[0].read = false")" &&
    ag no "$NONE" "" "$(RFL ag8 "$AGF | .floors.head_sha = \"$BASE\"")"
}
t_ag_base() { ag no "$NONE" "" "$(RFL ag9 "$AGF | .floors.base_sha = \"$HEAD\" | .depth = $(dep deep)")"; }
t_ag_yes() { ag yes "$NONE" "" "$(RFL ag10 "$AGF")" && ag yes "$FLF" "" "$(RFL ag11 ".floors = $FLQ")" && ag yes "$NONE" "" "$(RFL ag12 "$AGF | .depth = $(dep deep)")"; }
# Under a module root prefix, which the run file names: the floors and the findings are read from there.
t_ag_prefix() {
  local h; h="$(host agp '.prefix = "modules/x"')"
  ag yes "$NONE" "$h" "$(RFL ag13 "$AGF | .floors.dirs[0].dir = \"modules/x\" | .prefix = \"modules/x\"")" && ag yes "$FLF" "$h" "$(RFL ag14 ".floors = $FLQ | .floors.dirs[0].dir = \"modules/x\" | .prefix = \"modules/x\"")" &&
    ag no "$NONE" "$h" "$(RFL ag15 "$AGF | .floors.dirs[0].dir = \"modules/x\" | .prefix = \"modules/x\" | .behaviour.triggers += [$FTT]")"
}
t_ag_prefix_bad() { render "$NONE" "$(host agq '.prefix = "modules/x"')" "" "$(RFL ag16 '.prefix = "modules/y"')"; [ "$ST" = 2 ] && empty_out; }
t_ag_major() { ag no "$NONE" "" "$(RFL ag26 "$AGF | .floors.dirs[0] |= (.old_floor = \"5.90.0\" | .floor = \"6.0.0\")")" && ag no "$FLF" "" "$(RFL ag27)"; }
# A run file the render refuses: its own marks, a computed state or an unknown key.
t_ag_grammar() {
  local u r n=0; render "$NONE"; jq '.verdict = "approve"' "$O/result.json" > "$TMP/agg.json"
  for u in '.behaviour.triggers[0].floor = true' '.behaviour.triggers[0].demo = true' '.behaviour.triggers[0].state = "reported"' '.coverage.by_triggers = true' '.floors.dirs[0].extra = 1' '.extra = 1'; do
    n=$((n + 1)); r="$(RFL "agg$n" "$AGF | $u")"
    [ "$(bx_acc "$TMP/agg.json" "$r")" = "findings rejected: the run file does not fit its grammar" ] || return 1
  done
}
t_ag_skips() { # a witness list of another head, or of another merge base than the depth's
  local r; render "$NONE" "" "$BXCHK" "$(brx ags "[$BXCI]" "$BXWIT")"; r="$TMP/run-bx-ags.json"
  [ "$(verdict)" = "approve with nits COMMENT" ] && [ "$(bx_acc "$O/result.json" "$r")" = "findings accepted: full" ] || return 1
  jq --arg s "$BASE" '.coverage.skip_head_sha = $s' "$r" > "$TMP/ags-h.json"
  jq --arg s "$HEAD" --argjson d "$(dep deep)" '.coverage.skip_base_sha = $s | .depth = $d' "$r" > "$TMP/ags-b.json"
  [ "$(bx_acc "$O/result.json" "$TMP/ags-h.json")" = "$REJ" ] && [ "$(bx_acc "$O/result.json" "$TMP/ags-b.json")" = "$REJ" ]
}
t_ag_decided() { # a finding the owner decided leaves the page and stays in findings.json, so accept reads the set the render read
  local low; low="$(df scope.boundary LOW main.tf "$ADDR" | list agdl)"
  ag no "$FB" "" "$(RFL agd1 "$AGF | .owner_decisions = $D1")" && has_decided && ag yes "$low" "" "$(RFL agd2 "$AGF | .owner_decisions = $D1")" && has_decided &&
    ag no "$low" "" "$(RFL agd3 "$AGF | .behaviour.triggers += [$FTT] | .owner_decisions = $D1")"
}
t_ag_example() { # a Terraform floor in an example its own plan judges, and each case that leaves it an unknown
  ag yes "$NONE" "" "$(RXF ag1)" && ag no "$NONE" "" "$(RXF ag2 '.behaviour.triggers |= map(del(.example_floor))')" && ag no "$NONE" "" "$(RXF ag3 '.plan_ran = false')" &&
    ag no "$NONE" "" "$(RXF ag6 '.coverage.planned = ["examples/other"]')" &&
    ag no "$NONE" "" "$(RXF ag4 '.coverage = {class: "partial", inert: false, unplanned: [{dir: "examples/complete", reason: "budget"}]}')" &&
    ag no "$(f compat.version-constraint-raised LOW examples/complete/main.tf 3 "The example narrows a version constraint." "needs decision: (a) keep (b) revert." | list agxf)" "" "$(RXF ag5)"
}
t_ag_complete() { ag no "$NONE" "" "$(runf ag17 '.behaviour.triggers = ['"$(T556)"']')"; } # differences no finding explains
t_ag_reported() { ag yes "$(F556C)" "$H556N" "$(R556K ag18)"; } # differences a finding explains
t_ag_marks() { # unexercised and identical marks the render does not take
  ag no "$NONE" "" "$(RUX ag19 '.plan_ran = false')" && ag no "$NONE" "" "$(RID ag20 '.behaviour.triggers |= map(.category = "default-change")')" &&
    ag no "$(f compat.default-changed LOW main.tf 3 "The change alters a default." "needs decision: (a) keep (b) revert." | list agc)" "" "$(RID ag21)"
}
t_ag_merged() { ag no "$NONE" "" "$(runf ag22 '.plan_ran = true | .behaviour.triggers = [{id: "T-001", file: "main.tf", line: 1, category: "dynamic-block-change", also_categories: ["non-hcl-dependency"], state: "unverifiable"}]')"; }
t_ag_tests() { ag no "$NONE" "" "$(trun ag23 '{dir: "functions", result: "failed 1"}')" "$NHC"; } # the change's own tests fail
t_ag_nonhcl() { # an example the profile clears for the change, and one it does not
  ag yes "$NONE" "" "$(nhrun ag24 '["examples/build-package", "examples/container-image"]')" "$NHC" && ag no "$NONE" "" "$(nhrun ag25 '["examples/container-image"]')" "$NHC"
}
ordinary_case "accept agrees: a saved approval over a required_version trigger is refused" t_ag_core
ordinary_case "accept agrees: over a floor trigger with no constraint" t_ag_nocon
ordinary_case "accept agrees: over a floor trigger merged with another category" t_ag_also
ordinary_case "accept agrees: over a provider entry that changes in another way" t_ag_move
ordinary_case "accept agrees: over another provider, a floor not read and floors of another head" t_ag_floors
ordinary_case "accept agrees: over resolved floors that cross a major version, and a finding with none" t_ag_major
ordinary_case "accept: a run file with a mark of the render's own or an unknown key is refused" t_ag_grammar
ordinary_case "accept: a witness list of another head or merge base is refused" t_ag_skips
ordinary_case "accept agrees: over floors of another merge base than the depth is bound to" t_ag_base
ordinary_case "accept agrees: a provider floor Check A judged is taken, by floors and by a finding" t_ag_yes
ordinary_case "accept agrees: under a module root prefix" t_ag_prefix
ordinary_case "refused: a run file prefix that is not host.json's" t_ag_prefix_bad
ordinary_case "accept agrees: beside a finding the owner decided, over the finding, a floor that was judged and a required_version trigger" t_ag_decided
ordinary_case "accept agrees: over a Terraform floor in an example, judged by its plan or not" t_ag_example
ordinary_case "accept agrees: over a complete trigger whose differences no finding explains" t_ag_complete
ordinary_case "accept agrees: differences a finding explains are taken" t_ag_reported
ordinary_case "accept agrees: over unexercised and identical marks the render does not take" t_ag_marks
ordinary_case "accept agrees: over a trigger merged with one outside Terraform" t_ag_merged
ordinary_case "accept agrees: over tests that fail at the head" t_ag_tests
ordinary_case "accept agrees: over an example the module profile does not clear" t_ag_nonhcl
AGX='s/and \(could_report\(\$findings\) \| not\)/and (could_report(\$findings) | not) and'
mutate "a run file prefix of another module root taken" 's/\nRJ -e -n --slurpfile r "\$run" --slurpfile h "\$host" \x27\(\$r\[0\] \| has\("prefix"\)[^\n]*\n[^\n]*//' t_ag_prefix_bad
mutate_hp "accept exempting every floor trigger" "$AGX"' .category != "provider-version-floor-change"/' t_ag_core
mutate_hp "accept exempting a floor trigger with no constraint" "$AGX"' (.category != "provider-version-floor-change" or .constraint == "terraform")/' t_ag_nocon
mutate_hp "accept exempting a merged floor trigger" "$AGX"' (.also_categories \/\/ [] | length) == 0/' t_ag_also
mutate_hp "accept exempting every complete trigger" "$AGX"' .complete != true/' t_ag_complete
mutate_hp "accept exempting every rule 7 mark" "$AGX"' (rule7_trigger | not)/' t_ag_marks
mutate_hp "accept not reading a refuted state" 's/\n       or \(\$b \| behaviour_refuted\) > 0//' t_ag_tests
mutate_hp "accept exempting every example beside nonhcl evidence" 's/\n      and \(\[nonhcl_of/\n      and (\$run | has("nonhcl") | not) and ([nonhcl_of/' t_ag_nonhcl
mutate_hp "accept reading a run file outside its grammar" 's/\n    jq -e -L "\$HERE" \x27include "render-comment"; valid_run\x27[^\n]*//' t_ag_grammar
mutate_hp "accept reading an unbound witness list" 's/\(skips_shape\(\$run; \$h\) \| not\)/(\$run | skips_run_shape | not)/' t_ag_skips
mutate_hp "accept not reading the prefix" 's/prefix: \(\.prefix \/\/ ""\)/prefix: ""/' t_ag_prefix
mutate_hp "accept not reading the depth's merge base" 's/\.depth\.binding\.merge_base\? \/\/ //' t_ag_base

t_ag_pair() {
  ag yes "$FLF" "" "$(pair_run .)" && ag no "$FLF" "" "$(pair_run '.floors.dirs[0].read = false')"
}
ordinary_case "accept agrees on equal plans with a read and an unread provider floor raise" t_ag_pair
mutate_hp "accept ignores the exception" 's/or beside_raise\([^\n]+/or false/' t_ag_pair

echo
if [ "$fails" -eq 0 ]; then echo "render comment: all checks hold"; else echo "render comment: $fails failed"; exit 1; fi
