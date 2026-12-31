#!/bin/bash
# schema-pass.sh: resolves provider versions per module directory and renders provider
# fact sheets from a schema mirror. See schema-pass.md for the inputs, the layout and the
# reason codes. Usage: schema-pass.sh <facts output directory> <work directory> [<handoff directory>]
# Environment: SCHEMA_PROVIDERS, SCHEMA_TYPES (the gate's tokens), MODULESTF_SCHEMA_MIRROR,
# and for the schema handoff SCHEMA_HEAD, SCHEMA_MERGE_BASE, SCHEMA_INPUTS and SCHEMA_ROOT;
# SCHEMA_CACHE, an absolute directory, keeps checked mirror assets across runs.
# SCHEMA_DEPTH, the path of a depth.json, selects its depth's mode: the tokens come from
# it and the mirror is TRUSTED_MIRROR. At focused, any failure or overflow exits 3 with
# "schema pass: escalate <reason>" and publishes nothing; at deep, it exits 0 with
# "schema pass: deep partial <reason>", the sheets it completed and missing.json.
# Nothing downloaded is run. Every body is size-checked before any parser reads it.
# Runs under bash 3.2 with BSD or GNU tools.
set -uo pipefail
set -f

OUT="${1:?facts output directory}"
WORK="${2:?work directory}"
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
FACTS_JQ="$HERE/schema-facts.jq"
HANDOFF_JQ="$HERE/schema-handoff.jq"
HANDOFF="${3:-}"
: "${SCHEMA_PROVIDERS=}" "${SCHEMA_TYPES=}" "${MODULESTF_SCHEMA_MIRROR=}"
: "${SCHEMA_HEAD=}" "${SCHEMA_MERGE_BASE=}" "${SCHEMA_INPUTS=}" "${SCHEMA_DEPTH=}" "${SCHEMA_ROOT=}"
MODE="" # empty: the gate's tokens; focused or deep: from depth.json

# The trust anchor and the caps of the depth modes, from this checkout only, never from
# the input: focused bounds the reviewer's context, deep only the disk.
TRUSTED_MIRROR="modulestf/terraform-schema-mirror"
MAX_SHEETS=16
MAX_SHEET_BYTES=49152
MAX_DEEP_SHEETS=64
MAX_DEEP_BYTES=1048576
CAP_DEPTH=1048576

MAX_PROVIDERS=32
MAX_PROVIDER_VERSIONS=96
MAX_TYPES=1000
# The introduced versions: paths bisected per type, and bisect downloads per provider, which
# also count toward MAX_PROVIDER_VERSIONS. Past either: "unresolved overflow".
MAX_SINCE_PATHS=16
MAX_SINCE_DOWNLOADS=12
# The introduced sections' own byte cap per run, outside the sheet caps, and the wall-clock
# deadline of the whole search, which SCHEMA_SINCE_SECONDS may lower or raise (digits only).
MAX_SINCE_BYTES=8192
MAX_SINCE_SECONDS=120
CAP_SUMS=4096
CAP_MANIFEST=16384
CAP_VERSIONS=2097152
CAP_GZ=8388608
CAP_SCHEMA=134217728
CAP_HANDOFF=134217728
CAP_HANDOFF_GZ=16777216
MAX_CACHE_ENTRIES=64 # provider versions kept in the mirror cache, the least recently used removed first
MIRROR_HOSTS="github.com objects.githubusercontent.com release-assets.githubusercontent.com"
REGISTRY_HOSTS="registry.terraform.io"

rev_re='^(head|base)$'
name_re='^[a-z0-9][a-z0-9-]{0,63}$'
local_re='^[A-Za-z][A-Za-z0-9_-]{0,63}$'
ver_re='^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$'
type_re='^[a-z][a-z0-9_]{0,127}$'
dir_re='^(\.|[A-Za-z0-9._-]{1,64}(/[A-Za-z0-9._-]{1,64}){0,7})$'
con_re='^[0-9A-Za-z.,<>=~! -]{0,64}$'
mirror_re='^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$'
sha_re='^[0-9a-f]{40}$'
input_re='^([0-9a-f]{40}):([0-9a-f]{64}):(([A-Za-z0-9._-]{1,64}/){0,8}[A-Za-z0-9._-]{1,64}\.tf)$'
reason_re='^(not_in_mirror|network|http_error|rate_limited|host_rejected|redirect_limit|cap_exceeded|schema_too_large|checksum|manifest|json_shape|constraint_unparsable|constraint_unsatisfiable|registry_host|overflow|inputs|mirror_untrusted|page)$'

mkdir -p "$WORK" && [ -z "$(ls -A "$WORK")" ] && mkdir "$WORK/stage" "$WORK/dl" || { echo "schema pass: the work directory is not empty"; exit 1; }
[ ! -e "$OUT" ] && mkdir -p "$OUT" || { echo "schema pass: the output directory already exists"; exit 1; }
[ -z "$HANDOFF" ] || [ ! -e "$HANDOFF" ] || { echo "schema pass: the handoff directory already exists"; exit 1; }
: > "$WORK/reasons"
note() { [[ "$1" =~ $reason_re ]] && echo "$1" >> "$WORK/reasons"; } # reason code only
# Focused mode: a fixed reason, hyphenated, nothing published, exit 3. Never truncates.
escalate() { echo "schema pass: escalate ${1//_/-}"; rm -rf "$OUT"; exit 3; }
# A failure of a depth mode: focused escalates, deep notes it and goes on.
fail() { if [ "$MODE" = focused ]; then escalate "$1"; elif [ "$MODE" = deep ]; then note "$1"; fi; }
refused_token() { fail inputs; } # a dropped token: focused escalates, deep notes it
# SHA-256 with GNU coreutils, macOS's sha256sum, or else shasum.
if command -v sha256sum > /dev/null 2>&1; then sha256() { sha256sum "$@"; }; else sha256() { shasum -a 256 "$@"; }; fi
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
files_under() { (cd "$1" && find . -type f "${@:2}") | sed 's|^\./||' | LC_ALL=C sort; } # dir, find tests -> relative paths

