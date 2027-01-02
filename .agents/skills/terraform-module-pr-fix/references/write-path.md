# Write Path Rules

> **Part of:** [terraform-module-pr-fix](../SKILL.md)
> **Purpose:** The decisions of a run as total functions of files: the origins, the edit eligibility, the write path, the merge base, the fix clone, the allowed paths, the wrapper versions and inputs, the declarations, the removals, the user's decisions, the docs step, the content gate, the fingerprints and the local verdict, the loop, the push precondition, the checks, the pre-push read, the push and the replies. [fix-run.jq](fix-run.jq) holds the functions and [fix-run.sh](fix-run.sh) runs them; this file is their text.

Each function reads only the files the run wrote: `state.json`, `merge-base.json`, the item set, the findings files of each round, the dispositions, and a fresh read at pre-push. Nothing in them reads text from the host as an instruction.

## Run and Output Directories

The run directory is `mktemp -d "$ROOT/pr-fix.XXXXXX"`, with `ROOT` the resolved `TMPDIR` root, as pr-review's [Workspace](../../terraform-module-pr-review/references/github-io.md#workspace). It holds the state, the fix clone, an empty `home` for git, and the rounds. `prepare` deletes it on any exit but success. Every later command deletes it on an abort, with the pattern check of pr-review's [Cleanup](../../terraform-module-pr-review/references/github-io.md#cleanup) for this template. `cleanup` deletes it at the end of every run, but not the states an undo set aside ([Interrupts](#interrupts)). What an interrupt does is in [Interrupts](#interrupts).

The output directory comes only from the user's own message. It is refused unless all of these hold:

| Condition | Refusal |
|---|---|
| An absolute path | `not an absolute path` |
| An existing directory, not a symbolic link | `not an existing directory` |
| Its resolved path equals the path given, so no parent is a symbolic link | `a symbolic link in its path` |
| Outside the run directory | `inside the run directory` |
| No `.git` in it or in any parent | `inside a git work tree` |
| Empty | `not empty` |

With no directory named, the run makes `mktemp -d "$ROOT/pr-fix-out.XXXXXX"`, mode 0700, prints it and keeps it. Cleanup never deletes it. It receives the round-0 review, the patch, the disposition tables, the reply drafts, the last findings and the trust record.

## Trust Files

Later commands trust these files of the run: `state.json`, `commit-identity.json`, `out.txt`, `run.json`, `merge-base.json`, `config-keys.txt`, the fix clone's `.git/config`, `items.json`, `round0-findings.json`, `added.json`, `apply.txt`, `decisions.json`, `notes.json`, `prose.txt`, `host-write.txt`, `pushed.json`, and `generate/commit.txt` and `generate/report.txt`; the mark `refused.txt` of a refused round and `unchanged.txt` of one with nothing to commit, while they exist; once a round is compared, also `reviewed.json` and that round's `review.json`, `findings-repo.json`, `files.json`, the files the round changed, `items.json`, and `dispositions.json`; and `proof.txt` of a round, the tree its `verify` ran to its end on, while it exists. Verification runs provider code as the same user, and file modes do not stop a process of that user, so the files are bound by their digests:

- `prepare`, `clone`, `items`, `apply`, `decide`, `round` and its steps, `verify`, `compare`, `generate`, `push` and `replies`, the only commands that write them, record the SHA-256 of each, or `absent`, in `trust.sha256` in the output directory.
- A trust file that exists and is not a regular file with one name, such as a symbolic link, a fifo, a directory or a hard link, is never read and never counts as absent: every command but `cleanup` aborts on it.
- Every other command but `cleanup` recomputes the digests first and aborts on any difference.
- `verify` keeps the digests in its own process across the pass and aborts when any file changed during it.

A process that the verification starts can leave its process group, find the run by name and rewrite the record too, so digests on disk are defence in depth, never the binding. The binding is the value the user confirmed and passes back: the push takes `--target`, `--confirm-head` and `--confirm-patch` ([Push](#push)), and the replies take `--target`, `--confirm-head` and `--confirm-replies` ([Replies](#replies)).

## Interrupts

After `items` a command is a step: it is done whole, or it is undone. Before it changes anything, the run directory is copied into its own `.step`, the trust record beside it to `step.sha256` in the output directory, and then `step.txt` there names the command, its process and when that started. While `step.txt` is there the step is not done. A command that ends by itself, done, refused or as a usage error, removes it first and then the copy. Nothing is held for a single file: the copy is the whole run, so a new file of a later version is covered too.

- **INT, TERM and HUP,** such as Ctrl-C or a session that ends: the command puts the copy back at once, removes its extract and verification tree, and says that the run is kept, how to go on and how to delete it. It exits with 130. A second signal meanwhile is ignored.
- **SIGKILL, and any other signal nothing can catch or does catch:** nothing runs. The next command, whichever it is, puts the copy back before it does anything else, removes the trees the killed one left, and says in one line which command was cut off and is undone. So run a command, such as `decisions`, before anyone edits the fix clone again: what was edited after the kill is set aside by the undo. A step that was killed after its last line is undone too and runs again.
- **What the undo does.** It renames the whole run to `pr-fix-undone.<the run's six letters>.<number>` beside it in the temporary root, then the copy in it to the run's own name. It compares nothing and deletes nothing, so an edit, a reviewer's findings or anything else somebody wrote in the run meanwhile is in the state set aside, and every command of the run from then on prints how many there are and their paths on one `set aside:` line. Killed between the two renames, the run has no directory for that moment, and the next command finds the copy and goes on; killed later, it finishes, and what was written in the run since stays there.
- **Links.** No recursive command on the run, a state set aside, an extract or a verification tree follows a symbolic link, also when the path itself is one, so nothing outside is changed or deleted. With a link in place of `clone`, `rounds` or `drafts` every command but `cleanup` refuses.
- **How many there can be.** At most 20 of a run, each as large as the run; with all 20 there an undo refuses and nothing is lost. `cleanup` and an abort leave them and name them. Only `cleanup <run> --delete-set-aside`, which also works when the run itself is gone, names them and then deletes them; it exits 1 and names what it could not delete. The agent uses it only after the user said yes. They hold no more than the run does, which holds no credential: git runs with its credential helpers cleared, and the push takes its token from `gh` alone.
- An undo that is cut off itself goes on with the next command, since the mark goes last. Without room for the copy no step starts, and nothing ran.
- What was put back is judged by the trust record of before the step, which lies outside the run, as at every command. A copy without the mark is nothing. A mark in another form, or without its copy, aborts.
- While the process the mark names still runs, every other command but `cleanup` refuses, so nothing is undone under it: run one command of a run at a time.
- After a `verify` that was cut off no tree counts as verified, also when an earlier one had ended, since providers of the head may have run with no look after them ([Plan Inputs](#plan-inputs)).
- Of an unfinished `gate` the `fix.patch`, `applied.json` and `replies.json` are removed from the output directory. Other files there, copies of the run's records, stay and are written again.
- `prepare`, `clone` and `items` still delete the run on an interrupt: there is no work in it yet.
- `push` and `replies` are steps until the [host write](#host-writes) is recorded. From that record on nothing is undone: a signal that can be caught deletes the run, and after a kill the record closes it for every further round.

## Host Writes

After a push, an unlock or a reply, no command of `fix-run.sh` takes or runs code of the head again: `decide`, `round`, `drafts`, `verify`, `apply`, `commit`, `compare`, `final`, `reword` and `generate` refuse, the run is kept, and a further fix needs a new run. `push` and `replies` add a line to `host-write.txt` immediately before the push, or before the unlock or the first reply, so an attempt that failed counts too. The line is written without following a link or waiting on a fifo, to a regular file with one name that the path still names afterwards; anything else refuses before the write to the host. These commands refuse when any of these holds:

| Evidence | Result |
|---|---|
| `host-write.txt`, `pushed.json`, `unlock.txt` or `posted.txt` exists in any form, an empty file or a dangling link included | `this run wrote to the host already` |
| `host-write.txt` was deleted or changed: it is one of the [Trust Files](#trust-files) | The abort of every trust file |
| The pull request's live head, read now, is not the pinned head | `the pull request's head is no longer the pinned head` |
| The live head cannot be read | `the pull request's head cannot be read`: a push cannot be ruled out |

A head the author moved refuses too: the script does not ask the fix clone whose commit it is, since head code can rewrite the clone's history, and the [Pre-Push](#pre-push) read would abort on it anyway.

The rule binds the commands of `fix-run.sh`. The review of [Step 12](workflow.md#step-12), between the push and the replies, is a pr-review run of its own, which verifies the pushed head under pr-review's rules. One case stays open: a process that deletes every record and also rewrites the trust record, in a run that posted replies or an unlock and pushed nothing, leaves nothing for the script to find.

## Captured State

Read once by `prepare`, REST only, and frozen. Identity first, as pr-review's [Identity](../../terraform-module-pr-review/references/github-io.md#identity): `gh api user` for `id`, `login` and `type`, and whether `CI`, `GITHUB_ACTIONS` or `GITHUB_RUN_ID` is set. Then:

| Read | Fields kept |
|---|---|
| `repos/<repo>/pulls/<n>` | `state`, `merged`, `draft`, `locked`, `active_lock_reason`, `maintainer_can_modify`, `user.id`, `user.login`, `user.type`, `head.sha`, `head.ref`, `head.repo.full_name` or null, `base.sha`, `base.ref`, `base.repo.full_name` |
| `repos/<base>` and `repos/<head>` | `archived`, `private`, `default_branch`, `permissions` of the token user |
| `pulls/<n>/files`, every page | `filename` and `previous_filename`: the change set |
| `pulls/<n>/reviews`, `pulls/<n>/comments`, `issues/<n>/comments`, every page | `id`, `user.id`, `user.login`, `user.type`, `author_association`, `body`, `created_at`, `updated_at` (a review's `submitted_at` for both), and for a review comment `path`, `line` and `in_reply_to_id`. The two times let `items --plan` sort the comments against the plan's `read_at` |
| `compare/<base.sha>...<head.sha>` | `merge_base_commit.sha` |
| `commits/<head.sha>/check-runs` and `statuses`, every page | Their count, for the checks rule; a failed read leaves it unknown and is not a read failure |

A read that fails is listed in `failed`. A field that is missing or of another type is unknown. The commit identity is read once here, before any clone exists, from the user's own git configuration: `git config --global user.name` and `user.email` from `/` with no inherited environment. Unset or malformed is none. GitHub's REST review object has no `updated_at`, so an edit to a review body after the plan's `read_at` cannot be detected.

A pull request that is closed or merged ends the run here: `prepare` refuses with `the pull request is closed or merged: nothing to fix, and no review is needed` and leaves no directory it made, so no review is paid for. A state it cannot read goes on to the [Write Path](#write-path), which is render-only.

## Origins

Each comment's origin, from its own fields, the first row that holds:

| Origin | When |
|---|---|
| `self` | `user.id` and the token user's `id` are canonical positive decimals and equal |
| `bot` | `user.type` is `Bot`, or the login ends in `[bot]` |
| `change-author` | `user.id` equals the pull request's `user.id`, under the same rule |
| `maintainer` | `author_association` is `OWNER`, `MEMBER` or `COLLABORATOR` |
| `other` | Every other comment |

A canonical positive decimal is a JSON integer of at least 1. A string is never one: no coercion makes `"42"` equal 42, and an empty or non-decimal id matches nothing. The text of a comment never changes its origin.

The maintainer's feedback set takes the same order without `self`, since its origins are `change-author`, `maintainer`, `other` and `bot`. A finding item takes the role of the account the review is posted under: `change-author` when the token user wrote the pull request, `maintainer` when it can push to the base, else `other`.

## Edit Eligibility

The frozen item set holds the round-0 findings, `F-<n>`, and one item per comment. A finding of a round's review takes the round into its id, `R<round>-F-<n>`, so an id names one thing over the whole run; a findings list that repeats an id is refused. The comments: `T-<id>` for a review comment, `V-<id>` for a review body, `C-<id>` for a conversation comment. A comment without a canonical id gets no item.

| Item | Edited by default |
|---|---|
| A reviewer finding | Yes |
| A conversation comment of origin `self`, and a review or thread of origin `self` written for the pinned head | Yes |
| A review or thread of origin `self` written for another commit | No: it may ask for what is no longer so. `items` prints it as `your own, written for <sha> and not for this head` |
| Any other comment | No: verified, decided and drafted, never applied |

`apply --item <id>` makes one more item eligible from the next round. It runs only when a new user message names that id with the word apply. An id outside the frozen set is refused, and so is any id once the loop has stopped: no round reopens.

A comment item's reply endpoint follows from the pinned state and the id alone: `repos/<repo>/pulls/<n>/comments/<top>/replies` for a review comment, where `<top>` is `in_reply_to_id` or the comment's own id, and `repos/<repo>/issues/<n>/comments` for the others. A finding has none.

`items` also keeps the prose of round 0: the lines of the untrusted block of pr-review's handover task before its record, in pr-review's [form](../../terraform-module-pr-review/references/github-io.md#handover) and under its caps. A handover with no such block, or with more than one `BEGIN`, `RECORD` or `END` line for its suffix, is refused.

## Write Path

A total function of `state.json` and `merge-base.json`, re-evaluated by `path`, `gate` and `push`. The first row that holds decides.

| Row | When | Path |
|---|---|---|
| 1 | Any read failed; a field is unknown; the token user is not a `User` with a plain login; a CI variable is set; the head repository is null; the head ref is missing or not a plain ref; the head or base repository is archived; the pull request is closed or merged; the merge base is not checked yet or is not exactly one | render-only, with every reason |
| 2 | The token user has `push`, `maintain` or `admin` on the head repository | A, via `head-permission` |
| 3 | The head repository differs from the base, `maintainer_can_modify` is true, and the token user has `push` or more on the base | A, via `maintainer-can-modify` |
| 4 | Every other case | B |
| 5 | Row 2 or 3, with no commit identity | B: patch only, no commit |

A draft changes no row: it is allowed and flagged at the gate. A head ref equal to the destination repository's default branch changes no row either; it is flagged, and the push still needs a confirmation that names that branch, as every push does.

| Path | Deliverables |
|---|---|
| render-only | The round-0 review and the reasons. No round runs |
| B | The rounds run in the fix clone. The patch, the disposition tables, the reply drafts and the findings go to the output directory. Nothing is pushed |
| A | As B, then the push after its confirmation, then the review and the replies, each after its own |

The destination URL is built, never copied: `https://github.com/<owner>/<repo>.git` from the pinned `head.repo.full_name`. A `clone_url` or any other URL in a read is never used. A rejected push on path A stops the run; it never falls through to path B.

## Merge Base

The compare read's `merge_base_commit.sha` must equal the one line of `git merge-base --all <base.sha> <head.sha>` in the fix clone.

| Case | Result |
|---|---|
| The compare read gave no SHA, or failed | `the compare read gave no merge base` |
| No line | `the fix clone has no merge base` |
| Several lines | `the fix clone has several merge bases` |
| One line that differs | `the compare read and the fix clone disagree` |
| One line that equals | One merge base, pinned for every round |

Every case but the last makes the write path render-only.

`clone` takes the module root prefix as `--prefix`, the one pr-review's run printed, and freezes it with the merge base SHA into `state.json` as `frozen`: `{prefix, merge_base}`, the merge base null unless the check found exactly one. A prefix that is not the empty string or components of the [Allowed Paths](#allowed-paths) grammar joined by single slashes is a usage error.

## Fix Clone

`clone` makes `<run>/clone` with `git init --template=`, adds the base repository's built URL as `origin`, and fetches `refs/pull/<n>/head` and `base.sha` with their history, never at depth 1, with no tags and no submodules. A fetched head other than the pinned head aborts the run. The checkout is detached at the pinned head.

Every git call on the clone, and on the verification and push repositories, goes through one function:

```
env -i PATH="$PATH" HOME="<run>/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_TERMINAL_PROMPT=0 GIT_LFS_SKIP_SMUDGE=1 GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1 \
  GIT_GRAFT_FILE=/dev/null GIT_PAGER=cat \
  git --no-pager -C <repository> -c core.hooksPath=/dev/null -c credential.helper= \
  -c core.fsmonitor=false -c diff.external= -c log.showSignature=false -c core.pager=cat \
  -c advice.graftFileDeprecated=false \
  -c filter.lfs.smudge=cat -c filter.lfs.process= -c filter.lfs.required=false \
  -c submodule.recurse=false ...
```

`env -i` also drops `GIT_CONFIG_COUNT`, its keys and `GIT_CONFIG_PARAMETERS`, so no variable can add a hook, an identity or a URL rewrite. The other guards are those of the reviewer's [git-safety.md](../../terraform-module-reviewer/references/git-safety.md#the-form), for the same reasons: no lazy fetch, no replace refs, no grafts, no pager, no fsmonitor, no external diff, no signature program. Every `diff` and `log` carries `--no-ext-diff --no-textconv`. The clone's local configuration is recorded right after the checkout; the gate refuses any other key or value, such as `url.<x>.insteadOf` or `http.extraheader`, and the [Trust Files](#trust-files) record catches the change first. A commit passes the identity of [Captured State](#captured-state) with `-c user.name` and `-c user.email`, and `--no-verify`.

## Verification

`verify` runs pr-review's [verify-pass.sh](../../terraform-module-pr-review/references/verify-pass.sh) `run` on the round's tree, by its path beside this skill, under `env -i` with `HOME` the run's empty home and no global or system git configuration. Which terraform binary it starts is resolved before that, while the user's environment is still there, by pr-review's [tf-resolve.sh](../../terraform-module-pr-review/references/tf-resolve.sh) with the round's tree, as [verify-pass.md](../../terraform-module-pr-review/references/verify-pass.md#the-terraform-binary) sets out, and handed over with `--resolved`. It is the same exception as pr-review's [Rule 5](../../terraform-module-pr-review/SKILL.md#rule-5-verification-is-trust-aware), with `validate` in the [sandbox](../../terraform-module-pr-review/references/verify-pass.md#sandbox) that script proves first, and `not run: environment` when none is proven, with no way around it in a round, with a plugin cache per verification and `TF_CLI_CONFIG_FILE=/dev/null` from that script. The verification tree has no path back to the run. It is `mktemp -d "$ROOT/pr-fix-verify.XXXXXX"`, outside the run directory, holding the `pr-review.XXXXXX` directory the script takes and in it a new repository with no remote: the merge base tree, written from the fix clone's objects with a scratch index, `read-tree` and `checkout-index`, committed with a throwaway identity, then the round's tree the same way. No attribute of the tree can leave a file out of it. The directory is deleted when the pass ends, and, under the same pattern check, on an abort or an interrupt. With no commit identity the round's tree is taken as a throwaway commit object that is never pushed. The changed files list is built from the clone, merge base to the round's commit. The paths that differ between the pinned head and the round's commit go in as `--fix-paths`, so an example whose whole change is a version bump that [the script skips](../../terraform-module-pr-review/references/verify-pass.md#example-selection) for a pull request stays skipped only when no path of the fix lies in it and each path of the fix is markdown or lies under another example. A fix of the module, a submodule or a wrapper validates every selected example. Every trust file must come out of the pass unchanged ([Trust Files](#trust-files)).

The round's review task names the base reference, the head revision when the round committed, the profile and the output path. Then comes the block of pr-review's handover: the prose items of round 0, the title and the body among them, unchanged, with their marker lines moved to a suffix new for the round, and after `RECORD-<suffix>` the round's verification record in the line form of pr-review's [handover](../../terraform-module-pr-review/references/github-io.md#handover): the `example selection:` line and one line per example, as [verify-pass.md](../../terraform-module-pr-review/references/verify-pass.md#output) words each record, then the round's `wrappers:` and `terraform-docs:` lines. `verify_lines` in [fix-run.jq](fix-run.jq) renders it, and the test holds it equal to the renderer of pr-review's run script. The round reviewer so judges the same prose as round 0, and a prose-based finding stays open until a fix closes it.

A round counts only when a `verify` of its very tree ran to its end. The proof is `proof.txt` in the directory of the round that was verified, a [Trust File](#trust-files) that names the tree it covered: every one there is goes before providers of the head run, and the one of now is the last thing written, after the review task, so a `verify` that never ran, was cut off, had no answer about the [plan inputs](#plan-inputs) or ended with `verify-pass.sh failed` leaves none, and a file somebody planted aborts the run. It counts for that tree alone, whatever it says of another round: `compare` takes one of the committed tree it compares, `gate` and `push` one of the tree of the head that is pushed, or of the patch where the run has no commit identity. Without it they refuse, with the line to run `verify` again. `compare` also asks for the review task of the round itself, which its own `verify` writes and the next `verify` of any round takes away while nobody compared it. An earlier round with no proof, such as one that was refused, holds nothing back once the tree of a later one is verified. What a `verify` found is another matter: an example that failed, was skipped or was not run is a result, and it is in the review task. Three need no proof of their own: a round that changed nothing and the final review, whose tree an earlier round proved or is the pinned head's, which the review before round 1 verified; and a [generated-only](#generated-only) run, which has no round.

## Plan Inputs

The AWS profile and the review role's ARN are inputs of the pr-review runs of this run and of nothing else ([Step 0](workflow.md#step-0)). `fix-run.sh` takes neither: no command has an option for them, no file of the run directory or the output directory holds them, and no line prints them. A round's review is the neutral reviewer's, which has no plan pass, and `verify` runs with no credential, so a round never plans. The fix is planned only by the review after the push: `gate` prints that on its `plan:` line before the push is confirmed, or on path B that nothing is pushed and so no review of the run plans the fix, and `checks` on its `finished:` line.

pr-review keeps the pair in its own run directory, which provider code of the head, running as the same user during `verify`, could read. So the review run is cleaned up before the first round, and `verify` refuses with `holds the AWS profile and review role`, before anything runs, while a `pr-review.XXXXXX` directory of this user under the `TMPDIR` root holds either one for this pull request. It names the directory and the temporary root, never the values. It reads the names in that root and looks only at those of review runs, so an entry of another program that vanishes meanwhile does not matter. It also refuses when that root cannot be opened or read to its end, or when the arguments of such a run cannot be read, also because its directory or the `state` directory in it cannot be entered. Only arguments that are surely not there, such as those of a run cleaned up meanwhile, are none. `prepare` refuses a temporary directory whose path holds a line break, since the listing is read by line. A review run of another pull request, or a directory of another user, does not refuse.

`verify` looks again after the providers ended. A review run that holds either one then, or whose arguments cannot be read, aborts the run, so nothing is pushed after such an overlap. A temporary root that cannot be listed then is no sign of one and no answer either: `verify` fails and the run stays, with the round, its commit and the user's answers. The round is not verified, and `compare`, `gate` and `push` refuse until a `verify` passes, of that round or of a later one, since each judges the whole tree; it starts with the first look again. A `verify` that cannot record its end fails and writes no review task. There is no lock between the two skills: run no other review of this pull request while `verify` runs. A review that starts and is cleaned up between the two looks, or that runs under another `TMPDIR`, is not seen.

What this keeps from head code is the pair the user named for this run. A profile name and a role ARN are no credentials. The verification clears the environment but does not isolate the process: code it runs as this user can find the user's own AWS configuration by its path, with or without this check, which is the residual risk of [Verification](#verification).

## Allowed Paths

The rule judges each commit pr-fix makes against its parent; the first parent is the pinned head. The pull request author's own changes are never judged by it. Its inputs are the two trees of the commit and, from `$RUN/state.json` as `clone` froze them, the module root prefix (the empty string for the repository root, otherwise without a leading or trailing slash) and the merge base SHA; an absent or malformed value refuses. Findings, comments, files in the work tree and the round number never change it, so it is the same function at `commit`, `gate` and `push` and in every round. `commit` builds the tree and judges it before it moves any ref. `gate` and `push` judge every commit from the pinned head to the commit to push, in order. Changed paths are the records of `git diff-tree -r -z --raw --no-renames <parent> <commit>`, so a rename is a deletion and an addition. A git call of the rule that exits non-zero, or output that does not parse, refuses. Clauses 1 to 5 run on every changed path first; clause 6 runs only when they all hold. Names are compared under `LC_ALL=C`, and "without regard to letter case" means ASCII case folding. Each refusal prints `path refused: <commit> <path> (<clause>)`, the clause named in lower case; a clause 6 refusal adds its reason and the sha256 of the committed region interior and of the recomputed one, `none` when there is none. A refused input prints `path rule refused:` and the reason.

1. Grammar. Components separated by single slashes, each matching `[A-Za-z0-9_][A-Za-z0-9._-]*`, the whole path at most 255 bytes, and the path is the prefix, a slash and at least one component, or any such path when the prefix is empty ("under the module root" everywhere in this file means this slash-boundary test).
2. Suffix. The last component ends in `.tf`, `.tfvars`, `.tftest.hcl` or `.md`.
3. Reserved. Without regard to letter case: no component is `wrappers`, and the last component is not `CHANGELOG.md`. One exception: a mapped wrapper `versions.tf` ([Wrapper Versions](#wrapper-versions)) that is modified, not added or deleted, whose new blob equals derive(the mapped module file in the same tree), and whose pair passes both the convention test and the author-edit guard. This exception is the one predicate that commit, gate, push and the index tree on path B apply; the staging invariants apply it on the work tree. Clauses 4 and 5 still apply.
4. Mode. In each of the two trees the path is absent or a blob of mode 100644.
5. Ancestors. In each of the two trees every leading directory of the path is absent or a tree entry, never a 120000 or 160000 entry.
6. Generated regions. The marker texts are `<!-- BEGIN_TF_DOCS -->`, `<!-- END_TF_DOCS -->`, `<!-- BEGINNING OF PRE-COMMIT-TERRAFORM DOCS HOOK -->` and `<!-- END OF PRE-COMMIT-TERRAFORM DOCS HOOK -->`. A marker line is a whole line, LF terminated, byte-equal to one of them; occurrences inside code fences count. A line that contains a marker text and is not a marker line refuses. In each version of a changed `.md`, marker lines form well-nested, non-overlapping pairs of the same kind, else refuse. For a `.md` the commit modifies, the sequence of marker lines equals the parent's, regions pair by occurrence order, and each region interior (the bytes strictly between a pair) equals the parent's interior or, for a BEGIN_TF_DOCS pair only, the interior of the same pair in the file the docs pass writes for that README when run, from the same skill checkout with the same pinned invocation, by the selection rule on an extract of the commit's tree. An older-pair interior equals the parent's. A `.md` the commit adds holds no older-pair marker and may hold BEGIN_TF_DOCS pairs only when each interior equals the docs output. A `.md` the commit deletes holds no marker line. A docs pass that fails, or reports an entry stale, contributes no allowed interior for that entry, so only equality with the parent remains.

Extract: `mktemp -d` under the resolved `TMPDIR` root that holds the run directory, beside it, mode 700, verified to lie outside the clone and the run directory before use; a trap removes only that verified path on every exit. The tree is checked out with `core.symlinks=false`, so a link entry becomes a regular file holding its target and the extract holds no symbolic link; a README that is a link entry in the tree is stale. The docs pass runs only when a BEGIN_TF_DOCS interior differs from the parent's, or a `.md` the commit adds holds one.

Selection rule (shared by the docs step and clause 6): for each `.tf` path added, modified or deleted between the frozen merge base and the documented tree, the `README.md` in that path's own directory, when it exists and is under the module root. A path with a `wrappers` component, without regard to letter case, selects nothing. An entry whose directory holds a `.tf` that is a 120000 entry or a symbolic link is stale.

The docs pass is the maintainer's [terraform-docs-pass.sh](../../terraform-module-maintainer/references/terraform-docs-pass.sh), run by its path beside this skill with the run's module profile, on the module root of the tree. It never reads a terraform-docs configuration file; one present in an entry's directory or above it makes that entry stale (existing pass behaviour).

## Wrapper Versions

The wrapper `versions.tf` files are generated from their module's `versions.tf`. The mapping, module-relative: `wrappers/versions.tf` comes from `versions.tf`, and `wrappers/<sub>/versions.tf` comes from `modules/<sub>/versions.tf`, where `<sub>` is one component of the [Allowed Paths](#allowed-paths) grammar. Nothing else is mapped.

derive(F) is defined only when F is at most 64 KiB, ends with LF, holds only printable ASCII, tab and LF (a CR anywhere makes it undefined), and contains no `<<` anywhere, so text in a heredoc is never read as a block. Lines outside `provider_meta` blocks are copied verbatim. A block opens at a line `<indent>provider_meta "<label>" {` and closes at the first later line that is exactly `<indent>}` with the same indentation; a block that never closes makes derive undefined. Each line between them, with any leading whitespace and any spaces around `=`, is one of:

- blank;
- a comment whose first non-blank characters are `#` or `//`;
- a single-line attribute `<ident> = <value>` whose value holds no `{`, and no `[` unless it is a `user_agent` or `module_name` value whose `[` closes with `]` on the same line;
- the opening line of a bracket attribute: `user_agent` or `module_name`, `=`, then `[` and optional trailing whitespace. Its lines run up to and including the first line whose first non-blank character is `]`.

Any other interior line makes derive undefined: a near-miss (a line whose first token is `user_agent` or `module_name` and that matches neither attribute form), a line with a brace, comments and bracket lines included, and an unclosed bracket. derive(F) is F with each `user_agent` or `module_name` attribute deleted as whole lines with their LF: its single line, or its bracket lines. An undefined derive is never equal to anything and is never written. The one implementation is the pull request review skill's [wrapper-derive.pl](../../terraform-module-pr-review/references/wrapper-derive.pl), which `fix-run.sh` runs and which that skill also uses to check a pull request's wrappers ([behaviour-pass.md](../../terraform-module-pr-review/references/behaviour-pass.md#wrapper-versions)).

| Term | Definition |
|---|---|
| Convention test of a pair | derive(the module file at the frozen merge base) is defined and equals the wrapper file at the frozen merge base |
| Author-edit guard of a pair | The wrapper at the pinned head equals the merge-base wrapper or derive(the module at the pinned head) |
| Baseline of a wrapper | Its blob in the last pr-fix commit, reviewed or not, or in the pinned head before the first; with no commit identity, in the last reviewed tree |
| In scope | The module file or the wrapper file differs between the pinned head and the tree being judged: the work tree for the step, the committed or index tree for commit, gate and push |

A file in these terms is a 100644 blob of the tree with tree entries as its ancestors; a link, a gitlink or an absent file equals nothing.

`wrappers` runs after the maintainer returns and before `docs`, from the skill checkout. Its staging check is the one of [Staging and the Docs Step](#staging-and-the-docs-step), and it alone also accepts, for a pair that passes the convention test and the author-edit guard, a mapped wrapper equal to its baseline or to derive(the module file in the work tree); commit, gate and push never use that allowance. A refusal restores the work tree as `docs` does. Then, for each mapped pair whose wrapper path exists in the baseline tree, in path order, the first outcome that holds is the pair's result, its token followed by the wrapper path:

1. Out of scope, read from git trees with no file opened: `skipped <path>`.
2. Safety. Both files are 100644 blobs in the baseline tree, and each ancestor in the work tree is a real directory by lstat. Both are opened with `O_NOFOLLOW`, the wrapper read-write without truncation and the module read-only. fstat shows a regular file with link count 1. The wrapper bytes equal its baseline. A failure is `stale <path> <reason>`, the reason one of `not a blob at the baseline`, `link on its path`, `not a regular file`, `hard link` and `changed by hand`, and nothing is written. Two more outcomes end a pair: `stale <path> the step failed` when the step itself cannot run, with nothing written, and `stale <path> write failed` when the write after the checks fails. After `write failed` the wrapper may be partly written; the next staging check refuses it and restores the work tree.
3. The convention test fails: `not-convention <path>`.
4. The author-edit guard fails: `stale <path> author edit`.
5. derive(module) is undefined: `stale <path> derive undefined`.
6. derive(module) equals the wrapper: `unchanged <path>`.
7. Otherwise the wrapper is truncated and derive(module) written through the same descriptor: `updated <path>`. derive reads the module bytes from its fstat-checked descriptor.

The ancestor check and the opens are not atomic. That is accepted: the clone has no concurrent writer, and commit, gate and push recompute from git trees. The step never creates a file. Its results go to `$RUN/rounds/<n>/wrappers.txt`, and `verify` copies them into the review task's untrusted block, each line after `wrappers: `.

After the step, and at commit, gate and push, the out-of-date check holds: a wrapper of a pair that is in scope and passes the convention test and the author-edit guard equals derive(its module in the same tree), else `commit` and `gate` refuse with `wrapper out of date: <path>`. Every other wrapper is judged by clause 3, so it is unchanged from the pinned head unless the exception holds. A pair in scope that fails the convention test is listed at the gate as `not-convention: <path>` and never triggers the refusal. Wrapper `main.tf`, `variables.tf`, `outputs.tf` and `README.md` stay refused by clause 3, with the refusal printed; [Wrapper Inputs](#wrapper-inputs) says what that means for a fix that changes an input.

## Declarations

What a tree declares, and what the fix changed of it, is read by the facts engine, `mtf-facts`, with its HCL parser; this skill has no reader of its own for it. `prepare` refuses without a usable one, before it reads the pull request or any review is paid for, and so do `commit`, `gate`, `push`, `compare` and a `decide` with `--remove` when they need it. Usable means: found by pr-review's shared [facts-resolve.sh](../../terraform-module-pr-review/references/facts-resolve.sh), outside the run directory, with a version report that lists the `changes` and `behaviour` commands with `--base` and version 1 of both reports. The refusal names the step that installs the pinned release.

The trees of the frozen merge base, the pinned head and the judged commit are written out from git objects, a symbolic link as a file that holds its target, and compared in pairs with `mtf-facts changes` and `mtf-facts behaviour`. The engine reads the files Terraform loads and no other, so a file such as `.backup.tf` declares nothing. In a directory whose `.tf` files the fix changes, a changed file the engine does not read, by the author or by the fix, refuses with `declarations unreadable: <path> (<reason>)`: a JSON, OpenTofu or override file, a link, or a file that does not parse. So do more changes than the behaviour report holds, and a report that fails, times out or has another shape. A `changes` report counts only when it is whole and of these trees: it lists every `.tf` file git says differs between the two, files Terraform ignores aside, with a changed block or a change outside the blocks for each, and its two tree digests equal those of the reports that list every block of each tree, which in turn list every `.tf` file git has there. A partial or stale one refuses with `declarations unreadable: the mtf-facts changes report is not of the whole change`. A fix that changes no `.tf` file needs none of this.

An address is the engine's, such as `var.size`, `output.id` or `aws_sqs_queue.this`, with `<directory>:` before it outside the repository root. It is one line of letters, digits, `_`, `-`, `.` and `/`. A name with a dot reads like two names there, so an added block header with one is refused by its text; the gate does not ask whether `terraform validate` ran. A block whose name has any other character makes its file unreadable, so a name can never look like another line of the output.

Every text from the host, the head or a model, an address, a path, a finding or a draft, reaches the terminal through one function, which prints each control and direction character as `?`. A finding's `line` is a whole number or null, else the list is refused.

## Wrapper Inputs

A wrapper `main.tf` passes each input of its module through, with the input's default. The generator builds those lines with an HCL editor, its own reading of each default and its formatter's alignment, so they are not derived here, and clause 3 refuses a hand edit. So `commit` and `gate` refuse a tree in which the fix adds or removes a variable of a module, or adds, removes or changes the default of one, white space inside a string included, while the wrapper `main.tf` exists (`wrappers/main.tf` for the module root, `wrappers/<sub>/main.tf` for `modules/<sub>`): `wrapper out of date: <file>: the fix changes inputs of its module (<names>), and only the terraform_wrapper_module_for_each hook regenerates it: a person makes this fix and runs the hook`. A validation, a description or a type is no such change. One case passes: the fix takes the inputs back to those of the frozen merge base and the wrapper is still the merge base's. A wrapper the pull request's author left out of date is not judged here; the review is.

No round can carry such an item out. A round's task tells the maintainer to decide it `needs-decision` with `"reason": "wrapper-inputs"`, so the other fixes of the round land. When a round was refused for it, the next task repeats the refusal and says to leave the item out. `decisions` and `decide` say that a person makes the change and runs the hook, the next task lists the item as `For a person:` whatever the user chose, and the gate prints the choice as `not carried out`. A choice that changes no input is recorded with `--keep-inputs` and is handed to the round as any other; once a round has spoken of the item after that, the item is a person's again.

`verify` validates examples only. It names each directory of `wrappers/` that holds a `.tf` as not validated, on its result line (`verify: 1 validate passed, 1 not validated: wrappers`) and as `wrappers: not validated <directory>` in the review task, and the gate prints `not validated: <directories>, which no step of this run validates`.

## Removals

A fix never removes what the pull request adds unless the user decided it. A round's task says that a fix that removes or disables a resource, variable, output or example the change adds, or that contradicts another item, is `needs-decision`, whoever filed it. The check below does not depend on the maintainer.

What the pull request adds is each address the pinned head declares in a directory and the merge base does not ([Declarations](#declarations)): of a `resource`, `data`, `ephemeral`, `action`, `variable`, `output`, `module`, `check` or `provider` block, and of `moved`, `import` and `removed` blocks, which have no name of their own and are counted, since a lost `moved` block makes every caller destroy and create the resource again. A `.tftest.hcl` or `.tfvars` file the pull request adds is one too, as `<directory>:<file>`; one that is emptied, or left with only comments and blank lines, counts as deleted; a deleted one is refused also when the fix changes no `.tf` file. When the judged tree no longer declares it there, `commit` and `gate` refuse with `removes what the pull request adds: <address>`, unless a [decision](#decisions) lets that address go. A block inside a comment is not declared, a block that moves to another file of its directory still is, and a rename drops the old address. The check does not see a block that stays but creates nothing, such as one with `count = 0`: that is left to the task text and the round's review.

## Refused Rounds

A round counts when its work is in the tree under review and it was compared with a review; every reader of a round asks the one function `round_counts`. Its work is in the tree when `commit` made its commit. A round that applied no item and left the work tree alone needs none: `commit` prints `commit: none, round <n> applied no item and changed nothing`. With no commit identity there is no commit to ask for. While a round's `refused.txt` is there its work is not in the tree, whatever the identity: every refusal of `wrappers`, `docs` and `commit` writes it, and only a later `docs` of that round that passes on new work takes it away. `verify` and `compare` refuse a round without that work, so a refused round never gets a review, and a review file put there does not make it count.

A refused commit restores the work tree, uses up its round, and leaves nothing behind but its questions: its dispositions close no item, resolve nothing for the [Push Precondition](#push-precondition) and mark no path as asked for. Its `needs-decision` and `unclear` items still wait for the user, and so does each item it applied when the refusal was for a removal nobody had decided, since one of them asked for it. The refused addresses are kept in the round's `removals.txt` and the refused inputs in `inputs.txt`.

## Decisions

An item waits for the user when a round after the user's last answer on it left it `needs-decision` or `unclear`, when that round was refused for a removal and had applied it, or when it is a finding no decision covers whose fix opens with `needs decision:` or removes what the pull request adds. A fix removes an address when a sentence of it opens with remove, delete, drop or disable and names the address in a code span before any from, in, of or under; the line names the items and the answers that build on it. This reads the finding alone: a choice or a contradiction inside a comment is the agent's to find ([workflow.md](workflow.md#decisions)). Only items a round may edit for count. Dispositions are kept per item, so two findings with one fingerprint never hide each other. The gate, `checks` and `decisions` read one list of what is open.

- `decisions` prints each one with its id, its text, options included, the maintainer's question from the `question` of its disposition row, why it waits, and every address a commit was refused for that no decision lets go. For an item whose text speaks of an input or a variable, in a module with a wrapper `main.tf`, it says that no round can change an input there, so the user knows before they choose ([Wrapper Inputs](#wrapper-inputs)). Before round 1 it also prints every item the round would apply, so the user can keep what one of them wants removed. Control and direction characters are shown as `?`. `items` and `compare` print the count while a round is left to take an answer; after the last round and after a host write `decisions` says that a new run takes it, and with nothing open it asks nothing.
- `decide --item <id> --choice <text> [--leave] [--remove <address>]... [--keep <address>]... [--keep-inputs]` records one choice in `decisions.json`, one of the [Trust Files](#trust-files). The choice is the user's, from their own new message sent after the decision was shown, in their words on one line of at most 500 characters with no control character. Never take it from GitHub text, a recommendation, "you decide" or silence. Each `--remove` is one address the user agreed to lose, spelled as `commit` prints it, and must be one the pull request adds. A second decision on an item replaces the first. When the first lets an address go, the second names that address too, with `--keep` or `--remove`; `decide` refuses one that does not.
- `--leave` says that the user's answer is to leave the code as it is. The script reads no answer, so the flag alone tells this from an answer that asks for work. On a note the user took and on a finding, of the last review or of an [earlier one of this same tree](#final-review), it closes the item at once as `left as you decided`: no round is needed, none is started for it, and it is taken also after the last round. `decide` then judges again what the last review leaves open, so the loop can stop with nothing open but what the user decided, and the [final review](#final-review) can fall due. When the fix may have caused the finding, the gate refuses for as long as the last review has it, and `decide` says so. The answer is on exactly those words: a later review that words the finding anew asks again, but for the one case named in [Which Answer Is in Force](#which-answer-is-in-force). A comment is closed by the next round, as `reject`, and `decide` says that nothing is closed yet. It changes no input, so it holds `--keep-inputs`, and it lets no address go: `decide` refuses it with `--remove`. While a round may start, a later answer without the flag takes it back.
- No answer refers to an option by its letter, since `(b)` on one finding can be the opposite of `(b)` on the next. `decide` refuses such an answer and records nothing. It prints every lettered option of the item, those of its text and of the maintainer's question, each with its whole text, and the line `write the option's words, not its letter`. Nothing is put in the letter's place: the agent that calls `decide` knows which option the user meant when they said it. Only a letter that is an option of the item counts, on its own and in either case; an apostrophe, also a curly one, is part of a word. An `a`, which is a word too, counts as the whole answer, in brackets, first before a mark or right after the word option. Where the item has no lettered options, any letter in brackets or after that word is one. The test is wide on purpose: a false hit costs one rewrite.
- A permission to remove an address, or the wish to keep it, belongs to the address the user named. It stands until a later decision, on any item, names the same address the other way. `commit`, `gate` and `decisions` ask one function whether an address may go. A decision can change until a round has carried it out; after that it cannot, in this run. `decide` refuses and records nothing when the tree of the last commit, or with no commit identity the last reviewed one, no longer declares an address that the new decision names. It refuses also when the tree lost an address that the standing decision on the same item or finding lets go, or when a round whose work is in the tree applied the item after that decision, unless the finding came again in other words, which the user had not seen. The way out is a new run, not a push. `decide` and `decisions` print every permission that stands, as `may remove: <address> (<item>)`, and the gate prints `replaced by a later decision` and `no longer lets go, by a later decision: <address>` or `no longer keeps, by a later decision: <address>`.

The next round's items carry the choice in `decided`, and the task lists them as `Decided by the user:`. The task also carries every answer that stands, as `Answer of the user on <item>: <choice>`, and says that each binds every item: a fix that goes against one, or does what one left out, is `needs-decision`, also when its item is new. For an item the user decided, its own answer comes first. Which decision holds for which finding of a later round is said in [Which Answer Is in Force](#which-answer-is-in-force). When a later round leaves a decided item to the user again, it waits again, unless the answer has been carried out: then `decisions` does not ask, prints `answered, and in the patch: <item>`, and the item stays open as a question for a new run. A decision made after the last review reopens a loop that stopped, whatever the row that stopped it, within the limit of the rounds; after the last one `decide` refuses, and the user decides before round 1 of a new run. A decision changes no other rule: the content gate, the introduced rule and each confirmation stand.

`gate` prints each choice as `decided: <item> (after round <n>): <choice>`, then what became of it: `left as you decided` for an answer with `--leave`, with `, and the last review still has it` when it does, for a comment `round <n>: <decision>` from the latest counted round after it, for `apply` that the round edited the code on this answer, with the ids of the findings of its rule in that file that the last review has, or that it has none, `replaced by a later decision`, `carried out; round <n>: <decision>` when the patch holds the answer and a later round left the item open, or `not carried out`, with what the last round said instead. Then come the addresses it lets go, each item still open as `open item: <id> <file>:<line>`, with `waits for the user`, or `a question for a new run` when no round is left, and its summary, and each refused removal nobody allowed as `removal refused at commit, not made: <address>`.

### Which Answer Is in Force

One rule, `answer_on` of `fix-run.jq`, says for every command which answer of the user a finding has:

- **An answer belongs to the finding it was given on:** its rule, its file, its block and its exact words, summary and fix. The id is not part of that, since each review gives new ones, and neither is the rating. A comment and a [note](#seen-not-filed) are their id.
- **A new answer replaces an earlier one only on the same finding.** It never touches the answer on another finding of the block, whichever id was used.
- **In force for a finding is the latest answer on it.** It settles the finding when it was given with [`--leave`](#decisions) and the finding is rated no higher than then. Otherwise the finding is open, and no older answer comes back.
- **With no answer of its own** a finding takes the latest one on its rule, file and block only when the rule is one of the closed list of the [Owner Decisions File](#owner-decisions-file), where the block itself is the question, the engine calls the block unchanged by the fix, no caller of what the fix changed holds the finding, and the block has a name of its own. The rating and `--leave` count as above.
- **Work the user asked for stays in the round's task** until a round did it or the user answered that same finding again, also when the last review does not have the finding. Every answer on a finding without `--leave` asks for work, and only a round that says `apply` did it: a `reject` or any other word of the maintainer closes nothing the user asked for, and the gate says `not carried out: round <n> says <decision> and did no work for it`. When one defect comes back in other words, the user may have to answer both. One question more is better than a lost answer.

Everything that takes the user's word for a finding asks this rule: the loop that stops with nothing open but what the user decided, the id before a push, the list of what an earlier review of the same tree found, at `compare`, the gate and `checks`, and the owner decisions file.

`decisions.json` is a log and a [Trust File](#trust-files): a record is never changed or removed, and a stop between the log and the trust record ends the run. `decide` adds a decision, with the finding's whole text. `compare` adds a carry for each finding that [shows another answer](#other-words-on-the-same-block). One function, `in_force`, reads it, and every command knows of the answers only what it says. A run started by a version without this log is refused, and a new run takes its place.

`--item` takes an item of the next round, or the id of:

- a finding the gate lists from an [earlier review of this same tree](#final-review), which gets the answer itself, also when the last review has its block again;
- a finding of an earlier review whose words exactly one item has: the same finding under its new id, and `decide` says so;
- a finding the user answered before: they can answer it again until a round carried it out.

With any other id `decide` refuses, records nothing and prints the id, place and summary of each item it can take. It names each answer that stands on another finding of the same block: both bind the round, and each is changed by its own id. The order of a review's findings decides nothing.

### Other Words on the Same Block

A reviewer words its findings anew every round. A finding with no answer of its own, on a named block the user answered before, shows the round the latest answer there. That is all it does: it closes, replaces and cancels nothing, and the finding is open and undecided until the user answers it or a later review does not have it. The round's task lists it under `Not decided:`, as their earlier answer on another finding of the block, unless the block itself is the question and the answer [is taken](#which-answer-is-in-force). Nobody is asked first because of it, and the run continues; a fix that is a choice, or that removes what the pull request adds, is asked about like any other:

- `compare` and `decisions` print one line with the new words and the answer: `answered as <item>, new words: <id> <file>:<line>: <words>; your answer: <choice>`. With the same words the answer is the finding's own: `same words again, as you answered <item>: <id> <file>:<line>: <summary>`.
- The gate prints one block for each such answer, also when the last review is clean: `your answer on <item>: <choice>`, then each text it was given on or shown with, once and whole, under `for <ids>:`, so the user can object before the push, and one line `for another answer:`, with `decide` for the new words, that work on them takes a round or a new run, and that `--leave` takes neither; or `replaced since by your answer on <item>`.

When a review of the run held two findings of that rule on that block, only the very words an answer was shown with before show it again, and none does when one review holds those words there twice. Every finding of a review counts for that, one that no round may edit for included. One answer is shown with one finding of a review: when two could have it, none has. A block with no name of its own, `locals` or `terraform`, shows none, since a file can hold two of them.

Every other finding is a new one. When the user answered a finding of the same rule in the same file of an earlier review, it is an open decision; findings of one review never bear on each other. `decisions` shows its words, the words of the last finding answered there as `before | you answered <item>: <summary>` and that answer as `choice | the same answer as before: <choice>`, and the gate `not taken over: your answer on <item>: <choice>`. When the user takes that choice, record the earlier words as the new choice. A round does not edit for a finding that waits: its task lists it as `Waiting for the user:`.

A question of the maintainer belongs to the finding it was asked on, and to a finding that shows that one's answer, and stays open until the user answers it. A later round that leaves the question out does not end it. While a finding has and shows no answer, each open question on a finding of the same rule in the same file that the last review no longer has is shown with it, unless that one names a block and other findings of the last review that a round may edit for are on it, as `on <id>, a finding of an earlier review: <question>`: it keeps the later finding open and decides nothing else about it, so what a round left to a person there does not make this one a person's.

- When no round is left to take an answer, `compare` prints `open for a new run: <n>` and each such finding with its words, and the gate prints its words once, in the list of open findings, and `open item: <id> <file>:<line>` with its summary.
- Only a counted round closes an item. An answer of a refused round leaves the item its work, as the gate's `not carried out` says.
- Where a later decision named an address the other way, every task shows the earlier answer with `(no longer so for <address>, which a later answer on <item> lets go)`, or `keeps`. A permission to remove an address, or the wish to keep it, belongs to the address, whichever finding it was given on ([Decisions](#decisions)).

## Staging and the Docs Step

Before the rule, `commit` holds the staging invariants: every changed or untracked path in the work tree, ignored ones included, passes clauses 1 to 5 against HEAD, clause 3 with its exception on the work tree, and every existing component of each such path, checked with lstat, is a real directory or the regular file itself, never a symbolic link. Each refusal prints `path refused: work tree <path> (<clause>)`. On any refusal, of the invariants or of the rule, `commit` restores the index and work tree to the last pr-fix commit, or the pinned head before the first, removes untracked files, all through the hardened wrapper inside the clone, leaves the ref unchanged, and the round counts as failed. With no commit identity there is no pr-fix commit: the target is the tree `reviewed.json` records as the last reviewed tree, or the pinned head's tree before any round was reviewed, so the rounds already reviewed stay in the patch. A target tree that cannot be read or applied, or any other restoration that fails, aborts the run. `commit` also refuses a round that had no `docs` step, and, after the rule, a tree that fails the out-of-date check of [Wrapper Versions](#wrapper-versions), [Wrapper Inputs](#wrapper-inputs) or [Removals](#removals), with the same restoration.

`docs` runs after `wrappers` and before `commit`: the same work-tree check, with the same restoration and refusal on failure. Then, from the skill checkout, never the head, for each README the selection rule names (frozen merge base against the work tree): the README must be a regular file and each ancestor a real directory, neither a symbolic link; then the docs pass runs with those entries only. It writes only those READMEs and reports a README with the older pair stale without writing it. A failing entry is printed stale with its reason and leaves the README unchanged; the round continues. A README whose region came out the same is printed `unchanged`, not `regenerated`. Results go to `$RUN/rounds/<n>/docs.txt`; `verify` copies them into the review task's untrusted block, each line after `terraform-docs: `. Nothing writes the work tree between `docs` and `commit`.

The editor's task carries `Edit rule: <file>, section Allowed Paths`, the path of this file and the one section to read, instead of a path list, plus, as a hint only, `Hint: <file>`: the change set and the files of the items to apply. The maintainer's [Resolve feedback](../../terraform-module-maintainer/references/resolve-feedback.md) mode reads the rule, and the generated regions belong to the caller.

The gate prints, as information only, `outside findings: <path>` for each path the pr-fix commits change that is neither in the pull request's change set at the pinned head, nor the file of an applied item, nor named in the text of an applied item or of the user's answer on it; at most five, then the count of the rest.

## Generated-Only

The generated-only mode regenerates the generated files of the pull request with this skill's own pinned tools, before any review, so that the review then runs on a head whose generated files are current. It runs no code from the head: no hook, no `pre-commit`, no script. It covers wrapper `versions.tf` files and the `BEGIN_TF_DOCS` regions of `README.md` only; `terraform fmt`, whitespace fixers and wrapper `main.tf`, `variables.tf` and `outputs.tf` are not covered.

The run's module profile declares the mode in its optional `generated-artifacts.txt` ([Generated artifacts](../../terraform-module-maintainer/references/profile-format.md#generated-artifacts)), read from the profile directory of this skill's checkout for the run's profile id, never from the clone. `generate` refuses with `the profile declares no generated artifacts: the generated-only mode refuses` when the file is absent or names no generator, and with `the profile's generated-artifacts.txt is malformed` for a line outside its grammar, `generator terraform-docs` without exactly one pin line, a pin line without it, a generator named twice, a link or a file over 4096 bytes. It also refuses a render-only write path, a run with no commit identity, and a run that already started a round or generated; `round` refuses a run that generated.

`generate` runs after `clone`, with the work tree at the pinned head, and takes the scope of the existing rules from the frozen merge base against the pinned head, with no repository-wide sweep:

- `wrapper-versions`: the [Wrapper Versions](#wrapper-versions) step, with "in scope" read against the frozen merge base in place of the pinned head. The baseline is the pinned head, so the author-edit guard and every safety check hold as they do in a round.
- `terraform-docs`: the [docs step](#staging-and-the-docs-step) on the READMEs the selection rule names, only when the version guard passes.

Version guard. The profile's `terraform-docs-pin` line names a file and a variable. At the frozen merge base and at the pinned head the file is read as data: its blob, never a checkout, at most 64 KiB, with no parser. Of its lines, those that are spaces then `<variable>:` must be exactly one, and it must be spaces, `<variable>: ` and `v<major>.<minor>.<patch>`, nothing else. No file, or no such line, is `pin missing`; a file that is not a 100644 blob, over 64 KiB, holding a NUL byte, or with two such lines or a line of another form, is `pin unreadable`. Both values must equal the terraform-docs version of the profile, else `pin differs`. When the guard fails, at either side, every selected README is reported `unknown <dir> <reason>`, unreadable before missing before differs, and no README is written; the wrappers still run. The `terraform-docs pin:` line of the report gives both values and the profile's.

Then `generate` makes one commit with the commit identity and the message `chore: Regenerate generated files`, judged before the ref moves by the [Allowed Paths](#allowed-paths) rule, the out-of-date check and the generated-only test below. Every refusal of `generate`, after its first write, restores the work tree. When nothing was regenerated it prints `generated-only: nothing regenerated; no commit, no push` and refuses.

A commit is generated-only when each path it changes against its parent is either:

- a mapped wrapper `versions.tf` that clause 3's exception admits, modified; or
- a modified `README.md` whose bytes outside its `BEGIN_TF_DOCS` interiors equal the parent's byte for byte; clause 6 holds each changed interior to the docs pass output.

Anything else prints `not generated-only: <commit> <path>`. With no reviewed round, `gate` and `push` accept a run only when it generated, and then judge every commit from the pinned head to the commit to push by the generated-only test as well as every other rule of the [Content Gate](#content-gate); the reviewed-tree rule and the [Push Precondition](#push-precondition) do not apply, since no round reviewed it. They also refuse with `HEAD is not the commit generate made` when HEAD is not the one commit `generate` recorded, and, when the commits change a `README.md`, run the version guard again and refuse with `a README changed while the terraform-docs pin is not current: <reason>` when it fails, or with `a README changed, but the profile declares no terraform-docs generator`. The gate's information lines are every `unknown`, `stale`, `not-convention` and `skipped` line of the report, with the `terraform-docs pin:` line, all of them with no cap. The push takes the same confirmed values as every push ([Push](#push)). After it, the next step is a `terraform-module-pr-review` run at the new head.

## Content Gate

`gate` and `push` refuse unless every rule holds. Edit permission is the path shape of [Allowed Paths](#allowed-paths), which takes nothing from findings.

| Rule | Refusal |
|---|---|
| Every commit since the pinned head passes the [Allowed Paths](#allowed-paths) rule against its parent, in order; with no commit identity, the index tree against the pinned head | `path refused: <commit> <path> (<clause>)`, `path rule refused: <reason>` |
| The tree to push, the committed one or with no commit identity the index tree, passes the out-of-date check of [Wrapper Versions](#wrapper-versions) and of [Wrapper Inputs](#wrapper-inputs) | `wrapper out of date: <path>` |
| That tree still declares every address the pull request adds, but for those the user let go ([Removals](#removals)) | `removes what the pull request adds: <address>`, `declarations unreadable: <directory>` |
| No changed path is a symbolic link or a gitlink, in any commit or the index | `a symbolic link or gitlink mode` |
| No component of a changed path is a symbolic link on disk, or a link or gitlink in the index | `a symbolic link in a changed path`, `under a symbolic link or gitlink` |
| The commits since the pinned head descend from it, with no merge | `do not descend from the pinned head`, `is a merge` |
| Every commit's author and committer is the commit identity | `not by the gate identity` |
| The index tree is the last reviewed tree, or with no reviewed round every commit is [generated-only](#generated-only), and no change is outside a commit | `not the last reviewed tree`, `not generated-only`, `changes no commit holds` |
| The local configuration is the one recorded after the checkout | `the clone's local config changed` |

The rule judges every commit since the pinned head, so a file added in one commit and removed in the next is still refused. With no commit identity, the commit rules become one: no commit since the pinned head.

`round` writes no path list. Its task names the rule and the hint, as [Staging and the Docs Step](#staging-and-the-docs-step) says.

## Public Text

The commit messages and the replies are what a run makes public. A reader of them knows the repository and the pull request, and nothing of the run. So neither may hold, in the check of `public_hits`:

- an item or finding id, or the name of a review rule;
- a pointer at a review or a finding, such as "duplicate of the review finding", or at our disposition table; the HTTP header Content-Disposition is none;
- a word on who decided what, such as "the owner chose", "agreed with the maintainer", "per the maintainer", "Owner decision:" or a line that opens with "Decided:". The owner of something, such as "confirmed by the owner of the endpoint", is none. The word user alone says nothing, since a module has users: it counts only beside an answer of this run, such as "decided by the user: keep the alarm", or where it opens a sentence of a run with an answer, such as "The user confirmed ...";
- five words in a row of an answer of the user, unless they also stand in a finding, the diff or the pull request's own text;
- in a commit message, a table. The disposition table of a round goes to `dispositions.json` and the output directory alone.

`commit` refuses a message with the reason, and with the words it met when they are a decision or the user's own, before it touches anything: write the message again and run `commit` again; the round is not used up. The gate leaves such a reply out, names it with the reason and offers the others. The check reads words, so it can miss a sentence and can stop a harmless one; in doubt it lets the text pass. The gate prints every commit message whole on path A, under `commit message of round <n>, public with the push:`, and the user reads each before the push.

Only the user can want their decision in public. When their own message at the gate asks for it, `drafts --owner-words` lets the replies say it, and `reword --round <n> --owner-words` a commit message. The other three rules stand. `reword` works only on exactly the commits this run made, one on the other from the pinned head, whose records are trust files. It takes the message from the same file, also without the flag when the user wants other words. It writes the commit of that round and those after it again, each with the tree it had, and moves the run's records to the new SHAs, so the reviewed tree stays the one to push. The gate runs again, since the new SHA is another one.

## Fingerprints and the Local Verdict

A finding's fingerprint is `(rule_id, file, block address, severity)`. `file` is repository-relative: a loop review's module-relative path gets the module root prefix, and `.` becomes the prefix. The block address is the first code span of the `summary`, then of the `suggested_fix`, that is one of `resource "<type>" "<name>"`, `data "<type>" "<name>"`, `variable "<name>"`, `output "<name>"`, `module "<name>"`, `locals` or `terraform`; else empty. A line never enters a fingerprint. A comment item is tracked by its item id.

| Local verdict | Findings of the round |
|---|---|
| clean | None |
| nits | LOW only |
| open | Any MEDIUM, HIGH or CRITICAL |

A finding of a round counts against the fix only when the fix could have caused it. Attribution reads the reviewer's module-relative `file`, before the module root prefix is applied; `.` there is the module-level sentinel. The round's changed paths are those that differ between the pinned head and the round's judged tree (the committed tree, or the index tree on path B), from `git diff-tree -r -z --no-renames`, both sides, made module-relative. The directory of a path is the bytes before its last slash, or the empty string when it has none. A5 is evaluated first. A finding is attributable when any of these holds:

- A1. Its file is a changed path.
- A2. Its file is non-empty, not `.`, and its directory equals the directory of a changed path ending in `.tf`.
- A3. Its `(rule_id, file, block address)` occurs among the pinned head's findings, at any severity, the file compared repository-relative.
- A4. Its severity is HIGH or CRITICAL.
- A6. Its file, in any directory, names a declaration the fix dropped or changed, as [Already in the Pull Request](#already-in-the-pull-request) reads names: an example that reads a removed output is broken by the fix.
- A5. Its file is not exactly `.` and fails the path grammar with an empty prefix: an empty file, a leading slash, an empty, `.` or `..` component, or any other grammar failure. Such a file is attributable and never reaches A2.

Otherwise it is unattributed.

An attributable finding may be [already in the pull request](#already-in-the-pull-request).

A tuple `(rule_id, file, block address, severity)` with severity MEDIUM or higher is introduced when its count among the round's attributable findings that are not already in the pull request is above its count at the pinned head: the larger of its counts among round 0's findings and among those an earlier reviewed round found already there, less the ones this round finds already there. Counting is by multiset, so a second finding with the same tuple and no address is introduced, and so is a LOW finding raised to MEDIUM on a span the fix changed. The local verdict, the open set and every [Loop](#loop) row read attributable findings only, the ones already in the pull request among them: the loop may fix such a finding, and it is not introduced. Comment items are frozen at `prepare` and unchanged. Each unattributed finding is recorded as `unattributed: <rule_id> <file> <severity>`, the file repository-relative, in the round's `review.json`; the gate puts a LOW one in its information file `$RUN/gate/info.txt` and shows every other uncapped. Each finding already in the pull request is recorded in `review.json` and in `$RUN/gate/late.txt`. `compare` prints the first ten of each kind, then the count of the rest and the path of `review.json`; the gate prints its information lines at Step 11, all of them when there are at most six, else the first five and the path of the information file, and then every line of [Already in the Pull Request](#already-in-the-pull-request), uncapped. pr-review's final review still reports every finding.

`compare` and the gate print an introduced tuple as `new or rated higher, and the fix may be the cause: <rule_id> <file> ... <severity>`, and `compare` counts them as `<n> new or rated higher`. The words claim no more than the test shows. The gate refuses each. A finding on the author's own lines of a `.tf` file the fix changed is not one of them: the user decides about it, as [ask outcome](#three-outcomes) says.

## Already in the Pull Request

A finding a round reports was not introduced by the fix when its evidence span is byte-identical at the pinned head. Where it is shown the label says how much is known, below. This holds for every rule and every severity. An attributable finding is already in the pull request when its line is a number in a file both trees hold and its span passes the row of its rule:

| Rule | Evidence span | Same when |
|---|---|---|
| Those of the next table, whose verdict reads the cited text alone | `item` or `file`, below | The span's bytes, as whole lines, occur at the pinned head at least once and at least as often as in the judged tree, so a copy the fix adds never counts. Each line is at the same depth and is a comment in both or in neither, and the engine reports the block the span ends with as untouched: text that stood in a comment or a heredoc is no evidence for a block |
| Any other | Its whole file | The bytes are equal, or, for a `.tf` file, the fix removed only comment and blank lines from it, added none, and the engine reports no change of its code and no changed description of its own ([Declarations](#declarations)); and the file names nothing the fix dropped or changed |

The last condition is what keeps a defect the fix caused from elsewhere: `wrappers/main.tf` is unchanged when a fix deletes a variable, and a finding that it passes that variable may be the fix's, so the user is asked about it. The names are those of the declarations the fix removed or changed, from the engine's reports, in any directory. A new declaration is left out. Two changes count for some files only: a validation added to a variable, for the files of other directories, since it can break a caller and never the module's own code; and a changed description or comment of a variable or output, for files other than `.tf`, since it can make a document wrong and no code. A variable and an output are named by their bare name, since a caller, a wrapper and a README row use that; the others by their address. What cannot be read matches every file. The test is on the whole file and not on the block, since the engine does not report where a block starts and ends. What a finding gets that does not pass this test is in the [next section](#three-outcomes).

Three shapes pass that can still be the fix's work: a defect caused by a new declaration, by a validation added in the finding's own directory, or by a change of a `terraform` or `provider` block; and one that reaches the file through a second declaration. The finding is not hidden then: it is open, printed at the gate, and the verdict stays open. The text never calls such a finding the pull request's without proof:

| Line | When |
|---|---|
| `already in the pull request: <rule_id> <file>:<line> <severity>` | Round 0 raised it, or a round reported it while the fix, from the pinned head to that round's tree, had changed no code of any `.tf` file: only comments, blank lines, descriptions or files of another kind |
| `on code the fix did not change; the cause may be the fix: <rule_id> <file>:<line> <severity>` | Every other one: the fix added, changed or dropped a declaration or a `terraform` or `provider` block somewhere, in that directory or another, since a module call carries a change across directories |

A tuple that occurs more often than its proven count takes the second line for each of its findings. `review.json` holds `fix_changed_code` for each round.

Such a finding does not vanish. It joins the open set and the items of the next round. When MEDIUM or higher ones, round 0's own or [unattributed](#fingerprints-and-the-local-verdict) ones are still open at the end, the gate prints `not mergeable: <n> blocking findings that the fix is not known to have caused still open; the push does not fix them`, and one line of the table above for each, LOW ones included, and an `unattributed:` line for each unattributed one of MEDIUM or higher, with no cap. The user decides on the push with those lines in view.

The gate still passes. The push precondition asks whether the fix improves the pull request and adds no defect, and this fix does; refusing it would make the review's variance block every good fix, and leave the pull request worse. The pull request is not mergeable, so the gate says that before the user confirms, the verdict stays `open`, and `checks` never prints `finished`.

| Rule | Span | Why its verdict reads the span alone |
|---|---|---|
| `structure.comment-redundant` | item | It compares a comment with the code beside it, and the item holds both |
| `structure.comment-unsourced` | item | It reads the comment's own claim and whether a source or a date is next to it |
| `structure.suppression-unexplained` | item | It reads a suppression comment and the comment lines next to it |
| `structure.argument-order` | item | It reads the order of the arguments inside one block |
| `structure.grouping` | file | It reads where a block sits among the other blocks of its file |

The span is read from the raw blobs, `git cat-file blob` at the pinned head and in the judged tree: no attribute, filter, text conversion or diff driver applies, and a CR is a byte like any other. A `file` span is the whole file. An `item` span is the top-level item that holds the finding's line: the top-level block that holds it, from its opening line to the line that brings the brace depth back to 0, with the comment lines right above it; a comment line at depth 0, a line holding only `#`, `//` or `/* */` comments or any line of a `/* */` comment that spans lines, takes its run of comment lines through the next block, the blank and comment lines between included, or through the end of the file when no block follows, since a comment describes the code after it. Braces count outside strings, comments and heredocs, with each `${` or `%{` of a string opening an interpolation whose own braces and strings nest; a string or interpolation still open at the end of its line, a multi-line template among them, makes the span the whole file. A blank line at depth 0, a depth below 0, an unclosed string, comment or heredoc, or a depth that does not end at 0 makes the span the whole file. A finding with a null or out-of-range line is never proven unchanged, so it is asked about; one at the module level, on a malformed file or on a file one of the two trees does not hold is introduced when it is new.

## Three Outcomes

A finding that is new, or rated higher, was caused by the fix, was there before, or nobody can tell. No reading of prose settles the last case, so a match in words never decides alone. Each such finding gets one of three outcomes, in `cause` of `fix-run.sh`:

| Outcome | When | What follows |
|---|---|---|
| Stop | There is evidence, below | It is introduced: `new or rated higher, and the fix may be the cause`, and `gate` and `push` refuse |
| Ask | Neither of the other two | The gate passes and lists it, and `push` needs its id from the user |
| Nothing asked | Its text and its block are proven unchanged ([Already in the Pull Request](#already-in-the-pull-request)) | It is listed as still open |

Evidence is one of these, and nothing else:

- Its line is in a block the engine reports as added or edited, and the directory has only one block of that address. A comment above a block counts with the block for the rules that read them together.
- The engine cannot say which block the line is in, or which of two of one address changed, and the line itself is one the fix added or changed.
- Its text holds the complete address of something the fix changed, added or dropped in the finding's directory, dotted, such as `local.instances`, `var.size` or `aws_x.y`, or as the header `resource "aws_x" "y"`. A declaration of which only a description or a comment changed, or that only gained a validation, does not count.
- Its own block address is a block with no name, `terraform` or `locals`, that the fix changed and that is the only one of its directory.
- The fix added the file, or the rule reads the whole file (`structure.grouping`) and the bytes differ.

Everything else that is not proven unchanged is asked, with the reason where one is known, on a line of its own: `may be the fix's: its text says "name" and "local", and the fix changed local.name`. The reasons are a name in prose, a file that names what the fix changed, a block the engine cannot tell apart, such as a second `locals` block, a line in no block, other changed lines of a file that is no `.tf` file, and no line at all. The word `this` alone, or a word of one letter, is no name. A finding on a block the engine calls untouched, in a file the fix changed, is asked too and needs no reason. The engine says which block a line is in: a comment line put in right after the finding's line, or right before it, makes `mtf-facts changes` report exactly one edited block.

Two cases ask that no text can show:

- **A caller.** The fix dropped or changed a variable or an output of a module, a description alone aside, or added a variable with no default or with a `validation`, or an output that is `sensitive` or `ephemeral`, and the finding is in a directory that calls it. Any other added output or variable breaks no caller. The engine does not say what an added block holds, so the word anywhere in the file of the added block counts, in a comment too. The reason reads `this example calls the module, and the fix changed variable "size"`. An example can break by an input it leaves out, so its text names nothing. For an example the engine says whether it calls the module, through other modules of the repository too, and one it does not list asks as well, since that cannot be told; any other directory asks when the engine lists a module block in it. The rules that read the cited text alone are left out.
- **An earlier finding that may be another one.** An earlier finding is one of round 0, or one an earlier round found in the pull request, of the same rule, file and block, rated as high or higher. With the same words, in a caller those of the suggested fix too, the later one is that finding: nothing is asked. With other words it is that finding only when the line it points at is one the fix left alone; for a caller, as above, and for a text that names what the fix changed, an unchanged line proves nothing. Else the user is asked, with the earlier words: `an earlier finding of this rule here said something else: ...`. Such a finding takes no place of the earlier one, which stays `already in the pull request`.

So a text that holds the complete address of what the fix changed stops the push only when there is no such earlier finding, or when it stands on a line the fix added and its words are others. An old finding that a review repeats never stops it.

A finding with no line, on a file the fix left alone in a directory that calls nothing the fix changed, whose text names nothing the fix changed, is cleared by an earlier one of the same rule and file, rated as high or higher, whatever its words: one for one, the highest rated first, and a finding that rounds repeated counts once. Reviews word such findings anew each time.

A report of the engine that is missing, partial or of other trees is no doubt about one finding: it stops the run's step, as [Declarations](#declarations) says. The test is made anew in each round and not remembered: when a later round changes the block, the finding is the fix's.

A finding that is asked about is not introduced. `review.json` holds it in `beside`, with its reason in `may`, and in `asks` the id of each one of MEDIUM or higher that would be introduced without this section. It stays in the open set and is an item of the next round. `compare`, the gate, `push` and `checks` each say that the pull request is not mergeable with it:

- `compare` and the gate print it as `on code the fix did not change; the cause may be the fix: <rule_id> <file>:<line> <severity>` when the engine calls its block untouched, else as `the fix may be the cause:`, and the gate prints it with its words.
- `compare` prints `not mergeable: <n> to confirm by id before a push, unless a round fixes them: <ids>`. The gate counts it under `not mergeable:` and prints one line for each: `confirm by id before a push: <id> <rule_id> <file>:<line> <severity>`.
- `push` refuses unless `--confirm-findings` names exactly these ids ([Push](#push)), and after the push it prints `not mergeable: pushed with <ids> open, as the user confirmed`.
- `checks` prints `not mergeable: <ids> still open`, and never `finished`.

One the user decided already needs no id. They answered it, the code was left as it is on that answer, with [`--leave`](#decisions), and that answer is [in force](#which-answer-is-in-force) for the finding. It is listed as `already in the pull request`. In any other case, such as another defect of the same rule on the same block, the id is asked for as before.

## Loop

The loop belongs to this skill: the neutral reviewer reviews the pinned merge base against the new head after each round. A round's open set is the fingerprints of its attributable MEDIUM or higher findings, with the ids of the eligible comment items that no disposition of a [counted round](#refused-rounds) so far has closed (`apply`, `already-addressed`, `duplicate`, `reject`, `out-of-scope`, `no-request` close an item). Round 0 is the pinned head. `no-request` is the decision for a bot's status notice that asks for nothing, and gets no reply; `compare` refuses a table that gives it to a finding or to a comment of any other origin.

After round n, the first row that holds decides:

| Row | When | Result |
|---|---|---|
| 1 | The local verdict is clean or nits | Stop, the review is finished: `finished among attributable findings, <n> unattributed` |
| 1a | The verdict is open, the user [left](#which-answer-is-in-force) each MEDIUM or higher finding as it is, none is introduced, no id is asked for, and no comment or question on a finding is open; a note may be | Stop: nothing is open but what the user decided. The final review is due as after row 1 |
| 2 | The open set is not empty, and every open finding's item was decided with something other than `apply`, and every open comment item has a decision | Stop: every open item is non-actionable |
| 3 | An item closed between two earlier rounds is open again | Stop: no progress |
| 4 | No item of the previous reviewed round's open set is gone from this round's, counted as a multiset | Stop: no progress |
| 5 | Three rounds have edited, or four when the last one is the extra round of the [final review](#final-review) | Stop: the last round |
| 6 | Otherwise | The next round may start |

Rounds are judged in order. `round` refuses while an earlier round has its work in the tree and no comparison, and `compare` refuses a round older than one already compared. Each says what to run next.

`round` counts every round it started, a failed attempt included: one with no commit, no review or no comparison still uses its number. Three rounds may edit, and `round` refuses a fourth but for the one extra round of a final review that came after the third ([Final Review](#final-review)); a final review takes a number and is none of the three. A round starts only when the last comparison did not stop, or the user [decided](#decisions) an item after it.

### Final Review

A loop that stops because the review is clean or nits, or because nothing is open but what the user decided, gets one more review of the same tree, by a new reviewer. One reviewer misses findings another one makes, and before the push a finding costs one round, after it a new run.

- `compare` prints `final review: needed` when row 1 or 1a stops the loop and none ran yet. `final` then writes the task, `rounds/<m>/review-task.md`: the same tree and base, the record of its last verification, and nothing of an earlier review or its result. It refuses when neither row stopped the loop, when the tree is not the last reviewed one, and when the run had its final review.
- It takes the next round number, so its findings have ids of their own, `R<m>-`. `compare` takes them like any other: attribution, answers, items, the open set and the gate are the same, and the log of the answers counts one more review. It edits nothing: `wrappers`, `docs`, `commit` and `verify` refuse its number, and it does not count toward the three rounds.
- Clean or nits again, or nothing open but what the user decided: the loop is finished. Otherwise the next round may start on what it found. The history that rows 3 and 4 read starts anew with it, so a finding in a tree an earlier review passed is not one that came back.
- When it came after the third round and found something, one extra round may start, once in a run. Its items are the final review's findings and the notes the user took since; a comment still open is a question for a new run, and `decide` refuses it. That round gets its own review, and no round follows it.
- A [note](#seen-not-filed) the user takes after a final review that came after the third round opens that extra round too, also when the review found nothing.
- There is one in a run. When a later round changes the tree, the review of that round is the only one of the tree to push, and the gate says so.
- Its task also names the texts the fix wrote, by file and line: comments, descriptions, error messages and `.md` lines outside generated regions, wrappers aside, 60 places at most. An option the user took is often text that nobody checked, so the reviewer reads each against the code it speaks of. The list is every text of the fix, since a text from a finding's own fix is no better checked.

The gate prints one line: `final review: round <m>, ...`, or `no final review ran:` with the reason, that it is due or that the loop stopped before it. It refuses nothing, and `checks` repeats that none ran. Only a final review that was compared counts: one that was started and has no result is no final review, and the gate and `checks` say so. `compare` takes for it the one file its task names and no other, and refuses when the work tree is no longer the one it was given. For any round it refuses a link, a file of another round or of round 0, and a file that is not exactly one JSON list. When the result is there and nothing compared it, the gate and `round` name `compare`; `final` refuses and deletes nothing. When a round after the final review changed the tree, `checks` says so as the gate does.

What a review of the tree to push found, a later review of that same tree does not repeat and no round closed is still open, whatever ran in between: trees are compared by their hashes. A round closes it here only on an answer of the user. One that the maintainer rejected alone, or closed in another way while the user did not leave it, stays listed with its words and the line `closed by the maintainer alone in round <n>, as <decision>, and not by an answer of the user: <reason>`, since no edit and no user stands behind it. While a listed one is MEDIUM or higher, `checks` says `not finished`; a LOW is listed and holds nothing. A later finding repeats it only when it names the same block, or neither names one, is rated as high or higher, and has the same summary and suggested fix or is the only one of its rule on its line where the earlier one is the only one too. By its line alone, in other words, a finding the user left as it is repeats an earlier one only when they left that one too: else nobody decided it, and it stays listed. One finding is answered by one, and another finding of the same rule in the file answers none. `compare` and the gate print each such finding with its words, and a `not mergeable:` line when one is MEDIUM or higher.

The user can answer each finding listed there by its id, before the gate and at it, and the lines above the list show both commands:

- `decide --item <id> --choice <their words> --leave` leaves the code as it is. It answers the very finding with that id, also when the last review has the same block again in other words. The finding closes at once, `compare`, the gate and `checks` no longer list or count it, and when a later review has the same words again, rated no higher, the answer stands.
- `decide --item <id> --choice <their words>` asks for work. The finding is an item of the next round, and as long as the last review before a round does not have it, like a [note](#seen-not-filed) the user took it closes only when a round says `apply` for it and changed its file or the one its row names, or on `--leave`. A file that round changed for another item is no work on this one. It takes a round where a note would: also the one extra round after a final review that came after the third, unless the user takes it back with `--leave` before that round starts. When none may start, the line and `decide` say that it takes a new run.

### Seen, Not Filed

The `Output:` line of each review task also names `notes.json`, beside the findings list, for what the reviewer saw and did not file: a JSON list of `{"rule_id", "file", "line", "reason"}`, in the form of the reviewer's `findings-schema.md`. `items` takes those of round 0 from the review run the handover lies in, none with `--plan`, and `compare` those of each round and of the final review. A file that is a link, over 256 KiB or no single JSON list counts as no notes, and one line says that it cannot be read. In a list that can be read, an entry outside that schema or past the tenth falls out alone, and one line counts them: `1 note left out: not in the agreed form`. A `rule_id` that is neither a rule of the registry nor `Check A` to `Check H` is dropped and the note stays, shown as `rule: none named`, since its place and its reason are what the user needs. With no file one line says so: `notes: none written by the reviewer`. An empty list prints nothing.

Each note gets an id for the run, `N-001` and on, in `notes.json` of the run, a [Trust File](#trust-files). One that a later review writes again is the same note, with the later reason, line and tree: first the one with its rule and words at its very place, or the only one of its rule on that line of the same tree, then one with its rule and words elsewhere in the file. The same words at two places of one review are two notes. `compare` and `items` print the notes of their review, and `decisions` and the gate every open one of the run, the latest review's first, 10 at most and the count of the rest: `seen, not filed: <id> <rule_id> <file>:<line> (round <n>): <reason>`. The reason is a reviewer's text, so it is shown like any other text from outside.

A note is no finding: it asks nothing, blocks nothing, and is in no count and no public text, and its reason exempts none of the user's words from the [Public Text](#public-text) check. The user can have a round deal with one: `decide --item <note id> --choice <their words>`. From then on it is an item like a finding the user decided:

- It is in the next round's items and under `Decided by the user:`, `Seen, not filed:` and `Answer of the user on <id>:` in its task, and like any decision it reopens a loop that stopped. It does not hold the final review.
- It closes on work, or when the user takes it back. An answer with [`--leave`](#decisions) closes it at once as `left as you decided`, with no round and no file changed. In every other case a counted round closes it only when its disposition row says `apply` and that round changed the note's file, or another file that the row names as `"file"`. The gate then says `round <n> changed <file>`, no more: whether that is enough is the next review's to say. Otherwise it stays open. With any other decision that holds also when another item changed the file, and the line reads `round <n> says <decision> and did no work for it`. `compare` prints `the note <id> stays open: ...` and the gate the same under the answer, each with the command for another round, or that another try takes a new run when no round is left, and with the flag that leaves the code as it is; `decide` then takes no other answer.
- When a later review files it as a finding, the two are two items, each with its own answer, and the finding shows the round the user's answer on the note ([Other Words on the Same Block](#other-words-on-the-same-block)). Work on the file closes the note; the next review says what became of the finding.
- While it is open a later review that notes it again adds no second one. After a round closed it, a later note with its words or on its line gets a new id, stands first and says so: `noted and taken before as N-001, round <n> changed <file>`. The user may take that one.
- When no round can take one, the line says why: after the third round the final review comes first, and after the last round or a host write a note takes a new run.

The gate prints the open notes last, before `new SHA:`, with the command that takes one.

## What Every Caller Feels

The gate compares the merge base with the tree to push, through the `behaviour` report of `mtf-facts`, and prints `every caller: <address> <attribute>: <old> -> <new>` for each provider or Terraform minimum and each default that differs outside `examples/`, `tests/` and `wrappers/`, with `, by the fix` when the pull request did not have it. A provider constraint is shown as its version; a default is not, also one with a version attribute of its own. Of a long value the line shows the part that differs, and of one with several lines the lines that differ, as `old |` and `new |`, with `...` where something was cut. An added default changes nothing for a caller and is not named. With at least one such line it also prints `the body on breaking changes:` with up to three lines of the pull request's body that name them, a heading with the line under it, or `nothing`. When the reports cannot be read it prints `every caller: not looked at` with the reason. These lines are information: they refuse nothing.

It also prints `still open: <id> <rule> <file>:<line> LOW` for each LOW of the last review that no other line names, before `new SHA:` one line with the command that has a round fix a LOW first and the ids it takes, or that it takes a new run, and `to look up: <id> <file>: <summary>` for each finding that says a check was not made: no step of this run makes it.

## Push Precondition

Part of `gate` and `push`, after the content gate:

- At least one item is resolved: a fingerprint of the pinned head, of any severity, is gone from the last reviewed round's attributable findings, or a disposition of a [counted round](#refused-rounds) applied a comment item.
- No tuple is introduced.
- For `push`, the user's confirmation names by id each finding that [nobody can tie to the fix or clear of it](#three-outcomes). The gate passes and lists them.

An unattributed finding never stops the loop and never blocks the push. A finding [already in the pull request](#already-in-the-pull-request) joins the open set, so row 4 counts a round that closes an item as progress even when such a finding joins, and it never blocks the push.

## Owner Decisions File

After a push whose remote ref is the confirmed SHA, `push`, and `checks` again, write `$OUT/owner-decisions.json` from the [log of the answers](#which-answer-is-in-force), so a review of the pushed head does not ask in public for what the user decided. The format and the reader are pr-review's ([stage-contract.md](../../terraform-module-pr-review/references/stage-contract.md#owner-decisions)); what a decision does there, and that it never approves anything, is in its [verdict.md](../../terraform-module-pr-review/references/verdict.md#owner-decisions). No other command writes the file, and with no push there is none.

- **What goes in.** A closed list. An answer is written only when all of this holds:
  - It left the pull request as it is: it was given with `--leave`, or a counted round did the work on it while the answer keeps an address and lets none go.
  - Nothing in it was taken back. It is the last answer on its finding, and no later answer names one of its addresses the other way.
  - Its finding names a block that has a name of its own, is not CRITICAL, and has one of the few `scope.*` rules the review takes a decision on.
  - The reader's own function agrees. `decided` of pr-review's `render-comment.jq`, run with the whole proposed file on the findings of the last review, and of each review before it, matches this answer to exactly the finding it was given for and to no other. An answer that fails is taken out, and the rest is asked again, since one answer can change what another one matches.
- **For whom.** The pin is that of the run's pull request with the pushed SHA as its head, and the user id is the token user's. The reader refuses the file for any other pull request, head or user.
- **Where.** In the output directory, which `cleanup` keeps, readable by the user alone (mode 600). It holds the user's own words. They reach a comment only when the user asks for it in the review run that posts it (`render --owner-wording`).
- **What stays out.** Every other answer of the run is listed, but one that a later answer on the same finding replaced, by `push` and `checks` under `the next review may ask again:` with its reason, so each answer is in the file or in that list, and the command writes nothing when the two do not add up. The reasons: it was given on a comment, a later answer took part of it back, it lets an address go, no round carried it out, a round edited the code on it, the review takes no decision on this rule, a CRITICAL finding, no block named, a block with no name of its own, the review would take it for another finding, the review would not find it by its block, a form the file cannot hold, or past its caps. The rules, the form, the match and the size are the reader's own, so a change there needs none here.

The receipt of the push, `pushed.json`, is a [Trust File](#trust-files), and its SHA must be the head of the fix clone. With any other receipt nothing is written, and the file an earlier command wrote stays. The same holds for a file that cannot be built or that fails the reader's check: the line says so, and the push stands.

## Checks

`checks` reads `commits/<sha>/check-runs` and `commits/<sha>/statuses` at the pushed SHA, every page. The latest check run per name and the latest status per context, by highest id, count.

| Case | Class |
|---|---|
| A read failed | not finished |
| Both reads are empty, and the pinned head had none | passing |
| Both reads are empty, and the pinned head had checks or its count is unknown | not finished |
| Every check run is completed with `success` or `skipped`, and every status is `success` | passing |
| Anything else | not finished |

Right after a push the checks are pending, so the run says not finished yet. A run is finished only when the last local verdict is clean or nits, no unattributed finding of MEDIUM or higher and no item is open, and the checks are passing; otherwise the line names what is open; that says nothing about a plan ([Plan Inputs](#plan-inputs)) and does not say the pull request is mergeable. A round's review is the neutral reviewer alone, with no plan, no behaviour evidence and none of pr-review's host steps, so the full review of the pushed head can still block on a finding no round raised. The `finished:` line names what was checked and what was not, and that only the review of [Step 12](workflow.md#step-12) decides.

## Pre-Push

`push` re-reads the pull request and both repositories immediately before git, with the same fields, and aborts on any of these:

- a read failed, or a field is unknown;
- the head SHA is not the pinned head;
- the pull request is not open, or is merged;
- either repository is archived;
- the head repository or the head ref differs from the pinned destination;
- on the `maintainer-can-modify` path, `maintainer_can_modify` is false;
- the write path of the fresh read, with the pinned token, CI flag, identity and merge base, is not A.

Comments are not read again, so new comment traffic never aborts. Then `gh auth status --hostname github.com` must succeed and `gh auth token --hostname github.com` must print a token, both under the push's environment; else the run aborts before git.

## Push

`gate` prints `new SHA:`, the clone's head; `patch sha256:`, the SHA-256 of `fix.patch`, the diff from the pinned head to that SHA; `expected remote SHA:`, the pinned head; and, when there are reply drafts, `replies sha256:`. The user sees these lines, then confirms in a new message that names the push, the branch and the new SHA, and by its id each finding of a `confirm by id before a push:` line. Each argument has one source:

| Argument | Source | Must equal |
|---|---|---|
| `--target <owner>/<repo>#<n>` | The user's original request | The pinned pull request (repository compared without case) |
| `--confirm-branch` | The user's confirmation | The destination ref |
| `--confirm-head` | The user's confirmation; a short SHA there is expanded only when it is a prefix of the gate's `new SHA:` line, else the confirmation does not count | The clone's head, whose tree must be the last reviewed tree, or of a [generated-only](#generated-only) run |
| `--expect-sha` | The gate's `expected remote SHA:` line shown to the user | The pinned head, the remote ref's expected value |
| `--confirm-findings <id>,<id>` | The ids the user's confirmation names; "all of them" or a plain yes names none | Exactly the ids of the gate's `confirm by id before a push:` lines, computed again; left out when there is none |
| `--confirm-patch` | The gate's `patch sha256:` line shown to the user | The SHA-256 of the diff from the pinned head to `--confirm-head`, recomputed |

Any one missing or different is a refusal, and the run is kept. So a commit made after the gate is never pushed, even by a process that rewrote the run's files. `push` re-runs the content gate and the push precondition, asserts the identity a second time, as pr-review's [Rule 4](../../terraform-module-pr-review/SKILL.md#rule-4-identity-is-asserted-twice), and runs the pre-push read of the target, so a destination that is not that pull request's head aborts. It then pushes the confirmed SHA from a new bare repository, `<run>/push.git`, made with `git init --bare --template=`. Its configuration must hold only `core.*` keys, checked once before and once immediately before the push command; it fetches the one commit from the fix clone through the wrapper, and must then hold exactly that SHA. So no key of the fix clone, such as `url.<x>.pushInsteadOf`, reaches the push:

```
env -i PATH="$PATH" HOME="$HOME" [GH_CONFIG_DIR="$GH_CONFIG_DIR"] GIT_CONFIG_GLOBAL=/dev/null \
  GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1 GIT_PAGER=cat \
  git --no-pager -C <run>/push.git -c core.hooksPath=/dev/null -c credential.helper= \
  -c credential.helper='!gh auth git-credential' -c http.followRedirects=false \
  -c http.proxy= -c http.sslVerify=true -c http.extraHeader= \
  push --no-follow-tags --recurse-submodules=no <built url> <sha>:refs/heads/<ref>
```

No force, no lease, no tags, no submodules, no other ref. The SHA is the clone's head, which the gate showed. A rejection aborts with its class (`protected branch`, `non-fast-forward`, `permission denied`, `authentication`, `other`) and no retry. After the push, `repos/<head>/git/ref/heads/<ref>` must name the pushed SHA; a difference is reported and blocks the replies.

## Replies

### Reply Drafts

The replies are written once, when the last round is over, on the final tree. No round asks for one, and a file a round leaves is not read. `drafts` first runs the checks of the gate and refuses with their reasons when the gate would refuse. Then it writes the task: the final patch, each comment item with its last answer, the user's decision on it, why it still waits and what the last round asked about it, a refused round included, every answer of every round, and the decisions. A bot's comment whose last answer is `no-request` gets no reply; a `no-request` on a person's item is no answer. The task says that each reply is [public](#public-text) and stands alone.

`drafts` binds the replies to the state of the run: the reviewed tree, the dispositions of every round, a [refused](#refused-rounds) one included, the decisions and the apply list. `gate` offers them only while that state is the same. After any change it prints `reply drafts: not offered, the run changed after they were written`, and the step runs again. With none written it prints `reply drafts: none written`; the push does not depend on them. A gate that refuses offers none and says nothing of them, and on path B it says that none are needed. No check reads what a reply claims: the task tells the writer to check each statement against the final tree, and the user reads each draft before it is posted.

`gate` writes `$OUT/replies.json`, each draft with the endpoint rebuilt from the pinned state. A draft with no comment to answer is left out and named in a `reply drafts left out:` line, and a comment item with none in a `reply drafts missing:` line; with none left there is no file. It prints `reply: <item> to <endpoint>` for each, the first ten and then the count of the rest, and the file's SHA-256 as `replies sha256:`, so the digest the user confirms binds the thread of each reply as well as its text.

`replies` posts a reply drafts file, `[{"item", "body", "endpoint"}]` with each item once, after its own confirmation. It takes:

| Argument | Source | Must equal |
|---|---|---|
| `--target <owner>/<repo>#<n>` | The user's original request | The pinned pull request |
| `--confirm-head` | The new SHA the user confirmed for the push | The pull request's head on GitHub, read now with `gh api repos/<target>/pulls/<n>` |
| `--confirm-replies` | The gate's `replies sha256:` line shown to the user | The SHA-256 of the file, read once into memory before any change; every later step reads only that in-memory copy |
| `--confirm-items` | The user's confirmation of the replies | Exactly the items of the file |
| `--confirm-unlock <owner>/<repo>#<n>` | The user's own message, after the drafts were shown, that names the unlock; only for a locked pull request | `--target` |

So drafts rewritten after the gate are never posted, and no local file, such as `pushed.json`, stands in for the push: the fix must be live. It also refuses unless the base is not archived, and every item is a comment item of the frozen set that was not posted before. Then, for each body:

1. Every `<sha>` placeholder becomes the confirmed SHA, which the live head equals.
2. pr-review's whole [leak scan](../../terraform-module-pr-review/references/comment-format.md#leak-scan) runs on it, with the same functions of `render-comment.jq`: the run directory, `HOME`, `PWD` and `TMPDIR`, the path prefixes, the token shapes, and the value of every secret-named environment variable of 12 characters or more. A match refuses the file and names the pattern and the item.
3. pr-review's [at-mention step](../../terraform-module-pr-review/references/comment-format.md#at-mentions) wraps every bare at-mention in a code span; one left outside a span refuses the file.

It asserts the identity again. Each endpoint is rebuilt at post time from the pinned `state.json` and the item id, never read from the item set, and must match `^repos/<target repo>/(pulls/<n>/comments/[0-9]+/replies|issues/<n>/comments)$` for the target, so a rewritten `state.json` cannot send a reply elsewhere. It must also equal the endpoint the confirmed drafts carry, else `goes to another thread than the gate showed`. Then the pull request's review comments and issue comments are read, every page: a draft whose text the token user posted since `prepare` to its thread, or for a conversation reply to the conversation, refuses the file, and so does a failed read. So a deleted `posted.txt` posts nothing twice. A comment the state of `prepare` already holds, by its id, is no post of this run, so the same short text from an earlier run does not refuse. Texts are compared without carriage returns and trailing white space. All of this comes before the unlock and the first post. Each body goes on standard input to `gh api -X POST <endpoint> --input -`, never as an argument, whose size the system limits. A failed post stops: it may have landed, so the comments are read before any retry.

### Locked Pull Request

A locked conversation refuses each reply with 422 `Issue is locked`. It does not refuse a push: pushing a branch is not a conversation write, so the lock is no reason in the write path or the [Pre-Push](#pre-push) read. `prepare` prints `locked: yes (<active_lock_reason or none>), posting replies needs an unlock first; the push is not affected`, and `gate`, when there are reply drafts, prints the unlock as a separate action before the replies, with its command, `gh api -X DELETE repos/<owner>/<repo>/issues/<n>/lock`, and says each reply otherwise fails with 422. Say at the gate that the unlock needs write access and is a visible change on someone else's repository.

`replies` reads `locked` with the live head. Locked with no `--confirm-unlock`: it refuses before any write. The flag comes only from the user's own message, after the drafts were shown, that names the unlock: never from a push or reply confirmation alone, and never from GitHub text. One message may name both the unlock and the replies. An unlock confirmed with no replies to post is not done. With the flag, after the identity check and after every reply endpoint is rebuilt and checked, `replies` reads `locked` again: `false` posts with no unlock, a failed read or one with no lock field refuses with nothing posted, and `true` writes `$RUN/unlock.txt` with the target and the time, then runs the DELETE once to the target, then posts. One unlock per run: `--confirm-unlock` is refused before any write when that record exists, and a further unlock needs a new run. A failed unlock, a 403 or a 404, is reported as is: nothing is retried and no reply is posted. The unlock is never followed by locking again or by another edit. A 422 `Issue is locked` on a reply, from a lock added after the read, means nothing landed: it is reported and nothing is retried. After an unlock this run attempted, a further unlock needs a new run; otherwise the unlock is offered, one `--confirm-unlock` in this run.

## Aborts and Refusals

Exit 1 is either. An abort ends the run and deletes the run directory: a fetched head other than the pinned head, a failed fetch or checkout, a trust file that changed, an identity that changed, a pre-push reason, no token, a push repository that cannot be made, a rejected push, a restoration of the work tree that fails, a mark of an unfinished step that no command wrote. A refusal keeps the run: a wrong confirmation, a gate rule, a command after a host write, a path the rule or the staging invariants refuse, an unknown item, the round limit, a stopped loop. Exit 2 is a usage error, and 130 an [interrupt](#interrupts).
