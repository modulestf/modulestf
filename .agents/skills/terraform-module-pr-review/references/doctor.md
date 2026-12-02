# Doctor

> **Part of:** [terraform-module-pr-review](../SKILL.md)
> **Purpose:** The one check a maintainer runs on a new machine before the first review: what [doctor.sh](doctor.sh) checks, what it prints, and the one thing it may change.

Run it from a clone of this repository, or from the skill as installed:

```bash
bash .agents/skills/terraform-module-pr-review/references/review-run.sh doctor
```

`review-run.sh doctor` runs `doctor.sh` with the same arguments. Each check prints one line: `ok`, `FAIL` for a tool a review needs, or `note` for an optional one. Each `FAIL` and `note` line is followed by a `  fix:` line with the exact step to take on this machine: a Homebrew command on macOS, an `apt-get` command on a Debian or Ubuntu system, or the vendor's install page. The last line is `doctor: ready`, exit 0, or `doctor: <n> check(s) failed`, exit 1. A usage error exits 2.

## Checks

| Check | `ok` when | Else |
|---|---|---|
| bash | 3.2 or later, the version macOS ships | FAIL |
| git, perl, curl | installed | FAIL |
| jq | 1.6 or later | FAIL |
| terraform | `terraform version -json` gives a version; the line also names the version the plan runner pins | FAIL |
| gh | installed and logged in as a person: `gh api user` gives a login of type `User` | FAIL when not installed, not logged in, or `gh api user` gives no answer; note for a bot or app token, since such a run renders and never posts |
| ci | `CI`, `GITHUB_ACTIONS` and `GITHUB_RUN_ID` unset | note: such a run renders and never posts |
| mtf-facts | the version report names the release [mtf-facts-pin.json](mtf-facts-pin.json) pins | note for another release, older or newer, that reports every feature the skill reads; FAIL when absent, older than the version report, or missing a feature |
| sandbox | `ladder-pass.sh probe` proves the network-denied sandbox: `sandbox-exec` on macOS, `bwrap` on Linux | FAIL with the probe's last line, `probe gave no output`, or `probe timed out` after 120 seconds, when its whole process group is killed; FAIL on any other system; the probe needs terraform |
| docker | `docker info` answers within 30 seconds | note, `not installed` or `docker info gave no answer`: the plan pass then runs in laptop mode and the test pass does not run |
| aws, plan | only with `--plan`: AWS CLI version 2, and one session on the review role issued by [plan-session.sh](plan-session.sh) | FAIL |
| mcp | never checked: the Terraform MCP server is an agent setting | note |

The terraform, gh, mtf-facts, sandbox, docker and plan checks run their tools under a time limit that perl keeps, and terraform, mtf-facts and plan read with jq. With perl or jq missing, each of those checks prints the fixed line `FAIL <check>: not checked, needs perl` (or `jq`) with the install step, in place of a cause of its own.

## Flags

- `--plan --profile <name> --role-arn <arn>` adds the plan pass checks for the profile and review role the user names. The profile name takes the pattern of [plan-session.sh](plan-session.sh), letters, digits, `_` and `-`, and the role ARN the pattern of `prepare`. The session is issued and dropped; no credential is printed or kept.
- `--install-mtf-facts <absolute dir>` runs [mtf-facts-install.sh](mtf-facts-install.sh) into that directory before the mtf-facts check, and notes when the directory is not on `PATH`.

Without `--install-mtf-facts` the script installs nothing and changes no configuration. Its own files live in a temporary directory it removes; only the tools it asks may keep a cache, such as the AWS CLI's credential cache after `--plan`. A fix line is printed for the user to run, never run by the script.