dir_ok() { # directory -> status 0 when it matches the pattern and has no . or .. segment
  [[ "$1" =~ $dir_re ]] || return 1
  [ "$1" = . ] && return 0
  case "/$1/" in */./* | */../*) return 1 ;; esac
}

# One HTTPS request at a time, redirects followed by hand: each Location is checked
# against the host list before the next request. No credential, no -L, no URL from a
# body. Prints a reason code and returns 1 on failure.
fetch() { # url, output file, byte cap, allowed hosts
  local url="$1" out="$2" cap="$3" hosts="$4" hop=0 try code rc host loc last
  while :; do
    [[ "$url" =~ ^https://([^/?#@:[:space:]]+)(/[^#[:space:]]*)?$ ]] || { echo host_rejected; return 1; }
    host="$(lower "${BASH_REMATCH[1]}")"
    [[ " $hosts " == *" $host "* ]] || { echo host_rejected; return 1; }
    last=network
    for try in 1 2 3; do
      rm -f "$out" "$out.h"
      code="$(curl -s --proto '=https' --tlsv1.2 --max-redirs 0 --connect-timeout 10 --max-time 120 \
        --max-filesize "$cap" -D "$out.h" -o "$out" -w '%{http_code}' -- "$url" 2> /dev/null)"
      rc=$?
      [ "$rc" = 63 ] && { rm -f "$out" "$out.h"; echo cap_exceeded; return 1; }
      if [ "$rc" = 0 ]; then
        case "$code" in
          2?? | 30[12378] | 404) last=""; break ;;
          403 | 429) last=rate_limited ;;
          5??) last=http_error ;;
          *) rm -f "$out" "$out.h"; echo http_error; return 1 ;;
        esac
      else
        last=network
      fi
      [ "$try" = 3 ] || sleep "$try"
    done
    [ -z "$last" ] || { rm -f "$out" "$out.h"; echo "$last"; return 1; }
    if [ "$code" = 404 ]; then rm -f "$out" "$out.h"; echo not_found; return 1; fi
    if [[ "$code" == 2?? ]]; then
      rm -f "$out.h"
      [ -f "$out" ] && [ "$(wc -c < "$out")" -le "$cap" ] || { rm -f "$out"; echo cap_exceeded; return 1; }
      return 0
    fi
    # A redirect: its body is not read; the next URL is its checked Location.
    rm -f "$out"
    hop=$((hop + 1))
    [ "$hop" -le 3 ] || { rm -f "$out.h"; echo redirect_limit; return 1; }
    loc="$(awk 'tolower($0) ~ /^location:/ { sub(/^[^:]*:[ \t]*/, ""); sub(/\r$/, ""); l = $0 } END { print l }' "$out.h")"
    rm -f "$out.h"
    case "$loc" in
      https://*) url="$loc" ;;
      *://* | //* | "") echo host_rejected; return 1 ;;
      /*) url="https://$host$loc" ;;
      *) url="${url%%\?*}"; url="${url%/*}/$loc" ;;
    esac
  done
}

# Versions as integers, so comparisons are numeric per segment.
vnum() { echo $(( 10#$1 * 10000000000 + 10#$2 * 100000 + 10#$3 )); } # major, minor, patch

# A constraint as clauses "<op> <number>", one per line; status 1 when unparsable.
# Terraform's operators: = != > >= < <= ~>, a bare version is =, a comma is AND, a
# partial version is padded with zeros. ~> x.y is >= x.y.0, < (x+1).0.0; ~> x.y.z is
# >= x.y.z, < x.(y+1).0; ~> x is >= x.0.0, < (x+1).0.0.
clauses() { # constraint
  local c="${1// /}" part op a b p
  [ -z "$c" ] && return 0
  [[ "$c" =~ ^[0-9.,\<\>=~!]+$ && ! "$c" =~ (^,|,,|,$) ]] || return 1
  local IFS=,
  for part in $c; do
    [[ "$part" =~ ^(=|!=|>=|<=|>|<|~>)?([0-9]{1,5})(\.([0-9]{1,5}))?(\.([0-9]{1,5}))?$ ]] || return 1
    op="${BASH_REMATCH[1]:-=}" a="${BASH_REMATCH[2]}" b="${BASH_REMATCH[4]}" p="${BASH_REMATCH[6]}"
    if [ "$op" = "~>" ]; then
      echo ">= $(vnum "$a" "${b:-0}" "${p:-0}")"
      if [ -n "$p" ]; then echo "< $(vnum "$a" $((10#$b + 1)) 0)"; else echo "< $(vnum $((10#$a + 1)) 0 0)"; fi
    else
      echo "$op $(vnum "$a" "${b:-0}" "${p:-0}")"
    fi
  done
}

# The candidates, "<number> <x.y.z>" sorted ascending, filtered by the clauses file.
satisfying() { # clauses file, candidates file
  awk 'FILENAME == ARGV[1] { op[++n] = $1; v[n] = $2; next }
    { ok = 1
      for (i = 1; i <= n; i++) {
        if (op[i] == "=" && !($1 == v[i])) ok = 0
        if (op[i] == "!=" && !($1 != v[i])) ok = 0
        if (op[i] == ">" && !($1 > v[i])) ok = 0
        if (op[i] == ">=" && !($1 >= v[i])) ok = 0
        if (op[i] == "<" && !($1 < v[i])) ok = 0
        if (op[i] == "<=" && !($1 <= v[i])) ok = 0
      }
      if (ok) print }' "$1" "$2"
}
has_lower() { grep -qE '^(=|>=|>) ' "$1"; } # clauses file

# 0. The depth modes: the tokens come from depth.json, the mirror is the trusted one.
# Focused: schema_providers as given, schema_types only for a type named in touched_types,
# schema_locks; a touched type with no token escalates. Deep: every schema_types token.
: > "$WORK/locks"
if [ -n "$SCHEMA_DEPTH" ]; then
  [ -f "$SCHEMA_DEPTH" ] && [ ! -L "$SCHEMA_DEPTH" ] && [ "$(wc -c < "$SCHEMA_DEPTH")" -le "$CAP_DEPTH" ] || escalate depth_input
  jq -r 'def toks($k): .[$k] | if type == "array" and all(.[]; type == "string" and test("^[!-~]{1,300}$")) then .[] else error($k) end;
    if type == "object" and (.depth | IN("focused", "deep")) then . else error("shape") end
    | "D " + .depth, (toks("touched_types") | "X " + .), (toks("schema_providers") | "P " + .),
      (toks("schema_types") | "T " + .), (toks("schema_locks") | "L " + .)' "$SCHEMA_DEPTH" > "$WORK/depth" 2> /dev/null || escalate depth_input
  MODE="$(awk '$1 == "D" { print $2; exit }' "$WORK/depth")"
  if [ -n "$MODULESTF_SCHEMA_MIRROR" ] && [ "$MODULESTF_SCHEMA_MIRROR" != "$TRUSTED_MIRROR" ]; then
    fail mirror_untrusted
    MODULESTF_SCHEMA_MIRROR="" # deep goes on with no mirror: every type is page
  else
    MODULESTF_SCHEMA_MIRROR="$TRUSTED_MIRROR"
  fi
  SCHEMA_PROVIDERS="$(awk '$1 == "P" { print $2 }' "$WORK/depth")"
  SCHEMA_TYPES="$(awk -F'[ :]' -v m="$MODE" '$1 == "X" { x[$2] = 1; next } $1 == "T" && (m == "deep" || ($4 in x)) { print $2 ":" $3 ":" $4 ":" $5 ":" $6 }' "$WORK/depth" | sed 's/:*$//')"
  while read -r k t; do
    [ "$k" = X ] && [ "$MODE" = focused ] || continue
    [[ "$t" =~ $type_re ]] || escalate inputs
    awk -F: -v t="$t" '$3 == t { f = 1 } END { exit !f }' <<< "$SCHEMA_TYPES" || escalate type_unbound
  done < "$WORK/depth"
  while read -r k t; do
    [ "$k" = L ] || continue
    [[ "$t" =~ ^([^:]+):([^/]+)/([^=]+)=(.*)$ ]] || { fail inputs; continue; }
    dir="${BASH_REMATCH[1]}" ns="${BASH_REMATCH[2]}" name="${BASH_REMATCH[3]}" ver="${BASH_REMATCH[4]}"
    dir_ok "$dir" && [[ "$ns" =~ $name_re && "$name" =~ $name_re && "$ver" =~ $ver_re ]] || { fail inputs; continue; }
    echo "$ns/$name $ver" >> "$WORK/locks"
  done < "$WORK/depth"
  sort -u -o "$WORK/locks" "$WORK/locks"
fi

# 1. The gate's tokens, each checked again here. In a depth mode a dropped token fails;
# focused mode reads a base token only for the handoff's old floor, never an old floor sheet.
: > "$WORK/ptok"
: > "$WORK/unres"
for t in $SCHEMA_PROVIDERS; do
  IFS=: read -r rev dir rest <<< "$t"
  [[ "$rev" =~ $rev_re ]] && dir_ok "$dir" || { refused_token; continue; }
  [ "$MODE" != focused ] || [ "$rev" = head ] || [ -n "$HANDOFF" ] || continue
  if [[ "$rest" =~ ^!(constraint_unparsable)$ ]]; then
    echo "$rev $dir ${BASH_REMATCH[1]}" >> "$WORK/unres"; continue
  fi
  lp="${rest%%:*}" con="${rest#*:}"
  [ "$lp" != "$rest" ] || con=""
  loc="${lp%%=*}" src="${lp#*=}"
  [[ "$loc" =~ $local_re ]] || { refused_token; continue; }
  [[ "$con" =~ $con_re ]] || con="*" # outside the charset: kept, so it resolves as unparsable
  if [ "$src" = "!registry_host" ]; then echo "$rev $dir !$loc registry_host" >> "$WORK/unres"; continue; fi
  ns="${src%%/*}" name="${src#*/}"
  [[ "$ns" =~ $name_re && "$name" =~ $name_re ]] || { refused_token; continue; }
  echo "$rev|$dir|$ns/$name|${con// /}|$loc" >> "$WORK/ptok"
done
: > "$WORK/types"
for t in $SCHEMA_TYPES; do
  IFS=: read -r dir kind type src extra <<< "$t"
  [ -z "${extra:-}" ] && dir_ok "$dir" && [[ "$kind" =~ ^(resource|data)$ && "$type" =~ $type_re ]] || { refused_token; continue; }
  ns="${src%%/*}" name="${src#*/}"
  [[ "$ns" =~ $name_re && "$name" =~ $name_re ]] || { refused_token; continue; }
  echo "$dir $ns/$name $kind $type" >> "$WORK/types"
done
sort -u -o "$WORK/types" "$WORK/types"

