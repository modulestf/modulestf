# Doctor

> **Part of:** [terraform-module-pr-review](../SKILL.md)
> **Purpose:** The one check a maintainer runs on a new machine before the first review: what [doctor.sh](doctor.sh) checks, what it prints, and the one thing it may change.

Run it from a clone of this repository, or from the skill as installed:

```bash
bash .agents/skills/terraform-module-pr-review/references/review-run.sh doctor
```

`review-run.sh doctor` runs `doctor.sh` with the same arguments. Each check prints one line: `ok`, `FAIL` for a tool a review needs, or `note` for an optional one. Each `FAIL` and `note` line is followed by a `  fix:` line with the exact step to take on this machine: a Homebrew command on macOS, an `apt-get` command on a Debian or Ubuntu system, or the vendor's install page. The last line is `doctor: ready`, exit 0, or `doctor: <n> check(s) failed`, exit 1. A usage error exits 2, and so does a pin file with no release version or a `TMPDIR` that is not a writable directory, both refused before any check runs.

## Checks

| Check | `ok` when | Else |
|---|---|---|
| bash | the `bash` on `PATH`, which runs `review-run.sh` and each pass, is 3.2 or later, the version macOS ships | FAIL |
| git, perl, curl | installed | FAIL |
| jq | `jq --version` exits 0 with version 1.6 or later | FAIL |
| terraform | `terraform version -json`, run with `CHECKPOINT_DISABLE=1`, gives a version; the line also names the version the plan runner pins | FAIL |
| gh | installed, `gh auth status --hostname github.com` passes, and `gh api --hostname github.com user` gives a login of type `User` | FAIL when not installed, not logged in, or the answer is empty, failed, more than one line or outside its shape; note for another account type or a `[bot]` login, since such a run renders and never posts |
| ci | `CI`, `GITHUB_ACTIONS` and `GITHUB_RUN_ID` each empty or unset, the test `prepare` makes | note: such a run renders and never posts |
| install | only with `--install-mtf-facts`: the installer ends with status 0 | FAIL, and the directory is not added to `PATH` |
| mtf-facts | the version report lists every feature the skill reads and names the release [mtf-facts-pin.json](mtf-facts-pin.json) pins | note for another release that reports every feature; FAIL when absent, older than the version report, or missing a feature |
| sandbox | `ladder-pass.sh probe` exits 0 and proves the network-denied sandbox: `sandbox-exec` on macOS, `bwrap` on Linux | FAIL with the probe's last line, `probe ended with status <n>`, `probe gave no output`, or `probe timed out` after 240 seconds, when the probe's process group is ended; its output goes to a file in the run directory, so a process that leaves the group and keeps that output open cannot hold the doctor; FAIL on any other system; the probe needs terraform |
| docker | `docker info` answers within 30 seconds | note, `not installed` or `docker info gave no answer`: the plan pass then runs in laptop mode and the test pass does not run |
| aws | only with `--plan`: AWS CLI version 2 | FAIL |
| plan | only with `--plan`: one session on the review role issued by [plan-session.sh](plan-session.sh) | FAIL with its reason, or `session failed` when it gives none; `not checked` without AWS CLI version 2 |
| mcp | never checked: the Terraform MCP server is an agent setting | note |

The time limits always use perl, which runs the command in a process group of its own and ends that group at the limit or on INT or TERM. They never use `timeout`: GNU `timeout` moves itself and the command out of the terminal's foreground process group, so Ctrl-C would not reach them and the doctor would wait for the limit. The terraform, gh, sandbox and docker checks therefore need perl, and the mtf-facts and plan checks need it for their own reads; terraform, mtf-facts and plan read with jq. With a needed tool missing, each of those checks prints the fixed line `FAIL <check>: not checked, needs perl` (or `jq`) with the install step, in place of a cause of its own. The script runs in the C locale.

What the limit does not end: the ladder pass runs each sandboxed step under a runner that holds the step's process group with an anchor process, a group the limit cannot see. The limit sends KILL to the runner, and the runner holds the step's 60 second timer. After a probe timed out or Ctrl-C, that anchor keeps running until it is killed, and on macOS so may a hung sandboxed step still in its group, with no timer left to end it; such a step may still write to the run directory while the doctor removes it. Ending them needs the limit to send TERM before KILL and a TERM handler in the ladder pass's runner that kills the anchor's group.

## Flags

- `--plan --profile <name> --role-arn <arn>` adds the plan pass checks for the profile and review role the user names. The profile name and the role ARN take the patterns of [plan-session.sh](plan-session.sh): letters, digits, `_` and `-` for the profile, and a partition of `aws` with optional `-<letters>` parts for the ARN; the ARN also takes the caps of `prepare`, at most 600 characters and a role name of at most 512. `--profile` and `--role-arn` without `--plan` are refused, also when passed empty. The session is issued and dropped; no credential is printed or kept.
- `--install-mtf-facts <absolute dir>` runs [mtf-facts-install.sh](mtf-facts-install.sh) into that directory before the mtf-facts check. A trailing `/` is taken off; `/`, a colon, a control character and an empty, `.` or `..` segment are refused. Only after an install that succeeds does it note a directory that is not on `PATH` and add it for the mtf-facts check.

Without `--install-mtf-facts` the script installs nothing and changes no configuration. Its own files live in a temporary directory it removes, also when it is ended by INT or TERM; only the tools it asks may keep a cache, such as the AWS CLI's credential cache after `--plan`. A fix line is printed for the user to run, never run by the script.
