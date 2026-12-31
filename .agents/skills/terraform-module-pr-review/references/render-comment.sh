#!/bin/bash
# render-comment.sh: the host renders the review of a pull request from the merged findings,
# with no model: the verdict by the ladder in verdict.md, the body by comment-format.md, and
# the three files of render-output.md. The pure rules are in render-comment.jq. Invoke it by an
# absolute path in the host's own checkout of this repository pinned by commit; never from the
# head or the workspace.
#
#   render-comment.sh --head <sha> --findings <file> --host <host.json> --checks <dir>
#       --run <file> --assessment <file> --run-dir <dir> --out <dir> [--standard] [--links] [--event <EVENT>]
#
#   --findings    the merged findings, modulestf/facts schema/merged-findings.schema.json, with
#                 paths relative to the module root
#   --host        host.json from host-pass.sh run, checked against --head
#   --checks      the directory host-pass.sh checks wrote, checked with host-pass.sh check; a
#                 rejected one makes the Checks signal unknown and says so
#   Compatibility: this version requires the run file's coverage key and checks plan-hosted.json
#   with addresses and attributes per example; a host that pins this repository must move its
#   render, its host records and its plan job to the same commit (host-pass.md, Compatibility).
#   --run         this run's own facts, one object with exactly these keys:
#                 {"format": 1, "triage": bool, "plan_ran": bool,
#                  "verify_gaps": [{"dir": "<repository-relative>", "reason": "<fixed reason>"}],
#                  "coverage": {"class": "complete|partial|none", "inert": bool,
#                               "unplanned": [{"dir": "<repository-relative>", "reason": "<fixed reason>"}]},
#                  "counts": {"instruction-like-text-from-others": n,
#                             "conversation-claims-unread": n, "review.quoted-claim-unverifiable": n}}
#                 counts is null when the reviewer gave none, never 0 in their place: section 8
#                 then says "Counts: not reported by the review run." (host-pass.md, Host Facts)
#                 Section 5 lists the first 100 verify_gaps and one line counting the rest, then
#                 the first 100 unplanned examples and one line counting the rest; the verdict
#                 counts them all. coverage comes from verify-pass.sh coverage; an unplanned
#                 example is an unknown at ladder rule 4. The file's size cap bounds how many
#                 there can be.
#                 One optional key more, "behaviour": the object behaviour-pass.sh eval wrote
#                 (behaviour-pass.md, The run object); each unverified trigger and claim in it is a
#                 section 5 line and a gap, each refuted state blocks at rule 2, and it adds the
#                 evidence line under the rationale. A claim.* finding with no refuted state is refused.
#                 Without the key, outside a triage run, the step counts as not run by the host.
#                 One optional key more, "skipped_files": the changed files over the review budget
#                 (review-run-details.md, Review Budget), a non-empty list of distinct paths with
#                 no control character or backtick, else refused; one rule 4 unknown, each listed.
#                 One optional key more, "depth": the depth.json object depth.sh wrote (depth.md),
#                 known keys and values only, its binding head_sha equal to --head and its
#                 merge_base to host.json's, else refused. An example out of scope by it is no
#                 verification gap and no example not planned, and the body states the depth, its
#                 reasons and what is out of scope (verdict.md, Rule 4 per depth). Without the key
#                 the body is the one this script rendered before the key existed.
#   --assessment  section 1, the one part the model writes: printable ASCII, at most two short
#                 paragraphs and 700 characters (assessment_wrong of render-comment.jq). check-assessment
#                 <file> runs that check alone. The body prints it, and the text of each finding,
#                 with everything markdown would read escaped, code spans aside (prose there).
#   --run-dir     the run directory, which the leak scan looks for and --out must lie outside
#   --out         an existing directory holding none of the files written
#   --event       the event the user confirmed when it is not the proposed one: section 6 and the
#                 Earlier review section follow it; result.json keeps the proposed event
#   --standard    render the STANDARD tier even when every COMPACT condition holds
#                 (comment-format.md, Tiers); nothing forces COMPACT
#   The rule registry is read from the reviewer skill beside this one,
#   ../../terraform-module-reviewer/references/rule-facts.md: a finding whose rule_id is no row of
#   its table is kept and listed, and is an unknown at ladder rule 4, never read at its severity
#   (verdict.md). A registry that cannot be read, or has no row, is refused.
#   --links       render each finding location as a link to the file at --head in the
#                 repository host.json names (comment-format.md, Location links); without it the
#                 location is a plain code span
#
#   One optional key more, "earlier": {"review_id", "commit_id", "record", "items"}, the record of
#   the posting login's own CHANGES_REQUESTED that review-run.sh prepare read back, record one of
#   ok, missing, edited, mismatch, unreadable or empty, and per blocking finding of an ok record
#   {"id", "rule_id", "severity", "file", "line", "judgment", "at"}, judgment resolved, partly,
#   not-resolved or not-judged and at {"file", "line"} only when resolved; any other shape is
#   refused. Bound to host.json's own_review id and commit, it decides APPROVE or COMMENT over that
#   block and renders the Earlier review section (verdict.md, Our Earlier Block).
#   One optional key more, "owner_decisions": [{"rule_id", "file", "address", "choice"}], at most
#   20, what the owner decided in the fix this head carries, which review-run.sh prepare took from
#   the file named to it: file relative to the module root, address a block address or "", choice
#   null, or the owner's wording, printable ASCII of at most 200 characters with no backtick, only
#   when the run opted in to showing it. A finding a decision matches leaves What to do and the
#   Findings list for the Decided by the owner section; when such findings alone block, the
#   verdict stays block and the proposed event is COMMENT (verdict.md, Owner Decisions). It never
#   changes a verdict. Any other shape is refused.
#   One optional key more, "floors": {"head_sha", "base_sha", "dirs": [{"dir", "provider",
#   "old_floor", "floor", "read"} and an optional "old_floor_none"]}, the provider floors the schema pass read, written by
#   review-run.sh; with Check A run and its SHAs equal to --head and host.json's merge_base, a
#   provider-version-floor-change trigger whose directory's floors were all read is no gap, nor is
#   one a compat.provider-floor-raised finding names by its file (verdict.md, Provider floor
#   changes). Any other shape is refused.
#   One optional key more, "nonhcl": {"head_sha", "base_sha", "files": [{"file", "unreached"}]},
#   the examples the module profile proves run no changed file outside Terraform, which
#   nonhcl-reach.sh gives and review-run.sh writes; with its SHAs equal to --head and host.json's
#   merge_base it clears those examples not planned. A change with a behaviour trigger outside
#   Terraform is approve with nits at best (verdict.md, Changes outside Terraform). Any
#   other shape is refused.
#   The Checks signal reads as jobless when the accepted checks file's only unknown is workflows
#   that ended action_required or failure without starting a job: approve with nits at best
#   (verdict.md, Host Signals).
#   The run file may carry two keys more: "examples": {"count": n, "skipped": n, "validated": n},
#   the selected examples, those skipped as a version bump only and those that passed
#   `validate`, which COMPACT needs, and "plan_mode",
#   "laptop" or "runner", the plan pass mode of the plan record; a gate hit is a cause COMPACT
#   admits only after a laptop-mode pass. coverage may carry three keys more, all or none:
#   "covered_skips", the "covered" list skip-coverage.sh prints, [{"dir", "gate": "G1|G2|G3|role|docker|design",
#   "path", "witnesses": [{"attribute", "example", "address"}]}] with an optional "downloaded":
#   true when the covering hit is in a downloaded module (skip-coverage.md), role and docker the
#   recorded exceptions of a runner-mode pass, or a design skip in either mode, {"dir", "gate":
#   "design", "reason": "access-denied" or "refused-host", "witnesses"} with no path, and "skip_head_sha" and
#   "skip_base_sha", its head_sha and base_sha, 40 lowercase hex. dir, path and example are
#   relative paths in one spelling (no leading or trailing slash, no empty, "." or ".."
#   segment), no dir twice, attribute matches ^[a-z0-9_]{1,128}$, and address is 1 to 300
#   characters with no control character or backtick; any other shape is refused. The list takes
#   the skipped examples off ladder rule 4 only when every condition of verdict.md, Covered
#   safety-gate skips, holds for every one of them, gates G1 to G3 only after a laptop pass and
#   role and docker only after a runner pass, design after either (refused-host after a runner pass only), always with a plan_mode, skip_head_sha equal to --head, skip_base_sha
#   to host.json's merge_base and at most 100 distinct witnesses among them; else it is ignored. A
#   host.json prose-truncated entry
#   may carry "item" (body, title, thread or issue) and "omitted" (bytes); only a cut of the body, the
#   description, is a cause COMPACT admits. The behaviour object's triggers may carry claims-eval's
#   "complete", "outstanding" and "evidence_digest" (behaviour-pass.md, The Run Object); a trigger
#   whose outstanding differences findings explain is reported (verdict.md, Behaviour evidence).
#   An unverifiable trigger may also carry claims-eval's "limit", one of file-size, parser-limit,
#   no-input-states and module-call-argument; any other value, or one on another state, is refused.
#   Its section 5 line names the limit; it is still a rule 4 unknown. A version floor trigger may carry
#   "constraint": "terraform", "<namespace>/<name>" or "provider" (behaviour-pass.md, The Run Object);
#   without it Check A's reading clears nothing. One on a provider carries "floor_move", "raised" or
#   "other", and only "raised" is cleared.
#   A Terraform floor in an example may carry "example_floor", the example's directory, when that
#   example planned at the head. The run file's coverage must name it too, in the optional "planned", the
#   examples whose own plan succeeded (verdict.md, Terraform floors in examples): then it is no rule 4
#   unknown, and the verdict approve with nits at best.
#   The caps are per tier: STANDARD 700, 500 and 600 characters for the assessment, a summary and
#   a fix, COMPACT 350 in one paragraph, 200 and 250, or 600 for a fix that starts with
#   "needs decision:". Text over a COMPACT cap renders STANDARD in place of COMPACT, and one line
#   before the last, "rendered STANDARD, over the COMPACT limits: ...", names every offender with
#   its length and its limit. Over a STANDARD cap the input is refused, never cut; the message names
#   each finding, field, length and limit over it.
#
# Writes comment.md, findings.json and result.json, in that order, result.json last by a rename,
# and prints "rendered <verdict> (ladder rule <n>), proposed event <EVENT>, tier <TIER>", after the
# COMPACT fallback line when there is one and, with owner_decisions in the run file,
# "owner decisions: <n> matched a finding". Exit 2 is a usage
# error or a refused input, and nothing is written. Exit 1 is a leak scan match or a bare
# at-mention left after the wrap, and nothing is written, or a failed write, which leaves what
# was written and no result.json.
# The leak scan's runner-mode search for code-error kept lines is not done here: the hosted plan
# record, plan-hosted.json, carries no kept lines.
set -uo pipefail
set -f

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
CAP=1048576
CAP_SMALL=65536
sha_re='^[0-9a-f]{40}$'