# The handoff's inputs: the .tf files the gate read, as <commit>:<SHA-256>:<path>. Each
# token must name the head or the merge base; another commit, a token outside the
# pattern, or one path with two hashes in a revision means no handoff at all. SCHEMA_ROOT,
# a module root below the repository root, must be a plain directory other than ".".
hwhy=""
if [ -n "$HANDOFF" ]; then
  [[ "$SCHEMA_HEAD" =~ $sha_re && "$SCHEMA_MERGE_BASE" =~ $sha_re ]] || hwhy=no_commits
  [ -n "$hwhy" ] || [ -z "$SCHEMA_ROOT" ] || { [ "$SCHEMA_ROOT" != . ] && dir_ok "$SCHEMA_ROOT"; } || hwhy=inputs
  : > "$WORK/in-head"
  : > "$WORK/in-base"
  for t in $SCHEMA_INPUTS; do
    [ -z "$hwhy" ] || break
    [[ "$t" =~ $input_re ]] || { hwhy=inputs; break; }
    c="${BASH_REMATCH[1]}" s="${BASH_REMATCH[2]}" f="${BASH_REMATCH[3]}"
    case "/$f" in */./* | */../*) hwhy=inputs; break ;; esac
    [ "$c" = "$SCHEMA_HEAD" ] || [ "$c" = "$SCHEMA_MERGE_BASE" ] || { hwhy=sha_mismatch; break; }
    [ "$c" != "$SCHEMA_HEAD" ] || echo "$f $s" >> "$WORK/in-head"
    [ "$c" != "$SCHEMA_MERGE_BASE" ] || echo "$f $s" >> "$WORK/in-base"
  done
  for r in head base; do
    [ -z "$hwhy" ] || break
    LC_ALL=C sort -u -o "$WORK/in-$r" "$WORK/in-$r"
    [ -z "$(cut -d ' ' -f 1 "$WORK/in-$r" | uniq -d)" ] || hwhy=duplicate_path
  done
  mkdir "$WORK/hs"
fi

# 2. The directory and provider pairs: every head provider token and every provider a
# head type is bound to. A provider with no head token is unconstrained. Focused mode
# resolves only the pairs its touched types need.
{ [ "$MODE" = focused ] || awk -F'|' '$1 == "head" { print $2, $3 }' "$WORK/ptok"; awk '{ print $1, $2 }' "$WORK/types"; } | sort -u > "$WORK/pairs"
# Providers ranked by their count of needed types, most first, then by name.
awk '{ print $2 }' "$WORK/pairs" | sort -u > "$WORK/provs"
awk 'FNR == NR { n[$2 " " $3 " " $4]++; next } { c = 0; for (k in n) if (index(k, $1 " ") == 1) c++; print c, $1 }' \
  "$WORK/types" "$WORK/provs" | sort -k1,1nr -k2,2 | awk '{ print $2 }' > "$WORK/order"

# 3. The versions: one registry list per provider, stable x.y.z only.
: > "$WORK/resolved"
: > "$WORK/pv"
np=0
while read -r -u 3 prov; do
  np=$((np + 1))
  ns="${prov%%/*}" name="${prov#*/}"
  cand="$WORK/cand-$ns-$name"
  if [ "$np" -gt "$MAX_PROVIDERS" ]; then
    vreason=overflow
  elif r="$(fetch "https://registry.terraform.io/v1/providers/$ns/$name/versions" "$WORK/dl/versions.json" "$CAP_VERSIONS" "$REGISTRY_HOSTS")"; then
    vreason=""
    if jq -r '.versions | if type == "array" then .[] | .version? | strings else error("shape") end' "$WORK/dl/versions.json" > "$WORK/vlist" 2> /dev/null; then
      grep -E "$ver_re" "$WORK/vlist" | awk -F. '{ printf "%.0f %s\n", $1 * 10000000000 + $2 * 100000 + $3, $0 }' | sort -n -u -k1,1 > "$cand"
      [ -s "$cand" ] || vreason=constraint_unsatisfiable
    else
      vreason=json_shape
    fi
  else
    [ "$r" = not_found ] && r=http_error
    vreason="$r"
  fi
  rm -f "$WORK/dl/versions.json"
  while read -r -u 4 dir p; do
    [ "$p" = "$prov" ] || continue
    u="$(awk -v d="$dir" '$1 == "head" && $2 == d && NF == 3 { print $3; exit }' "$WORK/unres")"
    if [ -n "$u" ]; then note "$u"; echo "$dir $prov unresolved $u" >> "$WORK/resolved"; continue; fi
    [ -z "$vreason" ] || { note "$vreason"; echo "$dir $prov unresolved $vreason" >> "$WORK/resolved"; continue; }
    hc="$(awk -F'|' -v d="$dir" -v p="$prov" '$1 == "head" && $2 == d && $3 == p && $4 != "" { printf "%s%s", s, $4; s = "," }' "$WORK/ptok")"
    bc="$(awk -F'|' -v d="$dir" -v p="$prov" '$1 == "base" && $2 == d && $3 == p && $4 != "" { printf "%s%s", s, $4; s = "," }' "$WORK/ptok")"
    if ! clauses "$hc" > "$WORK/hcl"; then note constraint_unparsable; echo "$dir $prov unresolved constraint_unparsable" >> "$WORK/resolved"; continue; fi
    satisfying "$WORK/hcl" "$cand" > "$WORK/sat"
    [ -s "$WORK/sat" ] || { note constraint_unsatisfiable; echo "$dir $prov unresolved constraint_unsatisfiable" >> "$WORK/resolved"; continue; }
    latest="$(tail -n 1 "$WORK/sat" | cut -d ' ' -f 2)" min=- floor=-
    has_lower "$WORK/hcl" && min="$(head -n 1 "$WORK/sat" | cut -d ' ' -f 2)"
    # The old floor, from the base: a base constraint that cannot be read or satisfied
    # is recorded as old_floor_unresolved, never dropped. The handoff's floor, hf, is the
    # base floor even when it equals the minimum: null with no base entry, no_lower_bound
    # with one that has no lower bound.
    freason=- hf=null
    if awk -v d="$dir" '$1 == "base" && $2 == d && NF == 3 { f = 1 } END { exit !f }' "$WORK/unres"; then
      freason=constraint_unparsable
    elif awk -F'|' -v d="$dir" -v p="$prov" '$1 == "base" && $2 == d && $3 == p { f = 1 } END { exit !f }' "$WORK/ptok"; then
      hf=no_lower_bound
      if ! clauses "$bc" > "$WORK/bcl"; then
        freason=constraint_unparsable
      elif has_lower "$WORK/bcl"; then
        f="$(satisfying "$WORK/bcl" "$cand" | head -n 1 | cut -d ' ' -f 2)"
        if [ -z "$f" ]; then freason=constraint_unsatisfiable; else hf="$f"; [ "$f" = "$min" ] || [ "$MODE" = focused ] || floor="$f"; fi
      fi
    fi
    [ "$freason" = - ] || note "$freason"
    echo "$dir $prov ok $latest $min $floor $freason $hf" >> "$WORK/resolved"
  done 4< "$WORK/pairs"
done 3< "$WORK/order"

# The provider versions to read, in provider order: latest, minimum, then old floor, and
# in focused mode the head lock files' versions of the provider last.
while read -r prov; do
  for col in 4 5 6; do
    awk -v p="$prov" -v c="$col" '$2 == p && $3 == "ok" && $c != "-" { print p, $c }' "$WORK/resolved"
  done
  awk -v p="$prov" '$1 == p { print p, $2 }' "$WORK/locks"
done < "$WORK/order" | awk '!seen[$0]++' > "$WORK/pv-all"
awk -v m="$MAX_PROVIDER_VERSIONS" 'NR <= m' "$WORK/pv-all" > "$WORK/pv"
[ "$(wc -l < "$WORK/pv-all")" -le "$MAX_PROVIDER_VERSIONS" ] || note overflow

# The needed types, in name order, capped; a type past the cap is overflow.
awk '{ print $2, $3, $4 }' "$WORK/types" | sort -u -k3,3 -k2,2 -k1,1 > "$WORK/tall"
awk -v m="$MAX_TYPES" 'NR <= m' "$WORK/tall" > "$WORK/tkeep"
[ "$(wc -l < "$WORK/tall")" -le "$MAX_TYPES" ] || note overflow

# A cache entry's manifest and schema copied into an empty directory, when both are regular
# files within their caps; status 1 otherwise. What is copied is checked there, never trusted.
cache_take() { # entry, directory, schema file name
  local f
  for f in manifest.json "$3"; do [ -f "$1/$f" ] && [ ! -L "$1/$f" ] || return 1; done
  if cp "$1/manifest.json" "$1/$3" "$2/" 2> /dev/null && [ "$(wc -c < "$2/manifest.json")" -le "$CAP_MANIFEST" ] &&
    [ "$(wc -c < "$2/$3")" -le "$CAP_GZ" ]; then return 0; fi
  # Both copies or neither: a copy cut part-way leaves nothing to stand in for a download.
  rm -f "$2/manifest.json" "$2/$3"
  return 1
}
# A checked manifest and schema stored as the entry, whole or not at all; a failure leaves the
# run as it is.
cache_put() { # entry, directory, schema file name
  local t
  t="$(mktemp -d "$CACHE/.put.XXXXXX" 2> /dev/null)" || return 0
  # One rename of the whole entry, only when none exists: an entry another run stored meanwhile is
  # kept, and a rename that landed inside it is removed.
  if cp "$2/manifest.json" "$2/$3" "$t/" 2> /dev/null && [ ! -e "$1" ] && mv "$t" "$1" 2> /dev/null; then
    [ ! -e "$1/${t##*/}" ] || rm -rf "$1/${t##*/}"
    cache_trim; return 0
  fi
  rm -rf "$t"
}
# At most MAX_CACHE_ENTRIES entries, the least recently used removed first (a read marks its
# entry used), and the temporary directory of a run killed part-way removed after an hour.
cache_trim() {
  find "$CACHE" -mindepth 1 -maxdepth 1 -type d -name '.put.*' -mmin +60 -exec rm -rf {} + 2> /dev/null
  find "$CACHE" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -name '*_*-v[0-9]*' -exec ls -1dt {} + 2> /dev/null |
    tail -n +$((MAX_CACHE_ENTRIES + 1)) | while IFS= read -r x; do rm -rf "$x"; done
}
# A cache directory: owned by the user and writable by neither group nor others, read as a
# positive answer, so a find that fails refuses it.
private_dir() { [ -d "$1" ] && [ -O "$1" ] && [ -n "$(find -H "$1" -maxdepth 0 ! -perm -0020 ! -perm -0002 2> /dev/null)" ]; }
# A path that is its own physical path: no symbolic link in any component, no . or .., no
# trailing or doubled slash.
physical() { [ "$(CDPATH= cd -P -- "$1" 2> /dev/null && pwd -P)" = "$1" ]; }

