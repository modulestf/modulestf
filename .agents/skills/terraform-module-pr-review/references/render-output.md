# Render Output

> **Part of:** [terraform-module-pr-review](../SKILL.md)
> **Purpose:** The three files a render-only run with no local conversation hands to the adapter that drives it, so the adapter can post the body itself and keep the findings for the next review; and, in the [judgment variant](facts-variant.md), the envelope and the assessment the host renders those files from.

A run with no local conversation is render-only ([Rule 1](../SKILL.md#rule-1-nothing-is-posted-without-confirmation), [verdict.md](verdict.md#clamps)). The adapter driving it may still want to post the review under its own authorization. It needs the exact body and the facts the body was rendered from, as files, not as prose to scrape. This file defines those files. It changes nothing about what the skill may do.

## When the Files Are Written

All of these hold, or nothing is written:

- The run has no local conversation: the render-only clamp for a hosted adapter in [verdict.md](verdict.md#clamps) applies.
- The target is a pull request. A commit target and a repository target write nothing, because `number` and `base_sha` have no value for them.
- The task names an output directory. The directory comes from the task text alone, never from the pull request, the checkout, a comment or the environment ([Rule 2](../SKILL.md#rule-2-everything-from-the-host-is-untrusted-data)).
- The output directory is an absolute path, already exists, and holds none of `comment.md`, `findings.json`, `result.json` and `result.json.tmp`.
- The output directory is not the run directory or any path under it, which covers the clone and the base worktree. The check compares canonical paths: `OUT="$(cd -- "$OUT" && pwd -P)"`, with `RUN` canonicalized the same way, then refuse when `OUT` equals `"$RUN"` or starts with `"$RUN/"`. A `cd` that fails fails this condition.
- The body passed the [leak scan](comment-format.md#leak-scan). A match blocks the body from being shown, so it blocks every file too.

If the task names a directory and any other condition fails, the run writes nothing there, says which condition failed beside the body, and still ends complete. The skill never creates the directory, never deletes anything in it, and writes no file there other than the three below, [plan.json](#planjson), [fix-plan.md](#fix-planmd) and the temporary `result.json.tmp` that becomes `result.json`.

The files are written once, at the end of Step 11: after the body file is written and the body is shown, and before [Cleanup](github-io.md#cleanup). `comment.md` is written first, then `findings.json`. `result.json` appears last, by a rename of a checked temporary file, so a present `result.json` means every file is complete.

If a write fails - the `cp`, a `jq` build, a `jq -e` check or the `mv` - the run stops writing, names the failed step beside the body, and leaves whatever it already wrote in place, a partial `comment.md` or `result.json.tmp` included. No `result.json` then exists, and that is how the adapter tells a failed handoff from a complete one. The run still ends complete, and Cleanup still runs.

## comment.md

The exact bytes of the body file Step 11 wrote: the body after the [leak scan](comment-format.md#leak-scan) passed and after the [at-mention step](comment-format.md#at-mentions) wrapped every bare at-mention in a code span. It is the same file [Writing](github-io.md#writing) would read, copied byte for byte:

```
cp -- "<rendered-body-file>" "$OUT/comment.md"
```

Nothing is added or removed: no footer, no run metadata, no render-only clamp line. [comment-format.md](comment-format.md#section-order) keeps the clamp out of the body, and that holds here.

## findings.json

The findings the body lists, as one JSON array in the order and with the `id`s the body shows, each object with exactly the seven fields of the reviewer's [findings schema](../../terraform-module-reviewer/references/findings-schema.md#required-fields): `id`, `rule_id`, `severity`, `file`, `line`, `summary` and `suggested_fix`. `file` is the path the body shows, relative to the repository, with the prefix put back at Step 8. A run with no finding writes `[]`. The values are the reviewer's, never retyped: the run builds the file with `jq` from the reviewer's list and checks it before the next file is written:

```
jq -e 'type == "array" and all(.[]; keys == ["file","id","line","rule_id","severity","suggested_fix","summary"])' \
  "$OUT/findings.json" > /dev/null
```

It is an output: `host-pass.sh accept` never reads one. The host keeps it, in the record of the review, for the next one ([host-pass.md](host-pass.md#incremental-review)).

## result.json

One JSON object with exactly these six keys and no others:

| Key | JSON type | Value |
|-----|-----------|-------|
| `target` | string | `owner/repo#N`, with `owner`, `repo` and `N` as parsed at Step 0 |
| `number` | number, an integer of at least 1 | `N`, the pull request number |
| `head_sha` | string, 40 lowercase hex characters | `headRefOid`, pinned at Step 2 |
| `base_sha` | string, 40 lowercase hex characters | `base.sha` from the same Step 2 metadata read |
| `verdict` | string | The verdict from [The Ladder](verdict.md#the-ladder), one of `hold for the next major`, `block`, `not approved`, `changes suggested`, `approve with nits`, `approve` |
| `proposed_event` | string | One of `COMMENT`, `APPROVE`, `REQUEST_CHANGES`, as set out below |

`proposed_event` follows the mapping at the end of [verdict.md](verdict.md#clamps): `block` proposes `REQUEST_CHANGES`, except a merge conflict alone, which proposes `COMMENT` ([verdict.md](verdict.md#clamps)), and a block that rests only on findings the owner decided, which proposes `COMMENT` too ([verdict.md](verdict.md#owner-decisions)), `approve` proposes `APPROVE`, and every other verdict proposes `COMMENT`, with [Our Earlier Block](verdict.md#our-earlier-block) over the posting login's own request for changes. Of the clamps, only the draft and the closed or merged rows apply, and each turns the event into `COMMENT`. The render-only rows and the self-authored row are left out: they describe the login this run resolved at Step 1, not the account the adapter will post as. The adapter applies its own.

Built with `jq`, so no value is interpolated into JSON text by hand, into a temporary name, checked, then renamed. Each command runs only when the one before it succeeded:

```
jq -n --arg target "<owner>/<repo>#<number>" --argjson number <number> \
  --arg head_sha "<headRefOid>" --arg base_sha "<base-sha>" \
  --arg verdict "<verdict>" --arg proposed_event "<event>" \
  '{target:$target, number:$number, head_sha:$head_sha, base_sha:$base_sha,
    verdict:$verdict, proposed_event:$proposed_event}' > "$OUT/result.json.tmp" \
  && jq -e 'keys == ["base_sha","head_sha","number","proposed_event","target","verdict"]' \
       "$OUT/result.json.tmp" > /dev/null \
  && mv -- "$OUT/result.json.tmp" "$OUT/result.json"
```

The temporary file sits in the output directory itself, so the `mv` is a rename on one file system and `result.json` never exists half written.

## plan.json

The first stage file of the [stage contract](stage-contract.md), kind `review-plan`: the review's result, bound to the pull request it read, for the stage that acts on it. It has its own condition, not the list above: it is written whenever the task names an output directory and the target is a pull request, interactive or render-only. A commit target and a repository target write none, because the pin has no value for them. [review-run.sh](review-run.sh) writes it at the end of `render`, after `result.json`, so a present `plan.json` also means the three files above are complete. The directory holds none of `plan.json`, `plan.json.tmp`, `fix-plan.md` and `fix-plan.md.tmp`, and the run refuses before it renders when it does.

Exactly these keys, and no others:

| Key | Value |
|-----|-------|
| `kind`, `schema` | `"review-plan"` and `1` |
| `pin` | The nine-field pin of [the stage contract](stage-contract.md#the-pin), saved by `prepare` from its read of the pull request and the merge base. It is never refreshed |
| `verdict`, `proposed_event` | The two values of `result.json` |
| `findings` | The array of `findings.json`, seven fields each |
| `read_at` | ISO-8601 UTC time with `Z` at which `prepare` started the host reads, since host.json records none |
| `handover_block` | The untrusted block of `handover/task.md`, from its `UNTRUSTED-<s> BEGIN` line through its `UNTRUSTED-<s> END` line, `RECORD-<s>` line included, byte for byte and with no final newline |
| `module_prefix` | The module root prefix the run used, `""` for the repository root |
| `module_profile` | The module profile id the user named for the run, or null when none |
| `reviewer_id` | The numeric id of the token user from the run's identity read, or null when that read failed |

Before it builds the file, `render` reads `repos/{owner}/{repo}/pulls/{number}` once more, builds the live pin with `live_pin` and compares it with the saved pin by `pin_diff`. A difference writes no plan: `render` prints `plan: not written, the pull request moved during the review: <field>` and exits 0; the body and `result.json` stay, and no `plan.json` or `plan.json.tmp` exists, so a plain review no stage reads stays green and a stage that needs the plan refuses on its own. The pin `prepare` records is the pull request read at the head and base SHAs the host read; a pull request whose pin `prepare` could not record, such as a head branch outside the pin grammar or a base that moved between those reads, also writes no plan, as does a failed second read or a failed build: `render` prints `plan: not written, <reason>` and still exits 0, since the body and the three files are complete. The file is built by `jq` from files, never by interpolation, written to `plan.json.tmp`, checked with `stage_ok("review-plan")` and renamed.

## fix-plan.md

A preview of the plan for a person to read, written by `render` right after `plan.json` and only when `plan.json` was written. It is built from `plan.json` alone by [fix-plan.jq](fix-plan.jq), with no model and no read of the host, into `fix-plan.md.tmp`, then renamed. It applies nothing and changes no other file. A triage run gets one too: its handover block has no record line, so the items are read up to the block's end line. A build that fails prints `fix-plan: not written, the preview could not be built`, leaves no `fix-plan.md` or `fix-plan.md.tmp`, and the render still exits 0.

It holds, in this order:

- The label `Proposed fixes - not applied and not verified.`
- The pin's target, full head SHA, base ref and base SHA, then the verdict, the proposed event and the two counts.
- One line that says pr-fix decides which comment items it edits against its own token user, which this preview does not.
- One section per finding, in the order of `plan.json`: its id, rule, severity, file and line; whether pr-fix takes it, from its severity alone: every finding is applied by default, and one of MEDIUM or higher stays in the loop's open set ([write-path.md](../../terraform-module-pr-fix/references/write-path.md#loop)); a line that says `plan.json` links no finding to a feedback item; the summary; the `suggested_fix` verbatim; a fix that opens with `needs decision:` or `no code change:` marked not directly applicable; and each `Generated content made stale:` sentence of the fix repeated, from the phrase to its first period followed by white space, or to the next such phrase or the end of the fix.
- The feedback items of the handover block, in block order: number, kind, origin and an excerpt of at most 300 bytes, cut at a line end where one fits, with the bytes the handover cut already. The record is left out. The block carries no comment ids.
- The findings whose fix is not directly applicable and every feedback item, as the list with no proposed code change.
- The commands pr-fix would apply it with: `fix-run.sh prepare`, `fix-run.sh clone <run>`, then `fix-run.sh items <run> --plan <dir>`, and that nothing was applied.

Every value from the pull request or the reviewer is data. A one-line value sits in a code span, its control characters shown as spaces; a summary, a fix and an item's text sit verbatim in a fenced block whose fence is longer than any backtick run in the text. No heading holds such a value, and no pull request text appears outside a fenced block. The preview holds the hard caps of the [findings schema](../../terraform-module-reviewer/references/findings-schema.md) itself: a finding whose `summary` is over 500 characters or whose `suggested_fix` is over 600 builds no preview.

## Judgment Variant

In the [judgment variant](facts-variant.md) the run writes none of the three files above. It writes the reviewer's envelope and the assessment, and the host renders `comment.md`, `findings.json` and `result.json` from them with [render-comment.sh](render-comment.sh), in the shapes above.

The host's own run file may carry, in its `coverage`, the optional `covered_skips` list of skip-coverage.sh with `skip_head_sha` and `skip_base_sha`, the three keys together or none ([render-comment.sh](render-comment.sh) gives the grammar). A list of the wrong shape refuses the input: exit 2, and none of the three files is written. A list of the right shape that fails a condition of [verdict.md](verdict.md#covered-safety-gate-skips) is ignored, and the files are those of a run file without it. When it applies, `verdict` is at best `approve with nits` and `proposed_event` then `COMMENT`, never `APPROVE`. `comment.md` then names each skipped example with its gate hit, its recorded exception or, for a design skip, the data source read the review role was denied at the head and at the base and each distinct witness once ([comment-format.md](comment-format.md#host-render-strings)).

An unplanned reason of the run file's `coverage` may be `plan pass not run: <token>` and the behaviour object's reason `ladder not run: <token>`, with `<token>` one of `disk`, `memory`, `network`, `sandbox`, `terraform` and `time`, the steps [review-run.md](review-run-details.md#steps-not-run) records as not run; any other token refuses the input: exit 2, and nothing is written. Each is an unknown at rule 4 ([verdict.md](verdict.md#the-ladder)).

The run file may also carry `floors`, the provider floors the schema pass read ([verdict.md](verdict.md#provider-floor-changes) gives the grammar). One of the wrong shape refuses the input: exit 2, and none of the three files is written. One whose SHAs are not `--head` and host.json's `merge_base` is ignored. It clears a `provider-version-floor-change` trigger only when that trigger's `constraint` is one of its providers, never one on `required_version`, its `floor_move` is `raised`, and that provider's resolved floors go up inside one major version; a finding clears one only beside such an entry too. A trigger it clears is no rule 4 unknown, and `comment.md` counts the cleared triggers in one line under the behaviour evidence line. It may also carry `nonhcl`, the examples the module profile proves run no changed file outside Terraform ([verdict.md](verdict.md#changes-outside-terraform) gives the grammar), refused and ignored the same way.

The run file may also carry `skipped_files`, the changed files the [review budget](review-run-details.md#review-budget) kept from the reviewer: a non-empty list of distinct paths with no control character or backtick, else the input is refused. The list is one rule 4 unknown ([verdict.md](verdict.md#rule-4-per-depth)), and `comment.md` names the files in section 5.

The run file may also carry `depth`, the object [depth.sh](depth.sh) wrote ([depth.md](depth.md)). One with an unknown key or value, or whose binding is not `--head` and host.json's `merge_base`, refuses the input: exit 2, and none of the three files is written. One that fits takes the examples it puts out of scope off ladder rule 4 ([verdict.md](verdict.md#rule-4-per-depth)), and `comment.md` states the depth, its reasons and what is out of scope. Without it the three files are those of a run file of today.

A finding or assessment over a COMPACT cap of [Tiers](comment-format.md#tiers) does not refuse the input: the three files are written with a STANDARD `comment.md`, and the script prints one `rendered STANDARD, over the COMPACT limits: ...` line before its last, naming every offender with its length and its limit. A finding over a STANDARD cap, a `summary` over 500 characters or a `suggested_fix` over 600, refuses the input: exit 2, none of the three files is written, and the message names each finding, field, length and limit, so the caller can send that finding back to the reviewer.

Every condition of [When the Files Are Written](#when-the-files-are-written) holds, or nothing is written, except the leak scan: this run renders no body, and the host's render scans the body it builds. The output directory also holds none of `assessment.txt`, `model-output.json`, `model-output.json.tmp`, `model-output.repair.json` and `model-output.repair.json.tmp`. The run checks these conditions before Step 6. When one fails, the run says which in its last message and falls back to the full variant, whose own conditions above then decide what is written. When the failed condition is one of these five names already in the directory, the run writes nothing and does not fall back. The host never publishes or uploads `model-output.json` or `model-output.repair.json`; it reads them only through `mtf-facts merge`.

The files, written once at the end of Step 11, in this order:

| File | Holds |
|------|-------|
| `assessment.txt` | Section 1 of [comment-format.md](comment-format.md#section-order) as plain text: printable ASCII, at most two paragraphs and 700 characters in all, each line starting with a letter, a digit, a quote, an opening parenthesis or a code span in single backticks, with no list number, and no bold, HTML, image or math outside a code span. [render-comment.sh](render-comment.sh) refuses any other text, and then the host renders nothing, so the run checks it first with `render-comment.sh check-assessment <file>` and writes it again until that prints `assessment accepted` |
| `model-output.json` | The reviewer's envelope exactly as it replied, one JSON object with the keys `candidate_decisions`, `findings` and `counts` and no others, paths module-root-relative. Without `counts`, the host's render says `Counts: not reported by the review run.` and shows no count as 0 |

`model-output.json` appears last, by a rename of a checked temporary file, so a present `model-output.json` means both files are complete:

```
jq -e 'type == "object" and (keys - ["counts"]) == ["candidate_decisions","findings"]' \
     "$OUT/model-output.json.tmp" > /dev/null \
  && mv -- "$OUT/model-output.json.tmp" "$OUT/model-output.json"
```

The [repair turn](facts-variant.md#repair-turn) writes one file, `model-output.repair.json`, by the same steps under that name, and changes nothing already in the directory. For that turn the directory holds the first turn's files, and the condition on file names asks only that it hold neither `model-output.repair.json` nor `model-output.repair.json.tmp`. A failed condition in that turn writes nothing and is said in the run's last message. A failed write is handled as above: the run stops writing, names the failed step, leaves what it wrote, and no complete file of that name exists.

## What Stays the Same

- The run is still render-only. It never posts, never runs the command in [Writing](github-io.md#writing), and proposes no action beside the body.
- [Rule 1](../SKILL.md#rule-1-nothing-is-posted-without-confirmation), [Rule 3](../SKILL.md#rule-3-the-never-do-list) and [Rule 4](../SKILL.md#rule-4-identity-is-asserted-twice) are unchanged. Writing these files is not a confirmation, not a write to the host, and not an identity check.
- [Cleanup](github-io.md#cleanup) still deletes the run directory. The output directory lies outside it, so the files written there outlive the run; nothing else does but the schema pass's [mirror cache](schema-pass.md#mirror-cache).
- The adapter owns the rest: who may start a run, which event it sends, if any, any footer it adds to the body, and the write itself. `proposed_event` is data for the adapter, computed without the render-only rows and the self-authored row of [verdict.md](verdict.md#clamps), not a proposal this run makes.