die() { echo "render-comment.sh: $1" >&2; exit 2; }
stop() { echo "render-comment.sh: $1" >&2; exit 1; }

# What is wrong with an assessment, empty when nothing is.
assessment_wrong() { jq -L "$HERE" -r -R --slurp 'include "render-comment"; assessment_wrong // ""' "$1" 2> /dev/null; }
# render-comment.sh check-assessment <file>: the same check alone, for a run whose host renders later.
if [ "${1-}" = check-assessment ]; then
  [ $# = 2 ] && [ -f "$2" ] && [ ! -L "$2" ] && [ "$(wc -c < "$2")" -le 4096 ] || die "check-assessment needs one regular file of at most 4096 bytes"
  wrong="$(assessment_wrong "$2")" || die "the assessment cannot be read"
  [ -z "$wrong" ] || { echo "assessment refused: $wrong. Write it again within the limits and check again"; exit 1; }
  echo "assessment accepted"; exit 0
fi

head="" findings="" host="" checks="" run="" assessment="" rundir="" out="" standard=false links=false confirmed=""
while [ $# -gt 0 ]; do
  case "$1" in
    --standard) standard=true; shift ;;
    --links) links=true; shift ;;
    --head) head="${2-}"; shift 2 || die "--head needs a value" ;;
    --findings) findings="${2-}"; shift 2 || die "--findings needs a value" ;;
    --host) host="${2-}"; shift 2 || die "--host needs a value" ;;
    --checks) checks="${2-}"; shift 2 || die "--checks needs a value" ;;
    --run) run="${2-}"; shift 2 || die "--run needs a value" ;;
    --assessment) assessment="${2-}"; shift 2 || die "--assessment needs a value" ;;
    --run-dir) rundir="${2-}"; shift 2 || die "--run-dir needs a value" ;;
    --out) out="${2-}"; shift 2 || die "--out needs a value" ;;
    --event) confirmed="${2-}"; shift 2 || die "--event needs a value" ;;
    *) die "unexpected argument" ;;
  esac