# One provider version's schema from the mirror into an empty directory: the three assets,
# the checksums, the manifest, the decompressed size and the JSON shape, as schema-pass.md
# gives them. Leaves the schema as schema.json; prints nothing when every check passed,
# else one reason code.
get_schema() { # provider, version, directory
  local prov="$1" ver="$2" d="$3" ns="${1%%/*}" name="${1#*/}" sf base a f cap r e=""
  sf="${ns}_${name}-${ver}.schema.json.gz"
  base="https://github.com/$MODULESTF_SCHEMA_MIRROR/releases/download/${ns}_${name}-v${ver}"
  [ -z "$CACHE" ] || e="$CACHE/${ns}_${name}-v${ver}"
  # A cache entry stands in for the manifest and the schema only: SHA256SUMS always comes from
  # the mirror, and the copies in the staging directory get every check a download gets.
  if [ -n "$e" ] && cache_take "$e" "$d" "$sf"; then
    if ! r="$(fetch "$base/SHA256SUMS" "$d/SHA256SUMS" "$CAP_SUMS" "$MIRROR_HOSTS")"; then
      [ "$r" != not_found ] || r=not_in_mirror
      echo "$r"; return
    fi
    r="$(check_schema "$prov" "$ver" "$d" "$sf")"
    if [ -z "$r" ]; then touch -c "$e" 2> /dev/null; return 0; fi
    rm -rf "$e"
    rm -f "$d/manifest.json" "$d/$sf" "$d/sums" "$d/schema.json"
  elif [ -n "$e" ]; then rm -rf "$e" # an entry not usable whole is dropped, so the download stores it again
  fi
  for a in "SHA256SUMS $CAP_SUMS" "manifest.json $CAP_MANIFEST" "$sf $CAP_GZ"; do
    f="${a% *}" cap="${a#* }"
    [ "$f" != SHA256SUMS ] || [ ! -f "$d/$f" ] || continue # read for a cache entry that failed
    if ! r="$(fetch "$base/$f" "$d/$f" "$cap" "$MIRROR_HOSTS")"; then
      case "$r" in not_found) r=not_in_mirror ;; cap_exceeded) [ "$f" = "$sf" ] && r=schema_too_large ;; esac
      echo "$r"; return
    fi
  done
  r="$(check_schema "$prov" "$ver" "$d" "$sf")"
  [ -z "$r" ] || { echo "$r"; return; }
  [ -z "$e" ] || cache_put "$e" "$d" "$sf"
}
# The checks of one provider version's downloaded assets in a directory, as schema-pass.md
# gives them; prints nothing when every check passed, else one reason code.
check_schema() { # provider, version, directory, schema file name
  local prov="$1" ver="$2" d="$3" sf="$4" f n l
  # The exact lines for the schema and the manifest, each once, checked by sha256sum.
  : > "$d/sums"
  for f in "$sf" manifest.json; do
    n="$(awk -v a="$f" '{ x = $0; sub(/^[^ ]* [ *]?/, "", x); if (x == a) c++ } END { print c + 0 }' "$d/SHA256SUMS")"
    l="$(grep -xE "[0-9a-f]{64}  $(printf '%s' "$f" | sed 's/[.]/\\./g')" "$d/SHA256SUMS")"
    [ "$n" = 1 ] && [ "$(printf '%s\n' "$l" | grep -c .)" = 1 ] && printf '%s\n' "$l" >> "$d/sums" || { echo checksum; return; }
  done
  (cd "$d" && sha256 --strict -c sums > /dev/null 2>&1) || { echo checksum; return; }
  jq -e --arg p "$prov" --arg v "$ver" --arg f "$sf" 'type == "object" and .provider == $p and .version == $v and .file == $f
    and (.format_version | type == "string" and test("^([0-9]+)\\.[0-9]+$") and (split(".")[0] == "1"))' \
    "$d/manifest.json" > /dev/null 2>&1 || { echo manifest; return; }
  gzip -dc -- "$d/$sf" 2> /dev/null | head -c $((CAP_SCHEMA + 1)) > "$d/schema.json"
  local st=("${PIPESTATUS[@]}")
  [ "${st[1]}" = 0 ] || { echo json_shape; return; } # a write head could not do: the file is not the schema
  [ "${st[0]}" = 0 ] && [ "$(wc -c < "$d/schema.json")" -le "$CAP_SCHEMA" ] || { echo schema_too_large; return; }
  jq -e --arg k "registry.terraform.io/$prov" '(.format_version | type == "string" and test("^([0-9]+)\\.[0-9]+$") and (split(".")[0] == "1"))
    and (.provider_schemas | type == "object" and keys == [$k])' "$d/schema.json" > /dev/null 2>&1 || echo json_shape
}

# 4. Each provider version: download, check, render, all in its own staging directory.
: > "$WORK/pvok"
: > "$WORK/status"
: > "$WORK/nim"
if [[ -n "$MODULESTF_SCHEMA_MIRROR" && ! "$MODULESTF_SCHEMA_MIRROR" =~ $mirror_re ]]; then
  echo "schema pass: MODULESTF_SCHEMA_MIRROR is not owner/name; no mirror"
  MODULESTF_SCHEMA_MIRROR=""
fi
# The mirror cache across runs (schema-pass.md, Mirror Cache): an absolute physical path, and it
# and its <owner>/<name> directories each private_dir, else not used and one line says so. The
# directories under the root are made only once the root passed.
CACHE=""
if [ -n "$MODULESTF_SCHEMA_MIRROR" ] && [ -n "${SCHEMA_CACHE:-}" ]; then
  if [[ "$SCHEMA_CACHE" == /?* ]]; then
    (umask 077 && mkdir -p "$SCHEMA_CACHE") 2> /dev/null
    if physical "$SCHEMA_CACHE" && private_dir "$SCHEMA_CACHE"; then
      (umask 077 && mkdir -p "$SCHEMA_CACHE/${MODULESTF_SCHEMA_MIRROR%/*}") 2> /dev/null
      private_dir "$SCHEMA_CACHE/${MODULESTF_SCHEMA_MIRROR%/*}" && (umask 077 && mkdir -p "$SCHEMA_CACHE/$MODULESTF_SCHEMA_MIRROR") 2> /dev/null &&
        private_dir "$SCHEMA_CACHE/$MODULESTF_SCHEMA_MIRROR" && physical "$SCHEMA_CACHE/$MODULESTF_SCHEMA_MIRROR" &&
        CACHE="$SCHEMA_CACHE/$MODULESTF_SCHEMA_MIRROR"
    fi
  fi
  [ -n "$CACHE" ] || echo "schema pass: mirror cache not used"
