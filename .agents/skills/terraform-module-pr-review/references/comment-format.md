# Comment Format

> **Part of:** [terraform-module-pr-review](../SKILL.md)
> **Purpose:** What the rendered review comment contains, in what order, and the scan that runs before it is shown to anyone.

The body is destined for a public repository. Write it for the maintainer who will read it there, not for the person running the skill.

## Section Order

Fixed, so two runs are comparable and a reader knows where to look.

1. **Assessment.** One or two sentences addressed to the author: what the change does, whether it looks broadly right, and what class of thing is missing. Size it to the change, and to 700 characters at most in all, which the host render enforces: the verification and plan statements below are part of those characters, and the behaviour evidence line under the rationale is not repeated in the assessment. A one-line spelling fix gets one short sentence and no thanks for the effort. A large feature with real defects gets a sentence on whether the shape is right and one naming what is missing. Name the actual thing every time. Generic praise and boilerplate thanks tell the author nothing. The assessment may also say that `terraform validate` passed in the examples the change touches, but only with its provenance, in words such as "`terraform validate` passed with the providers this change declares", adding "in a separate job without credentials" when the results came from a host. A pass ran providers the head chose, so it is evidence, never proof ([verify-pass.md](verify-pass.md#limits)): never write an unqualified "verified", and never state a host's passing result as a fact about the code. Or the assessment may say that the examples were not verified and why, with the same reasons section 5 lists per directory: terraform was not installed, `init` failed, the environment stopped it (`not run: environment`: a plugin handshake, a sandbox or OS denial, or the network), `not run: command limit`, `not run: budget`, `not run: symbolic link`, `verification input refused`, `host results rejected: <reason>`, or `host verification did not run`. In a [triage](github-io.md#triage) run the assessment says nothing about verification: Step 5.5 did not run, and the triage line under the verdict covers it. When `validate` ran and only `plan` was skipped because no AWS profile was named, the assessment says so once for the whole run; section 5 lists the examples that were not planned. When a profile was named and the plan pass stopped at a gate, the assessment says once: ``a `plan` was not run: the plan pass stopped at a gate``, and names neither the gate nor the file. When it ended as another note, it says ``a `plan` was not run: the plan pass ended without a result``. When the plan pass planned some examples and stopped at a gate in others, the assessment may name the planned counts as below and says once, in words such as ``the other examples were not planned: the plan pass stopped at a gate``, naming neither the gate, the file nor the directories of the stopped examples; the class statement below never covers a stopped example. Section 5 lists no gate or note as a gap of its own: each example the pass did not plan is listed once, under its fixed reason from [verify-pass.md](verify-pass.md#plan-coverage), such as `plan gate G3`, which names the gate class, a host token, and never the file, the matched text or the hit. The assessment leaves the gate to section 5, which says it in fixed words. No kept line from a runner-mode plan pass, one whose record says `plan pass mode: runner` or carries plan evidence with no `plan pass mode:` line, appears anywhere in the body, whole or in part: not in the assessment, not in a finding summary, not in a Fix line. Such a pass ran the head's code with credentials, and a secret interleaved with text of that code's choosing passes the [leak scan](#leak-scan). When the plan pass planned an example, the assessment may name the counts on its kept `Plan:` summary line, such as `12 to add, 0 to change, 0 to destroy`, with the example's directory, and nothing else from the plan. It may also say, as a class, that the other examples the plan pass ran planned too, in words such as "the other examples the plan pass ran also planned", when the record has a `plan:` line for each of them and each is `planned` or `planned-no-changes`. An example with no `plan:` line in the record is not one the plan pass ran, and the statement never covers it. That statement names the class from the record's fixed `plan:` line, never a kept line, a count or a directory of those examples, as [plan-pass.md](plan-pass.md#what-crosses-to-the-reviewer) has a finding name the class.
2. **Verdict line.** The verdict from [verdict.md](verdict.md), in bold, with no `Verdict:` prefix, and, if a comment-only clamp applies, what it reduced the action to. A render-only clamp is never named in the body. It describes this run, not the change, and a body this run does not post can still reach the forge later, posted by hand or by a hosted adapter, where a line saying no action was proposed would be false. Its reason is shown beside the body where the run presents it, with the target, which satisfies [verdict.md](verdict.md#clamps)'s "say so next to the verdict" for a render-only run. Block reads `Changes requested before merge.`, or the `verdict-conflict` row of [Host Render Strings](#host-render-strings), `Rebase needed before merge.`, when a merge conflict alone blocks ([verdict.md](verdict.md#clamps)), changes suggested reads `Changes suggested.`, not approved reads `Not approved. A maintainer must check the points below before merge.`, approve reads `Good to merge.`, approve with nits reads `Good to merge, with nits.`, and hold for the next major reads `Breaking. Hold for the next major release.` The findings are still listed below it. On a closed or merged pull request the next line, in plain text, is the `clamp-closed` row of [Host Render Strings](#host-render-strings), `Comment only: this verdict describes a pull request that is no longer open.`, the closed or merged clamp of [verdict.md](verdict.md#clamps), in both tiers. In a [triage](github-io.md#triage) run a second line follows the verdict line, in plain text: `Triage only: the full review of this change has not run yet.` It is part of the body, since it describes what the review covered, and it appears only in a triage run.
3. **Rationale.** Two short sentences: the fact the verdict rests on, then the ladder rule that produced the verdict, in plain words and with its number. Nothing more: no new judgement, no praise, no summary of the change. When the behaviour step of [behaviour-pass.md](behaviour-pass.md) ran and a trigger or claim is refuted or not verified, or a trigger is over the cap, one more paragraph follows: the fixed `behaviour-evidence` line of [Host Render Strings](#host-render-strings), with the count of each trigger and claim state. A trigger judged by its example's plan is counted as that, in the `{judged}` slot, and not among those not verified; with none the slot is empty. Over-cap triggers are no classified trigger: the line ends with the `behaviour-evidence-capped` row, their count once, and they are one gap of rule 4 however many they are. When every trigger is verified, covered, inert or reported and every claim verified, the line is left out: it would say nothing a reader acts on. When an unverified trigger is a `non-hcl-dependency` and the accepted checks file holds at least one check run or commit status, the Checks signal gates it: it gets no `behaviour-trigger` row in section 5 and is no gap of rule 4 ([verdict.md](verdict.md#behaviour-evidence)). For the triggers so gated, and those the test pass marked tested, one more line follows, the `behaviour-untested` row of [Host Render Strings](#host-render-strings). When the run file's `tests` result of the test pass ([test-pass.md](test-pass.md)) is `passed <n>` or `failed <n>`, with `<n>` at least 1, the Python `non-hcl-dependency` triggers in its directory, unverified, are tested or refuted, and one more line follows: the `tests-passed` row, or the `tests-failed` row, with `{dir}` the tested directory, repository-relative, shown as [COMPACT sections](#compact-sections) shows names, `{count}` the number of tests and `{changes}` the number of triggers tested or refuted. A tested trigger gets no section 5 row and is no gap; a refuted one is a refuted state of rule 2. No line of the tests' own output reaches the body. An `error` or `not run` result adds no line and changes nothing.
4. **Findings.** Grouped by severity, CRITICAL first, then by rule as [Grouping Findings](#grouping-findings) defines, which keeps the order the reviewer returned them in. When the list holds more than 10 findings, some groups render collapsed, as [Collapsing Findings](#collapsing-findings) defines. A finding that shares its rule with no other finding of its severity is one line: `rule_id`, repository-relative path and line, then the summary. Under it, a nested `Fix:` line carries its `suggested_fix`, so a person or the maintainer skill can make the change from the comment alone. A finding with a null line shows the path alone. Findings are rendered whole here; a `review.check-not-run` finding is a finding and belongs in this section, not in the next one. The optional `source` and `confirmed_by` fields of [findings-schema.md](../../terraform-module-reviewer/references/findings-schema.md#optional-fields) are not rendered and do not split a group. A `review.tool-disputed` finding is the disputed note: it renders after every severity, under the bold label `Disputed tool findings`, in the forms [Grouping Findings](#grouping-findings) defines, and never under LOW, since the ladder does not read it ([verdict.md](verdict.md)). It is not counted toward the threshold of [Collapsing Findings](#collapsing-findings) and never collapses. The rationale never names it.
5. **Checks that could not run.** This skill's own degraded reads: thread resolution unknown, a file whose patch was unavailable, quoted prose truncated, and every example directory whose verification did not run, one line each with its reason: terraform was not installed, `init` failed, `not run: environment`, `not run: command limit`, `not run: budget`, `not run: symbolic link`, `verification input refused`, `host results rejected: <reason>` with `<reason>` one of the fixed words in [verify-pass.md](verify-pass.md#results-from-a-host), or `host verification did not run`. It also lists every example whose `validate` failed at the head and whose merge base re-run did not run, with `merge base not available`, `merge base not run: environment`, `merge base not run: command limit` or `merge base not run: budget`; that line names only the re-run, and the head's failure stays a result. After those, when the change is not inert, it lists every selected example the plan pass did not cover, grouped by its fixed reason from [verify-pass.md](verify-pass.md#plan-coverage), `no AWS profile named` among them, which means no profile was named; when one was and the plan pass gave no record, the host sets `plan pass did not run: refused` (it refused its input) or `plan pass did not run: failed` (any other failure) in its place: one `unplanned-group-one` or `unplanned-group-many` clause per reason, in the order of that reason list, with the count of its examples, and under it one `unplanned-name` line per example; a module with no example directory has the one `unplanned-no-examples` line instead, an unknown at rule 4 as well. One directory is enough; a run where the others verified still lists it. It also lists the behaviour evidence that did not verify ([behaviour-pass.md](behaviour-pass.md#the-run-object)): one line per trigger in state `unverifiable`, or, when more than five are, one line with their count per category, one line for the triggers over the classifier cap, one line per claim in state `unverifiable`, or the one line saying the behaviour step did not run and why. A trigger that is verified, covered by a plan or inert is not listed, and a refuted trigger or claim is not a gap: it blocks at rule 2. Each directory listed for one of these reasons is an unknown at [verdict.md](verdict.md#the-ladder) rule 4, so the verdict is not approved, unless it is in a yes class of [verdict.md](verdict.md#binary-resolution) or a rule above rule 4 fired, and so is each behaviour line. A plan pass note - a gate, the environment, needs input, the budget, output unrecognised, a plan pass that did not run or ended - is not a gap of its own and is never quoted ([plan-pass.md](plan-pass.md#what-crosses-to-the-reviewer)); the example it ended is listed once, as not planned, with the class as its reason. An inert change lists its examples that were not planned too, after the one `unplanned-inert` line (`unplanned-triggers-inert` when the change is inert only because every behaviour trigger is inert and no other rule 4 unknown is present, [verdict.md](verdict.md#the-ladder) rule 4; neither line, and no `unplanned-no-examples` row, when the only entry is `no example directory`), as information and not as gaps. When the run's skips are covered ([verdict.md](verdict.md#covered-safety-gate-skips)), one line per skipped example, `unplanned-covered` for a gate hit measured at the base or `unplanned-covered-downloaded` for one in a downloaded module, which the pull request cannot change and which is not measured at the base, then one `unplanned-covered-by` line per distinct witness (attribute, example and address), take the place of the reason clauses, as information and not as gaps, and the rationale ends with the `rationale-covered-one` or `rationale-covered-many` sentence. Covered skips leave no gap at all, so the section then holds only those lines, under the heading `### Examples not planned` in place of `### Checks that could not run`: under a verdict of approve with nits, no check is missing. When the module profile clears examples not planned of a change outside Terraform ([verdict.md](verdict.md#changes-outside-terraform)), the reason clauses stay and the `nonhcl-unreached-one` or `nonhcl-unreached-many` row follows them with the count of cleared examples; the section takes the heading `### Examples not planned` when no other example not planned is left. An example directory recorded as `not run: version bump only` is not a gap and is not listed here, and neither is anything about conversation comments: those go in section 8. Each says what could not be read and why. A `terraform plan` or `terraform validate` that ran and failed is a result, not a gap: it produced a finding, and it belongs in the findings section above. Only a check that never ran may be mentioned here. In a triage run Step 5.5 does not run, and nothing is listed for it: the triage line under the verdict covers it.
6. **Pull request state.** The four host signals, one line, only when one of them is failing or unknown, or mergeability is `not-applicable`, which a merged or closed pull request has and which is no unknown ([verdict.md](verdict.md#host-signals)). Also, whenever the review decision left out an earlier approval or request for changes by the posting login, one line naming it, first in the section, even when every signal passes. Use the review's own state and commit, and pick the tail by the proposed event, which is known at this step: the `own-review-replaced` row of [Host Render Strings](#host-render-strings) for `APPROVE` or `REQUEST_CHANGES`, the `own-review-stays` row for `COMMENT`, and the `own-review-kept` row for a `REQUEST_CHANGES` over our earlier request for changes whose record did not check out, `{state}` `changes requested` or `approved` and `{sha}` the 7-character short SHA. A `COMMENT` never replaces an earlier approval or request for changes, so the second tail is the true one there. If the user confirms a different event than the one proposed, render again with `--event <EVENT>` into a new output directory before the body is shown again, and post and record that body: section 6 and the Earlier review section then follow the confirmed event, so a confirmed `COMMENT` over our block carries the `own-review-stays` and `earlier-stands` lines and never the replace line, and `result.json` keeps the proposed event. The line keeps the posting user's earlier objection visible. When that earlier review requested changes, an `### Earlier review` section comes right before this one ([verdict.md](verdict.md#our-earlier-block)): with a record that checked out, the `earlier-intro` row, then a table with the header `| Earlier finding | Severity | Location | At this head |`, one row per blocking finding of the record, its id (a carried one, with `@` and the review that raised it, in a code span) and `rule_id`, its severity, its location and the reviewer's judgment (`earlier-resolved` with the head location, `earlier-partly`, `earlier-not-resolved` or `earlier-not-judged`), locations shown as [COMPACT sections](#compact-sections) shows names, then `earlier-all-resolved` when every one is resolved; with no such record, the `earlier-unchecked` row with its `earlier-reason-*` row. Under a proposed `COMMENT`, which never replaces the block, the section ends with `earlier-stands`, even when every finding is resolved and only another rule 7 cause kept `APPROVE` back. Under a `REQUEST_CHANGES` with no such record, it ends with `earlier-kept`: the new block carries the broken chain marker of [Our Earlier Block](verdict.md#our-earlier-block), so the earlier block stands and the two sections never say this review replaces it. Also, even when every signal passes, the related issues lines from [github-io.md](github-io.md#what-it-renders): one per open issue that merging would not close, naming the exact text to add, or the single line saying why the check did not run. They describe the pull request, not the code, and never explain the verdict. Also, even when every signal passes, when the accepted check runs file the task names ([host-pass.md](host-pass.md#check-runs-file)) has an `own_check_dropped` above 0, one line, exactly ``Checks: the host's own check `<name>` excluded.``, with `<name>` the file's `own_check`. Also, even when every signal passes, when that file has an `own_jobs_dropped` above 0, one line, exactly ``Checks: the jobs of the host's own workflow runs excluded.`` When that file has `own_jobs_unreadable` true, one line, exactly ``Checks: the host's own jobs could not be read.`` Per entry of that file's `jobless`, one line, exactly ``Checks: workflow `<file>` ended `<conclusion>` without starting a job, so its tests never ran and say nothing about this change.``, with `(unnamed)` and no code span when the file name is null. When `check` rejected that file, one line, exactly ``Checks: the host's check runs file was rejected.``
7. **Existing threads.** Only when a thread is known to be unresolved. One line each: the path, the line, and whether this run returned a finding at the same path and line. Never the thread's body. A path and a line match mechanically; whether a thread and a finding mean the same thing is a judgement, and this skill makes none.
8. **Conversation comments.** A few lines, only when a conversation or bot comment was considered, something was omitted, or a note applies. Considered means selected: handed to the reviewer as a `kind=conversation` item, or a `kind=bot` item for the bot line. It says how many were considered, then lists the omissions and notes from [github-io.md](github-io.md#omissions-and-notes) as their fixed strings, a counted omission as `<category>:<n>`: `Conversation comments considered: 2. Not considered: over-size:1, minimized-excluded:3. Notes: instruction-like-text-from-others:1.` Bot comments get their own line in the same shape, after it, only when a bot comment was considered or a `bot-` category applies: `Bot comments considered: 3. Not considered: bot-over-size:1.` The notes go on the first line only. The two classes share one fetch, so a whole-class omission omits both and is one line in place of both: `Conversation and bot comments not considered: fetch-failed.` A note with a count is listed only when the count is at least 1. Never a comment's body or its author. The line records what the review saw; it is not a gap and never explains the verdict. When the reviewer's summary line carries `review.quoted-claim-unverifiable:<n>` with `<n>` at least 1, the section also carries this line, after the first one when that one appears: `Claims quoted from the discussion and not confirmed from the code: <n>.` The count covers claims from every item kind, not only conversation comments. It is parsed like the counted notes, decimal digits alone or the line is dropped, and it alone is enough for the section to appear. It names no claim, no path and no author. When a host renders a judgment run whose reply gave no counts, none of the count notes and no claims line appears, and the section ends with the one line `Counts: not reported by the review run.`, which alone is enough for the section to appear; a count is never shown as 0 in their place.

A pull request body also carries the What to do section, between sections 3 and 4, as [What to Do](#what-to-do) defines. It keeps the section numbers above unchanged.

A run file with a `depth` key ([depth.md](depth.md)) adds the Review depth section between sections 5 and 6: the `depth-line` row with the depth and its reasons, each in a code span, then, when a check or an example is out of scope, the `depth-out-of-scope` row naming the checks out of scope, at light the plan pass, the ladder and the provider facts, and then the examples out of scope, the first 20 and `depth-more` with the count of the rest. Each is its own paragraph. An example out of scope is not listed in section 5 and is no unknown, nor, at light, an example not planned ([verdict.md](verdict.md#rule-4-per-depth)). A run file without the key renders no such section and nothing else changes.

A behaviour object with an undemonstrated trigger ([verdict.md](verdict.md#undemonstrated-features)) adds the Changes no example creates section between sections 5 and the Review depth section: one `undemonstrated-trigger` row per such trigger, with its file, line and category. It is information and no gap. A run file with a `profile` key adds the Profile section after the Review depth section: the `profile-line` row with the reviewer's profile label, `shipped:<id>` or `custom`, and its `profile_tree_sha256`, which the run checked against what it handed over ([github-io.md](github-io.md#handover)). In COMPACT the row is one more evidence note. A run file without the key renders no such section and nothing else changes.

A behaviour object with a covered trigger that adds or removes a resource ([verdict.md](verdict.md#added-resources)) adds the Resources added or removed section after the Changes no example creates section: one `added-trigger` row per such trigger, with its file, line and category.

A run file with `owner_decisions` ([verdict.md](verdict.md#owner-decisions)) adds the Decided by the owner section right after section 4, when a decision matches a finding: the `decided-intro` row, then, in the order of the findings, one `decided-finding` row per matched finding with its `rule_id`, location, severity and summary, and under it the fixed line of its rule in place of a Fix, `decided-record` for `scope.boundary` and `scope.new-submodule` and `decided-merge` for `scope.composition` and `scope.new-module`. `{choice}` is the `decided-choice-default` row, `kept as is`, unless the run opted in to the owner's wording, which then renders in a code span. A matched finding is not listed in section 4, which drops its heading when no other finding is left, and is no item of the What to do section. When the matched findings alone block and the event is `COMMENT`, the verdict line is the `verdict-decided` row, the rationale ends with the `rationale-decided` row, and the What to do section opens with `todo-lead-decided`. With a decided finding and an empty list the section does not render, whatever the event. A run file without the key, or with no decision that matches, renders no such section and nothing else changes.

A behaviour object with an identical trigger ([verdict.md](verdict.md#identical-plans)) adds the Changes the examples plan the same section after the Resources added or removed section: one `identical-trigger` row per such trigger, with its file, line, category and the examples the plan diff compared. It is information and no gap.

A behaviour object with a trigger judged by the example's plan ([verdict.md](verdict.md#terraform-floors-in-examples)) adds the Terraform floors in examples section after the Changes the examples plan the same section: one `example-floor-trigger` row per such trigger, with its file, line and example. It is information and no gap.

Sections 1 to 3 carry no heading: the assessment and the rationale are paragraphs and the verdict line is bold. The What to do section and sections 4 to 8 each open with a `###` heading naming the section: `### What to do`, `### Findings`, `### Decided by the owner`, `### Checks that could not run` (`### Examples not planned` when it holds covered skips only), `### Changes no example creates`, `### Resources added or removed`, `### Changes the examples plan the same`, `### Terraform floors in examples`, `### Review depth`, `### Profile`, `### Pull request state`, `### Existing threads`, `### Conversation comments`. An omitted section drops its heading too. Where a section above says one line, it means the content under that heading. Inside section 4 each severity is a bold label on its own line, not a heading.

Nothing else. No checklist outside the What to do section, no emoji, no closing pleasantry, no offer to make the change.

## Tiers

The host render chooses one of two layouts. Verification depth is the same in both: the tier reads the ladder's outcome, the findings, the trigger states and the rule 4 causes, never the size of the diff. The body is COMPACT only when every condition below holds, and STANDARD otherwise. `render-comment.sh --standard` forces STANDARD; nothing forces COMPACT. The script prints the tier on its last line.

1. The ladder lands at rule 4, 7 or 8, and no finding is MEDIUM or above. With covered skips ([verdict.md](verdict.md#covered-safety-gate-skips)) the body can be rule 7 with no finding at all, since rule 8 is then out of reach. The Checks signal is not `jobless` ([verdict.md](verdict.md#host-signals)): its maintainer item is in the What to do section, which COMPACT drops.
2. At most 3 findings count. A routed pre-existing finding, below, does not.
3. Every trigger is `verified`, `covered`, `inert` or `reported`, and no trigger is over the classifier cap.
4. The behaviour step ran.
5. No trigger has the category `provider-version-floor-change`, as its `category` or among its `also_categories`.
6. No group of [Grouping Findings](#grouping-findings) holds 3 or more counted findings.
7. Every rule 4 cause is in the cause table below. Covered skips are no cause. Any other unknown forces STANDARD: a triage run, a host signal that is unknown, a `review.*` finding, a `could_not_run` entry other than a cut of the description, a verification gap, an unverified trigger or claim, a behaviour step that did not run, an unresolved thread, or an example not planned for a reason outside the table.
8. No `review.tool-disputed` note is present, and the run file carries `examples`, the counts the verdict line states.
9. host.json names no earlier request for changes by the posting login: its Earlier review section has no COMPACT form.
10. No finding matches an owner decision: the Decided by the owner section has no COMPACT form.

STANDARD is the structure of [Section Order](#section-order) with its caps: the assessment 700 characters, a summary 500 and a fix 600. COMPACT has its own: the assessment 350 characters in one paragraph, a summary 200 and a fix 250, or 600 for a fix that starts with `needs decision:`. Nothing is cut. When every condition above holds but text is over a COMPACT cap, the body renders STANDARD instead, and the script prints one line before its last that names every offender, the assessment or a finding's id and field, each with its length and its limit: `rendered STANDARD, over the COMPACT limits: finding F-001 summary is 227 characters, limit 200`. Text over a STANDARD cap is refused, exit 2: one message names each finding, field, length and limit over it, `over the STANDARD limits: finding F-001 suggested_fix is 605 characters, limit 600; send the finding back to the reviewer`. The COMPACT caps of a finding are the [Length Targets](../../terraform-module-reviewer/references/findings-schema.md#length-targets) the handover states, so the reviewer writes to them by default; a finding over them is still valid.

### COMPACT sections

1. The assessment: effect first, any surprise in one clause, no `validate` or `plan` results.
2. The verdict line, host text: the bold verdict word; when a profile was named, `compact-validate-skipped` when an example was skipped as a version bump only, else `compact-validate-all` when every selected example passed `validate`, else `compact-validate-some`; with covered skips, the `compact-covered-one` or `compact-covered-many` sentence, its `-exception` form when every covered skip is a recorded exception, its `-design` form when every one is a design skip of reason `access-denied`, its `-refused` form when every one is a design skip of reason `refused-host`, and `compact-covered-mixed-many` when they are of more than one kind; at rule 4, `compact-not-checked` with one cause clause per cause, in table order, joined with `, `.
3. At rule 4 only, the action line: `compact-action` with one action clause per cause, in table order, the last after `, and `.
4. The findings: one `compact-finding` bullet each, in the order of the STANDARD findings section, with a `compact-fix` line under it. A finding with `source` tool, severity LOW and `predates_change` true, which says its rule fires on the base with the same subject, is routed: it renders as one `evidence-predates` line in the details block and does not count. A finding of any other severity renders here whatever its flag.
5. One collapsed details block, `evidence-summary`, when it holds a line: `evidence-not-planned` with the examples not planned (`evidence-not-planned-triggers-inert`, with the distinct reasons, when the change is inert only because every behaviour trigger is inert), or with covered skips, in its place, one line per skipped example, `evidence-covered`, `evidence-covered-downloaded`, `evidence-covered-exception`, `evidence-covered-design` or `evidence-covered-refused`, the last two with the reason token of the example's environment class, then one `evidence-covered-by` line per distinct witness; one line joining an `evidence-reported` sentence per reported trigger and `evidence-claims-one` or `evidence-claims-many`; the `evidence-predates` lines; then the depth lines of the Review depth section, the lines of sections 6 and 8 as list items.

The COMPACT body drops the rationale, the behaviour evidence line, the What to do section, the per-check list and the headings. Names the pull request controls, the example directories, the trigger locations and, in the covered lines, the gate hit's path, the witness example and the planned address, appear only in the details block: each is shown in a code span when every character is in `[A-Za-z0-9._/-]`, and as `name-withheld` otherwise, still counted. The names are sorted, at most three are listed, and `evidence-more` gives the count of the rest; the covered lines keep the order of `covered_skips`, a witness listed once however many skipped examples it covers, in the order it first appears, and an address is shown only when every character is in `[A-Za-z0-9_.-]`, at most 300. A trigger location is the trigger's file, repository-relative, with `:` and its line. The leak scan and the at-mention step run over the whole body, the details block included. findings.json lists the findings in the order the body shows them, the routed ones last.

### Cause table

The rule 4 causes a COMPACT body admits, in the order the verdict line and the action line take them. `{count}` is the number of examples not planned for the class, `{total}` the run file's `examples.count`, and `{cut}` the `omitted` bytes of host.json's `prose-truncated` entry with item `body`; 8000 is the body item cap of [github-io.md](github-io.md#caps).

| Cause | Verdict clause | Action clause |
|-------|----------------|---------------|
| A `prose-truncated` entry with item `body`: the description cut at the item cap | `cause-description` | `action-description` |
| Examples not planned for `plan gate G1`, `plan gate G2` or `plan gate G3`, the code-execution gates runner mode relaxes ([plan-pass.md](plan-pass.md)), after a laptop-mode pass | `cause-safety-gate` | `action-safety-gate-one` or `action-safety-gate-many` |
| Examples not planned for `plan gate G0`, which runner mode keeps, after a laptop-mode pass | `cause-file-gate` | `action-file-gate-one` or `action-file-gate-many` |
| Examples not planned for `no AWS profile named` | `cause-no-plan` | `action-no-plan` |

Covered skips are not in the table: they are no rule 4 cause at all, and the run lands at rule 7 or above it ([verdict.md](verdict.md#covered-safety-gate-skips)). A `prose-truncated` entry with item `title`, `thread` or `issue`, or with no item, is a cause outside the table. So is a finding whose `rule_id` is not in the rule registry ([verdict.md](verdict.md)), at any severity, so that its section 5 line renders. A gate hit is in the table only when the run file's `plan_mode` is `laptop`: runner mode still refuses what is left, so after a runner-mode pass, or with no `plan_mode`, it forces STANDARD, which gives no runner advice. Only the safety gate class takes the runner mode clause.

## A Commit Target

A commit target, from [github-io.md](github-io.md#commit-target), renders the same order with three sections gone and two changed. Sections 6, 7 and 8 do not render, headings included: a commit has no pull request state, no review threads, and no conversation comments read as input. Section 2 uses the commit verdict lines in [verdict.md](verdict.md#absent-host-signals), which say nothing about merging, and names no clamp: every clamp that reaches a commit is render-only, and a render-only clamp is shown beside the body, never in it. Section 5 can never carry a thread resolution line, since no thread is read. No What to do section renders, heading included: it is for a pull request only. The assessment is addressed to the commit's author. The leak scan below runs before the body is shown, exactly as for a pull request.

## A Repository Target

A repository target, defined in [verdict.md](verdict.md#absent-host-signals), renders as a commit target does, with one difference: section 6 renders as one line under the heading `### Repository state`, in place of the pull request state:

`No host signals: this reviews a whole repository at <short sha>, with no pull request or commit, so the verdict comes from the findings alone (ladder rules 0 to 2, 4 and 6 to 8).`

A commit comment sits on its commit, so where it appears says what it reviewed. A repository review has no such place, so the line says it instead, and says why no check result, thread or review decision appears. Sections 7 and 8 do not render. No What to do section renders either, as for a commit. Section 5 carries no thread resolution line. The assessment is addressed to the module's author. The run is render-only, so no clamp appears in the body. The leak scan and the at-mention step run as for a pull request.

## What to Do

A pull request body carries `### What to do` after the rationale and before `### Findings`. It lists what would change the verdict. It is a total function of the ladder rule that fired, the host signals, the number of unresolved threads, and each finding's severity, `rule_id`, count and location. It reads no summary and no fix, except that item 5 below searches each fix for one fixed phrase. It never rewords a finding or a fix. It does not render for approve, ladder rule 8, and never for a commit or a repository target. It never collapses, and [Collapsing Findings](#collapsing-findings) does not count it.

At rule 4 it also does not render when its list would hold only `todo-optional-*` items and the `todo-gaps-*` line: the findings are in section 4 and the unknowns in section 5 already. In its place the `compact-action` line follows the verdict line, built from the [Cause Table](#cause-table) as COMPACT builds it. When a rule 4 cause is outside that table, it has no action clause, and no action line renders.

A finding the owner decided ([verdict.md](verdict.md#owner-decisions)) forms no group here and is no item: nobody is asked for it again. When such findings alone block and the event is `COMMENT`, the lead is `todo-lead-decided` and the list holds only items 4 and 5. Whenever a finding is decided and the list holds no item, the section does not render: a decided finding beside an unknown, for one, leaves nothing to ask the author for, and the unknown is in sections 5 and 6.

A blocking group is a group of [Grouping Findings](#grouping-findings) whose severity is CRITICAL, HIGH or MEDIUM, whatever ladder rule fired. The disputed note forms no group here, and neither does a `review.*` rule, at any severity: those findings say how far the review reached, which the author cannot act on. They stay in section 4, and rule 4 counts them in item 6.

The section opens with one lead sentence chosen by the ladder rule, then one list. The leads are rows of [Host Render Strings](#host-render-strings): `todo-lead-block` for rules 1, 2, 3, 5 and 6, or `todo-lead-closed` in its place when the pull request is closed and not merged, since only a reopened one can merge, `todo-lead-4` for rule 4, `todo-lead-7` for rule 7, or `todo-lead-7-jobless` in its place when the list holds a `todo-checks-jobless-*` item, and `todo-lead-0` for rule 0. The items follow in this order, each from its row of that table:

1. The host signals: `todo-checks` when the Checks signal fails, `todo-mergeability` when Mergeability fails, or `todo-rebase` when a merge conflict alone blocks, and `todo-review-decision` when the Review decision fails. Then, at any rule, when the accepted checks file has a `jobless` entry, `todo-checks-jobless-one` for one entry or `todo-checks-jobless-many` for more, `{workflows}` each entry's file name in a code span, or `(unnamed)`, joined with `, `: a workflow that never started a job is the maintainer's to approve or re-run, not the author's to fix.
2. The open threads, when at least one is unresolved: `todo-threads-one` for one, `todo-threads-many` for more.
3. The blocking groups, in the order of the findings: `todo-fix-one` for a group of one finding, `todo-fix-many` for more. A group whose every finding has the `file` `.`, a finding on the module or the description with no file to apply a Fix in, takes `todo-fix-root-one` or `todo-fix-root-many` instead, whatever the module root prefix. Under rule 0 a group whose `rule_id` starts with `compat.` takes `todo-compat-one` or `todo-compat-many` instead, unless its rule is `compat.claim-contradicts-analysis` or every finding is at `.`: the description has no compatibility to restore, so those take `todo-fix-root-*` or `todo-fix-*`. Then, when no `claim.*` finding at HIGH or above words it, one `todo-refuted` item per trigger the behaviour evidence refutes, with `{location}` and `{category}` as in section 5.
4. The LOW groups, in the order of the findings, in every verdict with a LOW finding: `todo-optional-one` and `todo-optional-many`.
5. Generated documentation: `todo-generated`, once, when a fix names generated content, as below.
6. Rule 4 only: `todo-triage` in a triage run. Then `todo-checks-unknown`, unless item 1 holds a `todo-checks-jobless-*` item, `todo-threads-unknown`, `todo-review-decision-unknown` and `todo-mergeability-unknown`, each when its signal is unknown. Then `todo-gaps-one` or `todo-gaps-many` when its `{count}` is above 0. It counts every `review.*` finding but the disputed note, every `could_not_run` entry but `thread-resolution-unknown`, which `todo-threads-unknown` covers, every example directory that did not verify and, for a change that is not inert, every example not planned, those past the first 100 included, and each unverified trigger and claim, the triggers over the cap once however many they are, a behaviour step that did not run, once, and each finding at MEDIUM or above whose `rule_id` is not in the rule registry, which gets no item of its own.

An item opens with `- [ ] ` on items 1 and 2, on item 3 except a `todo-compat-*` one, and on item 5 when items 1 to 3 hold at least one `- [ ] ` item. Every other item opens with `- `.

In items 3 and 4, `{rule_id}` is the group's rule and `{count}` the number of its findings. `{locations}` lists every location of the group, its entries expanded in order, each in its own code span as section 4 writes it, separated by a comma and a space. A null line shows the path alone. Past eight locations, the first eight are listed and `todo-more` follows with the count of the rest.

Item 5 searches the `suggested_fix` of every finding, less the findings the owner decided, whose Fix is not shown, for the fixed phrase `Generated content made stale:` of the [Suggested Fix Contract](../../terraform-module-reviewer/references/findings-schema.md#suggested-fix-contract). An occurrence is suppressed when the text after its colon is one space and a lowercase `none`, then a period, a comma or the end of the fix. The item renders when at least one occurrence is not suppressed. So `none`, `none.` and `none, the directory has no README.md.` add nothing, while `None`, `none of` and `nonempty` add the item.

The ladder makes four things hold, which the renderer does not check and `tests/render-comment-test.sh` does: every block verdict and rule 5 have a `- [ ] ` item, rule 7 has only LOW findings, rule 8 has no finding open, and rule 0 has a `compat.*` group. The first has two exceptions: a block whose only CRITICAL, HIGH or MEDIUM findings carry a `review.*` rule, such as `review.untrusted-instruction` or `review.path-missing`, has no item, and the section is its lead alone; and a block whose blocking findings the owner all decided has no `- [ ] ` item either, and no section when its list is empty.

## Grouping Findings

A large change returns one rule many times, once per file or per line. One line per finding repeats the `rule_id` and buries the findings that differ. Grouping folds the repeats. It is a total function of the reviewer's findings list: the same list always renders the same lines, and nothing outside the list is read.

It runs after the verdict is computed and changes neither the verdict nor the finding set. The verdict is computed from the list, never from the render, and every finding appears in the render exactly once, at its own location.

Within one severity:

1. Findings with the same `rule_id` form one group. Groups are ordered by the position of their first finding in the reviewer's order.
2. Inside a group, findings whose summaries are identical byte for byte, and whose `suggested_fix` values are too, form one entry. An entry lists the location of each of its findings, `path:line` or the path alone for a null line, each in its own code span, separated by a comma and a space, in the reviewer's order. Entries are ordered by their first finding.
3. A group of one finding renders as one line: ``- `rule_id` - <location> - <summary>``.
4. A group of several findings and one entry renders as one line: ``- `rule_id` (<n>) - <locations> - <summary>``, where `<n>` is the number of findings in the group.
5. A group with several entries renders as ``- `rule_id` (<n>):``, then one nested line per entry, indented two spaces: `  - <locations> - <summary>`.
6. Every entry's line is followed by its Fix line, one level deeper: `  - Fix: <suggested_fix>` under a line of rule 3 or 4, and `    - Fix: <suggested_fix>` under a nested entry of rule 5. It is a list item of its own so that it renders on its own line; an indented line of plain text would join the summary's paragraph. Rules 7 and 8 are the exceptions.
7. A group of rule 5 with three or more entries, and fixes that rule 8 does not cover, keeps its entry lines and moves their Fix lines into one block under the group: a blank line, `<details><summary>Fix for each location (<n>)</summary>`, a blank line, one line per entry in entry order, `- <locations> - Fix: <suggested_fix>`, a blank line, then `</details>`. `<n>` is the number of findings in the group, and the summary text is the `fix-fold` row of [Host Render Strings](#host-render-strings). A blank line separates the block from what follows. A group of one or two entries keeps its nested Fix lines. So does any group where a summary, a `suggested_fix` or a location contains `<details` or `</details` in any case, or a newline, since that text could close the block early or open another.
8. A group of rule 5 whose entries all have the same `suggested_fix`, byte for byte, prints that fix once. Its entry lines carry no Fix line, and one line follows them at the entry level: `  - Fix for each location above: <suggested_fix>`, the `fix-shared` row of [Host Render Strings](#host-render-strings). It takes the place of the nested Fix lines of rule 6 and the Fix block of rule 7, whatever the number of entries. When one entry's fix differs in any character, rules 6 and 7 apply as written.

In these forms the separators are a space, a hyphen and a space, `<locations>` is the entry's list from rule 2, `<summary>` is the reviewer's summary and `<suggested_fix>` is the reviewer's `suggested_fix`, both in the reviewer's words and printed as [model text](#model-text), a `needs decision:` or `no code change:` prefix included. The prefix is what tells a reader, and the maintainer skill, that a person has to choose or that no file changes.

Nothing else merges. Findings of different severities never share a line. Summaries that differ in any character stay apart, and so do identical summaries whose fixes differ, and each is shown in full: none is shortened, reworded, or picked over another. Deciding that two summaries mean the same thing would be a judgement, and this skill makes none. A summary that names its own path therefore never merges with its siblings. That costs length and keeps every rendered word the reviewer's.

Grouping removes repetition, not words. Most of the length of a large review is in the summaries, which are the reviewer's and keep their words.

### Example: pull request 410

The first render of terraform-aws-modules/terraform-aws-s3-bucket pull request 410 listed 30 findings (3 HIGH, 16 MEDIUM, 11 LOW), one line each, in a body of about 8 KB. The verdict was block at ladder rule 2 and stays block: grouping reads the same 30 findings and the verdict never reads the render. Counts for the list lines of each section, severity label excluded:

| Section | Findings | Lines before | Lines after, top level / total | Bytes before | Bytes after |
|---|---|---|---|---|---|
| HIGH | 3 | 3 | 2 / 4 | 1239 | 1213 |
| MEDIUM | 16 | 16 | 8 / 19 | 4196 | 3988 |
| LOW | 11 | 11 | 5 / 9 | 2080 | 1544 |

This example and the collapsed one below record run 1's render as measured, before the Fix line existed. That run kept no `suggested_fix`, so their Fix lines are left out rather than written after the fact, and so are the Fix blocks of grouping rule 7, which hold only Fix lines. Run 1 also predates the [What to Do](#what-to-do) section, so the collapsed body has none, and the counts are that render's. [Example: Fix lines](#example-fix-lines) shows the line itself.

`compat.provider-floor-raised` shows both forms of merge. Five of its six findings carry the same summary and become one entry with five locations. The sixth, at `versions.tf:7`, words its summary differently and stays a separate entry. `structure.comment-unsourced` has five findings and five different summaries, so it gains one line and loses four repeated `rule_id` values, and every summary stays.

Before, MEDIUM and LOW as rendered:

```markdown
**MEDIUM**

- `review.check-not-run` - `.` - Check B, and Check A's comparison at the old floor 6.42, did not run on `aws_s3_bucket`, `aws_s3_directory_bucket`, `aws_s3_bucket_analytics_configuration` and the root's `aws_caller_identity`, `aws_partition` and `aws_region` data sources, because their schemas were not fetched in this run.
- `review.check-not-run` - `examples/file-system` - Check B did not run on the `aws_availability_zones` data source, because its schema was not fetched in this run.
- `structure.comment-unsourced` - `examples/file-system/main.tf:125` - The comment that file data is always served from S3 asserts service behaviour with no link to an official source and no date.
- `structure.copied-content-unattributed` - `examples/file-system/main.tf:260` - The literal service principal `lambda.amazonaws.com` at line 260 and the `s3files:ClientRootAccess` statement at line 289 carry no comment naming a source URL and a date.
- `examples.feature-undemonstrated` - `examples/file-system/main.tf` - `aws_iam_role_policy_attachment` and `aws_vpc_security_group_egress_rule` in `modules/file-system` are created by no example, because no example sets `iam_role_policies` or any egress rule.
- `structure.comment-unsourced` - `main.tf:1579` - The comment that S3 Files supports general purpose buckets only asserts a service limitation with no link to an official source and no date.
- `review.check-not-run` - `modules/file-system` - Check B, and Check A's comparison at the old floor 6.42, did not run on `aws_iam_role`, `aws_iam_role_policy`, `aws_iam_role_policy_attachment`, `aws_security_group`, `aws_vpc_security_group_ingress_rule`, `aws_vpc_security_group_egress_rule`, the `aws_service_principal`, `aws_caller_identity`, `aws_partition` and `aws_region` data sources, or on four `aws_s3files_*` types at 6.42, because those schemas were not fetched in this run.
- `scope.new-submodule` - `modules/file-system` - The new directory `modules/file-system` manages `aws_s3files_file_system`, `aws_s3files_mount_target`, `aws_s3files_access_point`, `aws_s3files_file_system_policy` and `aws_s3files_synchronization_configuration`, which are neither adjunct types nor allowed by a `docs/SCOPE.md`, since the base has none.
- `structure.comment-unsourced` - `modules/file-system/main.tf:59` - New comments at lines 59, 78, 91, 219, 302, 346, 551 and 590 assert service behaviour, such as directory buckets being unsupported, the default VPC fallback and AWS rejecting an empty policy, with no link to an official source and no date.
- `structure.copied-content-unattributed` - `modules/file-system/main.tf:153` - The role's permissions document reproduces AWS's published inline policy, including the `DO-NOT-DELETE-S3-Files*` rule name, and the comment at line 258 names the source URL but no date.
- `coverage.attribute-not-output` - `modules/file-system/outputs.tf` - No output exposes `aws_s3files_synchronization_configuration`, so its computed `latest_version_number` is unreachable to callers.
- `structure.comment-unsourced` - `modules/file-system/variables.tf:80` - Comments at lines 80 and 379 assert service behaviour, that S3 Files checks role permissions at creation and that the API takes exactly one expiration rule, with no source and no date; the provider documents `expiration_data_rule` as Optional at 6.44.0 and 6.66.0.
- `structure.flag-polarity` - `modules/file-system/variables.tf:334` - `create_policy` is a new `create_*` boolean that defaults to `false`.
- `review.check-not-run` - `modules/table-bucket` - Check A's reading of the changed default `resources` in the table bucket policy did not use the `aws_s3tables_table_bucket` schema, because it was not fetched in this run.
- `structure.comment-unsourced` - `variables.tf:799` - Comments in the `file_systems` type at lines 799 and 924 assert service behaviour with no link to an official source and no date.
- `structure.passthrough-field-drift` - `variables.tf:850` - The `mount_targets` object in `file_systems` has no `security_groups` attribute, while `modules/file-system/variables.tf:183` declares `security_groups` on each mount target, so no root caller can set security groups per mount target.

**LOW**

- `coverage.enum-value-unknown` - `examples/file-system/main.tf:76` - `trigger = "ON_DIRECTORY_FIRST_ACCESS"` at lines 76 and 129 is outside the documented value set `ON_FILE_ACCESS` at 6.44.0 and 6.66.0; either the example or the provider documentation is stale.
- `examples.argument-undemonstrated` - `examples/file-system/main.tf` - No example sets several new `file_systems` attributes, for example `kms_key_id`, `accept_bucket_warning`, `iam_role_kms_key_arns` and `create_iam_role = false`.
- `compat.provider-floor-raised` - `modules/account-public-access/versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44, and this directory uses nothing new.
- `structure.argument-order` - `modules/file-system/main.tf:37` - `tags` precedes the `dynamic "timeouts"` block in `aws_s3files_file_system.this` and, at line 437, in `aws_s3files_access_point.this`.
- `profile.unrelated-change-bundled` - `modules/notification/main.tf:1` - Under a `feat` title, `data "aws_partition" "this"` gains a `count` in a directory that takes no part in the file system feature.
- `compat.provider-floor-raised` - `modules/notification/versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44, and this directory uses nothing new.
- `compat.provider-floor-raised` - `modules/object/versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44, and this directory uses nothing new.
- `profile.unrelated-change-bundled` - `modules/table-bucket/main.tf:32` - Under a `feat` title, the default `resources` of the table bucket policy changes in a directory that takes no part in the file system feature.
- `compat.provider-floor-raised` - `modules/table-bucket/versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44, and this directory uses nothing new.
- `compat.provider-floor-raised` - `modules/vectors/versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44, and this directory uses nothing new.
- `compat.provider-floor-raised` - `versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44; every `aws_s3files_*` type the change uses already exists at 6.42.
```

After, the same findings grouped:

```markdown
**MEDIUM**

- `review.check-not-run` (4):
  - `.` - Check B, and Check A's comparison at the old floor 6.42, did not run on `aws_s3_bucket`, `aws_s3_directory_bucket`, `aws_s3_bucket_analytics_configuration` and the root's `aws_caller_identity`, `aws_partition` and `aws_region` data sources, because their schemas were not fetched in this run.
  - `examples/file-system` - Check B did not run on the `aws_availability_zones` data source, because its schema was not fetched in this run.
  - `modules/file-system` - Check B, and Check A's comparison at the old floor 6.42, did not run on `aws_iam_role`, `aws_iam_role_policy`, `aws_iam_role_policy_attachment`, `aws_security_group`, `aws_vpc_security_group_ingress_rule`, `aws_vpc_security_group_egress_rule`, the `aws_service_principal`, `aws_caller_identity`, `aws_partition` and `aws_region` data sources, or on four `aws_s3files_*` types at 6.42, because those schemas were not fetched in this run.
  - `modules/table-bucket` - Check A's reading of the changed default `resources` in the table bucket policy did not use the `aws_s3tables_table_bucket` schema, because it was not fetched in this run.
- `structure.comment-unsourced` (5):
  - `examples/file-system/main.tf:125` - The comment that file data is always served from S3 asserts service behaviour with no link to an official source and no date.
  - `main.tf:1579` - The comment that S3 Files supports general purpose buckets only asserts a service limitation with no link to an official source and no date.
  - `modules/file-system/main.tf:59` - New comments at lines 59, 78, 91, 219, 302, 346, 551 and 590 assert service behaviour, such as directory buckets being unsupported, the default VPC fallback and AWS rejecting an empty policy, with no link to an official source and no date.
  - `modules/file-system/variables.tf:80` - Comments at lines 80 and 379 assert service behaviour, that S3 Files checks role permissions at creation and that the API takes exactly one expiration rule, with no source and no date; the provider documents `expiration_data_rule` as Optional at 6.44.0 and 6.66.0.
  - `variables.tf:799` - Comments in the `file_systems` type at lines 799 and 924 assert service behaviour with no link to an official source and no date.
- `structure.copied-content-unattributed` (2):
  - `examples/file-system/main.tf:260` - The literal service principal `lambda.amazonaws.com` at line 260 and the `s3files:ClientRootAccess` statement at line 289 carry no comment naming a source URL and a date.
  - `modules/file-system/main.tf:153` - The role's permissions document reproduces AWS's published inline policy, including the `DO-NOT-DELETE-S3-Files*` rule name, and the comment at line 258 names the source URL but no date.
- `examples.feature-undemonstrated` - `examples/file-system/main.tf` - `aws_iam_role_policy_attachment` and `aws_vpc_security_group_egress_rule` in `modules/file-system` are created by no example, because no example sets `iam_role_policies` or any egress rule.
- `scope.new-submodule` - `modules/file-system` - The new directory `modules/file-system` manages `aws_s3files_file_system`, `aws_s3files_mount_target`, `aws_s3files_access_point`, `aws_s3files_file_system_policy` and `aws_s3files_synchronization_configuration`, which are neither adjunct types nor allowed by a `docs/SCOPE.md`, since the base has none.
- `coverage.attribute-not-output` - `modules/file-system/outputs.tf` - No output exposes `aws_s3files_synchronization_configuration`, so its computed `latest_version_number` is unreachable to callers.
- `structure.flag-polarity` - `modules/file-system/variables.tf:334` - `create_policy` is a new `create_*` boolean that defaults to `false`.
- `structure.passthrough-field-drift` - `variables.tf:850` - The `mount_targets` object in `file_systems` has no `security_groups` attribute, while `modules/file-system/variables.tf:183` declares `security_groups` on each mount target, so no root caller can set security groups per mount target.

**LOW**

- `coverage.enum-value-unknown` - `examples/file-system/main.tf:76` - `trigger = "ON_DIRECTORY_FIRST_ACCESS"` at lines 76 and 129 is outside the documented value set `ON_FILE_ACCESS` at 6.44.0 and 6.66.0; either the example or the provider documentation is stale.
- `examples.argument-undemonstrated` - `examples/file-system/main.tf` - No example sets several new `file_systems` attributes, for example `kms_key_id`, `accept_bucket_warning`, `iam_role_kms_key_arns` and `create_iam_role = false`.
- `compat.provider-floor-raised` (6):
  - `modules/account-public-access/versions.tf:7`, `modules/notification/versions.tf:7`, `modules/object/versions.tf:7`, `modules/table-bucket/versions.tf:7`, `modules/vectors/versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44, and this directory uses nothing new.
  - `versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44; every `aws_s3files_*` type the change uses already exists at 6.42.
- `structure.argument-order` - `modules/file-system/main.tf:37` - `tags` precedes the `dynamic "timeouts"` block in `aws_s3files_file_system.this` and, at line 437, in `aws_s3files_access_point.this`.
- `profile.unrelated-change-bundled` (2):
  - `modules/notification/main.tf:1` - Under a `feat` title, `data "aws_partition" "this"` gains a `count` in a directory that takes no part in the file system feature.
  - `modules/table-bucket/main.tf:32` - Under a `feat` title, the default `resources` of the table bucket policy changes in a directory that takes no part in the file system feature.
```

### Example: Fix lines

From a review of a new module contribution, five of its findings, rendered with their Fix lines. The two `scope.profile-file` findings share a fix and not a summary, so they stay two entries of one group, and by grouping rule 8 the fix they share is printed once, under both. Every fix is the reviewer's text as returned, from before the [Suggested Fix Contract](../../terraform-module-reviewer/references/findings-schema.md#suggested-fix-contract), so the flag-polarity fix offers two changes without the `needs decision:` prefix the contract now asks for. The render shows a fix as it is and never rewrites it.

```markdown
**HIGH**

- `scope.profile-file` (2):
  - `.github/workflows/security.yml` - New workflow file running Trivy, Checkov and Gitleaks; the profile's workflow set is exactly the five templates.
  - `.github/workflows/test.yml` - New workflow file running Terraform native tests; the profile's workflow set is exactly the five templates.
  - Fix for each location above: Remove the workflow.

**MEDIUM**

- `coverage.attribute-not-output` - `outputs.tf` - No output exposes the created role's `unique_id`, a stable computed attribute of `aws_iam_role`.
  - Fix: Add an `iam_role_unique_id` output with a `try()` fallback.
- `structure.flag-polarity` - `variables.tf:200` - `create_air_gapped_vault` is a `create_*` boolean that defaults to `false`.
  - Fix: Rename it to `enable_air_gapped_vault`, since the air-gapped vault is opt in, or default it to `true`.

**LOW**

- `structure.comment-redundant` - `main.tf:7` - The comment at line 7 restates the conditional on the next line.
  - Fix: Remove the comment.
```

## Collapsing Findings

Grouping still leaves a large review long, because the length is in the summaries. Collapsing keeps every CRITICAL and HIGH finding on screen and folds the rest under one line per rule that a reader can open. It is a total function of the reviewer's findings list and of the ladder rule that produced the verdict, which it reads and never changes. It runs after grouping and changes neither the verdict nor the finding set: every finding is still in the body, and the verdict is computed from the list, never from the render.

It applies only when the list holds more than 10 findings. A `review.tool-disputed` finding is not counted, and no rule below applies to it: it always renders in full under its own label, as [Section Order](#section-order) section 4 says. At 10 or fewer, every group renders in full as [Grouping Findings](#grouping-findings) defines.

Above 10, the first of these rules that matches decides how a group renders:

1. In full, when its severity is CRITICAL or HIGH.
2. When its `rule_id` is `review.check-not-run`: in full if the verdict came from ladder rule 4, collapsed otherwise. Under rule 4 these findings may be why the review is not approved, and the reader needs them on screen. Otherwise they describe how far the review could reach, which the change's author cannot act on.
3. In full, when its severity is the highest present in the list. Those findings produced the verdict.
4. Collapsed.

A group in full keeps the Fix block of [Grouping Findings](#grouping-findings) rule 7, or the one Fix line of rule 8. A collapsed group renders as a block:

```markdown
<details><summary><code>rule_id</code> (<n>)</summary>

- <locations> - <summary>
  - Fix: <suggested_fix>

</details>
```

The block holds one `- <locations> - <summary>` line per entry of the group, built as grouping rule 2 builds entries, each followed by its Fix line, so collapsing hides a fix only until the block is opened; when grouping rule 8 covers the group, the entry lines carry no Fix line and one `- Fix for each location above: <suggested_fix>` line follows them, and `<n>` is the number of findings in the group, 1 included. The summary element uses a `<code>` element, not backticks, because the host does not render Markdown inside it. The blank line after the `<summary>` line and the one before `</details>` are required for the lines between them to render as a list. Groups in one severity are separated by one blank line. The severity label stays visible above its groups, collapsed or not.

Collapsed means hidden until opened, not removed. The leak scan and the at-mention step run over the whole body, collapsed blocks and Fix lines included.

### Example: pull request 410 collapsed

Run 1 listed 30 findings, so collapsing applies. HIGH is the highest severity present, so the three HIGH findings stay in full, the four `review.check-not-run` findings fold under one line, and every other MEDIUM and LOW group folds under its own line. The verdict is still block at ladder rule 2.

Counts for the whole body. Visible lines are the non-blank Markdown lines outside a `<details>` block, each `<summary>` line counted once. Visible bytes are the bytes of the body less the lines a `<details>` block hides.

| Render | Bytes | Visible lines | Visible bytes |
|---|---|---|---|
| Run 1 as rendered | 8251 | 39 | 8251 |
| Grouped | 7481 | 41 | 7481 |
| Grouped and collapsed | 8139 | 26 | 2918 |

Run 1's MEDIUM and LOW sections as rendered are in the grouping example above. Its HIGH section is the same three findings one line each, and every other part of its body is the same text as below. After, the whole body:

```markdown
The change adds Amazon S3 Files support through a new `modules/file-system` submodule and the root `file_systems` input, and the overall shape looks right. What is missing: the new example cannot plan because one access point has no POSIX user, and two documented behaviours have no code behind them. A file system policy built only from source documents is rejected, and setting `security_groups` does not stop a security group being created. `examples/file-system` passed `terraform init` and `terraform validate`; no `plan` was run.

**Changes requested before merge.**

Three HIGH findings are open. Any HIGH finding blocks merge (ladder rule 2).

### Findings

**HIGH**

- `examples.example-broken` - `examples/file-system/main.tf:111` - Access point `reports` in the `agents` file system sets no `posix_user`, which `aws_s3files_access_point` marks Required at 6.44.0 and 6.66.0, so the module renders no `posix_user` block and the example cannot plan. `terraform validate` passed because it does not expand the `dynamic` block; this conclusion is read from the files and the provider documentation, not verified by a plan.
- `structure.docs-contradict-code` (2):
  - `modules/file-system/main.tf:593` - `source_policy_documents` and `override_policy_documents` are documented as merged into the file system policy, but the precondition counts only the `statement` blocks of `data.aws_iam_policy_document.policy`, which never include merged documents, so `create_policy = true` with only those inputs fails at plan.
  - `variables.tf:939` - The `create_file_system_security_group` description says a file system that sets its own `security_groups` never creates a group, but `create_security_group` is forwarded without reading `security_groups`, so a group is still created, and the `security_group_vpc_id` precondition at `modules/file-system/main.tf:348` fails when no VPC is set.

**MEDIUM**

<details><summary><code>review.check-not-run</code> (4)</summary>

- `.` - Check B, and Check A's comparison at the old floor 6.42, did not run on `aws_s3_bucket`, `aws_s3_directory_bucket`, `aws_s3_bucket_analytics_configuration` and the root's `aws_caller_identity`, `aws_partition` and `aws_region` data sources, because their schemas were not fetched in this run.
- `examples/file-system` - Check B did not run on the `aws_availability_zones` data source, because its schema was not fetched in this run.
- `modules/file-system` - Check B, and Check A's comparison at the old floor 6.42, did not run on `aws_iam_role`, `aws_iam_role_policy`, `aws_iam_role_policy_attachment`, `aws_security_group`, `aws_vpc_security_group_ingress_rule`, `aws_vpc_security_group_egress_rule`, the `aws_service_principal`, `aws_caller_identity`, `aws_partition` and `aws_region` data sources, or on four `aws_s3files_*` types at 6.42, because those schemas were not fetched in this run.
- `modules/table-bucket` - Check A's reading of the changed default `resources` in the table bucket policy did not use the `aws_s3tables_table_bucket` schema, because it was not fetched in this run.

</details>

<details><summary><code>structure.comment-unsourced</code> (5)</summary>

- `examples/file-system/main.tf:125` - The comment that file data is always served from S3 asserts service behaviour with no link to an official source and no date.
- `main.tf:1579` - The comment that S3 Files supports general purpose buckets only asserts a service limitation with no link to an official source and no date.
- `modules/file-system/main.tf:59` - New comments at lines 59, 78, 91, 219, 302, 346, 551 and 590 assert service behaviour, such as directory buckets being unsupported, the default VPC fallback and AWS rejecting an empty policy, with no link to an official source and no date.
- `modules/file-system/variables.tf:80` - Comments at lines 80 and 379 assert service behaviour, that S3 Files checks role permissions at creation and that the API takes exactly one expiration rule, with no source and no date; the provider documents `expiration_data_rule` as Optional at 6.44.0 and 6.66.0.
- `variables.tf:799` - Comments in the `file_systems` type at lines 799 and 924 assert service behaviour with no link to an official source and no date.

</details>

<details><summary><code>structure.copied-content-unattributed</code> (2)</summary>

- `examples/file-system/main.tf:260` - The literal service principal `lambda.amazonaws.com` at line 260 and the `s3files:ClientRootAccess` statement at line 289 carry no comment naming a source URL and a date.
- `modules/file-system/main.tf:153` - The role's permissions document reproduces AWS's published inline policy, including the `DO-NOT-DELETE-S3-Files*` rule name, and the comment at line 258 names the source URL but no date.

</details>

<details><summary><code>examples.feature-undemonstrated</code> (1)</summary>

- `examples/file-system/main.tf` - `aws_iam_role_policy_attachment` and `aws_vpc_security_group_egress_rule` in `modules/file-system` are created by no example, because no example sets `iam_role_policies` or any egress rule.

</details>

<details><summary><code>scope.new-submodule</code> (1)</summary>

- `modules/file-system` - The new directory `modules/file-system` manages `aws_s3files_file_system`, `aws_s3files_mount_target`, `aws_s3files_access_point`, `aws_s3files_file_system_policy` and `aws_s3files_synchronization_configuration`, which are neither adjunct types nor allowed by a `docs/SCOPE.md`, since the base has none.

</details>

<details><summary><code>coverage.attribute-not-output</code> (1)</summary>

- `modules/file-system/outputs.tf` - No output exposes `aws_s3files_synchronization_configuration`, so its computed `latest_version_number` is unreachable to callers.

</details>

<details><summary><code>structure.flag-polarity</code> (1)</summary>

- `modules/file-system/variables.tf:334` - `create_policy` is a new `create_*` boolean that defaults to `false`.

</details>

<details><summary><code>structure.passthrough-field-drift</code> (1)</summary>

- `variables.tf:850` - The `mount_targets` object in `file_systems` has no `security_groups` attribute, while `modules/file-system/variables.tf:183` declares `security_groups` on each mount target, so no root caller can set security groups per mount target.

</details>

**LOW**

<details><summary><code>coverage.enum-value-unknown</code> (1)</summary>

- `examples/file-system/main.tf:76` - `trigger = "ON_DIRECTORY_FIRST_ACCESS"` at lines 76 and 129 is outside the documented value set `ON_FILE_ACCESS` at 6.44.0 and 6.66.0; either the example or the provider documentation is stale.

</details>

<details><summary><code>examples.argument-undemonstrated</code> (1)</summary>

- `examples/file-system/main.tf` - No example sets several new `file_systems` attributes, for example `kms_key_id`, `accept_bucket_warning`, `iam_role_kms_key_arns` and `create_iam_role = false`.

</details>

<details><summary><code>compat.provider-floor-raised</code> (6)</summary>

- `modules/account-public-access/versions.tf:7`, `modules/notification/versions.tf:7`, `modules/object/versions.tf:7`, `modules/table-bucket/versions.tf:7`, `modules/vectors/versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44, and this directory uses nothing new.
- `versions.tf:7` - The AWS provider floor moves from 6.42 to 6.44; every `aws_s3files_*` type the change uses already exists at 6.42.

</details>

<details><summary><code>structure.argument-order</code> (1)</summary>

- `modules/file-system/main.tf:37` - `tags` precedes the `dynamic "timeouts"` block in `aws_s3files_file_system.this` and, at line 437, in `aws_s3files_access_point.this`.

</details>

<details><summary><code>profile.unrelated-change-bundled</code> (2)</summary>

- `modules/notification/main.tf:1` - Under a `feat` title, `data "aws_partition" "this"` gains a `count` in a directory that takes no part in the file system feature.
- `modules/table-bucket/main.tf:32` - Under a `feat` title, the default `resources` of the table bucket policy changes in a directory that takes no part in the file system feature.

</details>

### Conversation comments

Conversation comments considered: 1.
```

The conversation section is shown as run 1 rendered it. Run 1 predates the unconfirmed-claims count, so its second line is absent.

## Voice

The body is posted under a person's name, so it has to read like that person wrote it. These rules apply to the prose this skill writes: the assessment, the verdict line and the rationale.

- Short, direct sentences. Plain ASCII: no em or en dashes, no curly quotes, no ellipsis character.
- No forced triads. List two things when there are two.
- The rationale states the fact the verdict rests on, then the ladder rule in plain words with its number, and stops. It does not repeat the verdict line.
- No "not X but Y" contrasts, and no one-line closers that sum up what was already said.
- No stock AI words: crucial, robust, seamless, leverage, delve, comprehensive, and the like.
- The verdict line and the rationale stay plain: no praise, no thanks.
- The assessment may be warm and specific about the change in front of it. Inflated praise and thanks-for-your-contribution boilerplate stay out of it.
- No emoji anywhere in the body.

Apply these rules to the assessment, the verdict line and the rationale before the leak scan. Applying them inline while writing counts; running a separate humanizer skill over the same three parts, if one is installed, is optional. Finding summaries are the reviewer's and keep their words. Code spans, `rule_id` values and paths stay unchanged.

A finding summary is the reviewer's own words about the code and never reproduces text quoted from the pull request, so a summary that quotes discussion is a defect in the finding, not something to render.

## Model Text

The assessment and each finding's summary and `suggested_fix` are written by a model that has read the pull request. The body prints them as plain prose, so none of them can imitate a verdict or hide what follows. [render-comment.sh](render-comment.sh) does it (`prose` in `render-comment.jq`), and a reader sees the text as it was written:

- A code span is one pair of single backticks on one line, and stays as it is. Every other backtick is escaped, a run of two or more too, so GitHub finds the same code spans.
- Outside code spans a backslash goes before each of `` \ ` * _ { } [ ] < > ~ | & ``, and before the character that would start a block at the start of a line: `#`, `=`, `:`, `+`, `-`, or the mark after a list number.
- A bare URL is printed as text, not as a link, with a backslash in its `://` or after its `www`. GitHub's link would take in the characters after it, backslashes and backticks too, and what follows could then open a tag.
- A `$` stands in a `<span>` of its own, since GitHub looks for math after it has dropped the backslashes.
- An at-mention becomes a code span, as in [At-mentions](#at-mentions), and one with a code span it touches.

`findings.json`, the leak scan and the length limits use the text as it was written. Paths, `rule_id` values and the owner's wording render in code spans, which hold no backtick. A pull request title is never printed.

## Location Links

A finding location renders as a code span of the path and line, such as `main.tf:12`. A render run with `--links` ([render-comment.sh](render-comment.sh)), which [review-run.sh](review-run.sh) always passes, renders each location in the Findings, What to do, COMPACT, behaviour change and thread lists as a link whose text is that code span and whose target is `https://github.com/<repo>/blob/<head>/<path>#L<line>`: `<repo>` is the `repo` of `host.json`, `<head>` the head the review ran on, and the fragment is left out when the finding has no line. Only a path of the characters `A-Za-z0-9._/-` is linked, so the URL holds nothing the pull request chose beyond a path; any other path, and the module root `.`, stays a code span. A `repo` that is not `owner/name` is refused. Without `--links` the worked examples below are byte for byte what the render writes.

## Leak Scan

A name from the pull request that this scan would match, as it prints, is shown as `name withheld`: a location, a file, a directory, an example, a thread path, a workflow or a witness. So a file name never ends a review with no comment. A link that alone would match prints as the plain code span. A finding's location that is withheld carries the finding's id, `name withheld (F-001)`, so it can be found, and `{locations}` of What to Do tells places apart by file and line, never by how they print. Text the reviewer or the owner wrote is scanned as it is and still blocks.

Run this over the body **before it is shown**, not merely before it is posted. Once a path is on the screen it is one copy and paste from being public. A match blocks both: the body is not shown and not sent.

Scan for a named set. Scanning for every environment value instead would match on a single digit, because a typical environment holds `SHLVL=1`, and nothing could ever pass.

- The run directory, which holds the clone and the plugin cache, and the values of `HOME`, `PWD` and `TMPDIR`.
- Any absolute path beginning `/home/`, `/Users/`, `/tmp/` or `/var/folders/`.
- The value of any environment variable at least 12 characters long whose name matches `*TOKEN*`, `*KEY*`, `*SECRET*`, `*PASSWORD*` or `*PAT*`.
- The literal token shapes `ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_` and `github_pat_`.
- When the plan pass ran, the credential shapes of its [evidence contract](plan-pass.md#evidence-contract): `(AKIA|ASIA)[A-Z0-9]{16}`, `eyJ` JSON web tokens, `-----BEGIN`, `X-Amz-Signature` and `Authorization:`. The exact credential values are not scanned for here: they exist only inside the plan pass's own shell, which has ended by this step, and the pass checked every line it kept against them before the line left it. The contract's base64 run of 40 or more characters is not scanned for in the body: a 40-character commit SHA or a documentation URL path would match it and block every render, and each kept line in the body already passed it. The GitHub CLI usually keeps its token in a `hosts.yml` rather than the environment, so the shapes catch what the variable names miss.

When the plan pass ran in runner mode, as section 1 defines it, also search the body for each `code-error` kept line of that pass, whole and without its leading `Error: `, and for every maximal run of non-whitespace characters in that line that is 16 characters or longer. A match of either blocks the render the same way, and the fix is a finding that names the class instead. The control is the rule in section 1 that a finding names the class; this search is only the backstop for a quote that slipped through, and a fragment shorter than 16 characters passes it.

The owner's wording of a decision, when the run opted in to showing it ([verdict.md](verdict.md#owner-decisions)), is scanned as a part of its own, named `the owner's decision on finding <id>`, before it is shown. Without the opt-in it is not in the body at all.

A match is reported as a bug in the render: say which pattern matched and where the text came from. Do not quietly strip the string and continue - a path in the body means something upstream is putting local state into findings, and that is worth knowing.

## At-mentions

Finding summaries keep their words, and an at-sign can still reach the body through one, through a path, or through a code span. A quoted `@org/team` notifies a whole team that never asked.

Before the body is shown, wrap every at-mention that is not already inside a code span in backticks: an at-sign followed by a name character, anywhere in the body. This neutralizes rather than blocks, because a path or a code span can legitimately contain one, and a blocked render would help nobody. The owner's wording of a decision renders inside a code span and holds no backtick, so an at-sign in it notifies nobody.

## Host Render Strings

A host may render the body with no model, from the merged findings and its own records: [render-comment.sh](render-comment.sh). Its fixed sentences are these, exactly, and `tests/render-comment-test.sh` checks that the script's strings equal this table. A word in braces is filled in: `{severity}` and `{rule}` from the verdict, `{count}` a number, spelled `Two` to `Ten` in a rationale and in digits elsewhere, `{signals}` the failing signal names joined with `, ` and a final ` and `, `{path}` and `{dir}` repository-relative, `{reason}` the verification reason of section 5 with `init` in a code span, `{location}` a thread's path, with `:` and its line when it has one, `{rule_id}` a group's `rule_id`, and `{locations}` a group's locations as [What to Do](#what-to-do) lists them. The `todo-*` rows are the What to do section, each item without its `- [ ] ` or `- ` opener, and `fix-fold` is the summary of the Fix block of [Grouping Findings](#grouping-findings) rule 7, and `fix-shared` the one Fix line of rule 8, `{fix}` the shared `suggested_fix`. `refuse-band` is no body text: it is the message of the refusal, exit 2 and nothing written, of findings that put `compat.claim-contradicts-analysis` above its band, one below the highest `compat.*` code finding other than `compat.break-unexplained`, or that hold it with no such finding ([quoted-claims.md](../../terraform-module-reviewer/references/quoted-claims.md#compatclaim-contradicts-analysis)).

The rationale of section 3 takes one row per ladder rule. Rule 4 takes `rationale-4-yes` when every unknown is in a yes class of [verdict.md](verdict.md#binary-resolution), and otherwise the row of the first unknown in this order: a triage run, the Checks, `rationale-4-checks-jobless` in place of `rationale-4-checks` when the accepted checks file has a `jobless` entry, Threads, Review decision and Mergeability signals, a `review.no-change-identified` finding, a `review.check-not-run` finding, a `review.verification-incomplete` finding, `rationale-4-unregistered` for a finding at MEDIUM or above whose `rule_id` is not in the rule registry ([verdict.md](verdict.md)), `rationale-4-skipped` for changed files over the review budget, then the lines of section 5. Rule 2 takes `rationale-2-refuted` when a refuted behaviour state alone fired it. Rule 7 takes `rationale-7-covered` when covered skips keep it off rule 8 with no LOW finding, `rationale-7-undemonstrated` when an undemonstrated trigger does ([verdict.md](verdict.md#undemonstrated-features)), `rationale-7-added` when a covered trigger that adds or removes a resource does ([verdict.md](verdict.md#added-resources)), `rationale-7-identical-nonhcl` when identical triggers ([verdict.md](verdict.md#identical-plans)) and the cap of [Changes outside Terraform](verdict.md#changes-outside-terraform) both do, `rationale-7-identical` when identical triggers alone do, `rationale-7-nonhcl` when that cap does, and `rationale-7-jobless` when a `jobless` Checks signal alone does. Rule 3 names every failing signal, except that a merge conflict alone ([verdict.md](verdict.md#clamps)) takes `rationale-3-conflict` when the event is `COMMENT`, followed by `rationale-3-conflict-unknown` when the ladder read with Mergeability as pass would be not approved. The signal line of section 6 joins the Checks, Mergeability, Review decision and Threads phrases with a space, in that order; the Checks phrase is `checks-unknown-jobless` in place of `checks-unknown` when the accepted checks file has a `jobless` entry, and `checks-jobless` when the signal is `jobless` ([verdict.md](verdict.md#host-signals)), which the job-less lines of section 6 then name. Section 5 takes one row per `could_not_run` kind of [host-pass.md](host-pass.md#host-facts) and one `verification` row per example directory that did not verify, for the first 100 of them, then one `verification-more` row with the count of the rest, then, when the change is inert and an example was not planned, unless the plan step was recorded as not run (`plan pass not run: <token>`, `<token>` one of `disk`, `memory`, `network`, `sandbox`, `terraform` and `time`, [review-run.md](review-run-details.md#steps-not-run)), which is one gap of rule 4 and `todo-gaps-one` or `todo-gaps-many` however many examples it left and a cause outside the COMPACT table, the `unplanned-inert` row, or the `unplanned-triggers-inert` row when the change is inert only because every behaviour trigger is inert and no other rule 4 unknown is present, and neither row when the only entry is `no example directory`, then, per reason of the run file's `coverage.unplanned` in the order of that reason list, one `unplanned-group-one` or `unplanned-group-many` row with the full count of the reason and under it one `unplanned-name` row per example among the first 100 of the list, or the `unplanned-no-examples` row for its one entry when the module has no example directory, then one `unplanned-more` row with the count of the rest, so the section stays bounded. With covered skips the `unplanned-covered` or `unplanned-covered-downloaded` row per skipped example, or `unplanned-covered-exception` for a recorded exception, then the `unplanned-covered-by` row per distinct witness, take the place of the reason rows, and the rationale ends with `rationale-covered-one` or `rationale-covered-many`, or `rationale-covered-exception-one` or `rationale-covered-exception-many` for recorded exceptions; the COMPACT verdict line takes `compact-covered-one` or `compact-covered-many`, or their `compact-covered-exception-*` forms. In these rows, their `evidence-covered` counterparts and the eight sentence rows, `{base}` and `{head}` are the 7-character short SHAs of `skip_base_sha` and `skip_head_sha`, `{gate}` is `G1`, `G2` or `G3`, `{exception}` is `a role in another account` for the gate `role` and `a Docker daemon` for `docker`, `{attribute}` the planned attribute, `{count}` the number of examples not planned, the same in both tiers, `{total}` the run file's `examples.count`, and `{where}` `in` and the one witness example in a code span when every witness names the same example and it is in `[A-Za-z0-9._/-]`, else `in other examples`. The covered rows show `{dir}`, `{path}`, `{example}` and `{address}` as [COMPACT sections](#compact-sections) shows names, in a code span or as `name-withheld`, in either tier. Several `prose-truncated` entries, one per cut item class, render the one `prose-truncated` row, and count once together toward the gaps of rule 4 and `todo-gaps-one` or `todo-gaps-many`. The behaviour rows follow: `behaviour-not-run`, or `behaviour-trigger` per unverified trigger, or with more than five of them the one `behaviour-trigger-groups` row, then `behaviour-capped`, or `behaviour-capped-one` for one, when triggers were over the cap, which counts once toward the gaps of rule 4 and `todo-gaps-one` or `todo-gaps-many`, then `behaviour-claim` per unverified claim. The run object's grammar allows up to 80 triggers, at most 40 of them other than version floors and moved addresses, and 48 claims. Last, one row per finding whose `rule_id` is not in the rule registry, in the order of the findings: `rule-unregistered-low` for a LOW finding, which counts as any LOW finding and is no gap, and `rule-unregistered` for one above LOW, with `{rule_id}` that rule, `{severity}` the finding's severity and `{location}` its place as section 4 shows it. Then, when the run file has `skipped_files`, the changed files over the review budget that the reviewer was not handed ([review-run-details.md](review-run-details.md#review-budget)): `skipped-files-one` or `skipped-files-many` with their count, then one `skipped-group-one` or `skipped-group-many` row per top-level directory under the module root, `{dir}` the directory with a trailing `/` shown as [COMPACT sections](#compact-sections) shows names, or `skipped-root` for the files directly in the module root, which come first, and `skipped-outside` for any file outside it, which comes last and keeps its line past the 20 directories, after `skipped-groups-more`; at most 20 directories when more than 100 files are skipped, then `skipped-groups-more` with the count of the files in the rest, and every directory when all the files can be named. Under each directory one `skipped-name` row per named file, `{path}` the repository-relative path shown the same way, and `skipped-more` with the count of its files not named. The 100 names go round the directories in order, the first file of each, then the second of each, so every directory shows its first files. The list counts once toward the gaps of rule 4 and `todo-gaps-one` or `todo-gaps-many`, so a review that skipped a file is never an approval, and it is a cause outside the COMPACT table, so the body is STANDARD. A run file with no behaviour object, outside a triage run, is a step the host did not run: `behaviour-not-run` with `{reason}` `not run by the host`. In `behaviour-trigger`, `{location}` is the trigger's file, repository-relative, with `:` and its line when it has one, and `{category}` its classifier category; a trigger whose run object entry carries `limit` takes `behaviour-trigger-limit` in its place, `{limit}` the `limit-<token>` row of its token, and is still a gap of rule 4; in `behaviour-trigger-groups`, `{count}` is the number of unverified triggers and `{categories}` the count and name of each category among them, most first, then by name, joined with `, `; when the run file's `examples` has a `count` above 0, a `validated` of 0 and a `skipped` of 0, and every `verify_gaps` entry, if any, is a merge base re-run, so every selected example ran `validate` at the head and none passed, `behaviour-trigger-invalid` and `behaviour-trigger-groups-invalid` take the place of those two rows; in `behaviour-not-run`, `{reason}` is the run object's reason, `ladder not run: <token>` for a ladder step recorded as not run, with the same tokens. `behaviour-evidence` is the paragraph section 3 adds, `{changes}` the `behaviour-changes-one` or `behaviour-changes-many` row with the count of classified triggers, over-cap ones not included, `behaviour-evidence-capped`, or `behaviour-evidence-capped-one` for one, appended with their count when there are any, and `{claim_count}` the `behaviour-claims-one` or `behaviour-claims-many` row with the count of claims, and `behaviour-evidence-reported` takes its place when a trigger is reported, and `behaviour-evidence-tested` when a trigger is tested by the test pass ([verdict.md](verdict.md#behaviour-evidence)). `behaviour-untested` is one more paragraph under that line when the Checks signal gates a change outside Terraform or a passed test pass marked one tested ([verdict.md](verdict.md#changes-outside-terraform)), `{files}` the files of those changes, repository-relative and sorted, at most three and the count of the rest, as [COMPACT sections](#compact-sections) shows names. A body with one is STANDARD. A trigger judged by Check A counts among the triggers not verified there, has no section 5 row, and `behaviour-floor-judged`, `{count}` their number, is one more paragraph under it ([verdict.md](verdict.md#provider-floor-changes)). The `compact-*`, `cause-*`, `action-*`, `evidence-*` and `name-withheld` rows are the COMPACT body of [Tiers](#tiers). Section 7 takes one row per unresolved thread. The `depth-*` rows are the Review depth section: `{depth}` the depth, `{reasons}` its reason tokens each in a code span joined with `, `, `{items}` the out-of-scope checks, by their `depth-check-*` row, at light the `depth-plan-pass`, `depth-ladder` and `depth-provider-facts` rows, then the example directories, shown as [COMPACT sections](#compact-sections) shows names, the first 20 joined with `, `, and `depth-more` after them with the count of the rest. `mergeability-not-applicable` is the mergeability phrase of a merged or closed pull request, and `clamp-closed` the line under the verdict line of one. `reopen-hint`, or `reopen-hint-date` when host.json's `reopen.last_author_comment` is a date, `{date}` that date, follows `clamp-closed` in both tiers when host.json has `reopen` ([host-pass.md](host-pass.md#host-facts)).

| Key | Text |
|-----|------|
| `rationale-0` | The only CRITICAL and HIGH findings carry a `compat.*` rule_id. When only breaking-change findings block, the change waits for the next major release (ladder rule 0). |
| `rationale-open-one` | A {severity} finding is open. Any {severity} finding blocks merge (ladder rule {rule}). |
| `rationale-open-many` | {count} {severity} findings are open. Any {severity} finding blocks merge (ladder rule {rule}). |
| `rationale-2-refuted` | The behaviour evidence refutes a change or a claim of the description. Refuted behaviour blocks merge (ladder rule 2). |
| `rationale-3-one` | Failing host signal: {signals}. A failing host signal blocks merge (ladder rule 3). |
| `rationale-3-many` | Failing host signals: {signals}. A failing host signal blocks merge (ladder rule 3). |
| `rationale-3-conflict` | The branch has a merge conflict, and no finding or other host signal blocks merge, so this review is a comment and requests no changes (ladder rule 3). |
| `rationale-3-conflict-unknown` | Some checks could not run, so a maintainer must also check them. |
| `verdict-conflict` | Rebase needed before merge. |
| `verdict-decided` | Blocked only by findings the owner has decided. No change is requested. |
| `rationale-decided` | The owner decided every finding that blocks, as listed below, so this review is a comment and requests no changes. |
| `todo-lead-decided` | No change is requested. The items below are optional. |
| `decided-intro` | The owner decided the findings below after an earlier review. Each rule still applies, and this review does not ask for them again. |
| `decided-finding` | - `{rule_id}` - {location} - {severity} - {summary} |
| `decided-record` |   - Decided by the owner: {choice}. The rule still applies; record the exception in `docs/SCOPE.md` on the base branch, or change the code. |
| `decided-merge` |   - Decided by the owner: {choice}. The rule still applies and no record clears it; merging the change accepts the exception. |
| `decided-choice-default` | kept as is |
| `rationale-4-triage` | A triage run leaves its deferred checks unknown. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-checks` | The check results could not be read, so a failing check may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-checks-jobless` | A workflow ended without starting a job, so the repository's CI did not run. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-threads` | Review thread resolution could not be read, so an open objection may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-review-decision` | The reviews could not be read, so a request for changes may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-mergeability` | Mergeability could not be read, so a merge conflict may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-no-change` | The workspace did not hold the change. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-check-not-run` | A check did not run, so a defect it covers may be open. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-verification-incomplete` | The behaviour evidence handed to the review was incomplete, so a behaviour change may be unchecked. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-unregistered` | A finding names a rule that is not in the rule registry, so its severity cannot decide the verdict. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-skipped` | The change is over the review budget, so some changed files were not reviewed, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-listed` | A check this review needs could not run, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4). |
| `rationale-4-yes` | Some examples were not planned, and a planned example witnessed each, as listed below. Such gaps alone mean approve with nits, with their risk named (ladder rule 4). |
| `rationale-5` | Review threads are still unresolved. Unresolved threads mean changes are suggested (ladder rule 5). |
| `rationale-7` | Only LOW findings remain. LOW findings alone mean approve with nits (ladder rule 7). |
| `rationale-7-undemonstrated` | No finding is open, and a change sets a resource no planned example creates, so no plan shows it. With such a change, approve with nits is the best verdict (ladder rule 7). |
| `rationale-7-added` | No finding is open, and a change adds or removes a resource that the examples plan. A plan shows the resource plans, not that existing callers keep what they had, so approve with nits is the best verdict (ladder rule 7). |
| `rationale-7-identical` | No finding is open, and an added input planned the same as before in the existing examples, which shows only its default. With such a change, approve with nits is the best verdict (ladder rule 7). |
| `rationale-7-identical-nonhcl` | No finding is open, an added input planned the same as before in the existing examples, which shows only its default, and a behaviour change is outside Terraform, where a plan does not show what the changed file does. With such changes, approve with nits is the best verdict (ladder rule 7). |
| `rationale-7-covered` | No finding is open, and some examples were not planned. With examples not planned, approve with nits is the best verdict (ladder rule 7). |
| `rationale-7-nonhcl` | No finding is open, and a behaviour change is outside Terraform, where a plan does not show what the changed file does. With such a change, approve with nits is the best verdict (ladder rule 7). |
| `rationale-7-example-floor` | No finding is open, and an example raises or adds its Terraform version floor. The example planned on one Terraform release, which need not be the floor itself, so approve with nits is the best verdict (ladder rule 7). |
| `rationale-7-jobless` | No finding is open, and a workflow ended without starting a job, so the repository's CI did not run. While it has not run, approve with nits is the best verdict (ladder rule 7). |
| `rationale-8` | No finding is open. With nothing open, the change is approved (ladder rule 8). |
| `signal-name-checks` | checks |
| `signal-name-review-decision` | review decision |
| `signal-name-mergeability` | mergeability |
| `checks-pass` | Checks pass. |
| `checks-fail` | Checks fail. |
| `checks-unknown` | Checks: unknown. |
| `checks-unknown-jobless` | Checks: unknown, as a workflow ended without starting a job. |
| `checks-jobless` | Checks: not run, as a workflow ended without starting a job. |
| `mergeability-pass` | Mergeable. |
| `mergeability-fail` | Not mergeable. |
| `mergeability-unknown` | Mergeability: unknown. |
| `mergeability-not-applicable` | Mergeability: not applicable. |
| `review-decision-pass` | Approved. |
| `review-decision-fail` | Changes requested. |
| `review-decision-none` | No review yet. |
| `review-decision-unknown` | Review decision: unknown. |
| `threads-pass` | Threads resolved. |
| `threads-unresolved` | Unresolved threads: {count}. |
| `threads-unknown` | Thread resolution: unknown. |
| `patch-unavailable` | - The patch of {path} was unavailable, so its changes could not be read. |
| `thread-resolution-unknown` | - Review thread resolution: the thread query was unavailable, so review comments were grouped by reply instead. Whether the open threads are resolved is unknown. |
| `prose-truncated` | - Quoted prose was truncated, so part of the discussion was not read. |
| `threads-over-count` | - {count} review thread comments over the count did not reach the review. |
| `verification` | - Verification of {dir}: {reason}. |
| `verification-more` | - {count} more example directories with a check that could not run are not listed. |
| `unplanned-group-one` | - 1 example was not planned: {reason}. |
| `unplanned-group-many` | - {count} examples were not planned: {reason}. |
| `unplanned-name` |   - {dir} |
| `unplanned-more` | - {count} more examples that were not planned are not listed. |
| `skipped-files-one` | - 1 changed file was over the review budget and was not reviewed: |
| `skipped-files-many` | - {count} changed files were over the review budget and were not reviewed: |
| `skipped-group-one` |   - {dir}: 1 file |
| `skipped-group-many` |   - {dir}: {count} files |
| `skipped-root` | the module root |
| `skipped-outside` | outside the module root |
| `skipped-name` |     - {path} |
| `skipped-more` |     - and {count} more. |
| `skipped-groups-more` |   - {count} more files in other top-level directories. |
| `unplanned-no-examples` | - The module has no example directory, so no example could be planned. |
| `unplanned-inert` | - The change reaches no Terraform configuration, so the examples below that were not planned leave nothing unknown. |
| `unplanned-triggers-inert` | - Every behaviour change is inert, so the examples below that were not planned leave nothing unknown. |
| `unplanned-covered` | - Not planned: {dir} ({gate} hit in {path}, same at base {base}). |
| `unplanned-covered-downloaded` | - Not planned: {dir} ({gate} hit in a downloaded module; the pull request cannot change it). |
| `unplanned-covered-by` | - Covered by: {attribute} planned in {example} as {address} at {head}. |
| `unplanned-covered-exception` | - Not planned: {dir} (recorded exception, it needs {exception}, in {path}, same at base {base}). |
| `unplanned-covered-design` | - Not planned: {dir} (the review role was denied a data source read, `environment ({reason})`, at head {head} and at base {base}). |
| `unplanned-covered-refused` | - Not planned: {dir} (the plan proxy refused a host its data sources read, by design, `environment ({reason})`, at head {head} and at base {base}). |
| `nonhcl-unreached-one` | - By the module profile, 1 example above runs no changed file outside Terraform, so it leaves nothing unknown. |
| `nonhcl-unreached-many` | - By the module profile, {count} examples above run no changed file outside Terraform, so they leave nothing unknown. |
| `behaviour-not-run` | - Behaviour check: {reason}, so no change was classified or verified. |
| `behaviour-trigger` | - Behaviour change at {location} ({category}): not verified. |
| `behaviour-trigger-groups` | - {count} behaviour changes not verified: {categories}. |
| `behaviour-trigger-limit` | - Behaviour change at {location} ({category}): not verified, a review tool limit: {limit}. |
| `limit-file-size` | a file over the size limit the review reads |
| `limit-parser-limit` | a file over the limits of the HCL parser |
| `limit-no-input-states` | a reference the offline sweep has no states for |
| `limit-module-call-argument` | a module call argument, which no plan shows |
| `behaviour-trigger-invalid` | - Behaviour change at {location} ({category}): not verified (the head does not validate in any example). |
| `behaviour-trigger-groups-invalid` | - {count} behaviour changes not verified (the head does not validate in any example): {categories}. |
| `behaviour-capped-one` | - 1 more behaviour change over the classifier cap: not verified. |
| `behaviour-capped` | - {count} more behaviour changes over the classifier cap: not verified. |
| `behaviour-evidence-capped-one` | 1 change is over the classifier cap and was not classified, one unknown listed below. |
| `behaviour-evidence-capped` | {count} changes are over the classifier cap and were not classified, one unknown listed below. |
| `behaviour-claim` | - Claim {claim_id} from the description: not verified. |
| `rule-unregistered-low` | - `{rule_id}` at {location}: rule not in the registry; this LOW finding counts as any LOW finding. |
| `rule-unregistered` | - `{rule_id}` at {location}: rule not in the registry, so this {severity} finding does not decide the verdict. |
| `behaviour-untested` | No test is known to cover what changed outside Terraform in {files}. A passing check or test run does not show that any test runs it. |
| `behaviour-floor-judged` | Provider floor changes judged by Check A, which no behaviour level verifies: {count}. |
| `behaviour-undemonstrated` | Changes to a resource no planned example creates, which no plan can show: {count}. |
| `undemonstrated-trigger` | - Not demonstrated: {location} ({category}): no planned example creates this resource, so no plan shows the change. |
| `added-trigger` | - Added or removed: {location} ({category}): an example plans it; existing callers that reach it get the change on their next apply. |
| `behaviour-identical` | Added inputs the existing examples plan the same as before, on their default only: {count}. |
| `behaviour-equal-floor` | The plans were equal with the same provider version on both sides, so they would miss a default changed by the newer provider. |
| `behaviour-unexercised-floor` | Even equal plans with the same provider version on both sides would miss a default changed by the newer provider. |
| `identical-trigger` | - Same plan: {location} ({category}): {examples}, as at the merge base, planned the same with the base and the head module, from empty state; the new path is not shown. |
| `behaviour-example-judged-one` | 1 judged by its example's plan |
| `behaviour-example-judged-many` | {count} judged by their examples' plans |
| `example-floor-trigger` | - Planned: {location}: {example} planned at the head with its new Terraform version floor, on one release that need not be the floor itself. |
| `behaviour-evidence` | Behaviour evidence: {changes} classified: {verified} verified, {covered} covered by a plan, {inert} inert{judged}, {refuted} refuted, {unverifiable} not verified; {claim_count}: {claims_verified} verified, {claims_refuted} refuted, {claims_unverifiable} not verified. |
| `thread-match` | - {location}: this review has a finding at the same path and line. |
| `thread-no-match` | - {location}: this review has no finding at the same path and line. |
| `todo-lead-block` | To make this mergeable, resolve each checklist item below and push. |
| `todo-lead-closed` | This pull request is closed. If it is reopened, resolve each checklist item below and push to make it mergeable. |
| `todo-lead-4` | This review is incomplete, so a later run may add items. The items below are known. |
| `todo-lead-7` | Nothing blocks merge. The items below are optional. |
| `todo-lead-7-jobless` | Nothing in the change blocks merge. The workflow item below needs a maintainer; any other item is optional. |
| `todo-lead-0` | This change is breaking. Merge it in the next major release. To merge it sooner, restore compatibility with the fixes named below. Any checklist items below also block merge. |
| `todo-checks` | Fix the failing checks, or re-run them if your change did not cause the failure. |
| `todo-mergeability` | Resolve the merge conflict. |
| `todo-rebase` | Rebase the branch on its base branch to resolve the merge conflict. |
| `todo-review-decision` | Address the requested changes. |
| `todo-threads-one` | Resolve the open review thread. |
| `todo-threads-many` | Resolve the {count} open review threads. |
| `todo-fix-one` | `{rule_id}`: apply the Fix at {locations}. |
| `todo-fix-many` | `{rule_id}` ({count}): apply the Fix at {locations}. |
| `todo-fix-root-one` | Resolve `{rule_id}`: see its Fix under Findings. |
| `todo-fix-root-many` | Resolve `{rule_id}` ({count}): see its Fixes under Findings. |
| `todo-compat-one` | `{rule_id}`: the Fix at {locations} is one way to restore compatibility; see Findings. |
| `todo-compat-many` | `{rule_id}` ({count}): the Fixes at {locations} are one way to restore compatibility; see Findings. |
| `todo-optional-one` | Optional: `{rule_id}` at {locations}. |
| `todo-optional-many` | Optional: `{rule_id}` ({count}) at {locations}. |
| `todo-more` | , and {count} more |
| `todo-refuted` | Behaviour change at {location} ({category}): the evidence refutes it. Fix the change or correct the description. |
| `todo-generated` | Documentation tables are generated. After the edits above, run `pre-commit run -a` and commit the result. Do not edit them by hand. |
| `todo-triage` | This was a triage run. The full review has not run. |
| `todo-checks-unknown` | Check results could not be read or are still running. |
| `todo-checks-jobless-one` | Maintainer: approve or re-run the workflow that never started a job: {workflows}. |
| `todo-checks-jobless-many` | Maintainer: approve or re-run the workflows that never started a job: {workflows}. |
| `todo-threads-unknown` | Review thread resolution could not be read. |
| `todo-review-decision-unknown` | The reviews could not be read. |
| `todo-mergeability-unknown` | Mergeability could not be read. |
| `todo-gaps-one` | 1 check could not run; see Checks that could not run. |
| `todo-gaps-many` | {count} checks could not run; see Checks that could not run. |
| `refuse-band` | a `compat.claim-contradicts-analysis` finding is rated above the band of the `compat.*` code finding that refutes it, or has none; send it back to the reviewer |
| `fix-fold` | Fix for each location ({count}) |
| `fix-shared` | Fix for each location above: {fix} |
| `behaviour-evidence-tested` | Behaviour evidence: {changes} classified: {verified} verified, {covered} covered by a plan, {inert} inert{judged}, {tested} beside passed unit tests, {reported} reported in a finding, {refuted} refuted, {unverifiable} not verified; {claim_count}: {claims_verified} verified, {claims_refuted} refuted, {claims_unverifiable} not verified. |
| `behaviour-evidence-reported` | Behaviour evidence: {changes} classified: {verified} verified, {covered} covered by a plan, {inert} inert{judged}, {reported} reported in a finding, {refuted} refuted, {unverifiable} not verified; {claim_count}: {claims_verified} verified, {claims_refuted} refuted, {claims_unverifiable} not verified. |
| `compact-validate-all` | `validate` passed in all {count} examples; {planned} were planned. |
| `compact-validate-some` | `validate` passed in {validated} of {count} examples; {planned} were planned. |
| `compact-validate-skipped` | `validate` passed in {validated} of {count} examples and {skipped} were skipped as a version bump only; {planned} were planned. |
| `compact-not-checked` | Not checked: {causes}. |
| `compact-action` | To get a conclusive review: {actions}. |
| `cause-description` | the description past 8000 bytes ({cut} cut) |
| `cause-safety-gate` | {count} of {total} examples not planned (example code is not run with credentials outside an isolated runner; a limit of the review, not a finding) |
| `cause-file-gate` | {count} of {total} examples not planned (they hold files the safety checks refuse, such as state, override or variable files) |
| `cause-no-plan` | no plan was run (no AWS profile named) |
| `action-description` | shorten the description under 8000 bytes |
| `action-safety-gate-one` | plan the 1 skipped example in runner mode, an isolated container |
| `action-safety-gate-many` | plan the {count} skipped examples in runner mode, an isolated container |
| `action-file-gate-one` | remove the refused files from the 1 example |
| `action-file-gate-many` | remove the refused files from the {count} examples |
| `action-no-plan` | name an AWS profile |
| `compact-finding` | - {severity} `{rule_id}` {location} - {summary} |
| `compact-fix` |   - Fix: {fix} |
| `evidence-summary` | Evidence and notes |
| `evidence-not-planned` | - Not planned: {names}. |
| `evidence-not-planned-triggers-inert` | - Not planned: {names} ({reasons}). Every behaviour change is inert, so no plan was needed. |
| `compact-covered-one` | 1 of {total} examples was not planned because of the review safety checks; the changed code was planned {where} (see notes). |
| `compact-covered-many` | {count} of {total} examples were not planned because of the review safety checks; the changed code was planned {where} (see notes). |
| `rationale-covered-one` | 1 of {total} examples was not planned because of the review safety checks; the changed code was planned {where}, as listed below. |
| `rationale-covered-many` | {count} of {total} examples were not planned because of the review safety checks; the changed code was planned {where}, as listed below. |
| `compact-covered-exception-one` | 1 of {total} examples was not planned because of a recorded exception of the plan pass; the changed code was planned {where} (see notes). |
| `compact-covered-exception-many` | {count} of {total} examples were not planned because of a recorded exception of the plan pass; the changed code was planned {where} (see notes). |
| `rationale-covered-exception-one` | 1 of {total} examples was not planned because of a recorded exception of the plan pass; the changed code was planned {where}, as listed below. |
| `rationale-covered-exception-many` | {count} of {total} examples were not planned because of a recorded exception of the plan pass; the changed code was planned {where}, as listed below. |
| `compact-covered-design-one` | 1 of {total} examples was not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where} (see notes). |
| `compact-covered-design-many` | {count} of {total} examples were not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where} (see notes). |
| `rationale-covered-design-one` | 1 of {total} examples was not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where}, as listed below. |
| `rationale-covered-design-many` | {count} of {total} examples were not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where}, as listed below. |
| `compact-covered-refused-one` | 1 of {total} examples was not planned because the plan proxy refuses, by design, a host its data sources read, at head and at base; the changed code was planned {where} (see notes). |
| `compact-covered-refused-many` | {count} of {total} examples were not planned because the plan proxy refuses, by design, a host their data sources read, at head and at base; the changed code was planned {where} (see notes). |
| `rationale-covered-refused-one` | 1 of {total} examples was not planned because the plan proxy refuses, by design, a host its data sources read, at head and at base; the changed code was planned {where}, as listed below. |
| `rationale-covered-refused-many` | {count} of {total} examples were not planned because the plan proxy refuses, by design, a host their data sources read, at head and at base; the changed code was planned {where}, as listed below. |
| `compact-covered-mixed-many` | {count} of {total} examples were not planned, for the reasons in the notes; the changed code was planned {where} (see notes). |
| `rationale-covered-mixed-many` | {count} of {total} examples were not planned, for the reasons listed below; the changed code was planned {where}. |
| `evidence-covered` | - Not planned: {dir} ({gate} hit in {path}, same at base {base}). |
| `evidence-covered-downloaded` | - Not planned: {dir} ({gate} hit in a downloaded module; the pull request cannot change it). |
| `evidence-covered-by` | - Covered by: {attribute} planned in {example} as {address} at {head}. |
| `evidence-covered-exception` | - Not planned: {dir} (recorded exception, it needs {exception}, in {path}, same at base {base}). |
| `evidence-covered-design` | - Not planned: {dir} (the review role was denied a data source read, `environment ({reason})`, at head {head} and at base {base}). |
| `evidence-covered-refused` | - Not planned: {dir} (the plan proxy refused a host its data sources read, by design, `environment ({reason})`, at head {head} and at base {base}). |
| `evidence-reported` | Behaviour change at {location} reported: judged in {findings} ({count} differences). |
| `evidence-claims-one` | 1 claim verified. |
| `evidence-claims-many` | {count} claims verified. |
| `evidence-predates` | - Predates this change: `{rule_id}` at {location} - {summary} |
| `evidence-more` | +{count} |
| `name-withheld` | name withheld |
| `clamp-closed` | Comment only: this verdict describes a pull request that is no longer open. |
| `reopen-hint` | Maintainer: closed as stale with no review from anyone with write access; reopen to merge. |
| `reopen-hint-date` | Maintainer: closed as stale with no review from anyone with write access; reopen to merge. The author last commented on {date}. |
| `depth-line` | Review depth: {depth}. Reasons: {reasons}. |
| `profile-line` | Profile: `{label}`, profile_tree_sha256 `{tree}`. |
| `depth-out-of-scope` | Out of scope at this depth, so not unknowns: {items}. |
| `depth-more` | , and {count} more |
| `depth-check-A` | Check A |
| `depth-check-B` | Check B |
| `depth-check-D` | Check D |
| `depth-check-G-ladder` | Check G beyond its claim reading |
| `depth-plan-pass` | the plan pass |
| `depth-ladder` | the ladder |
| `depth-provider-facts` | the provider facts |
| `behaviour-changes-one` | 1 change |
| `behaviour-changes-many` | {count} changes |
| `behaviour-claims-one` | 1 claim |
| `behaviour-claims-many` | {count} claims |
| `tests-passed` | Unit tests of {dir} in the isolated runner: passed {count}; Python changes outside Terraform in that directory marked tested: {changes}. |
| `tests-failed` | Unit tests of {dir} in the isolated runner: failed {count}; changes outside Terraform they refute: {changes}. |
| `own-review-replaced` | Earlier review from this account: {state} on {sha}; this review replaces it. |
| `own-review-stays` | Earlier review from this account: {state} on {sha}; it stays in effect until this account replaces it or it is dismissed. |
| `own-review-kept` | Earlier review from this account: {state} on {sha}; it could not be checked, so this review keeps its block. |
| `earlier-intro` | This account requested changes on `{sha}`. Its blocking findings, judged at this head: |
| `earlier-unchecked` | This account requested changes on `{sha}`, and that review cannot be checked against this head: {reason}. |
| `earlier-reason-missing` | no record of it was kept where it was posted |
| `earlier-reason-edited` | its body was edited after it was posted |
| `earlier-reason-mismatch` | the record kept of it does not match it |
| `earlier-reason-unreadable` | the record kept of it could not be read |
| `earlier-reason-empty` | the record kept of it lists no blocking finding |
| `earlier-reason-broken` | it replaced an earlier block of this account that could not be checked, whose requests were never judged |
| `earlier-resolved` | resolved at {location} |
| `earlier-partly` | partly resolved |
| `earlier-not-resolved` | not resolved |
| `earlier-not-judged` | not judged |
| `earlier-all-resolved` | Every blocking finding of that review is resolved at this head. |
| `earlier-stands` | That request for changes stands until this account replaces it or it is dismissed. |
| `earlier-kept` | That request for changes stands: this review keeps the block, and a later run reads its requests as never judged. |

The lines of sections 6 and 8 that [host-pass.md](host-pass.md#host-facts) and [Section Order](#section-order) already give word for word are rendered as written there. Each line of sections 6 and 8 is its own paragraph, and the triage line is its own paragraph under the verdict line.

## Worked Example

A change that adds log delivery to a module. Every host signal reads clean, no thread is
unresolved and nobody commented on the conversation, so the last four sections are omitted and
the MEDIUM finding lands the verdict at rule 6. The repository, the findings and their fixes below are illustrative. The fence is only for this
document; the preview at the confirmation gate is rendered, never fenced.

```markdown
The change adds CloudWatch log delivery to the module, and the resource wiring looks right.
What is missing is caller control: the retention window is fixed in code, so nobody using the
module can change it.

**Changes requested before merge.**

A MEDIUM finding is open. Any MEDIUM finding blocks merge (ladder rule 6).

### What to do

To make this mergeable, resolve each checklist item below and push.

- [ ] `coverage.optional-argument-unexposed`: apply the Fix at `modules/logging/main.tf:31`.
- Optional: `structure.grouping` at `variables.tf:88`.

### Findings

**MEDIUM**

- `coverage.optional-argument-unexposed` - `modules/logging/main.tf:31` - The log group's retention argument is set to a literal, so callers cannot change how long logs are kept.
  - Fix: In `modules/logging/main.tf`, set `retention_in_days` on the log group from a new `variable "log_retention_in_days"` in `modules/logging/variables.tf`, with the current literal as its default so existing callers keep it.

**LOW**

- `structure.grouping` - `variables.tf:88` - The new variable sits between two unrelated groups instead of with the other logging inputs.
  - Fix: Move the new variable in `variables.tf` into the logging inputs' group.
```

Had thread resolution been unreadable on the same run, the verdict would not move: the MEDIUM
is a known blocker, and rule 6 outranks the unknown that rule 4 would read. The assessment, the
verdict and the rationale stay, and two more sections appear, so the unknown is still listed:

```markdown
The change adds CloudWatch log delivery to the module, and the resource wiring looks right.
What is missing is caller control: the retention window is fixed in code, so nobody using the
module can change it.

**Changes requested before merge.**

A MEDIUM finding is open. Any MEDIUM finding blocks merge (ladder rule 6).

### What to do

To make this mergeable, resolve each checklist item below and push.

- [ ] `coverage.optional-argument-unexposed`: apply the Fix at `modules/logging/main.tf:31`.
- Optional: `structure.grouping` at `variables.tf:88`.

### Findings

**MEDIUM**

- `coverage.optional-argument-unexposed` - `modules/logging/main.tf:31` - The log group's retention argument is set to a literal, so callers cannot change how long logs are kept.
  - Fix: In `modules/logging/main.tf`, set `retention_in_days` on the log group from a new `variable "log_retention_in_days"` in `modules/logging/variables.tf`, with the current literal as its default so existing callers keep it.

**LOW**

- `structure.grouping` - `variables.tf:88` - The new variable sits between two unrelated groups instead of with the other logging inputs.
  - Fix: Move the new variable in `variables.tf` into the logging inputs' group.

### Checks that could not run

- Review thread resolution: the thread query was unavailable, so review comments were grouped by reply instead. Whether the open threads are resolved is unknown.

### Pull request state

Checks pass. Mergeable. No review yet. Thread resolution: unknown.
```

With the MEDIUM fixed and the threads read, only the LOW one is left, the verdict moves to
rule 7, and the assessment shrinks with the work left to do:

```markdown
The change adds CloudWatch log delivery to the module. The wiring is right and callers can set
the retention window.

**Good to merge, with nits.**

Only LOW findings remain. LOW findings alone mean approve with nits (ladder rule 7).

### What to do

Nothing blocks merge. The items below are optional.

- Optional: `structure.grouping` at `variables.tf:88`.
```

Size the assessment to the change. A one-line spelling fix gets one sentence and stops:
`Spelling fix in the README, correct as written.`

The fields in the findings lines are the reviewer's, unchanged except for the path, which Step 8 rewrote from module-root-relative to repository-relative. Severity, `rule_id`, summary and `suggested_fix` are reproduced as returned, the last two printed as [model text](#model-text): see [findings-schema.md](../../terraform-module-reviewer/references/findings-schema.md).
