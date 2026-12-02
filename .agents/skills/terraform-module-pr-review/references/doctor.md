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
| gh | installed and logged in as a person: `gh api user` gives a login of type `User` | FAIL when not installed or not logged in; note for a bot or app token, since such a run renders and never posts |
| ci | `CI`, `GITHUB_ACTIONS` and `GITHUB_RUN_ID` unset | note: such a run renders and never posts |
| mtf-facts | the version report names the release [mtf-facts-pin.json](mtf-facts-pin.json) pins | note for another version that reports every feature the skill reads; FAIL when absent or older |
| sandbox | `ladder-pass.sh probe` proves the network-denied sandbox: `sandbox-exec` on macOS, `bwrap` on Linux | FAIL; the probe needs terraform |
| docker | `docker info` answers within 30 seconds | note: the plan pass then runs in laptop mode and the test pass does not run |
| aws, plan | only with `--plan`: AWS CLI version 2, and one session on the review role issued by [plan-session.sh](plan-session.sh) | FAIL |
| mcp | never checked: the Terraform MCP server is an agent setting | note |

## Flags

- `--plan --profile <name> --role-arn <arn>` adds the plan pass checks for the profile and review role the user names, as `prepare` takes them. The session is issued and dropped; no credential is printed or kept.
- `--install-mtf-facts <absolute dir>` runs [mtf-facts-install.sh](mtf-facts-install.sh) into that directory before the mtf-facts check, and notes when the directory is not on `PATH`.

Without `--install-mtf-facts` the script installs nothing and changes no configuration. Its own files live in a temporary directory it removes; only the tools it asks may keep a cache, such as the AWS CLI's credential cache after `--plan`. A fix line is printed for the user to run, never run by the script.