fi
while read -r -u 3 prov ver; do
  [ -n "$MODULESTF_SCHEMA_MIRROR" ] || break
  ns="${prov%%/*}" name="${prov#*/}"
  [[ "$ver" =~ $ver_re ]] || continue
  d="$WORK/dl" st="$WORK/stage/$ns/$name/$ver"
  rm -rf "$d" && mkdir -p "$d" "$st" || exit 1
  sf="${ns}_${name}-${ver}.schema.json.gz"
  bad="$(get_schema "$prov" "$ver" "$d")"
  # The handoff's block schemas for this version, every type; a malformed part leaves the
  # version out of the handoff, and the fact sheets go on.
  if [ -z "$bad" ] && [ -n "$HANDOFF" ] && [ -z "$hwhy" ]; then
    jq -c --arg key "registry.terraform.io/$prov" --arg ver "$ver" -f "$HANDOFF_JQ" "$d/schema.json" > "$WORK/hs/${ns}_${name}_$ver.json" 2> /dev/null ||
      { rm -f "$WORK/hs/${ns}_${name}_$ver.json"; echo "schema pass: no handoff schema for one provider version, json_shape"; }
  fi
  if [ -z "$bad" ]; then
    # The types this provider version is needed for, as JSON arguments; never program text.
    want="$(awk -v p="$prov" '$1 == p { print $2, $3 }' "$WORK/tkeep" | jq -R -c -s 'split("\n") | map(select(. != "") | split(" "))')"
    sha="$(sha256 "$d/$sf" | cut -d ' ' -f 1)"
    head="$(jq -n -c --arg p "$prov" --arg v "$ver" --arg s "$sha" '{provider: $p, version: $v, schema_sha256: $s}')"
    if jq -r --arg key "registry.terraform.io/$prov" --argjson want "$want" --argjson head "$head" -f "$FACTS_JQ" \
      "$d/schema.json" > "$d/rendered" 2> /dev/null; then
      mkdir -p "$st/resources" "$st/data-sources"
      : > "$d/index"
      while read -r kind type status b64; do
        [[ "$kind" =~ ^(resource|data)$ && "$type" =~ $type_re && "$status" =~ ^(sheet|absent|miss)$ ]] || { bad=json_shape; break; }
        cat=resources; [ "$kind" = data ] && cat=data-sources
        if [ "$status" = sheet ]; then
          printf '%s' "$b64" | base64 -d > "$st/$cat/$type.facts" 2> /dev/null || { bad=json_shape; break; }
        fi
        [ "$status" = miss ] && status=page
        echo "$kind:$type $status" >> "$d/index"
      done < "$d/rendered"
      [ -n "$bad" ] || jq -R -s -c --arg p "$prov" --arg v "$ver" --arg s "$sha" \
        '{provider: $p, version: $v, schema_sha256: $s, types: (split("\n") | map(select(. != "") | split(" ") | {(.[0]): .[1]}) | add // {})}' \
        "$d/index" > "$st/index.json" || bad=json_shape
    else
      bad=json_shape
    fi
  fi
  if [ -n "$bad" ]; then
    note "$bad"
    [ "$bad" != not_in_mirror ] || echo "$prov $ver" >> "$WORK/nim"
    rm -rf "$st"
  else
    echo "$prov $ver" >> "$WORK/pvok"
    jq -r --arg p "$prov" --arg v "$ver" '.types | to_entries[] | "\($p) \($v) \(.key | sub(":"; " ")) \(.value)"' "$st/index.json" >> "$WORK/status"
  fi
done 3< "$WORK/pv"
rm -rf "$WORK/dl"

# The mirror publishes once a day, so the registry's newest release can be missing from it for
# hours. At deep, a directory whose latest version is the one the mirror lacks, and that is
# not its declared minimum, its old floor or a head lock version, is recorded as latest_not_mirrored: "dir provider version". The latest
# stays not_in_mirror, noted as any other; only the versions the pass can read are decoupled
# from it, as step 5 and missing.json say. Any other missing version stays whole.
: > "$WORK/lnm"
if [ "$MODE" = deep ]; then
  while read -r dir prov st latest min floor _; do
    [ "$st" = ok ] && grep -qxF "$prov $latest" "$WORK/nim" || continue
    [ "$latest" != "$min" ] && [ "$latest" != "$floor" ] || continue
    ! awk -v p="$prov" -v v="$latest" '$1 == p && $2 == v { f = 1 } END { exit !f }' "$WORK/locks" || continue
    echo "$dir $prov $latest" >> "$WORK/lnm"
  done < "$WORK/resolved"
fi

# 5. Same source per type: a type is read from sheets only when every version it is
# needed at is a sheet or absent, the lock versions included; otherwise it is page at
# every version. The latest of a latest_not_mirrored directory is left out of that rule: its
# types are page at that version alone, and the versions that were read keep their sheets.
awk 'FILENAME == ARGV[1] { st[$1 " " $2 " " $3 " " $4] = $5; next }
  FILENAME == ARGV[2] { res[$1 " " $2] = $3 " " $4 " " $5 " " $6; next }
  FILENAME == ARGV[3] { keep[$0] = 1; next }
  FILENAME == ARGV[4] { use[$2 " " $3 " " $4] = use[$2 " " $3 " " $4] " " $1; next }
  FILENAME == ARGV[5] { lk[$1] = lk[$1] " " $2; next }
  FILENAME == ARGV[6] { ln[$1 " " $2] = 1; next }
  { k = $1 " " $2 " " $3; page = !(k in keep)
    m = split(lk[$1], lv, " ")
    for (i = 1; i <= m && !page; i++) {
      s = st[$1 " " lv[i] " " $2 " " $3]
      if (s != "sheet" && s != "absent") page = 1
    }
    n = split(use[k], ds, " ")
    for (i = 1; i <= n && !page; i++) {
      split(res[ds[i] " " $1], r, " ")
      if (r[1] != "ok") { page = 1; break }
      for (j = 2; j <= 4; j++) {
        if (r[j] == "-" || (j == 2 && (ds[i] " " $1) in ln)) continue
        s = st[$1 " " r[j] " " $2 " " $3]
        if (s != "sheet" && s != "absent") { page = 1; break }
      }
    }
    if (page) print k }' "$WORK/status" "$WORK/resolved" "$WORK/tkeep" "$WORK/types" "$WORK/locks" "$WORK/lnm" "$WORK/tall" > "$WORK/pagetypes"
while read -r -u 3 prov ver; do
  ns="${prov%%/*}" name="${prov#*/}" st="$WORK/stage/$ns/$name/$ver"
  keys="$(awk -v p="$prov" '$1 == p { print $2 ":" $3 }' "$WORK/pagetypes" | jq -R -s -c 'split("\n") | map(select(. != ""))')"
  jq -c --argjson ks "$keys" '.types |= with_entries(if (.key | IN($ks[])) then .value = "page" else . end)' "$st/index.json" > "$st/index.n" &&
    mv "$st/index.n" "$st/index.json" || exit 1
  awk -v p="$prov" '$1 == p { print ($2 == "data" ? "data-sources" : "resources") "/" $3 ".facts" }' "$WORK/pagetypes" |
    while IFS= read -r f; do rm -f "$st/$f"; done
  rmdir "$st/resources" "$st/data-sources" 2> /dev/null
done 3< "$WORK/pvok"

# The pages the host prefetches into the page cache: every needed version of a page type,
# and the latest version of every other type, for the rules that need page facts.
: > "$WORK/wanted-pages"
while read -r dir prov st latest min floor _; do
  [ "$st" = ok ] || continue
  ns="${prov%%/*}" name="${prov#*/}"
  awk -v d="$dir" -v p="$prov" '$1 == d && $2 == p { print $3, $4 }' "$WORK/types" | while read -r kind type; do
    [[ "$type" == "${name}_"* ]] || continue
    cat=resources; [ "$kind" = data ] && cat=data-sources
    vs="$latest"
    grep -qxF "$prov $kind $type" "$WORK/pagetypes" && vs="$latest $min $floor"
    for v in $vs; do
      [ "$v" = - ] || echo "$ns/$name/$v/$cat/${type#"${name}_"}.md"
    done
  done
done < "$WORK/resolved" >> "$WORK/wanted-pages"
sort -u -o "$WORK/wanted-pages" "$WORK/wanted-pages"

# The depth modes. Focused publishes only a whole answer: no reason of any kind, every
# provider version read, every needed type a sheet or absent at every version, and the
# sheets within both caps; else it escalates. Deep publishes what it completed, within its
# caps, and lists in missing.json every type that has no sheet.
if [ -n "$MODE" ]; then
  if [ "$MODE" = focused ]; then
    [ ! -s "$WORK/reasons" ] || escalate "$(head -n 1 "$WORK/reasons")"
    [ "$(wc -l < "$WORK/pvok")" -eq "$(wc -l < "$WORK/pv")" ] || escalate not_in_mirror
    [ ! -s "$WORK/pagetypes" ] && ! awk '$5 != "sheet" && $5 != "absent" { f = 1 } END { exit !f }' "$WORK/status" || escalate page
  fi
  # One sheet per type for the versions whose sheets are the same below the header (the
  # six lines up to schema_sha256): kept at the highest of them with a versions line, its
  # file removed at the others, whose index.json names it in same_as.
  files_under "$WORK/stage" -name '*.facts' | while IFS= read -r p; do
    IFS=/ read -r ns name ver cat file <<< "$p"
    echo "$ns/$name/$cat/$file $(tail -n +7 "$WORK/stage/$p" | sha256 | cut -d ' ' -f 1) $(vnum ${ver//./ }) $ver"
  done | sort -k1,1 -k2,2 -k3,3n | awk '{ g = $1 " " $2; if (g != last) { if (n > 1) print out; out = $1; n = 0; last = g }
    out = out " " $4; n++ } END { if (n > 1) print out }' > "$WORK/same"
  while read -r k vs; do
    IFS=/ read -r ns name cat file <<< "$k"
    keep="${vs##* }" kind=resource
    [ "$cat" = resources ] || kind=data
    kf="$WORK/stage/$ns/$name/$keep/$cat/$file"
    awk -v v="$vs" '{ print } /^version: / && !d { print "versions: " v; d = 1 }' "$kf" > "$kf.n" && mv "$kf.n" "$kf" || exit 1
    for v in $vs; do
      [ "$v" != "$keep" ] || continue
      ix="$WORK/stage/$ns/$name/$v/index.json"
      rm -f "$WORK/stage/$ns/$name/$v/$cat/$file" && rmdir "$WORK/stage/$ns/$name/$v/$cat" 2> /dev/null
      jq -c --arg k "$kind:${file%.facts}" --arg v "$keep" '.same_as[$k] = $v' "$ix" > "$ix.n" && mv "$ix.n" "$ix" || exit 1
    done
  done < "$WORK/same"
