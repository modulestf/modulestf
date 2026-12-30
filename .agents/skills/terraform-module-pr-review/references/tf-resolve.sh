#!/bin/bash
# Which terraform binary a run uses, for verify-pass.sh and the fix rounds of terraform-module-pr-fix
# (verify-pass.md, The terraform binary). It decides by what the file is and never by starting a
# file it does not know. Run it in the caller's directory with the caller's whole environment, before
# any code of a pull request runs:
#
#   bash /abs/path/tf-resolve.sh <empty-dir> [<clone>]
#
# Prints one line of three tab-separated fields and exits 0; exit 2 is a usage error.
#   ok       <version>  <path>     the binary, every link followed, and the version it prints
#   absent   -          <message>  no terraform on PATH
#   no       <code>     <message>  none is certain; the message names the file and can hold a local path
# The rows, the first that applies: MTF_TERRAFORM, the user's own word; a version manager's shim, by
# that manager's answer in the empty directory, then for the X.Y.Z the clone's root pins; a native
# executable; anything else is no. A native executable is settled by reading it: no manager is
# started. Every program started here has LIMIT seconds, and its whole process group ends with it.
set -uf
# shellcheck source=facts-resolve.sh
. "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)/facts-resolve.sh" || { echo "tf-resolve.sh: facts-resolve.sh cannot be read" >&2; exit 2; }
LIMIT=10
D=${1:-}; CLONE=${2:-}
case "$D" in /?*) [ -d "$D" ] && [ -z "$(ls -A "$D")" ] ;; *) false ;; esac || { echo "tf-resolve.sh: not an empty directory: $D" >&2; exit 2; }
CALLER=$PWD
cd "$D" || exit 2
say() { printf '%s\t%s\t%s\n' "$1" "$2" "$(printf '%s' "$3" | LC_ALL=C tr -c ' -~' '?')"; exit 0; }
no() { say no "$1" "$2. Set MTF_TERRAFORM to the absolute path of the real terraform binary"; }
real() { perl -MCwd=realpath -e 'my $r = realpath(shift); print $r if defined $r' "$1"; }
exe() { [ -f "$1" ] && [ -x "$1" ]; }
native() { # an ELF or Mach-O file, by its first four bytes
  case "$(od -An -N4 -tx1 "$1" 2> /dev/null | tr -d ' \n')" in 7f454c46 | cffaedfe | cefaedfe | feedfacf | feedface | cafebabe | cafebabf) ;; *) return 1 ;; esac
}
version_of() { # binary: the version it prints with PATH and a new empty HOME alone
  local h v; h="$(mktemp -d "${TMPDIR:-/tmp}/tfr.XXXXXX")" || return 1
  v="$(FACTS_RUN_NOERR=1 facts_run "$LIMIT" 65536 env -i PATH="$PATH" HOME="$h" CHECKPOINT_DISABLE=1 "$1" version -json | jq -r '.terraform_version | strings' 2> /dev/null)"
  case "$h" in */tfr.??????) rm -rf -- "$h" ;; esac
  printf '%s\n' "$v" | grep -Ex '[0-9]+[.][0-9]+[.][0-9]+[0-9A-Za-z.+-]*'
}

