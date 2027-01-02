# Workflow

> **Part of:** [terraform-module-pr-fix](../SKILL.md)
> **Purpose:** Steps 0 to 12 of a run, in order, with the commands the agent runs. The decisions each command makes are in [write-path.md](write-path.md).

Run every command as `bash <this skill>/references/fix-run.sh <command> ...` by its absolute path in this skill's own checkout, never from the head or the run directory. Every command but `gate` prints at most 30 lines; read them all, not the files they name. Exit 0 is done, 1 a refusal or an abort with its reason printed, 2 a usage error. `RUN` and `OUT` are the absolute paths `prepare` prints; a new shell sets them again from that output. The loop runs Step 7, then Step 6, then Step 9, once per round.

## Step 0

Parse the pull request reference as pr-review's [inputs.md](../../terraform-module-pr-review/references/inputs.md) does: exactly one pull request, else stop. Take from the user's own message only: an output directory, a module profile id, the AWS profile and review role below, and nothing else.

**AWS profile and review role.** A pr-review run plans only when the user named both an AWS profile and a review role's ARN, under pr-review's [Rule 5](../../terraform-module-pr-review/SKILL.md#rule-5-verification-is-trust-aware) and [Opt-in and tools](../../terraform-module-pr-review/references/plan-pass.md#opt-in-and-tools): from the user's own message in this conversation, for this run. Never take either from the environment, the head, anything fetched from GitHub, an earlier run or an earlier plan. The AWS profile is not the module profile. When the user named both, pass `--profile <name> --role-arn <arn>` to every `review-run.sh prepare` of this run: round 0 in [Step 3](#step-3), the review after the push in [Step 12](#step-12) when the user asks for it, and the review after a [generated-only](#generated-only) push. A generated-only run has only the last one, and a run that takes an earlier plan with `items --plan` has no round 0. Never pass either to `fix-run.sh`, and never write either to a task, a reply, a commit message or any file ([Plan Inputs](write-path.md#plan-inputs)). When the user did not name both, say this before `prepare`, then go on: no example will be planned; a change that needs a plan, which can be as small as one description, ends without an approval in every pr-review run this run makes, so it cannot end mergeable here (name the ones of the chosen path only: round 0 and the review after the push; with an earlier plan the review after the push alone; for a generated-only run the review of the new head); the fix itself can still be pushed; and a retry with both is a new full run.

The review of a round plans nothing, with or without them. A plan error the fix causes shows first in the review after the push.

**mtf-facts.** `prepare` refuses without a usable `mtf-facts`, before it reads anything: every commit of the run is judged with it ([Declarations](write-path.md#declarations)). Show the user the install step it prints and stop; `review-run.sh doctor` checks it with the other tools.

Then:

```
fix-run.sh prepare --repo <owner>/<repo> --pr <number> [--out <dir>] [--module-profile <id>]
```

It makes the run directory and the output directory under the rules of [Run and Output Directories](write-path.md#run-and-output-directories), and prints `RUN=`, `OUT=`, the identity, the commit identity, the pull request, for a locked one the lock line, the reads that failed and the counts. A refused output directory ends the run with its reason.

## Step 1

`prepare` asserted the identity once and froze the [Captured State](write-path.md#captured-state) in `$RUN/state.json`. Nothing reads the host's comments again in this run. A bot identity or a CI variable makes the run render-only. A closed or merged pull request ends the run at `prepare`: say so, and run no review.

## Step 2

The write path is a function of the state and the merge base, so it is final after Step 3. `fix-run.sh path "$RUN"` prints it at any time with its reasons, the destination and the flags.

## Step 3

Review the pinned head with pr-review, render-only, by its own [run guide](../../terraform-module-pr-review/references/review-run.md): `review-run.sh prepare --repo <owner>/<repo> --pr <number> --render-only`, with `--module-profile <id>` when the user named one and `--profile <name> --role-arn <arn>` when the user named both ([Step 0](#step-0)), then the steps its depth needs, the reviewer and the assessment, then:

```
review-run.sh render <pr-review run> --assessment <file> --out "$OUT/round-0"
```

Read the module root prefix with `jq -r .prefix <pr-review run>/index.json`. Then the fix clone and the merge base check, which freeze the prefix and the merge base for the [Allowed Paths](write-path.md#allowed-paths) rule, and the frozen item set, which also keeps the prose of pr-review's handover for the round reviews:

```
fix-run.sh clone "$RUN" --prefix <prefix>
fix-run.sh items "$RUN" --review "$OUT/round-0" --handover <pr-review run>/handover/task.md
```

With a plan, skip the round-0 review. When the user names a directory that holds the `plan.json` of an earlier pr-review render, read its `module_prefix` with `jq -r .module_prefix <dir>/plan.json`, run `clone` with that prefix, and then:

```
fix-run.sh items "$RUN" --plan <dir>
```

`--plan` excludes `--review` and `--handover`. `items` refuses a file that is not a `review-plan` stage file of schema 1 or has an unknown field, and compares the plan's pin with a pin built from the run's own frozen state: a difference refuses with `the plan is of another pull request state: <key> differs`, naming the first differing key, and the user reviews again. It also refuses a `module_prefix` other than the one `clone` froze and a `module_profile` other than the one `prepare` was given. The round-0 findings come from the plan's `findings`, the prose from its `handover_block`, and the profile from its `module_profile`. A comment created after the plan's `read_at` is no item of this run and is counted in the line `comments after the review, not items of this run: <n>`; a comment created before it and edited after it refuses with `a comment changed after the review: <item id>; review again` (the item id, such as `T-601`). After a gate that passes, a run that took a plan leaves `$OUT/applied.json`, the `applied` stage file of [the stage contract](../../terraform-module-pr-review/references/stage-contract.md), with the pinned head's pin and the commit the gate expects to push.

Then run pr-review's `cleanup`, `review-run.sh cleanup <pr-review run>`, before the first round: its run directory holds the AWS profile and review role when the user named them, and `verify` then refuses while it is there. `clone` prints the merge base and the write path. `items` refuses a round-0 review of another head and a handover with no untrusted block. On the render-only path the run ends here: show the round-0 body and the write path's reasons, then run Step 12's cleanup.

Otherwise `items` prints each item id with its origin and whether it is applied or drafted only. Show the user each item that is drafted only, with its text from `$RUN/items.json` as quoted data, and for one of their own written for another commit say so: it may ask for what is no longer so. Then ask once which of them to apply; "none" is an answer. Run `fix-run.sh apply "$RUN" --item <id>` for each id the user's answer names, then start round 1. The question is asked once, before round 1. Read the comments for choices and contradictions the script cannot see: one that offers alternatives, asks for two things, or goes against another item or a finding. Put each to the user as a question of its own, in the same question. When `items` prints `open decisions:`, or two items contradict each other, or an item asks to remove what the pull request adds, make the [decision](#decisions) step first, in the same question: before round 1 `decisions` shows every item the round would apply, with its id, so the user can answer on any of them.

### Decisions

Before each round, after the final review, whenever `items` or `compare` prints `open decisions: <n>`, and when `commit` refuses with `removes what the pull request adds:`, run:

```
fix-run.sh decisions "$RUN"
```

It also lists the open [notes](write-path.md#seen-not-filed), what a reviewer saw and did not file, each as `seen, not filed: <note id> ...`. Show each to the user as quoted text, with its place, and first those that say that a setting fails, is ignored or does nothing: a reviewer files only what a rule names, so a real fault can stand there. Say that they can have a round deal with one, and that the others ask nothing. Never wait for an answer on a note, never recommend one as harmless, and never take one yourself: only the user's own new message that names it does, recorded with `decide "$RUN" --item <note id> --choice "<the user's words>"`. Say of one with `noted and taken before as` what the line says: with `round <n> changed <file>` a round of this run worked on it and the reviewer still sees it; with `left as you decided` the user left the code as it is, no round worked on it, and the reviewer has only written it again. With `notes: none written by the reviewer` say that the reviewer left no notes, which does not mean that there was nothing to see. With `the note <id> stays open:` say that the round changed nothing for it, and ask whether another round shall, or whether the code stays as it is.

Show the user each decision it prints, as quoted data, with its options and every address its choice would remove, and ask. With a `before |` line the user answered a finding of the same rule in the same file, and this one may be another: show the words of both and offer the earlier answer as one choice, `the same answer as before`, beside the options of the finding. Never take it without the user; when they choose it, record the words of that line as the `--choice`. A `same words again` or `answered as <id>, new words:` line of `compare` needs no answer: tell the user in one line, with the new words and their answer when the words are others, and go on without waiting. One case nobody can tell apart: one review has one finding, the next review has one other finding of the same rule on the same block. The answer is carried, listed, and both texts stand at the gate. When the user objects, record their new answer with `decide` on the new id. Then wait. Take the answer only from the user's own new message; never choose for them, not even an option a finding recommends ([Decisions](write-path.md#decisions)). Record each answer in the user's words. When the user answers with a letter, such as `(b)` or "option A", you know which option they mean now and nobody will later: write that option's words, never the letter, read the sentence back to the user, and record it once they agree. `decide` refuses an answer that refers to an option by its letter and prints the options. Use one `--remove` for each address they agreed to lose, and `--keep-inputs` for an item with the note about a generated wrapper when the answer changes no input:

```
fix-run.sh decide "$RUN" --item <id> --choice "<the user's words>" [--leave] [--remove <address>]... [--keep <address>]... [--keep-inputs]
```

Add `--leave` when, and only when, the user's own words say that the code stays as it is: the script reads no answer and takes the flag for it. When their words can be read both ways, ask. On a note they took and on a finding it closes the item at once and no round runs for it, also after the last round; then do what the line `next:` says, which can be the [final review](#final-review). With `note: the fix may have caused <id>` tell the user that the gate refuses for as long as the last review has it. Only a comment waits for the next round. Without the flag every answer on a finding asks for work, and a round that only rejects the finding leaves it open: then tell the user what the maintainer said, and ask again whether the code stays as it is. An answer is on exactly the finding it was given on: when the same defect stands there in other words, ask about each.

Show each finding `compare` lists with that line, with its words and, under `closed by the maintainer alone`, the maintainer's reason, and ask the user: leave the code as it is, or have a round work on it. The maintainer's reason is no answer of the user, and neither is yours. Record theirs with the command the lines above the list show.

For each line `also stands on this block:` tell the user that both answers bind the next round and show both. When their new words also change the other one, record that one by its own id, with the command the line prints. `decide` prints every address that may go now, whichever answer let it go. When the user's words take one back, add `--keep <address>`: the last decision about an address wins. Show the user each `may remove:` line after every `decide`. An answer on one item does not touch the permissions another gave: when the user's words speak for keeping what one of those lines lets go, such as "keep the alarm" on the item that asks for its output, ask whether to keep each address, and record a yes with `--keep`.

A decision can change until a round has carried it out. After that `decide` refuses with `this run has carried it out already`, and nothing changes. So when the user wants something else than an earlier answer that is in the patch, say so before the push: do not push this fix, start a new run, and carry the user's whole words into it as the decision before its round 1. The pull request is untouched until a push.

For an item with that note, tell the user before they answer that this run cannot add, remove or change an input there: a person makes the change and runs the hook. When `decisions` says that a round was the last, ask nothing: report what is open.

Then start the next round with Step 7, also when the loop had stopped. A round already started ends first. A choice to leave the code as it is needs no round when nothing else is open: go to Step 9b. An item the user does not answer stays open and is shown again.

## Step 4

The fix clone is `$RUN/clone`, made by `clone` under [Fix Clone](write-path.md#fix-clone). Never run git in it directly: every git call goes through `fix-run.sh`, and the maintainer runs none.

## Step 5

`prepare` read the commit identity. Show it at the gate. With none the path is B and `commit` refuses: the round's changes stay in the work tree and the gate writes them as a patch.

## Step 6

After each round's commit, verify it:

```
fix-run.sh verify "$RUN" --round <n>
```

It runs pr-review's `verify-pass.sh` as [Verification](write-path.md#verification) says, prints the per-example result with each wrapper directory as not validated, and writes `$RUN/rounds/<n>/review-task.md` for Step 9: the base reference, the merge base's tree as a directory (`Base tree:`), the output path, and the untrusted block with round 0's title and prose and this round's record. A trust file changed by the pass aborts the run. Without a `verify` that ended, `compare`, `gate` and `push` refuse the round. Run no other review of this pull request while `verify` runs: one that holds the AWS profile and review role refuses the step, or aborts the run when it started meanwhile ([Plan Inputs](write-path.md#plan-inputs)).

After an interrupt in this or a later step the run is still there, as it was before the command, and the output says so: run the command again. Only `push` and `replies` end the run when they are interrupted after they began to write to the host. When a command was killed or you cannot tell how it ended, run `fix-run.sh decisions "$RUN"` before anyone edits a file: it undoes the unfinished step and says which one ([Interrupts](write-path.md#interrupts)). Every command of a run with such a state prints a `set aside:` line: tell the user the paths, each is the run as it was before an undo, with edits of a person and the findings of a reviewer. `cleanup` leaves them. Use `cleanup "$RUN" --delete-set-aside` only after the user said yes to deleting them. Run one command of a run at a time.

## Step 7

Start a round, then hand it to the maintainer:

```
fix-run.sh round "$RUN"
```

Start one subagent with the `terraform-module-maintainer` skill, in its Resolve feedback mode. Its prompt is the text of `$RUN/rounds/<n>/task.md`, whole and unchanged, and one reply line asking for the paths the task names and a short summary only. The task carries `Review loop: caller`, `Commit: one commit per round`, `Verification: caller`, `Edit rule:` with the path of [write-path.md](write-path.md) and the one section to read, Allowed Paths, a hint file with the change set and the files of the items to apply, the items to apply and the items to draft only. The maintainer edits only paths the [Allowed Paths](write-path.md#allowed-paths) rule allows, leaves every generated region to the caller, writes the commit message, which is [public](write-path.md#public-text) and holds no table, and the disposition table, with the question of each `needs-decision` and `unclear` row, to the paths the task names, writes no reply, and runs no git or terraform command. A fix that removes or disables what the pull request adds, two items that contradict each other, and a fix that changes the inputs of a module with a wrapper `main.tf` are `needs-decision` ([Removals](write-path.md#removals), [Wrapper Inputs](write-path.md#wrapper-inputs)). A bot's status notice that asks for nothing is `no-request`. When `commit` refuses the message, hand the reason back to the maintainer, let it write the message again and run `commit` again: the round goes on. Then the wrappers step, the docs step and the commit:

```
fix-run.sh wrappers "$RUN" --round <n>
fix-run.sh docs "$RUN" --round <n>
fix-run.sh commit "$RUN" --round <n>
```

`wrappers` checks the work tree, then rewrites each wrapper `versions.tf` from its module's `versions.tf` as [Wrapper Versions](write-path.md#wrapper-versions) says, and prints each pair `updated`, `unchanged`, `skipped`, `not-convention` or `stale` with its reason. `docs` checks the work tree, then runs the maintainer's terraform-docs pass from this skill's checkout on the READMEs the selection rule names, as [Staging and the Docs Step](write-path.md#staging-and-the-docs-step) says, and prints each README regenerated or stale. `commit` checks the work tree again, builds the commit and judges it by the rule, the wrappers' out-of-date check and the [Removals](write-path.md#removals) check before it moves the ref. A refusal of any of them restores the work tree to the last commit and the round counts as failed. After a failed round start the next one, unless the refusal is a removal: then make the [decision](#decisions) step first. A `wrapper out of date: <file>` refusal that names the hook is a fix this run cannot make: tell the user the file and the hook. The next round's task repeats the refusal and tells the maintainer to leave the item that asks for it out, so the round's other fixes land; once the maintainer has marked the item, the task lists it as `For a person:`. When an item asks for a new, renamed or removed input before round 1, tell the user this before they answer. Do not run `verify` or `compare` on a refused round: both refuse. A refused round closes no item and answers none ([Refused Rounds](write-path.md#refused-rounds)).

Every attempt counts as a round, a failed one included. When the user names another item with "apply" in a new message while the loop runs, run `fix-run.sh apply "$RUN" --item <id>` before the next round. Once the loop stopped, `apply` refuses; only a [decision](#decisions) of the user reopens a round. After a push, a reply or an unlock, `decide`, `round`, `drafts`, `verify`, `apply`, `commit`, `compare` and `generate` refuse for the rest of the run ([Host Writes](write-path.md#host-writes)).

## Step 8

The [Content Gate](write-path.md#content-gate) runs inside `gate` and again inside `push`. It judges every commit since the pinned head by the [Allowed Paths](write-path.md#allowed-paths) rule, the same function `commit` ran, so no path the rule refuses reaches a push.

## Step 9

Start one subagent with the `terraform-module-reviewer` skill, read-only. Its workspace is the path `verify` printed and its task the text of `$RUN/rounds/<n>/review-task.md`, whole and unchanged. It writes its findings list to the path the task names. Then:

```
fix-run.sh compare "$RUN" --round <n> --findings "$RUN/rounds/<n>/findings.json"
```

It prints the local verdict, the open count, each introduced tuple as `new or rated higher, and the fix may be the cause:`, each `unattributed:` finding, each finding on code the fix left byte-identical, as `already in the pull request:` `on code the fix did not change; the cause may be the fix:` or `the fix may be the cause:`, with the reason on a `may be the fix's:` line where one is known, a `not mergeable:` line with the ids a push would need confirmed ([Three Outcomes](write-path.md#three-outcomes)), and the loop decision of [Loop](write-path.md#loop). The verdict, the open set and the loop read only the findings the fix could have caused, as [Fingerprints and the Local Verdict](write-path.md#fingerprints-and-the-local-verdict) says. When it prints `open decisions:`, make the [decision](#decisions) step. When it says the next round may start, go back to Step 7. When it prints `final review: needed`, make the [final review](#final-review) step. Show the user each `seen, not filed:` line as the [decision](#decisions) step says. When it says stop, go to Step 9b, but first, when it printed `open for a new run:`, show the user each finding under that line in its own words and say that no answer of theirs covers it and that a new run asks about it: do this before the gate.

### Final Review

Once, when the loop ended clean, with nits only or with nothing open but what the user decided ([Final Review](write-path.md#final-review)):

```
fix-run.sh final "$RUN"
```

Start a new subagent with the `terraform-module-reviewer` skill, never the one of an earlier round and never a fork of this conversation. Its workspace is the path `final` printed and its prompt the text of the task it names, whole and unchanged. Say nothing of an earlier review, of its result or that this is a second one. Then `compare "$RUN" --round <m> --findings <file>`, with the number `final` printed. Then the [decision](#decisions) step, for its notes: one the user takes gets a round, also when this was after the third. Clean again, or nothing open but what the user decided, and no note taken: go on to Step 9b. Otherwise what it found are the items of the next round: go back to Step 7, or make the [decision](#decisions) step first when it prints `open decisions:`. After the third round that is the one extra round; tell the user that it is the last. A loop that stopped for another reason gets no final review.

## Step 9b

The replies, once, when the loop has ended:

```
fix-run.sh drafts "$RUN"
```

It refuses with the gate's reasons when the gate would refuse: then no reply is needed. With `drafts: no comment to answer` go on. Otherwise start one subagent with the `terraform-module-maintainer` skill. Its prompt is the text of `$RUN/drafts/task.md`, whole and unchanged, and one line asking for the path and a short summary only. It reads the final tree and patch, writes one reply for each comment item to the path the task names, and edits nothing. Each reply is [public](write-path.md#public-text): add `--owner-words` to `drafts` only when the user's own message asks that the replies say what they decided. Then the gate. When anything changes after this step, an answer of the user or a round, the gate says so and offers no draft: run the step again. On path B skip it: nothing is pushed, so no reply can be posted.

## Step 10

```
fix-run.sh gate "$RUN"
```

It runs the content gate and the [Push Precondition](write-path.md#push-precondition), writes `$OUT/fix.patch`, the disposition tables, `$OUT/replies.json` with the drafts of [Step 9b](#step-9b), and the last findings, and prints the whole diff stat, the verdict, whether a final review ran (`final review:` or `no final review ran:`), each `still open, from the review of round <n> of this same tree:` line, each commit message whole, an `every caller:` line for each minimum or default that changes for every caller with `the body on breaking changes:` beside it ([What Every Caller Feels](write-path.md#what-every-caller-feels)), a `still open:` line for each LOW left, and before `new SHA:` the line `to have a LOW fixed before the push:` and each open `seen, not filed:` note with the command that takes one, a `to look up:` line for each check nobody made, the author, the write path, the destination URL and branch, the expected remote SHA, the draft and default-branch flags, an `outside findings: <path>` flag for each changed path that is neither in the change set nor a file an applied item is on or names, a `not-convention: <path>` line for each wrapper pair that fails the convention test, an `unattributed:` line for each finding of the last round the fix did not cause, a `not mergeable:` line when findings the fix is not known to have caused still block it, an `already in the pull request:` or `on code the fix did not change; the cause may be the fix:` line for each of them, a `confirm by id before a push:` line for each one the user has to decide about, an `unattributed:` line for each other finding of MEDIUM or higher, a `decided:` line for each choice of the user with what became of it, an `open item:` line for each item still open, a `not validated:` line for the wrappers, all of them past the cap on information lines, and, for a locked pull request with reply drafts, the `locked:` line with the unlock command. On a refusal it prints every reason. On a refusal, tell the user each reason, that nothing can be pushed, and where the patch is. For `new or rated higher, and the fix may be the cause:` never say that the fix introduced it: read the cited lines at the pinned head first, and say whether they were there before. On path B the run ends here with the patch.

## Step 11

Show the gate: the diff (`$OUT/fix.patch`), the disposition table, the verdict, the author identity, the destination URL and branch, the expected remote SHA, the new SHA and the patch digest (`new SHA:` and `patch sha256:`), the endpoint of each reply (`reply: <item> to <endpoint>`), each `reply drafts` line, each draft beside the item it answers, the `plan:` line, with and without the AWS profile and review role, the reply drafts' digest (`replies sha256:`), and the flags, each `outside findings:`, `not-convention:` and `unattributed:` line among them as information only. Say in your own words what each `every caller:` line means for somebody who only upgrades, and when the body says that nothing breaks, say that the two do not agree. Show every `still open:` and `still open, from the review of round <n> of this same tree:` line, and when the line `to have a LOW fixed before the push:` stands there, say that a round can still fix it, with the ids it names. Ask about each finding of the second kind as the [decision](#decisions) step says: one the user leaves as it is closes with `--leave` and needs no round, only this gate again. Show every `seen, not filed:` line as the [decision](#decisions) step says, before you ask for the push: it is the last chance to have one dealt with in this run. A LOW or a note the user wants fixed is a `decide`, then Step 7, and not this push. For each `to look up:` line look the fact up now, from the provider's documentation, and tell the user what you found, or that nobody did. Show every `decided:`, `replaced by a later decision`, `may remove, as decided:`, `no longer lets go, by a later decision:`, `no longer keeps, by a later decision:`, `carried out`, `not carried out`, `open item:`, `removal refused at commit, not made:` and `not validated:` line, and when there is a `not mergeable:` line say first that the push improves the pull request but does not make it mergeable, and list each `already in the pull request:` and `on code the fix did not change; the cause may be the fix:` line in those words: never tell the user that a finding of the second kind is the author's. For each `confirm by id before a push:` line show the finding whole, with its `may be the fix's:` line, say what the cited lines were at the pinned head and what the fix changed, and that the fix may be its cause or not. With `no final review ran: it is due`, make the [final review](#final-review) step now, before you show the gate. Show each commit message as the gate prints it and say that it becomes public with the push and cannot be taken back. When the user wants other words, write them to `$RUN/rounds/<n>/commit-message.txt`, run `fix-run.sh reword "$RUN" --round <n>`, with `--owner-words` only when their message asks that it says what they decided, and run the gate again. For a finding to confirm the user decides: push with it open, another round to fix it while one is left, or no push. The loop has stopped by now, so another round starts with their answer on the finding, `fix-run.sh decide "$RUN" --item <id> --choice "<the user's words, such as: Fix it.>"`, and then Step 7. Ask them to name the id of each one they accept. A yes to the push that names no id accepts none, and you never add an id the user did not write. For each `your answer on <id>:` block show the user the answer and each text under it, whole, before you ask for the push; one with `replaced since by your answer` says what holds now: when they say that it does not fit, do not push, but take the way the line `for another answer:` names. Read each draft against the patch before the push: when one says what is not so, run [Step 9b](#step-9b) and the gate again, since no draft can be written after the push. When `decide` refused an answer in this run, repeat it first, in the user's words. Do what the refusal says, then run a round, not this push. Only a refusal that offers nothing needs a new run: this patch still holds the earlier answer. Ask once whether to push, and wait. Only a new user message after the gate that names the push, the branch and the new SHA confirms it. Take each argument from its source, as [Push](write-path.md#push) lists them: `--target` from the user's original request; `--confirm-branch` and `--confirm-head` from that confirmation, a short SHA in it expanded only when it is a prefix of the gate's `new SHA:` line; `--expect-sha` and `--confirm-patch` from the gate's lines the user saw. Then:

```
fix-run.sh push "$RUN" --target <owner>/<repo>#<number> --confirm-branch <ref> --expect-sha <pinned head> \
  --confirm-head <new SHA> --confirm-patch <patch sha256> [--confirm-findings <id>,<id>]
```

It checks the target against the pinned pull request, refuses unless the clone's head is the confirmed SHA with the reviewed tree and the patch has the confirmed digest, re-runs the gate, asserts the identity again, runs the [Pre-Push](write-path.md#pre-push) read of the target, checks the token, and pushes the confirmed SHA once as [Push](write-path.md#push) gives it. A refused confirmation keeps the run; an abort ends it. Then, after a while:

```
fix-run.sh checks "$RUN"
```

Right after the push the checks are pending, and the run says not finished yet. It is finished only when the last local verdict is clean or nits and the checks are passing. Finished does not mean mergeable or planned. A round's review sees less than a full pr-review run, no round plans, and the review of [Step 12](#step-12) runs only when the user asks for it. So a run can end finished with no plan of the pushed head at all. The `finished:` line says so; when no such review ran, or it ran without the AWS profile and review role, or it planned no example, tell the user in the final report that the pushed head was not planned. When `checks` says that no final review ran, say so. When the review of Step 12, a subagent or your own reading shows that the pull request's body promises something the fix removed or changed, name the sentence: only the author or the owner can edit the body. The final report repeats each `not mergeable:` line of `push` and `checks`, names each item still open, says what was checked, the last round review and the pull request's checks, and what was not, and that only the full review after the push decides whether the pull request is mergeable. Never call the pull request mergeable or ready before that review approves it.

When the user decided something, `checks` ends with what a later review knows of it ([Owner Decisions File](write-path.md#owner-decisions-file)). Tell the user in the final report, in plain words:

- Under `owner decisions: <n> kept as you decided`, each finding they decided to leave as it is. A later review of this head that is given the file does not ask again for a finding it reports under the same rule and the same block; one it reports under another rule, with no block, twice on that block or as CRITICAL is asked again. It approves nothing because of the file. Give the path of the file and the line `to run it:`, and say that the file holds their own words, which stay out of the comment unless they ask that review to show them.
- Under `the next review may ask again:`, each decision the review cannot take, with its reason, so a repeated question is no surprise.

A new push makes the file worthless: it is for this head only.

## Step 12

Each of these needs its own confirmation, from a new user message that names the action:

- **Post the review.** This is the only pr-review run after the push, and the only plan of the fix. Run pr-review again on the pull request, now at the pushed SHA: `review-run.sh prepare` without `--render-only`, with `--module-profile <id>` when the user named one, `--profile <name> --role-arn <arn>` when the user named both ([Step 0](#step-0)), and `--owner-decisions "$OUT/owner-decisions.json"` when `checks` of this run printed that file, the steps of its depth, the reviewer, the assessment and `render`, then its Rule 1 and its Step 12 write. Show its `owner decisions:` line: with `refused` the review asks as if nothing was decided. Only a review reads the file: a second fix run on this pull request does not, so it asks again. Pass `render --owner-wording` only when the user's own message asks for their words in this review's comment. This skill never posts a review itself.
- **Post the replies.** Show each draft of `$OUT/replies.json` with the item it answers. When one is not true of the pushed patch, say so and post none of them: `replies` takes the whole file the gate showed. Each `<sha>` in a draft becomes the confirmed new SHA when it is posted. Take `--target` from the user's original request, `--confirm-head` from the new SHA the user confirmed for the push, `--confirm-replies` from the gate's `replies sha256:` line the user saw, and `--confirm-items` from the user's confirmation of the replies. For a locked pull request, `locked: yes` in `prepare` and `gate`, also propose the unlock as a separate action listed before the replies, with its exact command, `gh api -X DELETE repos/<owner>/<repo>/issues/<number>/lock`, and say that without it each reply fails with 422 `Issue is locked`, and that the unlock needs write access and is a visible change on someone else's repository. Only the user's own message after the drafts were shown that names the unlock confirms it; then add `--confirm-unlock <owner>/<repo>#<number>` ([Locked Pull Request](write-path.md#locked-pull-request)). An unlock confirmed with no replies to post is not done. A run makes at most one unlock. Then:

```
fix-run.sh replies "$RUN" --target <owner>/<repo>#<number> --file "$OUT/replies.json" \
  --confirm-head <new SHA> --confirm-replies <replies sha256> --confirm-items <id>,<id> \
  [--confirm-unlock <owner>/<repo>#<number>]
```

It refuses drafts whose digest differs, a draft whose thread is not the one the gate showed, a text this user posted there since `prepare`, a pull request whose live head is not the confirmed SHA, and a locked one without `--confirm-unlock`. A failed unlock posts nothing and is not retried. A 422 `Issue is locked` on a reply means nothing landed: report it and retry nothing. After an unlock this run attempted, a further unlock needs a new run; otherwise offer the unlock, one `--confirm-unlock` in this run.

It runs pr-review's leak scan and at-mention step on each body and posts each to the endpoint it rebuilds from the pinned state ([Replies](write-path.md#replies)).

Never merge, resolve a thread, or edit the title, the body or the lock, but for the confirmed unlock. The run ends with:

```
fix-run.sh cleanup "$RUN"
```

on every path, a refused or stopped run included. The output directory is kept.

## Generated-Only

A run of its own, before any review, when the user asks to bring the pull request's generated files up to date ([Generated-Only](write-path.md#generated-only)). After Step 0 and Step 1, with the module root prefix, empty for a module at the repository root:

```
fix-run.sh clone "$RUN" --prefix <prefix>
fix-run.sh generate "$RUN"
fix-run.sh gate "$RUN"
```

`generate` prints each wrapper pair and each README with its result, the `terraform-docs pin:` line and the commit. It refuses for a profile that declares no generated artifacts, and when nothing was regenerated. Show the gate as Step 11 says, with every `unknown`, `stale`, `not-convention` and `skipped` line it prints; it prints all of them, past the usual 30 lines, so a skip never reads as success. Only the user's confirmation that names the push, the branch and the new SHA confirms it; then `push` as in Step 11, and `cleanup`. The last step of this run is a pr-review run at the new head, `review-run.sh prepare` with `--module-profile <id>` when the user named one and `--profile <name> --role-arn <arn>` when the user named both ([Step 0](#step-0)), under pr-review's own rules.