fi

# 5b. The introduced versions. For each type with a sheet at both the latest version and
# the declared minimum of a directory, every attribute or block path at the latest and not
# at the minimum gets the lowest stable version that has it: a bisection over the
# candidates between the two, presence assumed monotone. Every version already staged is an
# observation; a bisect download is read as in step 4 and never published. A path ends with
# the lowest version that has it next to a version that does not, or unresolved with a
# reason. The result is the sorted introduced section of the latest version's sheet.
sheet_paths() { # sheet file -> the dotted paths of its attributes and blocks, sorted
  awk 'h < 1 { if ($0 == "") h = 1; next } $0 == "" { exit }
    { match($0, /^ */); d = RLENGTH / 2; s = substr($0, RLENGTH + 1)
      if (s ~ /^(attr|block) /) { split(s, w, " "); n = w[2] } else { n = s; sub(/:.*/, "", n) }
      p[d] = n; q = p[0]; for (i = 1; i <= d; i++) q = q "." p[i]; print q }' "$1" | LC_ALL=C sort -u
}
sheet_file() { # provider, version, kind, type -> the staged file holding that sheet, or nothing
  local st="$WORK/stage/$1/$2" cat=resources h
  [ "$3" = resource ] || cat=data-sources
  if [ -f "$st/$cat/$4.facts" ]; then echo "$st/$cat/$4.facts"; return; fi
  h="$(jq -r --arg k "$3:$4" '.same_as[$k] // empty' "$st/index.json" 2> /dev/null)"
  [[ "$h" =~ $ver_re ]] && [ -f "$WORK/stage/$1/$h/$cat/$4.facts" ] && echo "$WORK/stage/$1/$h/$cat/$4.facts"
}
observe() { # kind:type, version, file of the paths it has -> one observation per target of the type
  awk -v t="$1" -v v="$2" -v n="$(vnum ${2//./ })" 'FILENAME == ARGV[1] { h[$0] = 1; next }
    index($0, t ":") == 1 { print $0, n, v, ((substr($0, length(t) + 2) in h) ? 1 : 0) }' "$3" "$WORK/s-tgt" >> "$WORK/s-obs"
}
# Per target: the lowest version observed with the path (P) and the highest below it
# without (A). An observation without it above P is non_monotone. Adjacent candidates end
# the search; else the next probe is the candidate halfway between.
since_state() { # candidates file -> "<key> done <x.y.z>", "<key> fail <reason>" or "<key> probe <x.y.z>"
  awk 'FILENAME == ARGV[1] { n++; cv[n] = $2; ix[$1] = n; next }
    FILENAME == ARGV[2] { fr[$1] = $2; next }
    FILENAME == ARGV[3] { if (!($2 in ix)) next; k = $1; m[k]++; ov[k, m[k]] = $2; op[k, m[k]] = $4
      if ($4 == 1 && (!(k in P) || $2 + 0 < P[k] + 0)) P[k] = $2; next }
    { k = $1
      if (k in fr) { print k, "fail", fr[k]; next }
      if (!(k in P)) { print k, "fail", "non_monotone"; next }
      A = ""; bad = 0
      for (i = 1; i <= m[k]; i++) if (op[k, i] == 0) {
        if (ov[k, i] + 0 > P[k] + 0) bad = 1
        else if (A == "" || ov[k, i] + 0 > A + 0) A = ov[k, i]
      }
      if (bad || A == "") print k, "fail", "non_monotone"
      else if (ix[P[k]] - ix[A] == 1) print k, "done", cv[ix[P[k]]]
      else print k, "probe", cv[int((ix[A] + ix[P[k]]) / 2)] }' "$1" "$WORK/s-fail" "$WORK/s-obs" "$WORK/s-tgt"
}
probe() { # provider, version -> observations of every target type at it; prints a reason on failure
  local prov="$1" v="$2" d="$WORK/dl" r want hd kind type status b64
  rm -rf "$d" && mkdir -p "$d" || exit 1
  r="$(get_schema "$prov" "$v" "$d")"
  [ -z "$r" ] || { rm -rf "$d"; echo "$r"; return 1; }
  hd="$(sha256 "$d/${prov%%/*}_${prov#*/}-$v.schema.json.gz" | cut -d ' ' -f 1)"
  echo "$prov $v $hd" >> "$WORK/probed"
  want="$(tr ':' ' ' < "$WORK/s-types" | jq -R -c -s 'split("\n") | map(select(. != "") | split(" "))')"
  hd="$(jq -n -c --arg p "$prov" --arg v "$v" --arg s "$hd" '{provider: $p, version: $v, schema_sha256: $s}')"
  jq -r --arg key "registry.terraform.io/$prov" --argjson want "$want" --argjson head "$hd" -f "$FACTS_JQ" \
    "$d/schema.json" > "$d/rendered" 2> /dev/null || { rm -rf "$d"; echo json_shape; return 1; }
  while read -r kind type status b64; do
    case "$status" in
      sheet) printf '%s' "$b64" | base64 -d > "$d/sheet" 2> /dev/null && sheet_paths "$d/sheet" > "$d/have" || status=miss ;;
      absent) : > "$d/have" ;;
    esac
    # A type this version cannot be read for observes nothing: its targets that need it fail.
    if [ "$status" = sheet ] || [ "$status" = absent ]; then observe "$kind:$type" "$v" "$d/have"; else echo "$v $kind:$type json_shape" >> "$WORK/s-vfail"; fi
  done < "$d/rendered"
  rm -rf "$d"
}
if [ -n "$MODE" ]; then
  if [ "$MODE" = deep ]; then
    # Deep's caps bound the disk: types in name order, each with all its sheets or none;
    # a type that does not fit is page at every version, the next one may still fit.
    files_under "$WORK/stage" -name '*.facts' | while IFS= read -r p; do
      IFS=/ read -r ns name ver cat file <<< "$p"
      kind=resource; [ "$cat" = resources ] || kind=data
      echo "$ns/$name $kind ${file%.facts} $(wc -c < "$WORK/stage/$p" | tr -d ' ')"
    done | awk '{ k = $1 " " $2 " " $3; n[k]++; b[k] += $4 } END { for (k in n) print k, n[k], b[k] }' |
      sort -k1,1 -k3,3 -k2,2 | awk -v ms="$MAX_DEEP_SHEETS" -v mb="$MAX_DEEP_BYTES" \
      '{ if (s + $4 <= ms && t + $5 <= mb) { s += $4; t += $5 } else print $1, $2, $3 }' > "$WORK/over"
    [ ! -s "$WORK/over" ] || note overflow
    while read -r prov kind type; do
      ns="${prov%%/*}" name="${prov#*/}" cat=resources
      [ "$kind" = resource ] || cat=data-sources
      while read -r p v; do
        [ "$p" = "$prov" ] || continue
        st="$WORK/stage/$ns/$name/$v"
        rm -f "$st/$cat/$type.facts" && rmdir "$st/$cat" 2> /dev/null
        jq -c --arg k "$kind:$type" '.types[$k] = "page" | if .same_as then del(.same_as[$k]) | if .same_as == {} then del(.same_as) else . end else . end' \
          "$st/index.json" > "$st/index.n" && mv "$st/index.n" "$st/index.json" || exit 1
      done < "$WORK/pvok"
      echo "$prov $kind $type" >> "$WORK/pagetypes"
    done < "$WORK/over"
    [ -s "$WORK/reasons" ] || [ ! -s "$WORK/pagetypes" ] || note page
    # Every type with no sheet, with the versions it was needed at: the reviewer fetches
    # these and only these through its fetch helper. A type of a latest_not_mirrored
    # directory lists that latest alone, unless another rule made it page.
    awk 'FILENAME == ARGV[1] { if ($3 == "ok") res[$1 " " $2] = $4 " " $5 " " $6; next }
      FILENAME == ARGV[2] { lk[$1] = lk[$1] " " $2; next }
      FILENAME == ARGV[3] { pg[$1 " " $2 " " $3] = 1; next }
      FILENAME == ARGV[4] { ln[$1 " " $2] = $3; next }
      { k = $2 " " $3 " " $4 }
      ($1 " " $2) in ln { print k, ln[$1 " " $2] }
      k in pg { print k, "-"
        n = split(res[$1 " " $2] " " lk[$2], a, " "); for (i = 1; i <= n; i++) if (a[i] != "-") print k, a[i] }' \
      "$WORK/resolved" "$WORK/locks" "$WORK/pagetypes" "$WORK/lnm" "$WORK/types" | sort -u |
      jq -R -s -c --arg r "$(awk '!s[$0]++' "$WORK/reasons" | tr '_' '-' | tr '\n' ' ')" '
        split("\n") | map(select(. != "") | split(" ")) | group_by(.[0:3])
        | map({provider: .[0][0], type: (.[0][1] + ":" + .[0][2]), versions: (map(.[3] | select(. != "-")) | unique)})
        | {format: 1, reasons: ($r | split(" ") | map(select(. != ""))), missing: .}' > "$WORK/missing.json" || exit 1
  fi
  sheets="$(files_under "$WORK/stage" -name '*.facts' | wc -l | tr -d ' ')"
  bytes="$(find "$WORK/stage" -type f -name '*.facts' -exec cat -- {} + | wc -c | tr -d ' ')"
  if [ "$MODE" = focused ]; then
    [ "$sheets" -le "$MAX_SHEETS" ] && [ "$bytes" -le "$MAX_SHEET_BYTES" ] || escalate overflow
  fi
