#!/bin/bash
# Turns a stub script into a native executable, for the suites that stub terraform: tf-resolve.sh
# takes no script as the terraform binary. The program holds the script's text and runs it with the
# interpreter of its first line, sh, bash or perl; $0 of a shell script is the path it was started by.
# Usage: bash tests/native-stub/make.sh <script> <executable>, which can be the same file. Needs cc.
set -eu
command -v cc > /dev/null 2>&1 || { echo "FAIL this suite needs a C compiler, cc" >&2; exit 1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/native-stub.XXXXXX")"; trap 'rm -rf "$d"' EXIT
line="$(head -n 1 "$1")"; int="${line#\#!}"
case "$int" in /bin/sh | /bin/bash) flag=-c self='a[n++] = v[0];' ;; /usr/bin/perl) flag=-e self='a[n++] = "--";' ;; *) echo "FAIL no known interpreter: $line" >&2; exit 1 ;; esac
{
  printf '#include <unistd.h>\nstatic char text[] = {'
  od -An -v -tu1 "$1" | tr -s ' \n' ',,' | sed 's/^,//; s/,$//'
  printf ', 0};\nint main(int c, char **v) {\n  char *a[c + 5]; int n = 0;\n  a[n++] = "%s"; a[n++] = "%s"; a[n++] = text; %s\n' "$int" "$flag" "$self"
  printf '  for (int i = 1; i < c; i++) a[n++] = v[i];\n  a[n] = 0; execv(a[0], a); return 127;\n}\n'
} > "$d/stub.c"
sed 's/{,/{/' "$d/stub.c" > "$d/s.c"
cc -w -o "$d/stub" "$d/s.c"
rm -f "$2"; mv "$d/stub" "$2"
