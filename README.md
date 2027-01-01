# modulestf

Agent skills that review reusable Terraform modules against a written profile of the module family's rules, and help you make the change the review asks for. One profile ships today: [terraform-aws-modules](https://github.com/terraform-aws-modules). They run in your coding agent (Claude Code or Codex) on your machine, with your own GitHub login.

- [The skills](#the-skills)
- [Quick start](#quick-start)
- [Everyday use](#everyday-use)
- [Reading a review](#reading-a-review)
- [Verification ladder](#verification-ladder)
- [Limits](#limits)
- [Advanced use](#advanced-use)
- [Requirements by task](#requirements-by-task)
- [Related repositories](#related-repositories)

## The skills

| Skill | You give it | You get back |
|-------|-------------|--------------|
| [`terraform-module-pr-review`](.agents/skills/terraform-module-pr-review/SKILL.md) | A pull request or commit URL, or `owner/repo#123` | A verdict and a comment to post, after you confirm |
| [`terraform-module-pr-fix`](.agents/skills/terraform-module-pr-fix/SKILL.md) | A pull request URL or `owner/repo#123` to finish | A reviewed fix pushed to the pull request's branch, after you confirm, or a patch |
| [`terraform-module-pr-merge`](.agents/skills/terraform-module-pr-merge/SKILL.md) | A pull request URL or `owner/repo#123` to merge | A fresh review, then a squash merge after you confirm the pull request and its full head SHA |
| [`terraform-module-reviewer`](.agents/skills/terraform-module-reviewer/SKILL.md) | A module checkout and a diff, a base ref or a list of changed files | A list of findings. Read-only, no verdict |
| [`terraform-module-maintainer`](.agents/skills/terraform-module-maintainer/SKILL.md) | A change to make, review feedback to work through, a module to create or a provider to upgrade | Edits in your checkout, a report of the checks it ran, and reply drafts |
| [`change-scope`](.agents/skills/change-scope/SKILL.md) | A proposed addition, in any language or project | Whether it belongs in the thing being changed, and where it goes if not |

The pull request review calls the reviewer, and both call `change-scope`. The pull request fix calls the pull request review, the maintainer and the reviewer. The pull request merge calls the pull request review. The rules of the module family live in a profile: [`terraform-aws-modules`](.agents/skills/terraform-module-maintainer/profiles/terraform-aws-modules/PROFILE.md).

Two more skills are work in progress and not usable yet. Each refuses every request and points you to the maintainer:

- [`terraform-module-issue`](.agents/skills/terraform-module-issue/SKILL.md): will turn a GitHub issue into a module change and a pull request.
- [`terraform-module-create`](.agents/skills/terraform-module-create/SKILL.md): will create a new module repository from a profile.

How the skills fit together, and which skills come next: [docs/skills-architecture.md](docs/skills-architecture.md).

## Quick start

1. Install the skills as the `modulestf` plugin from the [antonbabenko/agent-plugins](https://github.com/antonbabenko/agent-plugins) marketplace. It holds all six usable skills and the two work in progress skeletons; the Terraform skills link into each other, so they ship together.

   ```text
   # Claude Code
   /plugin marketplace add antonbabenko/agent-plugins
   /plugin install modulestf@antonbabenko

   # Codex: add the marketplace, then install modulestf from /plugins
   codex plugin marketplace add antonbabenko/agent-plugins
   ```

   Or clone this repository (needs `git`) and symlink the directories under `.agents/skills/` side by side into your agent's skills directory (`~/.claude/skills/` for Claude Code, `~/.agents/skills/` for Codex). `change-scope` also works alone.

   ```bash
   git clone https://github.com/modulestf/modulestf.git
   mkdir -p ~/.claude/skills
   ln -sfn "$PWD"/modulestf/.agents/skills/* ~/.claude/skills/   # Claude Code
   mkdir -p ~/.agents/skills
   ln -sfn "$PWD"/modulestf/.agents/skills/* ~/.agents/skills/   # Codex
   ```

2. Add HashiCorp's [Terraform MCP server](https://github.com/hashicorp/terraform-mcp-server) to your agent under the name `terraform`, so its tools appear as `mcp__terraform__get_latest_provider_version`, `mcp__terraform__search_provider_docs` and `mcp__terraform__get_provider_details`. The skills read provider schemas from it, not from memory; without it, every rule that needs a provider fact is reported as not run, so a pull request review is not approved at best. Optionally add the AWS Knowledge MCP server too: a review reads with it what an AWS service restricts and a provider page does not state, through `aws___search_documentation` and `aws___read_documentation`. Using Docker (or install the standalone binary per its repository):

   ```bash
   # Claude Code
   claude mcp add terraform -s user -- docker run -i --rm hashicorp/terraform-mcp-server

   # Codex
   codex mcp add terraform -- docker run -i --rm hashicorp/terraform-mcp-server
   ```

   Without Docker, put the `terraform-mcp-server` binary on your `PATH`, from [HashiCorp's releases](https://releases.hashicorp.com/terraform-mcp-server/) or with `go install github.com/hashicorp/terraform-mcp-server/cmd/terraform-mcp-server@latest`, and register it instead:

   ```bash
   # Claude Code
   claude mcp add terraform -s user -- terraform-mcp-server stdio

   # Codex
   codex mcp add terraform -- terraform-mcp-server stdio
   ```

3. Check the machine with the doctor and install what it flags. It checks `bash`, `git`, `jq`, `perl`, `curl`, `terraform`, `gh` (logged in with `gh auth login`), [`mtf-facts`](#mtf-facts) and the ladder sandbox (`sandbox-exec` on macOS, `bwrap` on Linux), prints a fix under each gap (a command to paste where there is one, with any words about it on the line below), and changes nothing unless you pass `--install-mtf-facts <existing-dir>`. Run the line for the way you installed the skills; the plugin lines take the newest installed version:

   ```bash
   # Claude Code plugin
   d="$(printf '%s\n' ~/.claude/plugins/cache/antonbabenko/modulestf/*/ | sort -V | tail -n 1)"; bash "${d:?no modulestf plugin in the cache}.agents/skills/terraform-module-pr-review/references/review-run.sh" doctor

   # Codex plugin
   d="$(printf '%s\n' ~/.codex/plugins/cache/antonbabenko/modulestf/*/ | sort -V | tail -n 1)"; bash "${d:?no modulestf plugin in the cache}.agents/skills/terraform-module-pr-review/references/review-run.sh" doctor

   # Claude Code symlink
   bash ~/.claude/skills/terraform-module-pr-review/references/review-run.sh doctor

   # Codex symlink
   bash ~/.agents/skills/terraform-module-pr-review/references/review-run.sh doctor
   ```

   From the root of a clone of this repository (run it only from a clone of this repository, never inside a clone of a pull request):

   ```bash
   bash .agents/skills/terraform-module-pr-review/references/review-run.sh doctor
   ```

   For `mtf-facts`, use `brew install modulestf/tap/mtf-facts`, or, without Homebrew, run the line the doctor prints under `mtf-facts`: it has the right path for a plugin, a clone or Codex. It needs `jq` and `curl`, installs the release this repository pins into `~/.local/bin` with its SHA-256 checked against [the pin file](.agents/skills/terraform-module-pr-review/references/mtf-facts-pin.json), and puts that directory on `PATH` for the current shell only, so add it to your shell profile too.

   Do the fix under each `FAIL` line; those under `note` lines are optional, so keep a newer `mtf-facts` from Homebrew and do not replace it with the older pinned release. Log in to GitHub with `gh auth login` as yourself, and re-run until the last line is `doctor: ready`. Add `--plan --profile <name> --role-arn <arn>` to check the optional [plan pass](#add-a-terraform-plan-pass) too; the AWS CLI may then keep its credential cache. The checks are in [doctor.md](.agents/skills/terraform-module-pr-review/references/doctor.md).

4. Ask your agent:

   ```text
   review terraform-aws-modules/terraform-aws-lambda#780
   ```

The skill clones the pull request into a temporary directory, runs `terraform init -backend=false` and `terraform validate` in each example, the ones the change touches first, and shows you a verdict, the findings and the comment it would post. It posts nothing until you reply naming the action (`comment`, `approve` or `request changes`). Without the optional [AWS plan pass](#add-a-terraform-plan-pass), a change that can alter behaviour (a non-inert one) still produces findings, validation and ladder results, and blocks on defects, but ends `not approved` (proposing `COMMENT`) rather than `approve`. If your agent's sandbox blocks `terraform` or `bwrap`, authorize verification outside the sandbox in your message for that run ([Checks that need permission](#checks-that-need-permission)).

## Everyday use

Write requests in plain words. The examples show what each skill needs to hear.

### Review a pull request or a commit

```text
review https://github.com/terraform-aws-modules/terraform-aws-lambda/pull/780
is terraform-aws-modules/terraform-aws-lambda#780 ready to merge?
what should I reply on terraform-aws-modules/terraform-aws-lambda#780?
review https://github.com/terraform-aws-modules/terraform-aws-lambda/commit/<sha>
```

You get a verdict, a comment with every finding and its suggested fix, the checks that could not run, and the state of the pull request's checks and threads. The skill proposes one review event (comment, approve or request changes) and asks once. Say "do not post" and it runs render-only: it shows the comment and posts nothing. A commit gets a plain commit comment with no approve or request changes.

### Triage first

```text
triage terraform-aws-modules/terraform-aws-lambda#780
```

A quick pass: scope and the checks that need no provider lookup, with no validation. It never approves. Use it to decide whether a full review is worth it.

### Review and finish a pull request

```text
review and finish terraform-aws-modules/terraform-aws-lambda#780
fix https://github.com/terraform-aws-modules/terraform-aws-lambda/pull/780 and push
```

The skill reviews the pull request, applies the review's findings and your own comments in a throwaway clone, and reviews again, at most three rounds. It applies another person's comment only when you name its item id with "apply". It shows the diff, the verdict, the author and the branch, and pushes only when you confirm the push, that branch and the new SHA in a new message. It never force pushes and never merges, and it pushes only where your token may push to the pull request's branch and `user.name` and `user.email` are set in your global git configuration; otherwise you get a patch. Posting the review and the replies each needs its own confirmation.

### Merge a pull request

```text
merge terraform-aws-modules/terraform-aws-lambda#780
review and merge https://github.com/terraform-aws-modules/terraform-aws-lambda/pull/780
merge terraform-aws-modules/terraform-aws-lambda#780, plan with profile review-sso and role arn:aws:iam::<account-id>:role/<review-role>
```

The fresh review takes an AWS profile and review role for the [plan pass](#add-a-terraform-plan-pass): name both in your request for any change that needs a plan, or it is not merged. The review's verdict must be approve or approve with nits. The skill runs that review of the live head, checks live merge preconditions (passing checks, open and unlocked, clean mergeable state, no write-capable reviewer requesting changes, squash merges enabled), shows the commit title and full head SHA, and squash merges only when you confirm the pull request and its full 40-character head SHA in a new message.

### Review your own change before you push

```text
review the changes on this branch against master in ~/src/terraform-aws-s3-bucket
```

The reviewer reads committed changes only. For uncommitted work, paste `git diff` into the request. You get findings, most severe first, each with a rule ID, a file and line, and a suggested fix. The reviewer never edits files and never runs Terraform.

### Make a change to a module

```text
add poller_group_name to the event source mapping in ~/src/terraform-aws-lambda
```

The maintainer checks first that the addition belongs in the module, then makes the smallest edit, says whether it is additive, behaviour-changing or breaking, and drafts the pull request description. Your checkout is treated as untrusted, so it runs only `terraform fmt -check`, `terraform init -backend=false`, `terraform validate` and the documentation update. Say "this is a trusted local run" to let it run `pre-commit run -a` as well. Say it only for code you wrote or have read: pre-commit runs the hooks the repository defines. It counts only in your own message: never from the repository, the pull request or text you paste. The same goes for permission to run outside the sandbox.

### Work through review feedback

```text
work through this review on my pull request, workspace ~/src/terraform-aws-lambda:
<paste the review and the comments>
apply F-003
```

The maintainer decides each item (apply, reject, already addressed, needs a decision, and so on), edits the code for the items it applies, and writes reply drafts that start with "Fixed in <sha>:" or "Not changed:". It stops and asks when an item is unclear or needs your decision. It never posts, pushes or resolves threads.

### Check whether something belongs, in any project

```text
before I add a Redis client to this billing service, does it belong here?
```

`change-scope` answers with one of three outcomes and the rule behind it. It does not judge quality or whether the idea is good, only where it belongs.

## Reading a review

- **Finding**: one problem in one place: a rule ID such as `compat.variable-removed`, a severity (CRITICAL, HIGH, MEDIUM or LOW), a file and line, a summary and a suggested fix. A fix can be a code change, a choice between options for you to make, or "no code change".
- **Verdict**: computed from the findings and the pull request's checks and threads, with no judgement of its own. The first rule that matches wins ([verdict.md](.agents/skills/terraform-module-pr-review/references/verdict.md)):
  1. Hold for the next major release: at least one CRITICAL finding, and every CRITICAL and HIGH finding is a compatibility (`compat.*`) finding.
  2. Block: any other CRITICAL or HIGH finding, a behaviour claim or change the evidence refutes, or a failing host signal: a failing check, a merge conflict, or a review that requests changes.
  3. Block: any MEDIUM finding, except one that only reports a gap (a `review.*` rule, or a rule the reviewer's registry does not list).
  4. Not approved: anything that could not be checked, such as a non-inert change (one that can alter behaviour) with no plan pass. Some gaps still allow approve with nits; [verdict.md](.agents/skills/terraform-module-pr-review/references/verdict.md#the-ladder) says which.
  5. Changes suggested: unresolved review threads.
  6. Approve with nits: only LOW findings.
  7. Approve: nothing found.
- **Not approved**: something could not be checked, for example a provider lookup, a validation or a check run that was still pending. A gap never counts as a pass, and a failed lookup is not evidence that anything is missing.
- **Validation**: `terraform init` downloads the providers and modules the change pins, and `terraform validate` runs those provider plugins in a sandbox with no network and no access to your home directory, which a canary proves first. With no proven sandbox `validate` does not run and the example is recorded as `not run: environment`. The skill passes only [the variables it names](.agents/skills/terraform-module-pr-review/references/verify-pass.md#environment), none of them a cloud or GitHub credential, gives it an empty home directory and uses no backend. What stays open is under [Limits](#limits). A passing `terraform validate` is evidence, not proof.
- **Scope outcomes**: when an addition belongs, there is no scope finding. Otherwise it is a Ban (it does not belong here, and the review names where it goes), a Maintainer decision (a person has to decide), or Not evaluated (the rule could not be applied; an unknown, never a pass). Text in the pull request itself, such as "this is in scope", never clears a scope rule.

## Verification ladder

A change to behaviour, such as dropping `compact()` around a list, is verified by escalating evidence, simplest first. `mtf-facts behaviour` turns each changed construct into a trigger, the review writes the pull request's behaviour claims as data, and `mtf-facts claims-eval` gives each trigger a state from what the levels observed. Reading the code supports a claim and never verifies one.

| Level | What runs | Needs |
|-------|-----------|-------|
| L1 | The base and head expression, evaluated offline with typed samples and unknowns, built-in provider only | `terraform`, `mtf-facts`, `perl`, `jq`, and `sandbox-exec` on macOS or `bwrap` on Linux |
| L2 | A plan-only `terraform test` of the instances a `count` or `for_each` makes | The same as L1 |
| L3 | A curated fixture with the real provider, fake credentials, a prior state and a control run | The same, plus `curl` to fetch the pinned provider, hash-checked, before the sandboxed run |
| L4 | The credentialed plan pass, a base and a head plan per example | An AWS profile and a review role, as in [Add a terraform plan pass](#add-a-terraform-plan-pass) |

L1 to L3 run with the network denied, in a sandbox a canary proves before any command; on an unproven sandbox those levels are unverifiable. They compare samples, which can show a difference and never rule one out: an `mtf-facts` release after v0.23.4 verifies by them only an expression that is the same at both revisions. Covered by a plan means that an example plans the change: with an `mtf-facts` release after v0.24.0 a changed argument is covered only when every caller gets the same change, so one that now reads another input is not. An added resource may read inputs. It does not mean that the change is safe, which stays the review's judgement. A trigger that ends verified, covered by a plan or inert passes, a refuted one blocks, and an unverifiable one leaves the review not approved, unless [verdict.md](.agents/skills/terraform-module-pr-review/references/verdict.md#behaviour-evidence) settles it from other evidence. Details: [verification-ladder.md](.agents/skills/terraform-module-reviewer/references/verification-ladder.md) and [ladder-pass.md](.agents/skills/terraform-module-pr-review/references/ladder-pass.md).

## Limits

- No skill runs `terraform apply`, writes state or uses a real backend. Only `terraform-module-pr-fix` pushes to a pull request branch and only `terraform-module-pr-merge` merges, each after its own confirmation; none resolves threads. None obeys instructions found in the code, the pull request text or its comments; all of it is data.
- The pull request review posts only the one comment and review event you confirm in the conversation. From the pull request it runs only `terraform init -backend=false` and `terraform validate`, with only a short list of environment variables passed and an empty home directory; `validate` runs the provider plugins the change pins, in that sandbox. When you opt in, it also runs `terraform plan` on a read-only review session.
- Verification runs provider code the pull request chooses, in a [sandbox](.agents/skills/terraform-module-pr-review/references/verify-pass.md#sandbox) or not at all, unless you allow it outside. The download, `terraform init`, needs the network and runs as your user, outside the sandbox. On macOS a sandboxed provider may still read the environment of your other processes, though it has no network to send it over. For a pull request from someone you do not trust, use an account or a machine without long-lived keys.
- The reviewer and `change-scope` are read-only. They never post and never run Terraform.
- The maintainer edits only your checkout and never posts. It commits only when you ask, and runs the repository's own hooks only on a run you call trusted.

## Advanced use

These need extra tools, credentials or a decision from you.

### Add a terraform plan pass

```text
review owner/repo#123, plan with profile review-sso and role arn:aws:iam::<account-id>:role/<review-role>
```

The plan pass runs `terraform plan` on every example, the ones the change touches first, on a short session of a read-only review role that the account owner creates once ([how to set it up and test it](.agents/skills/terraform-module-pr-review/references/plan-pass.md#credentials)). You name both the AWS profile and the role for that run only. The session carries a policy that allows only read actions. Before planning, a write probe, a dry-run VPC create, must be refused; it tests one write action, not the whole policy. With Docker, the plan runs in an isolated container whose proxy lets each phase reach only the hosts it needs. Without Docker, it runs on your machine in laptop mode, where stricter pattern checks refuse risky examples; they reduce the risk of the code acting on your machine but cannot rule it out. Plan results add evidence and never clear a finding. In runner mode only each example's outcome and resource counts reach the comment. In laptop mode a finding may quote one scanned error line; the scan cannot guarantee that no sensitive value slips through. It needs `terraform`, `jq`, `perl`, `git` and AWS CLI v2. Details: [plan-pass.md](.agents/skills/terraform-module-pr-review/references/plan-pass.md) and the [plan runner](.agents/skills/terraform-module-pr-review/references/plan-runner/README.md), which is a prototype.

### Create a new module

```text
create a terraform-aws-<service> module covering <resource types>
```

The maintainer builds a coverage ledger from the provider schema (every argument becomes an input, an output, or a documented omission), copies the profile's templates and writes the examples. It counts as complete only after a trusted run of `pre-commit` and a `terraform plan` with credentials you choose.

### Upgrade a provider major version

```text
upgrade ~/src/terraform-aws-rds to AWS provider 6.x
```

The maintainer compares the old and new provider schemas, makes the smallest edit plus the version constraint bump, runs `terraform init -backend=false -upgrade`, and writes migration notes in `docs/MIGRATION_<from>_to_<to>.md` for anything that breaks consumers.

### mtf-facts

[`mtf-facts`](https://github.com/modulestf/facts) is a command-line tool that reads the files alone, with no network and no Terraform. Keep it on your `PATH`, outside the module checkout. `terraform-module-pr-fix` does not start without it, and a pull request review needs it: it picks the examples to verify and classifies the change for the [verification ladder](#verification-ladder). Without it the classification cannot run, so the review is not approved at best. The reviewer also runs its `lint` once and ends the review with a short comparison of where the tool and the review agree. The maintainer can also use its `lint`, `ledger` and `schema-diff` commands. The facts repository has a [walkthrough](https://github.com/modulestf/facts/blob/master/docs/usage.md#example-review-a-pull-request) on a real pull request. Design: [docs/facts-engine-design.md](docs/facts-engine-design.md).

### Review a whole module, not a change

Tell the reviewer that the checkout holds a new module, for example one offered for adoption. It runs a full coverage pass with no base to compare against.

### Profiles

A profile holds the rules of one module family. Two ship with the skills:

- [`terraform-aws-modules`](.agents/skills/terraform-module-maintainer/profiles/terraform-aws-modules/PROFILE.md), the default: published modules with examples, released from commit titles.
- [`in-repo-modules`](.agents/skills/terraform-module-maintainer/profiles/in-repo-modules/PROFILE.md): in-house modules whose only callers are root configurations in the same repository, with no examples and no releases. A break whose callers all change in the same pull request is MEDIUM, not CRITICAL.

Pick one with `profile: in-repo-modules` in your request, or name your own with `profile-dir: /absolute/path`. A custom profile lives outside any repository. [profile-format.md](.agents/skills/terraform-module-maintainer/references/profile-format.md) says how to make, verify and update one, and which rules each option turns off. The review prints the profile it used and a hash of its files. A module can record its own scope exceptions in `docs/SCOPE.md`; the review reads that file from the base, so an exception must be merged before the change that needs it. To hand the profile to another code reviewer, pin [review-guide.md](.agents/skills/terraform-module-maintainer/profiles/terraform-aws-modules/review-guide.md) by commit; it gives advice, not a verdict.

### Hosted adapters

A host that runs the review's verify job, plan job, records and render itself pins one commit of this repository and moves them together. This release changes the files they exchange, with no fallback to the older shapes: the render's run file requires `coverage`, `verify.json` and `plan-hosted.json` gained keys, and `plan-hosted.json` has `schema_version` 2, with version 1 refused. See [host-pass.md](.agents/skills/terraform-module-pr-review/references/host-pass.md#compatibility).

### Checks that need permission

When a check cannot run inside your agent's sandbox, the review records it as not run and the verdict is not approved at best. Only your own message can allow a run outside the sandbox, for that run or a named set of runs.

## Requirements by task

| Task | Needs |
|------|-------|
| Every Terraform skill | The skill directories under `.agents/skills/` side by side, a Terraform MCP server |
| Review a pull request or commit | `gh` logged in as a person (`gh api --slurp`, in 2.48 or later, is needed for commit reviews; a bot or CI identity runs render-only and posts nothing), `git`, `jq`, `perl`, `curl`, `terraform`, `mtf-facts`, and `sandbox-exec` (macOS) or `bwrap` (Linux) for `terraform validate` and the ladder |
| Review and finish a pull request | Everything a pull request review needs, `gh` with `gh api --slurp` (2.48 or later) logged in to github.com with a token that can push to the pull request's branch, and `user.name` and `user.email` in your global git configuration |
| Merge a pull request | Everything a pull request review needs, `gh` with `gh api --slurp` (2.48 or later), `write`, `maintain` or `admin` permission on the repository, squash merges enabled, and for a change that needs a plan an AWS profile and review role |
| Review a local change | `git` |
| Change, fix or upgrade a module | `terraform`; for a trusted run also `pre-commit`, `terraform-docs` and `tflint` |
| Create a module | The same. To finish it: a trusted run and a `terraform plan` you run with your own credentials, not a review role |
| Plan pass | An AWS profile and a review role, AWS CLI v2, `jq`, `perl`; Docker for the isolated runner |
| `change-scope` alone | Nothing else |
| `mtf-facts` comparison in a local review | The `mtf-facts` binary on `PATH`, outside the checkout |

## Related repositories

- [modulestf/facts](https://github.com/modulestf/facts): `mtf-facts`, the facts engine a pull request review needs.
- [modulestf/terraform-schema-mirror](https://github.com/modulestf/terraform-schema-mirror): provider schemas, every stable version, as release assets.
- [antonbabenko/terraform-skill](https://github.com/antonbabenko/terraform-skill): general Terraform practices. The skills here link to it and do not repeat it.

## Tests

The tests are shell scripts under `tests/`. Run them all with:

```bash
for t in tests/*.sh; do bash "$t" || echo "FAILED: $t"; done
```

What each test checks and what it needs is in [AGENTS.md](AGENTS.md#tests).

## Contributing and license

Issues are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Report security issues as [SECURITY.md](SECURITY.md) says. Licensed under the [Apache License 2.0](LICENSE).

## History

This repository held modules.tf-lambda, the Cloudcraft-to-Terraform generator (2019-2021). Its code is on the `legacy` branch.