fi

# Here, after every sheet cap: the sections are outside them, so no line escalates a focused
# run or makes a deep run partial.
: > "$WORK/since-want"
: > "$WORK/since"
: > "$WORK/probed"
tried=0 late=""
[[ "${SCHEMA_SINCE_SECONDS:-}" =~ ^[0-9]{1,5}$ ]] && MAX_SINCE_SECONDS="$SCHEMA_SINCE_SECONDS"
since_start="$(date +%s)"
if [ -n "$MODULESTF_SCHEMA_MIRROR" ]; then
  # "<provider> <latest> <kind> <type> <path>": the paths new at a directory's latest.
  while read -r dir prov st latest min _; do
    [ "$st" = ok ] && [ "$min" != - ] && [ "$min" != "$latest" ] || continue
    awk -v d="$dir" -v p="$prov" '$1 == d && $2 == p { print $3, $4 }' "$WORK/types" | while read -r kind type; do
      l="$(sheet_file "$prov" "$latest" "$kind" "$type")" m="$(sheet_file "$prov" "$min" "$kind" "$type")"
      [ -n "$l" ] && [ -n "$m" ] || continue
      sheet_paths "$m" > "$WORK/p-min"
      sheet_paths "$l" | LC_ALL=C comm -23 - "$WORK/p-min" | sed "s|^|$prov $latest $kind $type |"
    done
  done < "$WORK/resolved" | LC_ALL=C sort -u > "$WORK/since-want"
  left=$((MAX_PROVIDER_VERSIONS - $(wc -l < "$WORK/pv")))
  while read -r -u 3 prov; do
    awk -v p="$prov" '$1 == p { print $3 ":" $4 ":" $5 }' "$WORK/since-want" | LC_ALL=C sort -u > "$WORK/s-all"
    [ -s "$WORK/s-all" ] || continue
    : > "$WORK/s-tgt"; : > "$WORK/s-obs"; : > "$WORK/s-fail"; : > "$WORK/s-vfail"
    # The first MAX_SINCE_PATHS paths of each type, by name, are bisected; the rest are only
    # counted in the section's summary line ("more").
    awk -F: -v m="$MAX_SINCE_PATHS" -v t="$WORK/s-tgt" '++n[$1 ":" $2] <= m { print > t; next } { print $0, "more" }' "$WORK/s-all" >> "$WORK/s-fail"
    cut -d: -f1,2 "$WORK/s-all" | LC_ALL=C sort -u > "$WORK/s-types"
    # The versions already read: a sheet gives its paths, absent gives none, page nothing.
    while read -r p v; do
      [ "$p" = "$prov" ] || continue
      while IFS=: read -r kind type; do
        f="$(sheet_file "$prov" "$v" "$kind" "$type")"
        if [ -n "$f" ]; then
          sheet_paths "$f" > "$WORK/s-have"
        elif [ "$(jq -r --arg k "$kind:$type" '.types[$k] // ""' "$WORK/stage/$prov/$v/index.json" 2> /dev/null)" = absent ]; then
          : > "$WORK/s-have"
        else
          continue
        fi
        observe "$kind:$type" "$v" "$WORK/s-have"
      done < "$WORK/s-types"
    done < "$WORK/pvok"
    cand="$WORK/cand-${prov%%/*}-${prov#*/}"
    used=0
    while :; do
      since_state "$cand" > "$WORK/s-state"
      nx="$(awk '$2 == "probe" { print $1, $3; exit }' "$WORK/s-state")"
      [ -n "$nx" ] || break
      k="${nx% *}" v="${nx#* }"
      r="$(awk -v v="$v" -v t="${k%:*}" '$1 == v && ($2 == "*" || $2 == t) { print $3; exit }' "$WORK/s-vfail")"
      if [ -n "$r" ]; then echo "$k $r" >> "$WORK/s-fail"; continue; fi
      [ $(($(date +%s) - since_start)) -lt "$MAX_SINCE_SECONDS" ] || late=1
      if [ -n "$late" ] || [ "$used" -ge "$MAX_SINCE_DOWNLOADS" ] || [ "$left" -le 0 ]; then
        awk '$2 == "probe" { print $1, "overflow" }' "$WORK/s-state" >> "$WORK/s-fail"
        continue
      fi
      used=$((used + 1)) left=$((left - 1)) tried=$((tried + 1))
      r="$(probe "$prov" "$v")" || echo "$v * ${r:-json_shape}" >> "$WORK/s-vfail"
    done
    awk -v p="$prov" '$2 == "done" { print p, $1, $3; next } { print p, $1, "unresolved", $3 }' "$WORK/s-state" >> "$WORK/since"
    awk -v p="$prov" 'FILENAME == ARGV[1] { k[$1] = 1; next } !($1 in k) { print p, $1, "unresolved", $2 }' "$WORK/s-tgt" "$WORK/s-fail" >> "$WORK/since"
  done 3< "$WORK/order"
  # The introduced section, appended to the sheet that holds each latest version's sheet.
  awk 'FILENAME == ARGV[1] { k = $1 " " $2; $1 = ""; $2 = ""; sub(/^  /, ""); r[k] = $0; next }
    { print $1, $2, $3, $4, $5, r[$1 " " $3 ":" $4 ":" $5] }' "$WORK/since" "$WORK/since-want" | while read -r prov latest kind type path res; do
    f="$(sheet_file "$prov" "$latest" "$kind" "$type")"
    [ -n "$f" ] && [ -n "$res" ] && echo "${f#"$WORK/stage/"} since: $path $res"
  done | LC_ALL=C sort -u |
    # The byte bound, in sheet and path order: one line per path while the since lines so
    # far, itself included, total at most MAX_SINCE_BYTES. The first line that does not fit
    # stops the lines of every later path; those, and the paths past MAX_SINCE_PATHS, are
    # counted in one fixed line per sheet, last in its section.
    awk -v m="$MAX_SINCE_BYTES" -v cf="$WORK/since-count" '
      !($1 in seen) { seen[$1] = 1; ord[++nf] = $1 }
      { n++; l = $0; sub(/^[^ ]* /, "", l)
        if ($NF == "more" || shut || t + length(l) + 1 > m) { if ($NF != "more") shut = 1; c[$1]++; u++; next }
        if ($4 == "unresolved") u++
        t += length(l) + 1; out[$1] = out[$1] $0 "\n" }
      END { for (i = 1; i <= nf; i++) { f = ord[i]; printf "%s", out[f]; if (c[f]) print f, "since:", c[f], "more paths unresolved overflow" }
        print n + 0, u + 0 > cf }' > "$WORK/since-lines"
  cut -d ' ' -f 1 "$WORK/since-lines" | uniq | while IFS= read -r f; do
    { echo; echo "introduced:"; awk -v f="$f" '$1 == f { $1 = ""; sub(/^ /, ""); print }' "$WORK/since-lines"; } >> "$WORK/stage/$f" || exit 1
  done || exit 1
  read -r n u < "$WORK/since-count" || n=0 u=0
  [ "$n" = 0 ] || echo "schema pass: introduced $n paths, $u unresolved, $tried bisect downloads"
  [ -z "$late" ] || echo "schema pass: introduced deadline of $MAX_SINCE_SECONDS s passed, open paths unresolved overflow"
fi