# A relative or empty entry of PATH names another file in each directory. It counts only when the
# caller's shell would take terraform from it, which is then not certain; the managers below get
# the absolute entries alone.
F=; REL=; A=; IFS=:
for p in $PATH:; do
  case "$p" in
    /*) A="$A${A:+:}$p"; [ -n "$F$REL" ] || ! exe "$p/terraform" || F="$p/terraform" ;;
    '~/'*) [ -n "$F$REL" ] || ! exe "${HOME:-}/${p#??}/terraform" || REL=$p ;;
    *) [ -n "$F$REL" ] || ! exe "$CALLER/${p:-.}/terraform" || REL=${p:-an empty entry} ;;
  esac
done
unset IFS
PATH=$A

# The manager of a shim, "<name> <its command>", or nothing. mise links terraform to itself, tenv's
# terraform is a native proxy built from tenv's module, tfenv's stands beside tfenv, asdf's is a
# script that ends in "asdf exec".
manager() { # file, the same with every link followed
  local c
  if [ "${2##*/}" = mise ]; then echo "mise $2"
  elif native "$2"; then ! LC_ALL=C grep -qF 'github.com/tofuutils/tenv/' "$2" || echo "tenv ${2%/*}/tenv"
  elif exe "${2%/*}/tfenv"; then echo "tfenv ${2%/*}/tfenv"
  else
    c="$(sed -n 's/^exec "\{0,1\}\([^ "]*asdf\)"\{0,1\} exec "terraform" .*/\1/p' "$2" 2> /dev/null | head -n 1)"
    [ "$c" != asdf ] || c="$(command -v asdf || echo none)"
    [ -z "$c" ] || echo "asdf $c"
  fi
}

if [ -n "${MTF_TERRAFORM:-}" ]; then
  case "$MTF_TERRAFORM" in /*) ;; *) no setting-unusable "MTF_TERRAFORM is not an absolute path: $MTF_TERRAFORM" ;; esac
  R="$(real "$MTF_TERRAFORM")"
  exe "$R" || no setting-unusable "MTF_TERRAFORM names no executable file: $MTF_TERRAFORM"
  [ -z "$(manager "$MTF_TERRAFORM" "$R")" ] || no setting-unusable "MTF_TERRAFORM names a version manager's shim: $MTF_TERRAFORM"
  V="$(version_of "$R")" || no setting-unusable "the file MTF_TERRAFORM names prints no terraform version: $MTF_TERRAFORM"
  say ok "$V" "$R"
fi

[ -z "$REL" ] || no relative-path "terraform is found through a PATH entry that is no absolute path: $REL"
[ -n "$F" ] || say absent - "no terraform on PATH"
R="$(real "$F")"
exe "$R" || no unknown-file "$F cannot be read"
M="$(manager "$F" "$R")"
if [ -z "$M" ]; then
  native "$R" || no unknown-file "$F is neither a native executable nor the shim of a version manager this check knows (tfenv, tenv, asdf, mise)"
  V="$(version_of "$R")" || no no-version "$R prints no terraform version"
  say ok "$V" "$R"
fi

K=${M%% *}; C=${M#* }
exe "$C" || no no-manager "$F is a shim of $K, and $K itself is not found"
export TFENV_AUTO_INSTALL=false TENV_AUTO_INSTALL=false MISE_AUTO_INSTALL=false
LATE=; Q=
query() { # arguments: the manager's answer in Q; a manager that gives none in time is not asked again
  [ -z "$LATE" ] || return 1
  Q="$(FACTS_RUN_NOERR=1 facts_run "$LIMIT" 65536 "$C" "$@")"; [ $? != 124 ] || { LATE=1; return 1; }
}
ask() { # the binary the manager names for this directory, native, or nothing; tfenv and tenv name a version only
  local b='' v=''
  case "$K" in
    asdf | mise) query which terraform || return 1; b="$(printf '%s\n' "$Q" | grep '^/' | head -n 1)" ;;
    tfenv) query version-name || return 1; v="$(printf '%s\n' "$Q" | tail -n 1)"; b="${TFENV_CONFIG_DIR:-${TFENV_ROOT:-${C%/*/*}}}/versions/$v/terraform" ;;
    tenv) query tf detect -n -q || return 1; v="$(printf '%s\n' "$Q" | sed -n 's/^Terraform \([^ ]*\) will be run.*/\1/p')"; b="${TENV_ROOT:-${TFENV_ROOT:-${HOME:-}/.tenv}}/Terraform/$v/terraform" ;;
  esac
  case "$K$v" in tfenv | tenv | *[!0-9A-Za-z.+-]*) return 1 ;; esac
  b="$(real "$b")"
  exe "$b" && native "$b" && [ -z "$(manager "$b" "$b")" ] && V="$(version_of "$b")" || return 1
  [ -z "$v" ] || [ "$v" = "$V" ] || return 1
  B=$b
}
B=; V=
if ! ask && [ -n "$CLONE" ] && [ -z "$LATE" ]; then
  # No default version: the plain X.Y.Z the clone's root pins, read as text.
  blob() { env -i PATH="$PATH" HOME="$D" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git -c core.fsmonitor=false -C "$CLONE" cat-file blob "HEAD:$1" 2> /dev/null; }
  pin="$({ blob .terraform-version; blob .tool-versions | sed -n 's/^terraform[[:space:]]\{1,\}//p'; } | sed 's/[[:space:]]*$//' |
    grep -Ex '[0-9]{1,4}[.][0-9]{1,4}[.][0-9]{1,4}' | head -n 1)"
  if [ -n "$pin" ]; then
    export TFENV_TERRAFORM_VERSION="$pin" ASDF_TERRAFORM_VERSION="$pin" MISE_TERRAFORM_VERSION="$pin"
    ask && [ "$V" = "$pin" ] || B=
  fi
fi
[ -z "$LATE" ] || no manager-timeout "$F is a shim of $K, which gave no answer in $LIMIT seconds"
[ -n "$B" ] || no no-default "$F is a shim of $K, which names no installed terraform as your default version. Set a default version in $K, or"
say ok "$V" "$B"
