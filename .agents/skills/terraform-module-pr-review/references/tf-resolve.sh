#!/bin/bash
# The terraform binary behind the terraform on PATH, for verify-pass.sh (verify-pass.md,
# Environment) and the fix rounds of terraform-module-pr-fix. A version manager puts a shim on PATH
# that needs variables of its own and can load more from the user's configuration. So the shim runs
# here only: with the caller's environment, in an empty directory, where no file of a pull request
# can choose what it starts, and before any code of a pull request runs.
#
#   bash /abs/path/tf-resolve.sh <empty-dir> [<X.Y.Z>]
#       Prints the absolute path of a binary that prints its version with no variable but PATH and an
#       empty HOME, and exits 0; exits 1 when there is none. With a version, asks tfenv, asdf and
#       mise for that one; automatic installs are off, so only an installed one is found.
set -u
D=${1:-}
case "$D" in /?*) [ -d "$D" ] && [ -z "$(ls -A "$D")" ] ;; *) false ;; esac || { echo "tf-resolve.sh: not an empty directory: $D" >&2; exit 2; }
V=${2:-}
[ -z "$V" ] || export TFENV_TERRAFORM_VERSION="$V" ASDF_TERRAFORM_VERSION="$V" MISE_TERRAFORM_VERSION="$V"
export TFENV_AUTO_INSTALL=false MISE_AUTO_INSTALL=false CHECKPOINT_DISABLE=1
cd "$D" || exit 1
lim() { perl -e 'alarm 10; exec @ARGV; exit 127' "$@" < /dev/null; }
try() { # candidate path
  case "$1" in /?*) [ -f "$1" ] && [ -x "$1" ] ;; *) false ;; esac || return 1
  lim env -i PATH="$PATH" HOME="$D" CHECKPOINT_DISABLE=1 "$1" version -json 2> /dev/null | jq -e '.terraform_version | type == "string"' > /dev/null 2>&1 || return 1
  printf '%s\n' "$1"; exit 0
}
command -v terraform > /dev/null 2>&1 || exit 1
# The path terraform logs as the one it was started by, else the file on PATH, else what mise names
try "$(TF_LOG=info TF_LOG_PATH='' TF_CLI_ARGS='' TF_CLI_ARGS_version='' lim terraform version 2>&1 |
  sed -n 's/.*CLI args: \[\]string{"\(\/[^"]*\)".*/\1/p' | head -n 1)"
try "$(perl -MCwd=realpath -e 'print realpath(shift) // ""' "$(command -v terraform)")"
command -v mise > /dev/null 2>&1 || exit 1
try "$(lim mise which terraform 2> /dev/null | grep '^/' | head -n 1)"
exit 1