if [ -n "$MODE" ]; then
  if [ "$MODE" = focused ]; then
    echo "schema pass: focused, mirror $TRUSTED_MIRROR, $sheets sheets, $bytes bytes"
  elif [ -s "$WORK/reasons" ]; then
    echo "schema pass: deep partial $(head -n 1 "$WORK/reasons" | tr '_' '-'), $sheets sheets, $bytes bytes, $(jq '.missing | length' "$WORK/missing.json") types without a sheet"
  else
    echo "schema pass: deep, mirror $TRUSTED_MIRROR, $sheets sheets, $bytes bytes"
  fi
  # The run record's provenance: per provider version, the release tag and the SHA-256 of
  # the schema file it was read from, checked against that release's SHA256SUMS above.
  while read -r prov ver; do
    ns="${prov%%/*}" name="${prov#*/}"
    echo "schema pass: source $TRUSTED_MIRROR ${ns}_${name}-v$ver $(jq -r .schema_sha256 "$WORK/stage/$ns/$name/$ver/index.json")"
  done < "$WORK/pvok"
  # A bisect download is a version read too, unless step 4 already read it.
  awk 'FILENAME == ARGV[1] { s[$1 " " $2] = 1; next } !(($1 " " $2) in s) && !d[$1 " " $2]++' "$WORK/pvok" "$WORK/probed" |
    while read -r prov ver sha; do
      echo "schema pass: source $TRUSTED_MIRROR ${prov%%/*}_${prov#*/}-v$ver $sha"
    done
fi

# 6. Publish: each staged provider version moves whole; then versions.json; then the
# checksums, last.
while read -r prov ver; do
  ns="${prov%%/*}" name="${prov#*/}"
  mkdir -p "$OUT/$ns/$name" && mv "$WORK/stage/$ns/$name/$ver" "$OUT/$ns/$name/$ver" || exit 1
done < "$WORK/pvok"
{
  awk '{ print $1, $2, $3, $4, $5, $6, ($7 == "" ? "-" : $7), ($8 == "" ? "-" : $8) }' "$WORK/resolved"
  awk '$1 == "head" && NF == 4 { print $2, $3, "unresolved", $4 }' "$WORK/unres"
} | jq -R -s -c --arg mode "$MODE" '
  split("\n") | map(select(. != "") | split(" "))
  | reduce .[] as $r ({};
      .[$r[0]][$r[1]] = (if $r[2] == "ok"
        then {latest: $r[3]} + (if $r[4] != "-" then {minimum: $r[4]} else {} end) + (if $r[5] != "-" then {old_floor: $r[5]} else {} end)
          + (if $r[6] != "-" then {old_floor_unresolved: $r[6]} else {} end)
          # A minimum the base did not bound, by no entry or no lower bound, is recorded where an
          # old floor would be, so the floors writer never mistakes it for a floor that did not move.
          + (if $mode == "deep" and $r[4] != "-" and $r[5] == "-" and $r[6] == "-" and ($r[7] | IN("null", "no_lower_bound"))
             then {old_floor_none: (if $r[7] == "null" then "no_entry" else "no_lower_bound" end)} else {} end)
        else {unresolved: $r[3]} end))
  | {format: 1, directories: .}' > "$OUT/versions.json" || exit 1
# A latest the mirror lacks, with the versions that were read still published.
if [ -s "$WORK/lnm" ]; then
  jq -c --rawfile f "$WORK/lnm" 'reduce ($f | split("\n")[] | select(. != "") | split(" ")) as $r (.; .directories[$r[0]][$r[1]].latest_not_mirrored = $r[2])' \
    "$OUT/versions.json" > "$WORK/versions.n" && mv "$WORK/versions.n" "$OUT/versions.json" || exit 1
fi
[ "$MODE" != deep ] || cp "$WORK/missing.json" "$OUT/missing.json" || exit 1
(cd "$OUT" && files_under . ! -path ./files.sha256 | while IFS= read -r f; do sha256 "$f"; done) > "$WORK/files.sha256" &&
  mv "$WORK/files.sha256" "$OUT/files.sha256" || exit 1

# 7. The schema handoff, as schema-pass.md gives it: per directory and local name the
# versions or a reason, per provider version its block schemas, the commits and the .tf
# inputs. Written under both caps, then moved into place whole; otherwise nothing.
tree() { # "<path> <sha256>" lines sorted by path bytes -> {tree_hash, files}
  jq -R -s -c --arg h "$(awk '{ print $2 "  " $1 }' "$1" | sha256 | cut -d ' ' -f 1)" \
    '{tree_hash: $h, files: (split("\n") | map(select(. != "") | split(" ") | {path: .[0], sha256: .[1]}))}' "$1"
}
if [ -n "$HANDOFF" ] && [ -z "$hwhy" ]; then
  # One line per directory and local name: a reason, or - and the three versions. With
  # SCHEMA_ROOT, a directory relative to it, as the facts engine names its areas; one
  # outside it is left out.
  while read -r dir prov st a b _ e hf; do
    hd="$dir"
    if [ -n "$SCHEMA_ROOT" ]; then
      case "$dir" in
        "$SCHEMA_ROOT") hd=. ;;
        "$SCHEMA_ROOT"/*) hd="${dir#"$SCHEMA_ROOT"/}" ;;
        *) continue ;;
      esac
    fi
    if [ "$st" != ok ]; then why="$a"
    elif [ "$b" = - ]; then why=no_lower_bound
    elif [ "$e" != - ]; then why="old_floor_$e"
    elif [ "$hf" = no_lower_bound ]; then why=old_floor_no_lower_bound
    else why=-; fi
    locs="$(awk -F'|' -v d="$dir" -v p="$prov" '$1 == "head" && $2 == d && $3 == p { print $5 }' "$WORK/ptok" | sort -u)"
    for l in ${locs:-${prov#*/}}; do
      [[ "$l" =~ ^[a-z][a-z0-9_-]{0,63}$ ]] && echo "$hd $l $prov $why ${a:--} ${b:--} ${hf:-null}"
    done
  done < "$WORK/resolved" | LC_ALL=C sort -u > "$WORK/hdirs"
  jq -R -s -c 'split("\n") | map(select(. != "") | split(" ")) | group_by(.[0])
    | map({path: .[0][0], providers: map({local_name: .[1], source: ("registry.terraform.io/" + .[2])}
      + if .[3] == "-" then {versions: {latest: .[4], declared_minimum: .[5], old_floor: (if .[6] == "null" then null else .[6] end)}}
        else {unresolved_reason: .[3]} end)})' "$WORK/hdirs" > "$WORK/hdirs.json" || hwhy=json_shape
  { tree "$WORK/in-head" && tree "$WORK/in-base"; } > "$WORK/hin.json" || hwhy=json_shape
  files_under "$WORK/hs" -name "*.json" | while IFS= read -r f; do cat -- "$WORK/hs/$f"; done > "$WORK/hps.json"
  [ -n "$hwhy" ] || jq -n -c --arg h "$SCHEMA_HEAD" --arg m "$SCHEMA_MERGE_BASE" --argjson cz "$CAP_HANDOFF_GZ" --argjson cu "$CAP_HANDOFF" \
    --slurpfile in "$WORK/hin.json" --slurpfile ds "$WORK/hdirs.json" --slurpfile ps "$WORK/hps.json" \
    '{head_sha: $h, merge_base_sha: $m, inputs: {head: $in[0], merge_base: $in[1]},
      caps: {compressed_bytes: $cz, uncompressed_bytes: $cu}, directories: $ds[0], provider_schemas: $ps}' > "$WORK/handoff.json" || hwhy=json_shape
  [ -n "$hwhy" ] || [ "$(wc -c < "$WORK/handoff.json")" -le "$CAP_HANDOFF" ] || hwhy=cap_exceeded
  [ -n "$hwhy" ] || gzip -n -c -- "$WORK/handoff.json" > "$WORK/handoff.json.gz" || hwhy=json_shape
  [ -n "$hwhy" ] || [ "$(wc -c < "$WORK/handoff.json.gz")" -le "$CAP_HANDOFF_GZ" ] || hwhy=cap_exceeded
  # A handoff that cannot be put in place is refused; it never fails the fact sheets.
  if [ -z "$hwhy" ] && ! { mkdir -p "$HANDOFF" && mv "$WORK/handoff.json.gz" "$HANDOFF/schema-handoff.json.gz"; } 2> /dev/null; then
    hwhy=write_failed
    rm -rf "$HANDOFF" 2> /dev/null
  fi
  [ -n "$hwhy" ] || echo "schema pass: handoff written, $(jq length "$WORK/hdirs.json") directories, $(grep -c . "$WORK/hps.json") provider schemas"
  rm -f "$WORK/handoff.json" "$WORK/handoff.json.gz"
fi
[ -z "$HANDOFF" ] || [ -z "$hwhy" ] || echo "schema pass: no handoff, $hwhy"

awk '{ print $2, $3 }' "$WORK/lnm" | LC_ALL=C sort -u | while read -r p v; do echo "schema pass: latest_not_mirrored $p $v"; done
echo "schema pass: $(( $(wc -l < "$WORK/pvok") )) of $(( $(wc -l < "$WORK/pv") )) provider versions read, $(grep -c . "$WORK/pagetypes") page types"
sort "$WORK/reasons" | uniq -c | awk '{ print "schema pass reason: " $2 " " $1 }'
exit 0