done
[[ "$head" =~ $sha_re ]] || die "--head must be a 40 character SHA"
[ -z "$confirmed" ] || [[ "$confirmed" =~ ^(COMMENT|APPROVE|REQUEST_CHANGES)$ ]] || die "--event takes COMMENT, APPROVE or REQUEST_CHANGES"

input() { # name, path, cap
  [ -n "$2" ] || die "$1 is required"
  [ -f "$2" ] && [ ! -L "$2" ] || die "$1 is not a regular file"
  [ "$(wc -c < "$2")" -le "$3" ] || die "$1 is over the size cap"
}
input --findings "$findings" "$CAP"
input --host "$host" "$CAP"
input --run "$run" "$CAP_SMALL"
input --assessment "$assessment" 4096
for v in "$checks" "$rundir" "$out"; do
  case "$v" in /?*) ;; *) die "--checks, --run-dir and --out must be absolute paths" ;; esac
done
[ -d "$rundir" ] || die "--run-dir is not a directory"
RUN="$(cd -- "$rundir" && pwd -P)" || die "--run-dir cannot be read"
OUT="$(cd -- "$out" && pwd -P)" || die "--out is not an existing directory"
[ -d "$out" ] && [ ! -L "$out" ] || die "--out is not an existing directory"
case "$OUT/" in "$RUN"/*) die "--out lies in the run directory" ;; esac
for f in comment.md findings.json result.json result.json.tmp; do
  [ ! -e "$OUT/$f" ] && [ ! -L "$OUT/$f" ] || die "--out already holds $f"
done

RJ() { jq -L "$HERE" "$@"; }
RULES="$HERE/../../terraform-module-reviewer/references/rule-facts.md"
[ -f "$RULES" ] && [ ! -L "$RULES" ] || die "the rule registry, the reviewer's rule-facts.md, is not a regular file"
registry="$(RJ -c -R -s 'include "render-comment"; registry_ids | select(length > 0)' "$RULES" 2> /dev/null)" \
  && [ -n "$registry" ] || die "the rule registry, the reviewer's rule-facts.md, holds no rule"
one() { RJ -e --slurp --arg head "$head" "include \"$2\"; length == 1 and (.[0] | $3)" "$1" > /dev/null 2>&1; }
RJ -e --slurp 'include "render-comment"; length == 1 and (.[0] | below_floor)' "$findings" > /dev/null 2>&1 \
  && die "a finding that explains differences is rated below LOW, the floor; send it back to the reviewer"
over="$(RJ -r 'include "render-comment"; standard_over | join("; ")' "$findings" 2> /dev/null)"
[ -z "$over" ] || die "over the STANDARD limits: $over; send the finding back to the reviewer"
one "$findings" render-comment valid_findings || die "the findings do not fit the merged findings schema (a summary is at most 500 characters and a suggested_fix at most 600, the STANDARD limits)"
RJ -e --slurp --arg head "$head" 'include "host-records"; length == 1 and (.[0] | valid_host($head))' \
  "$host" > /dev/null 2>&1 || die "host.json is not valid for this head"
one "$run" render-comment valid_run || die "the run file does not fit its grammar"
RJ -e -n --slurpfile r "$run" --slurpfile h "$host" \
  'include "render-comment"; ($r[0] | has("depth") | not) or ($r[0].depth | depth_bound($h[0]))' > /dev/null 2>&1 \
  || die "the run file's depth is not bound to this head and host.json's merge base"
RJ -e -n --slurpfile f "$findings" --slurpfile r "$run" 'include "render-comment"; claims_consistent($f[0]; $r[0])' \
  > /dev/null 2>&1 || die "a claim.* finding with no refuted state in the behaviour object"
one "$findings" render-comment band_ok || die "$(RJ -n -r 'include "render-comment"; tx("refuse-band")')"
wrong="$(assessment_wrong "$assessment")" || die "the assessment cannot be read"
[ -z "$wrong" ] || die "the assessment is refused: $wrong. Write it again within the limits and render again"

# The Checks signal: the checks file when host-pass.sh accepts it, else unknown (host-pass.md).
# jobless_only: every read complete, the job-less list under host-pass.sh's cap of 10 (a list at
# the cap may have lost an entry), every check run and commit status passed, and the only
# unknown is workflows that ended action_required or failure without starting a job
# (verdict.md, Host Signals); the ladder then reads the signal as jobless, not unknown.
if [ "$(bash "$HERE/host-pass.sh" check "$checks" --head "$head" 2> /dev/null)" = "checks accepted" ]; then
  cj="$(jq -c '{accepted: true, signal, own_check, own_check_dropped, own_jobs_dropped, own_jobs_unreadable, jobless,
    jobless_only: (.jobless != [] and (.jobless | length) < 10 and .reads == "ok" and (.own_jobs_unreadable | not)
      and all(.jobless[]; .conclusion | IN("action_required", "failure"))
      and all(.check_runs[]; .status == "completed" and (.conclusion | IN("success", "neutral", "skipped")))
      and (.statuses == null or .statuses.total_count == 0 or .statuses.state == "success")),
    runs: ((.check_runs | length) + (.statuses.total_count // 0))}' \
    "$checks/checks.json")" || die "the checks file cannot be read"
else
  cj='{"accepted": false, "signal": "unknown"}'
fi

link_base=""
if [ "$links" = true ]; then
  repo="$(jq -r '.repo' "$host")"
  [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "--links needs a repository of the form owner/name in host.json"
  link_base="https://github.com/$repo/blob/$head"
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/render-comment.XXXXXX")" || die "no temporary directory"
trap 'rm -rf "$TMP"' EXIT

# The named set of comment-format.md, Leak Scan. Values that are empty or the root would match
# everything, so they are left out.
lits="$(jq -n --arg run "$RUN" --arg home "${HOME-}" --arg pwd "${PWD-}" --arg tmp "${TMPDIR-}" '
  [ {name: "the run directory", v: $run}, {name: "HOME", v: $home}, {name: "PWD", v: $pwd},
    {name: "TMPDIR", v: $tmp} ] | map(select(.v != "" and .v != "/"))
  + [ "/home/", "/Users/", "/tmp/", "/var/folders/", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_"
      | {name: ., v: .} ]
  + [ $ENV | to_entries[] | select((.key | test("TOKEN|KEY|SECRET|PASSWORD|PAT")) and (.value | length >= 12))
      | {name: "the value of \(.key)", v: .value} ]')" || die "the leak scan set cannot be built"

# The credential shapes, when the plan pass ran.
res="$(jq -c 'if .plan_ran then
       [ "(AKIA|ASIA)[A-Z0-9]{16}", "eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+", "-----BEGIN", "X-Amz-Signature",
         "Authorization:" ] | map({name: ., v: .})
     else [] end' "$run")" || die "the leak scan set cannot be built"

RJ -n --slurpfile f "$findings" --slurpfile h "$host" --slurpfile r "$run" --rawfile a "$assessment" \
  --argjson c "$cj" --argjson lits "$lits" --argjson res "$res" --argjson std "$standard" --arg link_base "$link_base" --argjson reg "$registry" \
  --arg confirmed "$confirmed" '
  include "render-comment";
  ($a | assessment_text) as $text
  | render({findings: $f[0], host: $h[0], checks: $c, run: $r[0], assessment: $text, standard: $std, registry: $reg,
            confirmed: (if $confirmed == "" then null else $confirmed end)}) as $o
  | $o + {leak: leak_hit($o.parts; $lits; $res)}
  | .body |= wrap_mentions
  | .mention_left = (.body | bare_mention)
  | del(.parts)' > "$TMP/render.json" || die "the render failed"

leak="$(jq -r 'if .leak then "\(.leak.pattern) in \(.leak.src)" else "" end' "$TMP/render.json")"
[ -z "$leak" ] || stop "leak scan: $leak; nothing written"
[ "$(jq -r '.mention_left' "$TMP/render.json")" = false ] || stop "an at-mention is left outside a code span; nothing written"

# render-output.md: comment.md, then findings.json checked, then result.json by a checked rename.
jq -j '.body' "$TMP/render.json" > "$OUT/comment.md" || stop "writing comment.md failed"
jq '.findings' "$TMP/render.json" > "$OUT/findings.json" \
  && jq -e 'type == "array" and all(.[]; keys == ["file","id","line","rule_id","severity","suggested_fix","summary"])' \
    "$OUT/findings.json" > /dev/null || stop "writing findings.json failed"
jq --slurpfile h "$host" '{target: "\($h[0].repo)#\($h[0].number)", number: $h[0].number,
    head_sha: $h[0].head_sha, base_sha: $h[0].base_sha, verdict, proposed_event: .event}' \
    "$TMP/render.json" > "$OUT/result.json.tmp" \
  && jq -e 'keys == ["base_sha","head_sha","number","proposed_event","target","verdict"]' \
    "$OUT/result.json.tmp" > /dev/null \
  && mv -- "$OUT/result.json.tmp" "$OUT/result.json" || stop "writing result.json failed"

jq -r '.fallback // empty | "rendered STANDARD, \(.)"' "$TMP/render.json"
jq -r '.decided // empty | "owner decisions: \(.) matched a finding"' "$TMP/render.json"
jq -r '"rendered \(.verdict) (ladder rule \(.rule)), proposed event \(.event), tier \(.tier)"' "$TMP/render.json"
