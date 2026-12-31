# Review Run

> **Part of:** [terraform-module-pr-review](../SKILL.md)
> **Purpose:** The run guide: every command of [review-run.sh](review-run.sh) with its inputs and outputs, in the order a run uses them. With SKILL.md it is all a normal run reads; the edge cases are in [review-run-details.md](review-run-details.md) and the step text in [workflow.md](workflow.md).

Invoke `bash <this skill>/references/review-run.sh <command> ...` by its absolute path in this skill's own checkout, never from the head or the run directory. Every command prints at most 30 lines; read those, not the files. Exit 0 is done, 1 a refusal or a failed step with its reason, 2 a usage error. No command posts: the write stays Steps 11 and 12 under Rules 1 and 4.

## A Run, Step by Step

1. **Parse** the request (Step 0, [inputs.md](inputs.md)).
2. **`prepare --repo <owner>/<repo> --pr <number>`**, with flags from the user's own message only: `--render-only`; `--triage`; `--profile <name> --role-arn <arn>` when the user named both for this run; `--owner-depth deep` for the exact token `depth: deep`. `--module-profile <id>` or `--module-profile-dir <path>` for `profile:`, `profile-dir:` ([handover](github-io.md#handover)). `--owner-pid <pid>` is optional: the process that owns the review, named in the ladder's lease ([ladder-pass.md](ladder-pass.md)); without it the lease expires a day ahead. `--owner-decisions <file>`: [after a fix](review-run-details.md#owner-decisions). It prints `RUN=<directory>`, the identity, the depth, its reasons, the signals, the next commands, and `base: no file under the module root, reviewed as a new module` when the merge base holds no file there, and writes `<run>/index.json`: the head, base and merge base, the depth, its reasons, the checks and examples out of scope, the signals, the state flags and counts, no host prose. A refusal prints `prepare refused: <reason>`: say the review is inconclusive and why, and run `cleanup`.
3. **Claims** (Step 5.4), outside a triage run: read `<run>/behaviour/behaviour.json` and the title and body in `<run>/host/task.md`, and write `<run>/behaviour/claims.json` as [the claims file](../../terraform-module-reviewer/references/verification-ladder.md#the-claims-file) says; no claim, no file.
4. **`evidence <run>`**: runs the evidence commands of the depth, the table below, and prints each one's status with its seconds. At light and focused they run in order, and one that prints `depth: escalated to deep` adds the deep steps not yet run. At deep, where no step escalates, `schema` runs beside `verify`, which runs first and alone among the downloading steps, since its `init` has a fixed time limit and the laptop plan pass clears the files it leaves; then the chain `plan`, `skip-coverage`, `ladder` and `tests` run side by side.
5. **`handover <run>`**: writes `<run>/handover/task.md` and prints the workspace and task path.
6. **The reviewer**, as [Starting the Reviewer](#starting-the-reviewer) says.
7. **The assessment**, as [The Assessment](#the-assessment) says.
8. **`render <run> --assessment <file> --out <dir>`**: prints the render line, the body path and the identity line.
9. **Show and confirm** under Rule 1: the body file rendered as markdown, the target, the login and the event; for a render-only run, the clamp's reason beside it. After the write, `record`.
10. **`cleanup <run>`** ends every run, a refused or stopped one too.

## Commands per Depth

| Depth | After `prepare` and the claims |
|---|---|
| light | `verify`, `plan`, `ladder`, `handover` |
| focused | `schema`, `verify`, `plan`, `skip-coverage`, `ladder`, `handover` |
| deep | `schema`, `verify`, `plan`, `skip-coverage`, `ladder`, `handover` |
| triage | `handover` only, with no claims |

With a `non-hcl-dependency` trigger, `tests` joins every depth but triage, beside the others at deep. `handover` and `render` refuse until every step of the depth has run, naming the missing one.

## Commands

| Command | Reads | Writes and prints |
|---|---|---|
| `schema <run>` | `depth.json` | Fact sheets in `<run>/facts` from [schema-pass.sh](schema-pass.sh), whole at focused; at deep partial, with `missing.json` naming the types with no sheet, and `schema pass: deep ...` is a success; never run at light, nor when no `.tf`, `.tf.json` or `.hcl` file changed: `schema: not run, no .tf, .tf.json or .hcl file changed`, a done step for `handover`. The `schema pass: source` lines go into the record. It also writes the schema handoff for `mtf-facts`, bound to the head and the merge base, or says `schema: no handoff, <code>`. At focused a failure escalates: `schema: escalated to deep (reason <r>)`. At deep a failure leaves no sheets, and the reviewer reads pages |
| `verify <run> [--outside]` | The clone, `files.json` | `<run>/verify.json`, the default pass ([verify-pass.md](verify-pass.md)) in every example. A failed `validate` at light, or one new under the change at focused in any example, escalates. `--outside` re-runs the examples that ended `not run: environment`, only under the user's authorization in [github-io.md](github-io.md#allowed-commands) |
| `plan <run>` | The profile and role from `prepare` | The plan pass ([plan-pass.md](plan-pass.md)), runner or laptop mode, at focused and deep with a profile; then `<run>/coverage.json` at every depth. At light the unplanned reason is `plan pass skipped at light depth`; else [Steps Not Run](review-run-details.md#steps-not-run) |
| `tests <run>` | `behaviour.json`, the merge base | The test pass in the runner ([test-pass.md](test-pass.md)): `<run>/tests.json`, `tests: <result>`; no runner is `not run: no runner` |
| `evidence <run>` | The depth | Step 4's commands, then `evidence: depth <depth>, done (<n>s)` |
| `skip-coverage <run>` | `coverage.json`, the plan record | `<run>/skip-check.json` ([skip-coverage.md](skip-coverage.md)), only for gate, exception or design skips |
| `ladder <run>` | `behaviour.json`, `claims.json` | The ladder record at focused and deep ([ladder-pass.md](ladder-pass.md)), then the claims evaluation at every depth: `behaviour/run-behaviour.json` and `behaviour/record.txt`; `--not-run`: [Steps Not Run](review-run-details.md#steps-not-run) |
| `handover <run>` | Every output above | `<run>/handover/task.md`, `record.txt`, `change.diff` and the reviewer's [reference bundle](github-io.md#reference-bundle); `<run>/review/` for the reviewer's output. With an empty base the task states the new module shape and has no diff, `Diff:` or `Merge base:` line ([github-io.md](github-io.md#handover)) |
| `render <run> --assessment <file> --out <dir> [--findings <file>] [--summary <file>] [--standard] [--event <EVENT>] [--owner-wording]` | The reviewer's output, the run's files | The body, `findings.json`, `result.json`, `plan.json`, `carried.json` and `fix-plan.md` in `--out`, outside the run ([render-comment.sh](render-comment.sh)) |
| `record --out <dir> --review-id <id>` | The posted review, `plan.json` | The [post record](github-io.md#the-post-record) `prepare` reads back |
| `cleanup <run>` | Nothing | Deletes the run directory |
| `doctor` | This machine | A fix step per gap ([doctor.md](doctor.md)) |

## Starting the Reviewer

Start one subagent with the `terraform-module-reviewer` skill, read-only: it edits no file of the workspace and runs no command the reviewer skill does not allow. Its prompt is the workspace, the task and one reply line, `{workspace, task, reply}`: the workspace is the path `handover` prints; the task is the text of `<run>/handover/task.md`, whole and unchanged, or, when the file is over 100 KB and a prompt cannot carry it, one line that names its path and tells the reviewer to read it whole and carry it out as written; the reply line asks for the paths the task's `Output:` line names and a short summary only. The skill is the one the host loads by name, or the `SKILL.md` path of the skills checkout the user named for this run. Add nothing else: the task's own lines already carry the head revision, `Write short:`, `Depth:`, `Provider fact sheets:` when the schema pass gave sheets, `Schema handoff:` when it wrote one, `Diff:`, `Merge base:`, `Output:` and `References:` when it wrote the bundle, then the untrusted block with the prose and the verification record.

The `Output:` line names where the reviewer writes, all under `<run>/review/`: `findings.json`, the findings list with paths relative to the module root; `summary.txt`, its summary line; `facts-comparison.txt`, the facts engine note, which the render does not read; with an `Earlier review:` line, `earlier.json`, its judgments. Read nothing of its reply but those paths and the summary. When a STANDARD cap refuses the render, send the finding back to the same reviewer once with the render's message.

## The Assessment

The assessment is section 1 of the comment and the only text the model writes for it ([comment-format.md](comment-format.md#section-order)): what the change does and what matters in it, from the findings and the diff, never a finding of its own. Write it to a file outside the clone, such as `<run>/a.txt`. Printable ASCII, at most two short paragraphs and 700 characters, each line starting with a letter, a digit, a quote, an opening parenthesis or a code span in single backticks, with no list number, and no bold, HTML, image or math outside a code span. A `render` that refuses it writes nothing and names the line: write the assessment again and run `render` again. The COMPACT tier takes at most 350 characters in one paragraph; over a cap the render refuses and says which.

## Render and Confirm

`render` defaults `--findings` to `<run>/review/findings.json` and `--summary` to `<run>/review/summary.txt`, builds the run file, checks the depth binding, and runs render-comment.sh. It prints `rendered <verdict> (ladder rule <n>), proposed event <EVENT>, tier <TIER>`, the body path and the identity. When the login is the pull request author and the event is not `COMMENT`, it adds `clamp: own pull request, propose COMMENT in place of <EVENT>`, the self-authored row of [verdict.md](verdict.md#clamps): propose `COMMENT`. `result.json` keeps the event without that row, for an adapter ([render-output.md](render-output.md)). Text over a COMPACT cap renders STANDARD. Then Step 11 of [workflow.md](workflow.md#step-11) and Rule 1: show the body file, ask once, and post only on a confirmation that names the event.
