#!/bin/bash
# Self-check for the schema pass of terraform-module-pr-review (references/schema-pass.sh
# and schema-facts.jq) in its depth modes: the tokens from depth.json, the versions per
# type (latest, declared minimum, head lock file) deduplicated, one sheet for versions with
# the same body, the focused caps and overflow code, the trusted mirror, each escalate
# reason, deep's partial results and missing.json, the introduced versions (a found version
# and its predecessor, a path that is not monotone, a version the mirror lacks mid-search,
# each cap, the same bytes on a second run), nothing downloaded run, and a negative
# self-check that mutates temp copies of the script. curl is stubbed: no network.
# Needs jq; it runs the script with /bin/bash and the system tools only (BSD or GNU), so a
# GNU-only flag fails here as it would on a Mac.
# Run: tests/schema-pass-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
REF="$SRC/.agents/skills/terraform-module-pr-review/references"
SP="$REF/schema-pass.sh" # the script under test; the self-check swaps in mutated copies
DOC="$REF/schema-pass.md"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/schema-pass-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
fails=0

check() { # name, command status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

mkdir -p "$TMP/bin"
# SHA-256 with GNU coreutils, macOS's sha256sum, or else shasum, as the script does.
if command -v sha256sum > /dev/null 2>&1; then sha256() { sha256sum "$@"; }; else sha256() { shasum -a 256 "$@"; }; fi
# The system PATH only: the stubs below, then the host's own tools, never a g-prefixed set.
# A terraform that marks any call: the pass must never run it, nor anything downloaded.
printf '#!/bin/sh\ntouch "%s/ran-terraform"\n' "$TMP" > "$TMP/bin/terraform"
chmod +x "$TMP/bin/terraform"
# A cp that, when CP_FAIL names its second source, copies the first one and fails: a copy from
# the mirror cache cut part-way, as another run removing the entry or a full disk would.
cat > "$TMP/bin/cp" <<'EOF2'
#!/bin/bash
if [ -n "${CP_FAIL:-}" ] && [ "$#" = 3 ] && [ "$2" = "$CP_FAIL" ]; then /bin/cp "$1" "$3"; exit 1; fi
# CP_MAKE names an entry another run stores while this one copies into its temporary directory.
if [ -n "${CP_MAKE:-}" ] && [[ "${@: -1}" == */.put.*/ ]]; then mkdir -p "$CP_MAKE" && echo other > "$CP_MAKE/marker"; fi
exec /bin/cp "$@"
EOF2
chmod +x "$TMP/bin/cp"

# The curl stub: the registry answers from $SITE/registry; a download from the trusted
# mirror redirects once to the asset host, which answers from $SITE/mirror. A file named
# REDIRECT beside an asset makes the asset host redirect to the URL it holds instead.
cat > "$TMP/bin/curl" <<'EOF'
#!/bin/bash
out="" hdr="" cap="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -D) hdr="$2"; shift 2 ;;
    --max-filesize) cap="$2"; shift 2 ;;
    -w | --proto | --connect-timeout | --max-time | --max-redirs) shift 2 ;;
    -s | --tlsv1.2) shift ;;
    --) url="$2"; shift 2 ;;
    *) echo "OPTION $1" >> "$STUB_LOG"; shift ;;
  esac
done
echo "URL $url" >> "$STUB_LOG"
reply() { # code, body file or -, location
  printf 'HTTP/1.1 %s X\r\n' "$1" > "$hdr"
  [ -z "${3:-}" ] || printf 'Location: %s\r\n' "$3" >> "$hdr"
  if [ "$2" != - ]; then
    if [ -n "$cap" ] && [ "$(wc -c < "$2")" -gt "$cap" ]; then exit 63; fi
    cp "$2" "$out"
  else
    echo "redirect body" > "$out"
  fi
  printf '%s' "$1"
}
M=https://github.com/modulestf/terraform-schema-mirror/releases/download/
case "$url" in
  https://registry.terraform.io/v1/providers/*/*/versions)
    p="${url#https://registry.terraform.io/v1/providers/}"; p="${p%/versions}"; f="$SITE/registry/${p/\//_}.json"
    if [ -f "$f" ]; then reply 200 "$f"; else reply 404 /dev/null; fi ;;
  "$M"*) reply 302 - "https://release-assets.githubusercontent.com/a/${url#"$M"}?sig=1" ;;
  https://release-assets.githubusercontent.com/a/*)
    p="${url#https://release-assets.githubusercontent.com/a/}"; p="${p%%\?*}"
    if [ -f "$SITE/mirror/${p%/*}/REDIRECT" ]; then reply 302 - "$(cat "$SITE/mirror/${p%/*}/REDIRECT")"
    elif [ -f "$SITE/mirror/$p" ]; then reply 200 "$SITE/mirror/$p"
    else reply 404 /dev/null; fi ;;
  *) reply 404 /dev/null ;;
esac
EOF
chmod +x "$TMP/bin/curl"
# The system tools only, so a GNU-only flag in the script fails here as it would on a Mac;
# jq is linked in from wherever the host keeps it.
jq_bin="$(command -v jq)" && ln -s "$jq_bin" "$TMP/bin/jq" || { echo "FAIL no jq"; exit 1; }
export PATH="$TMP/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export SITE="$TMP/site" STUB_LOG=/dev/null
mkdir -p "$SITE/registry" "$SITE/mirror"

# A schema of the provider example/demo per version: small types that differ at every
# version, demo_part that differs only between minor versions, demo_lookup the same at
# every version, one malformed, one large, and a description that would run a command if
# anything ever evaluated it.
small='{"block": {"attributes": {"id": {"type": "string", "computed": true}, "name": {"type": "string", "required": true}},
  "block_types": {"rule": {"nesting_mode": "list", "max_items": 2, "block": {"attributes": {"x": {"type": "number", "optional": true}}}}}}}'
schema() { # version -> the schema JSON
  jq -n -c --argjson s "$small" --arg mark "$TMP/ran-description" --arg v "$1" '
    ($v | gsub("[.]"; "_")) as $vu | ($v | split(".")[0:2] | join("_")) as $mu
    | ($s | .block.attributes["since_\($vu)"] = {type: "bool", optional: true}) as $d
    | {format_version: "1.0", provider_schemas: {"registry.terraform.io/example/demo": {
    resource_schemas: {
      demo_thing: ($d | .block.attributes.name.description = "$(touch \($mark)) `touch \($mark)`"),
      demo_a: $d, demo_b: $d, demo_c: $d, demo_d: $d, demo_e: $d, demo_f: $d,
      demo_part: ($s | .block.attributes["since_\($mu)"] = {type: "bool", optional: true}),
      demo_broken: {block: {attributes: {x: {type: "string", optional: "yes"}}}},
      demo_big: {block: {attributes: ([range(1100)] | map({key: "attribute_number_\(.)", value: {type: "string", optional: true}}) | from_entries
        | .["since_\($vu)"] = {type: "bool", optional: true})}}},
    data_source_schemas: {demo_lookup: $s}}}}'
}
release() { # version
  local d="$SITE/mirror/example_demo-v$1" f="example_demo-$1.schema.json.gz"
  mkdir -p "$d"
  schema "$1" | gzip -n > "$d/$f"
  jq -n -c --arg v "$1" --arg f "$f" '{provider: "example/demo", version: $v, file: $f, format_version: "1.0"}' > "$d/manifest.json"
  (cd "$d" && sha256 "$f" manifest.json > SHA256SUMS)
}
jq -n -c '{versions: [$ARGS.positional[] | {version: .}]}' --args 1.0.0 1.2.0 1.2.5 1.3.0 2.0.0-beta > "$SITE/registry/example_demo.json"
for v in 1.0.0 1.2.0 1.2.5 1.3.0; do release "$v"; done

mk() { # touched types, provider tokens, type tokens, lock tokens -> depth.json text
  jq -n -c --arg x "$1" --arg p "$2" --arg t "$3" --arg l "$4" --arg d "${DEPTH:-focused}" 'def w($s): $s | split(" ") | map(select(. != ""));
    {format: 1, depth: $d, touched_types: w($x), schema_providers: w($p), schema_types: w($t), schema_locks: w($l)}'
}
PROV="head:.:demo=example/demo:>=1.2"
TOK=".:resource:demo_thing:example/demo .:resource:demo_a:example/demo .:data:demo_lookup:example/demo"
run() { # name; env D (depth.json text), DP (its path instead), MIRROR, SPX (another script), HS (a commit: write a handoff), HR (its module root)
  R="$TMP/run-$1"
  mkdir -p "$R.d" && printf '%s\n' "${D:-}" > "$R.d/depth.json"
  if [ -n "${MIRROR+x}" ]; then export MODULESTF_SCHEMA_MIRROR="$MIRROR"; else unset MODULESTF_SCHEMA_MIRROR; fi
  STUB_LOG="$R.log" SCHEMA_DEPTH="${DP:-$R.d/depth.json}" SCHEMA_PROVIDERS="head:.:demo=example/demo:>=1.0" \
    SCHEMA_TYPES=".:resource:demo_b:example/demo" SCHEMA_HEAD="${HS-}" SCHEMA_MERGE_BASE="${HS-}" SCHEMA_INPUTS="${HS:+$HS:$(printf 'cd%.0s' $(seq 32)):main.tf}" SCHEMA_ROOT="${HR-}" \
    /bin/bash "${SPX:-$SP}" "$R/facts" "$R/work" ${HS:+"$R/handoff"} > "$R.out" 2>&1
  RC=$?
  : >> "$R.log"
}
fetched() { grep -c "^URL https://github.com/modulestf/terraform-schema-mirror/releases/download/example_demo-v$1/SHA256SUMS$" "$R.log"; } # version
sheets() { (cd "$R/facts" 2> /dev/null && find . -name '*.facts' | sed 's|^\./||' | LC_ALL=C sort | tr '\n' ' '); }
esc() { # name, reason: exit 3, the one fixed line, nothing published
  [ "$RC" = 3 ] && [ "$(grep -c '^schema pass: escalate ' "$R.out")" = 1 ] && grep -qx "schema pass: escalate $2" "$R.out" && [ ! -e "$R/facts" ]
  check "escalates: $1 is $2, exit 3, nothing published" "$?"
}

# --- Versions: the latest allowed, the declared minimum and the lock version, deduplicated;
# only touched types; no old floor; the env tokens ignored.
D="$(mk demo_thing "$PROV base:.:demo=example/demo:>=1.0" "$TOK" ".:example/demo=1.2.5")" run versions
[ "$RC" = 0 ] && grep -qx 'schema pass: focused, mirror modulestf/terraform-schema-mirror, 3 sheets, [0-9]* bytes' "$R.out"
check "versions: exit 0 and the focused line" "$?"
[ "$(sheets)" = "example/demo/1.2.0/resources/demo_thing.facts example/demo/1.2.5/resources/demo_thing.facts example/demo/1.3.0/resources/demo_thing.facts " ]
check "versions: one whole sheet per touched type at the latest 1.3.0, the minimum 1.2.0 and the lock 1.2.5" "$?"
[ "$(fetched 1.0.0)" = 0 ] && ! grep -q 'example_demo-v2' "$R.log"
check "versions: no old floor from a base token, no pre-release" "$?"
[ "$(jq -c .types "$R/facts/example/demo/1.3.0/index.json")" = '{"resource:demo_thing":"sheet"}' ]
check "versions: an untouched type token and the SCHEMA_TYPES env are not rendered" "$?"
[ "$(jq -c '.directories["."]["example/demo"]' "$R/facts/versions.json")" = '{"latest":"1.3.0","minimum":"1.2.0"}' ] &&
  (cd "$R/facts" && sha256 --strict -c files.sha256 > /dev/null)
check "versions: versions.json and files.sha256 as in normal mode" "$?"
ver_bytes="$(sed -n 's/^schema pass: focused, .*, 3 sheets, \([0-9]*\) bytes$/\1/p' "$R.out")"
v_sheets="$(sheets)"
HS="$(printf 'ab%.0s' $(seq 20))" D="$(mk demo_thing "$PROV base:.:demo=example/demo:>=1.0" "$TOK" ".:example/demo=1.2.5")" run versions-handoff
h="$(gzip -dc "$R/handoff/schema-handoff.json.gz" 2> /dev/null)"
[ "$RC" = 0 ] && grep -qx 'schema pass: handoff written, 1 directories, 0 provider schemas' "$R.out" &&
  [ "$(jq -c '.directories[0].providers[0].versions' <<< "$h")" = '{"latest":"1.3.0","declared_minimum":"1.2.0","old_floor":"1.0.0"}' ]
check "versions: with a handoff, focused reads the base token for the handoff's old floor (the fixture's malformed type leaves every version out)" "$?"
[ "$(sheets)" = "$v_sheets" ] && [ "$(fetched 1.0.0)" = 0 ] &&
  [ "$(jq -c '.directories["."]["example/demo"]' "$R/facts/versions.json")" = '{"latest":"1.3.0","minimum":"1.2.0"}' ]
check "versions: with a handoff, focused still reads no old floor sheet" "$?"
unset HS
[ "$ver_bytes" = "$(for f in "$R"/facts/example/demo/*/resources/*.facts; do perl -0777 -pe 's/\nintroduced:\n.*\z//s' "$f"; done | wc -c | tr -d ' ')" ] &&
  grep -q '^introduced:$' "$R/facts/example/demo/1.3.0/resources/demo_thing.facts"
check "versions: the byte count is the sheets' total without their introduced sections" "$?"
src="$(sed -n 's/^schema pass: source //p' "$R.out" | LC_ALL=C sort)"
want="$(for v in 1.2.0 1.2.5 1.3.0; do printf 'modulestf/terraform-schema-mirror example_demo-v%s %s\n' "$v" \
  "$(sha256 < "$SITE/mirror/example_demo-v$v/example_demo-$v.schema.json.gz" | cut -d ' ' -f 1)"; done)"
idx="$(for v in 1.2.0 1.2.5 1.3.0; do printf 'modulestf/terraform-schema-mirror example_demo-v%s %s\n' "$v" \
  "$(jq -r .schema_sha256 "$R/facts/example/demo/$v/index.json")"; done)"
[ -n "$src" ] && [ "$src" = "$want" ] && [ "$src" = "$idx" ]
check "provenance: one source line per version read, the mirror, the release tag and the schema file's SHA-256, as in index.json" "$?"
[ ! -e "$TMP/ran-terraform" ] && [ ! -e "$TMP/ran-description" ] && ! grep -rq 'touch' "$R/facts"
check "nothing downloaded or named in a schema is run, no description reaches a sheet" "$?"
grep -E '^OPTION' "$R.log"; [ $? = 1 ]
check "no unexpected curl option" "$?"

D="$(mk demo_thing "$PROV" "$TOK" ".:example/demo=1.3.0 examples/x:example/demo=1.3.0")" run dedupe
[ "$RC" = 0 ] && [ "$(fetched 1.3.0)" = 1 ] && [ "$(fetched 1.2.0)" = 1 ] && [ "$(fetched 1.2.5)" = 1 ] &&
  [ "$(grep -c "^URL https://github.com/.*/SHA256SUMS$" "$R.log")" = 3 ]
check "versions: a lock version equal to the latest is read once (1.2.5 is the introduced-version bisect)" "$?"
D="$(mk "demo_lookup demo_nope" "$PROV" "$TOK .:resource:demo_nope:example/demo" ".:example/demo=1.2.5")" run data-absent
[ "$RC" = 0 ] && [ "$(sheets)" = "example/demo/1.3.0/data-sources/demo_lookup.facts " ] && grep -q ', 1 sheets, ' "$R.out" &&
  [ "$(jq -r '.types["resource:demo_nope"]' "$R/facts/example/demo/1.3.0/index.json")" = absent ]
check "a data source sheet; a type absent from the schema is absent, no sheet, no escalation" "$?"
f="$R/facts/example/demo/1.3.0/data-sources/demo_lookup.facts"
[ "$(sed -n 2,3p "$f")" = "$(printf 'version: 1.3.0\nversions: 1.2.0 1.2.5 1.3.0')" ] && [ "$(grep -c '^versions: ' "$f")" = 1 ] &&
  [ "$(jq -c .same_as "$R/facts/example/demo/1.2.0/index.json") $(jq -c .same_as "$R/facts/example/demo/1.2.5/index.json")" = \
    '{"data:demo_lookup":"1.3.0"} {"data:demo_lookup":"1.3.0"}' ] &&
  [ "$(jq -r '.types["data:demo_lookup"]' "$R/facts/example/demo/1.2.0/index.json")" = sheet ] &&
  [ "$(jq -c .same_as "$R/facts/example/demo/1.3.0/index.json")" = null ]
check "dedupe: one sheet for three versions with the same body, at the highest, a versions line, same_as at the others" "$?"
D="$(mk demo_part "$PROV" ".:resource:demo_part:example/demo" ".:example/demo=1.2.5")" run part
[ "$RC" = 0 ] && [ "$(sheets)" = "example/demo/1.2.5/resources/demo_part.facts example/demo/1.3.0/resources/demo_part.facts " ] &&
  grep -qx 'versions: 1.2.0 1.2.5' "$R/facts/example/demo/1.2.5/resources/demo_part.facts" &&
  ! grep -q '^versions:' "$R/facts/example/demo/1.3.0/resources/demo_part.facts" &&
  [ "$(jq -c .same_as "$R/facts/example/demo/1.2.0/index.json")" = '{"resource:demo_part":"1.2.5"}' ] &&
  (cd "$R/facts" && sha256 --strict -c files.sha256 > /dev/null)
check "dedupe: only versions with the same body share a sheet; files.sha256 still holds" "$?"
D="$(mk "" "$PROV" "$TOK" "")" run none
[ "$RC" = 0 ] && grep -q ', 0 sheets, 0 bytes$' "$R.out" && [ "$(grep -c '^URL' "$R.log")" = 0 ]
check "no touched type: no download, 0 sheets, exit 0" "$?"
MIRROR=modulestf/terraform-schema-mirror D="$(mk demo_thing "$PROV" "$TOK" "")" run trusted-env
[ "$RC" = 0 ]
check "trust: MODULESTF_SCHEMA_MIRROR equal to the trusted mirror is accepted" "$?"

# --- Caps: 16 sheets and 49152 bytes after the dedupe; overflow never truncates.
FOUR="demo_thing demo_a demo_b demo_c"
SIX="$FOUR demo_d demo_e"
toks() { for t in "$@"; do printf '.:resource:%s:example/demo ' "$t"; done; } # types -> type tokens
D="$(mk "$FOUR" "$PROV" "$(toks $FOUR)" ".:example/demo=1.2.5")" run twelve
[ "$RC" = 0 ] && grep -q ', 12 sheets, ' "$R.out"
check "caps: 4 types at 3 versions, 12 small sheets, pass" "$?"
D="$(mk "$SIX" "$PROV" "$(toks $SIX)" ".:example/demo=1.2.5")" run eighteen
esc "18 sheets" overflow
D="$(mk demo_big "head:.:demo=example/demo:=1.3.0" ".:resource:demo_big:example/demo" "")" run big-one
big="$(sed -n 's/^schema pass: focused, .*, 1 sheets, \([0-9]*\) bytes$/\1/p' "$R.out")"
[ "$RC" = 0 ] && [ -n "$big" ] && [ "$big" -le 49152 ] && [ $((big * 2)) -gt 49152 ]
check "caps: one large sheet under the byte cap passes" "$?"
D="$(mk demo_big "$PROV" ".:resource:demo_big:example/demo" "")" run big-two
esc "two large sheets over 49152 bytes" overflow

# --- Escalate reasons: each failure exits 3 with one fixed reason and publishes nothing.
D="$(mk demo_x "$PROV" "$TOK" "")" run unbound; esc "a touched type with no token" type-unbound
D="$(mk demo_thing "$PROV" "$TOK" ".:example/demo=v1.2")" run bad-lock; esc "a lock version outside x.y.z" inputs
D="$(mk demo_thing "$PROV" "$TOK" "../x:example/demo=1.2.0")" run bad-lock-dir; esc "a lock directory with .." inputs
D="$(mk demo_thing "$PROV" "../x:resource:demo_thing:example/demo" "")" run bad-type; esc "a touched type token outside its pattern" inputs
D="$(mk demo_thing "head:.:demo=Example/demo:>=1.2" "$TOK" "")" run bad-prov; esc "a provider token outside its pattern" inputs
D="$(mk 'Demo-x' "$PROV" "$TOK" "")" run bad-touched; esc "a touched type outside the type pattern" inputs
DP="$TMP/nowhere.json" run no-depth; esc "a missing depth.json" depth-input
D='not json' run not-json; esc "depth.json not JSON" depth-input
D='{"touched_types": [], "schema_providers": [], "schema_types": []}' run no-locks; esc "depth.json without schema_locks" depth-input
D='{"touched_types": ["a b"], "schema_providers": [], "schema_types": [], "schema_locks": []}' run space; esc "a token with a space" depth-input
ln -s "$TMP/run-versions.d/depth.json" "$TMP/link.json"; DP="$TMP/link.json" run link; esc "depth.json a symbolic link" depth-input
MIRROR=example/mirror D="$(mk demo_thing "$PROV" "$TOK" "")" run untrusted; esc "another mirror" mirror-untrusted
[ "$(grep -c '^URL' "$R.log")" = 0 ]
check "trust: an untrusted mirror is refused before any request" "$?"
D="$(mk demo_thing "$PROV" "$TOK" ".:example/demo=1.1.0")" run lock-missing; esc "a lock version the mirror lacks" not-in-mirror
D="$(mk demo_thing "head:.:demo=example/demo:>=9" "$TOK" "")" run unsat; esc "constraints no version satisfies" constraint-unsatisfiable
D="$(mk demo_thing "head:.:demo=example/demo:>=1||<2" "$TOK" "")" run unparsable; esc "an operator Terraform lacks" constraint-unparsable
D="$(mk demo_thing "head:.:!constraint_unparsable" "$TOK" "")" run dir-unparsable; esc "a directory whose required_providers could not be read" constraint-unparsable
D="$(mk other_x "head:.:other=example/other:>=1" ".:resource:other_x:example/other" "")" run no-registry; esc "a provider the registry lacks" http-error
D="$(mk demo_broken "$PROV" ".:resource:demo_broken:example/demo" "")" run miss; esc "a type that is a miss" page
DEMO="$SITE/mirror/example_demo-v1.3.0"
cp -R "$DEMO" "$TMP/keep"
reset() { rm -rf "$DEMO" && cp -R "$TMP/keep" "$DEMO"; }
D="$(mk demo_thing "$PROV" "$TOK" "")"
sed 's/^[0-9a-f]/0/' "$TMP/keep/SHA256SUMS" > "$DEMO/SHA256SUMS"; run bad-hash; esc "a checksum mismatch" checksum; reset
printf 'x' >> "$DEMO/example_demo-1.3.0.schema.json.gz"; run tampered-schema; esc "a schema file whose hash disagrees with SHA256SUMS" checksum
! grep -q '^schema pass: source ' "$R.out"
check "provenance: no source line when the run escalates" "$?"
reset
jq -c '.version = "1.2.0"' "$TMP/keep/manifest.json" > "$DEMO/manifest.json"
(cd "$DEMO" && sha256 example_demo-1.3.0.schema.json.gz manifest.json > SHA256SUMS); run bad-manifest; esc "a manifest for another version" manifest; reset
echo "https://evil.example.com/x" > "$DEMO/REDIRECT"; run evil; esc "a redirect off the host list" host-rejected; reset
printf '#!/bin/sh\ntouch "%s/ran-asset"\n' "$TMP" | gzip -n > "$DEMO/example_demo-1.3.0.schema.json.gz"
chmod +x "$DEMO/example_demo-1.3.0.schema.json.gz"
(cd "$DEMO" && sha256 example_demo-1.3.0.schema.json.gz manifest.json > SHA256SUMS); run script-asset; esc "an asset that is a script" json-shape
[ ! -e "$TMP/ran-asset" ]
check "a downloaded script is never run" "$?"
reset
bad=""
for f in "$TMP"/run-*.out; do
  l="$(sed -n 's/^schema pass: escalate //p' "$f")"
  [ -z "$l" ] || [[ "$l" =~ ^[a-z0-9-]{1,64}$ ]] || bad="$bad $l"
done
[ -z "$bad" ]
check "every escalate reason matches ^[a-z0-9-]{1,64}\$" "$?"
DEPTH=light D="$(DEPTH=light mk demo_thing "$PROV" "$TOK" "")" run light; esc "a depth other than focused or deep" depth-input

# --- Deep: every schema_types token, the old floor too, generous caps, and a failure never
# escalates: exit 0, the sheets it completed, and missing.json naming every type without one.
missing() { jq -c '[.missing[] | "\(.type)@\(.versions | join(","))"]' "$R/facts/missing.json"; }
DT=".:resource:demo_thing:example/demo .:resource:demo_a:example/demo .:data:demo_lookup:example/demo"
DEPTH=deep D="$(DEPTH=deep mk "" "$PROV base:.:demo=example/demo:>=1.0" "$DT" ".:example/demo=1.2.5")" run deep-full
[ "$RC" = 0 ] && grep -qx 'schema pass: deep, mirror modulestf/terraform-schema-mirror, 9 sheets, [0-9]* bytes' "$R.out" &&
  [ "$(jq -c . "$R/facts/missing.json")" = '{"format":1,"reasons":[],"missing":[]}' ] &&
  [ -f "$R/facts/example/demo/1.0.0/resources/demo_a.facts" ] && [ -f "$R/facts/example/demo/1.2.5/resources/demo_thing.facts" ] &&
  [ "$(sheets | tr ' ' '\n' | grep -c 'demo_lookup')" = 1 ] && [ "$(grep -c '^schema pass: source ' "$R.out")" = 4 ] &&
  (cd "$R/facts" && sha256 --strict -c files.sha256 > /dev/null)
check "deep full: every type token, not only touched, at latest, minimum, lock and old floor, deduplicated, missing.json empty" "$?"
[ "$(jq -c '.directories["."]["example/demo"]' "$R/facts/versions.json")" = '{"latest":"1.3.0","minimum":"1.2.0","old_floor":"1.0.0"}' ]
check "deep full: versions.json gives the old floor and no old_floor_none" "$?"
c_none() { DEPTH=deep D="$(DEPTH=deep mk "" "$PROV" "$DT" "")" run m-none; }
k_none() { [ "$RC" = 0 ] && [ "$(jq -c '.directories["."]["example/demo"]' "$R/facts/versions.json")" = '{"latest":"1.3.0","minimum":"1.2.0","old_floor_none":"no_entry"}' ]; }
c_nolow() { DEPTH=deep D="$(DEPTH=deep mk "" "$PROV base:.:demo=example/demo:<2.0" "$DT" "")" run m-nolow; }
k_nolow() { [ "$RC" = 0 ] && [ "$(jq -c '.directories["."]["example/demo"]' "$R/facts/versions.json")" = '{"latest":"1.3.0","minimum":"1.2.0","old_floor_none":"no_lower_bound"}' ]; }
c_none; k_none; check "deep: a minimum with no base entry is recorded old_floor_none no_entry" "$?"
c_nolow; k_nolow; check "deep: a minimum over a base with no lower bound is recorded old_floor_none no_lower_bound" "$?"
D="$(mk "" "$PROV" "$DT" "")" run focused-none
[ "$RC" = 0 ] && [ "$(jq -c '.directories["."]["example/demo"] | has("old_floor_none")' "$R/facts/versions.json")" = false ]
check "focused: no old_floor_none, as no old floor is read" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "$PROV" "$DT .:resource:demo_broken:example/demo" "")" run deep-miss
[ "$RC" = 0 ] && grep -q '^schema pass: deep partial page, 5 sheets, [0-9]* bytes, 1 types without a sheet$' "$R.out" &&
  [ "$(missing)" = '["resource:demo_broken@1.2.0,1.3.0"]' ] && [ "$(jq -c .reasons "$R/facts/missing.json")" = '["page"]' ] &&
  [ "$(jq -r '.types["resource:demo_broken"]' "$R/facts/example/demo/1.3.0/index.json")" = page ] &&
  [ -f "$R/facts/example/demo/1.3.0/resources/demo_thing.facts" ] && [ ! -e "$R/facts/example/demo/1.3.0/resources/demo_broken.facts" ]
check "deep partial: a miss is page at every version and in missing.json, the other sheets published, exit 0" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "$PROV" "$DT" ".:example/demo=1.1.0 .:example/demo=v9")" run deep-fail
[ "$RC" = 0 ] && grep -q '^schema pass: deep partial inputs, 0 sheets, 0 bytes, 3 types without a sheet$' "$R.out" &&
  [ "$(jq -c .reasons "$R/facts/missing.json")" = '["inputs","not-in-mirror"]' ] &&
  [ "$(missing)" = '["data:demo_lookup@1.1.0,1.2.0,1.3.0","resource:demo_a@1.1.0,1.2.0,1.3.0","resource:demo_thing@1.1.0,1.2.0,1.3.0"]' ]
check "deep partial: a bad lock token is noted, a lock version the mirror lacks makes every type of the provider page, exit 0" "$?"
MIRROR=example/mirror DEPTH=deep D="$(DEPTH=deep mk "" "$PROV" "$DT" "")" run deep-untrusted
[ "$RC" = 0 ] && grep -q '^schema pass: deep partial mirror-untrusted, 0 sheets, 0 bytes, 3 types without a sheet$' "$R.out" &&
  [ "$(grep -c '^URL https://github' "$R.log")" = 0 ]
check "deep partial: an untrusted mirror is never read, every type is listed missing, exit 0" "$?"
mkdir -p "$TMP/deepcap" && cp "$REF/schema-facts.jq" "$REF/schema-handoff.jq" "$TMP/deepcap/" &&
  sed 's/^MAX_DEEP_SHEETS=64$/MAX_DEEP_SHEETS=3/' "$SP" > "$TMP/deepcap/schema-pass.sh"
SPX="$TMP/deepcap/schema-pass.sh" DEPTH=deep D="$(DEPTH=deep mk "" "$PROV" "$(toks demo_a demo_b demo_thing)" ".:example/demo=1.2.5")" run deep-cap
[ "$RC" = 0 ] && grep -q '^schema pass: deep partial overflow, 3 sheets, ' "$R.out" &&
  [ "$(sheets)" = "example/demo/1.2.0/resources/demo_a.facts example/demo/1.2.5/resources/demo_a.facts example/demo/1.3.0/resources/demo_a.facts " ] &&
  [ "$(missing)" = '["resource:demo_b@1.2.0,1.2.5,1.3.0","resource:demo_thing@1.2.0,1.2.5,1.3.0"]' ]
check "deep caps: types in name order with all their sheets or none, the rest page and missing, never truncated" "$?"
grep -qxF 'MAX_DEEP_SHEETS=64' "$SP" && grep -qxF 'MAX_DEEP_BYTES=1048576' "$SP" && grep -qF 'at most 64 sheets and 1048576 bytes' "$DOC"
check "doc: the deep caps match the script" "$?"

# --- Introduced versions: a provider example/hist whose type hist_thing has a known history
# over 1.0.0 to 1.8.0: alpha from 1.5.0, beta only at 1.4.0 and 1.8.0 (not monotone), and the
# block gamma with its attribute x from 1.6.0. The constraint >= 1.0 makes 1.0.0 the minimum
# and 1.8.0 the latest, so the bisect reads only versions between them.
hschema() { # index 0 to 8 -> the schema JSON
  jq -n -c --argjson i "$1" '{format_version: "1.0", provider_schemas: {"registry.terraform.io/example/hist": {
    resource_schemas: {hist_thing: {block: ({attributes: ({id: {type: "string", computed: true}}
      + (if $i >= 5 then {alpha: {type: "string", optional: true}} else {} end)
      + (if $i == 4 or $i == 8 then {beta: {type: "bool", optional: true}} else {} end))}
      + (if $i >= 6 then {block_types: {gamma: {nesting_mode: "list", block: {attributes: {x: {type: "number", optional: true}}}}}} else {} end))},
      hist_many: {block: {attributes: ({id: {type: "string", computed: true}} + (if $i == 8 then [range(600)]
        | map({key: "attribute_with_a_rather_long_name_number_\(1000 + . | tostring)", value: {type: "string", optional: true}}) | from_entries else {} end))}}},
    data_source_schemas: {}}}}'
}
HV="1.0.0 1.1.0 1.2.0 1.3.0 1.4.0 1.5.0 1.6.0 1.7.0 1.8.0"
i=0
for v in $HV; do
  d="$SITE/mirror/example_hist-v$v" f="example_hist-$v.schema.json.gz"
  mkdir -p "$d" && hschema "$i" | gzip -n > "$d/$f"
  jq -n -c --arg v "$v" --arg f "$f" '{provider: "example/hist", version: $v, file: $f, format_version: "1.0"}' > "$d/manifest.json"
  (cd "$d" && sha256 "$f" manifest.json > SHA256SUMS)
  i=$((i + 1))
done
jq -n -c '{versions: [$ARGS.positional[] | {version: .}]}' --args $HV > "$SITE/registry/example_hist.json"
HP="head:.:hist=example/hist:>=1.0"
HT=".:resource:hist_thing:example/hist"
hfetched() { # versions -> how many times each one's SHA256SUMS was read, space separated
  for v in "$@"; do grep -c "^URL https://github.com/modulestf/terraform-schema-mirror/releases/download/example_hist-v$v/SHA256SUMS$" "$R.log"; done | tr '\n' ' '
}
intro() { sed -n '/^introduced:$/,$p' "$R/facts/example/hist/${1:-1.8.0}/resources/${2:-hist_thing}.facts" | tr '\n' '|'; } # version, type
D="$(mk hist_thing "$HP" "$HT" "")" run since
[ "$RC" = 0 ] && grep -qx 'schema pass: focused, mirror modulestf/terraform-schema-mirror, 2 sheets, [0-9]* bytes' "$R.out" &&
  [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: beta unresolved non_monotone|since: gamma 1.6.0|since: gamma.x 1.6.0|' ] &&
  [ "$(tail -n 6 "$R/facts/example/hist/1.8.0/resources/hist_thing.facts" | head -n 1)" = "" ]
check "introduced: the found versions in a sorted introduced section of the latest sheet, a nested path included" "$?"
[ "$(hfetched 1.1.0 1.2.0 1.3.0 1.4.0 1.5.0 1.6.0 1.7.0)" = "0 0 0 1 1 1 0 " ] &&
  grep -qx 'schema pass: introduced 4 paths, 1 unresolved, 3 bisect downloads' "$R.out"
check "introduced: alpha at 1.5.0 is read present and its predecessor 1.4.0 absent; three bisect downloads in all" "$?"
grep -q '^since: beta unresolved non_monotone$' "$R/facts/example/hist/1.8.0/resources/hist_thing.facts"
check "introduced: beta, present at 1.4.0 and absent at 1.6.0, is unresolved non_monotone, never a version" "$?"
! grep -q '^introduced:' "$R/facts/example/hist/1.0.0/resources/hist_thing.facts" && [ ! -e "$R/facts/example/hist/1.4.0" ] &&
  [ "$(grep -c '^schema pass: source modulestf/terraform-schema-mirror example_hist-v' "$R.out")" = 5 ] &&
  (cd "$R/facts" && sha256 --strict -c files.sha256 > /dev/null)
check "introduced: no section at the minimum, a bisect version is not published but has a source line, files.sha256 holds" "$?"
since_out="$(cat "$R.out")"
(cd "$R/facts" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do sha256 "$f"; done) > "$TMP/since-a"
D="$(mk hist_thing "$HP" "$HT" "")" run since-again
(cd "$R/facts" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do sha256 "$f"; done) > "$TMP/since-b"
[ "$RC" = 0 ] && cmp -s "$TMP/since-a" "$TMP/since-b" && [ "$(cat "$R.out")" = "$since_out" ] && [ -s "$TMP/since-a" ]
check "introduced: the same input gives the same bytes, every file and the output" "$?"
D="$(mk hist_thing "$HP" "$HT" ".:example/hist=1.4.0 .:example/hist=1.6.0")" run since-locks
[ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: beta unresolved non_monotone|since: gamma 1.6.0|since: gamma.x 1.6.0|' ] &&
  grep -qx 'schema pass: introduced 4 paths, 1 unresolved, 1 bisect downloads' "$R.out" && [ "$(hfetched 1.5.0 1.2.0 1.3.0 1.7.0)" = "1 0 0 0 " ]
check "introduced: non_monotone from the lock versions read in any case (beta at 1.4.0, not at 1.6.0), whatever the bisect probes" "$?"
# With 1.6.0 gone, beta's search reads 1.2.0 and 1.3.0 only and ends at 1.4.0: a path absent
# again at a version the search never reads is not seen, the documented limit.
mv "$SITE/mirror/example_hist-v1.6.0" "$TMP/hist-1.6.0"
D="$(mk hist_thing "$HP" "$HT" "")" run since-404
[ "$RC" = 0 ] && grep -q '^schema pass: focused, ' "$R.out" &&
  [ "$(intro)" = 'introduced:|since: alpha unresolved not_in_mirror|since: beta 1.4.0|since: gamma unresolved not_in_mirror|since: gamma.x unresolved not_in_mirror|' ] &&
  grep -qx 'schema pass: introduced 4 paths, 3 unresolved, 4 bisect downloads' "$R.out"
check "introduced: a version the mirror lacks mid-search leaves the paths that need it unresolved not_in_mirror, the run goes on" "$?"
mv "$TMP/hist-1.6.0" "$SITE/mirror/example_hist-v1.6.0"

# --- The mirror cache across runs (SCHEMA_CACHE): the same bytes as a run without it, every
# file and the output; a warm run reads each release's SHA256SUMS from the mirror and no
# other asset; a cached file that fails the checks is dropped and downloaded again; a cache
# directory that is not the user's own, a link or writable by others is not used.
C="$TMP/mirror-cache"
assets() { grep -c '^URL https://github.com/modulestf/terraform-schema-mirror/releases/download/example_hist-v.*/\(manifest\.json\|example_hist-.*\.schema\.json\.gz\)$' "$R.log"; }
same_as_since() { # the run's facts and output equal the run without a cache, the given extra line aside
  (cd "$R/facts" 2> /dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do sha256 "$f"; done) > "$TMP/cache-b"
  [ "$RC" = 0 ] && cmp -s "$TMP/since-a" "$TMP/cache-b" && [ "$(grep -vxF "${1:-no such line}" "$R.out")" = "$since_out" ]
}
entry() { echo "$C/modulestf/terraform-schema-mirror/example_hist-v$1"; } # version -> its cache entry
SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run cache-cold
same_as_since && [ "$(assets)" = 10 ] && [ "$(find "$C" -type f | wc -l | tr -d ' ')" = 10 ] &&
  cmp -s "$(entry 1.8.0)/example_hist-1.8.0.schema.json.gz" "$SITE/mirror/example_hist-v1.8.0/example_hist-1.8.0.schema.json.gz" &&
  [ ! -e "$(entry 1.8.0)/SHA256SUMS" ] && [ "$(find "$C" -maxdepth 0 -perm 0700 | wc -l | tr -d ' ')" = 1 ]
check "cache: a cold run gives the same bytes and output, and stores each checked manifest and schema, never SHA256SUMS" "$?"
SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run cache-warm
same_as_since && [ "$(assets)" = 0 ] && [ "$(hfetched 1.0.0 1.4.0 1.5.0 1.6.0 1.8.0)" = "1 1 1 1 1 " ]
check "cache: a warm run gives the same bytes and output, reads every SHA256SUMS from the mirror and nothing else" "$?"
c_tamper() { # the cached 1.8.0 schema replaced by a valid schema of 1.7.0, its manifest kept
  cp "$SITE/mirror/example_hist-v1.7.0/example_hist-1.7.0.schema.json.gz" "$(entry 1.8.0)/example_hist-1.8.0.schema.json.gz" 2> /dev/null
  SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run "${1:-cache-tamper}"
}
k_tamper() {
  same_as_since && [ "$(assets)" = 2 ] &&
    cmp -s "$(entry 1.8.0)/example_hist-1.8.0.schema.json.gz" "$SITE/mirror/example_hist-v1.8.0/example_hist-1.8.0.schema.json.gz"
}
c_tamper; k_tamper
check "cache: a cached schema that fails its checksum is dropped, downloaded and stored again; the same bytes" "$?"
rm "$(entry 1.4.0)/manifest.json" && ln -s "$SITE/mirror/example_hist-v1.4.0/manifest.json" "$(entry 1.4.0)/manifest.json"
SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run cache-link
same_as_since && [ "$(assets)" = 2 ] && [ ! -L "$(entry 1.4.0)/manifest.json" ]
check "cache: a cached file that is a symbolic link is not read; the release is downloaded and stored as files" "$?"
k_croot() { same_as_since 'schema pass: mirror cache not used' && [ "$(assets)" = 10 ] && grep -qx 'schema pass: mirror cache not used' "$R.out"; }
mkdir -p "$TMP/cache-shared" && chmod 0777 "$TMP/cache-shared"
ln -s "$C" "$TMP/cache-link"
mkdir -p "$TMP/cache-g" "$TMP/cache-o" && chmod 0770 "$TMP/cache-g" && chmod 0702 "$TMP/cache-o"
mkdir -p "$TMP/cache-sub/modulestf" && chmod 0700 "$TMP/cache-sub" && chmod 0777 "$TMP/cache-sub/modulestf"
nbad=0
for bad in relative/cache "$TMP/cache-shared" "$TMP/cache-link" "$TMP/cache-link/" "$TMP/cache-link/." "$TMP/cache-g/../cache-link" \
  "$TMP/cache-g" "$TMP/cache-o" "$TMP/cache-sub"; do
  SCHEMA_CACHE="$bad" D="$(mk hist_thing "$HP" "$HT" "")" run "cache-bad-$((++nbad))"
  k_croot && [ -z "$(find "$TMP/cache-shared" "$TMP/cache-g" "$TMP/cache-o" -mindepth 1)" ] && [ ! -e relative ] &&
    [ -z "$(find "$TMP/cache-sub/modulestf" -mindepth 1)" ]
  check "cache: SCHEMA_CACHE $bad is not used, one line says so, the same bytes" "$?"
done
# A copy from the cache cut part-way: the cached manifest, which differs from the mirror's, is
# copied and the schema is not. Nothing of the entry stands in for a download.
c_partial() {
  jq . "$SITE/mirror/example_hist-v1.8.0/manifest.json" > "$(entry 1.8.0)/manifest.json"
  CP_FAIL="$(entry 1.8.0)/example_hist-1.8.0.schema.json.gz" SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run "${1:-cache-partial}"
}
k_partial() { same_as_since && [ "$(assets)" = 2 ] && cmp -s "$(entry 1.8.0)/manifest.json" "$SITE/mirror/example_hist-v1.8.0/manifest.json"; }
c_partial; k_partial
check "cache: a copy from the cache cut part-way is not used in part; the release is downloaded and stored again" "$?"
# At most 64 entries, the least recently used removed first: 70 entries of another provider,
# older than every entry of example/hist, and two read entries older still, kept because a read
# marks them used; three entries removed so that the run stores, and trims, three times.
c_trim() {
  local i
  rm -rf "$(entry 1.4.0)" "$(entry 1.5.0)" "$(entry 1.6.0)"
  for i in $(seq 70); do mkdir -p "$C/modulestf/terraform-schema-mirror/example_old-v1.0.$i" &&
    touch -t 202101010000 "$C/modulestf/terraform-schema-mirror/example_old-v1.0.$i"; done
  touch -t 202001010000 "$(entry 1.0.0)" "$(entry 1.8.0)"
  mkdir -p "$C/modulestf/terraform-schema-mirror/.put.stale" && touch -t 202001010000 "$C/modulestf/terraform-schema-mirror/.put.stale"
  mkdir -p "$C/modulestf/terraform-schema-mirror/.put.fresh" "$C/modulestf/terraform-schema-mirror/notes" &&
    touch -t 201901010000 "$C/modulestf/terraform-schema-mirror/notes"
  SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run "${1:-cache-trim}"
}
k_trim() {
  local m="$C/modulestf/terraform-schema-mirror"
  same_as_since && [ "$(assets)" = 6 ] && [ "$(find "$m" -mindepth 1 -maxdepth 1 -name 'example_*' | wc -l | tr -d ' ')" = 64 ] &&
    [ "$(find "$m" -mindepth 1 -maxdepth 1 -name 'example_hist-v*' | wc -l | tr -d ' ')" = 5 ] &&
    [ ! -e "$m/.put.stale" ] && [ -d "$m/.put.fresh" ] && [ -d "$m/notes" ]
}
c_trim; k_trim
check "cache: at most 64 entries, the least recently used removed first, a read entry kept, a stale temporary directory swept, a fresh one and another directory kept" "$?"
# Another run stores the entry while this one copies into its temporary directory: that entry is
# kept, and no temporary directory is left inside it.
c_race() { rm -rf "$(entry 1.8.0)"; CP_MAKE="$(entry 1.8.0)" SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run "${1:-cache-race}"; }
k_race() { same_as_since && [ "$(assets)" = 2 ] && [ -f "$(entry 1.8.0)/marker" ] && [ -z "$(find "$(entry 1.8.0)" -name '.put.*')" ]; }
c_race; k_race
check "cache: an entry another run stores meanwhile is kept, with no temporary directory left inside it" "$?"

# --- The newest release is not in the mirror yet (it runs once a day). At deep the latest stays
# not_in_mirror, so every rule on the latest schema is an unknown as before, but the minimum, the
# old floor and the lock versions are still read and published, so the floors can be read; the
# directory is recorded as latest_not_mirrored. A pinned, minimum, old floor or lock version the
# mirror lacks, and a latest that failed for another reason, stay whole.
mirror_away() { for v in "$@"; do mv "$SITE/mirror/example_hist-v$v" "$TMP/hist-away-$v"; done; }
mirror_back() { for v in "$@"; do mv "$TMP/hist-away-$v" "$SITE/mirror/example_hist-v$v"; done; }
HPF="head:.:hist=example/hist:>=1.2 base:.:hist=example/hist:>=1.0"
dv() { jq -c --arg d "${1:-.}" '.directories[$d]["example/hist"] | del(.old_floor_none)' "$R/facts/versions.json"; } # directory
hmissing() { jq -c '[.missing[] | "\(.type)@\(.versions | join(","))"]' "$R/facts/missing.json"; }
mirror_away 1.8.0
DEPTH=deep D="$(DEPTH=deep mk "" "$HPF" "$HT" ".:example/hist=1.7.0")" run lag
[ "$RC" = 0 ] && grep -q '^schema pass: deep partial not-in-mirror, ' "$R.out" && [ ! -e "$R/facts/example/hist/1.8.0" ] &&
  [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.2.0","old_floor":"1.0.0","latest_not_mirrored":"1.8.0"}' ] &&
  grep -qx 'schema pass: latest_not_mirrored example/hist 1.8.0' "$R.out" && [ "$(jq -c .reasons "$R/facts/missing.json")" = '["not-in-mirror"]' ]
check "lag: a latest the mirror lacks is recorded, stays not_in_mirror and makes a deep partial run" "$?"
hsheets() { # versions: each a sheet in index.json, in its own file or in the one its same_as names
  for v in "$@"; do [ "$(jq -r '.types["resource:hist_thing"]' "$R/facts/example/hist/$v/index.json")" = sheet ] &&
    [ -f "$R/facts/example/hist/$(jq -r '.same_as["resource:hist_thing"] // "'"$v"'"' "$R/facts/example/hist/$v/index.json")/resources/hist_thing.facts" ] || return 1; done; }
[ "$(hmissing)" = '["resource:hist_thing@1.8.0"]' ] && hsheets 1.0.0 1.2.0 1.7.0
check "lag: the type is missing at the latest alone, a sheet at the old floor, the minimum and the lock version" "$?"
[ "$(grep -c '^schema pass: source ' "$R.out")" = 3 ] && ! grep -q 'example_hist-v1.8.0' "$R.out" && (cd "$R/facts" && sha256 --strict -c files.sha256 > /dev/null)
check "lag: a source line for each version read and none for the missing one, files.sha256 holds" "$?"
[ "$(dv | jq -c 'del(.latest_not_mirrored)')" = '{"latest":"1.8.0","minimum":"1.2.0","old_floor":"1.0.0"}' ]
check "lag: the latest, the minimum and the old floor keep their places in versions.json" "$?"
D="$(mk hist_thing "$HP" "$HT" "")" run lag-focused; esc "focused, a latest the mirror lacks" not-in-mirror
DEPTH=deep D="$(DEPTH=deep mk "" "$HP" ".:resource:hist_thing:example/hist modules/m:resource:hist_thing:example/hist" "")" run lag-dirs
[ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0","latest_not_mirrored":"1.8.0"}' ] && [ "$(hmissing)" = '["resource:hist_thing@1.8.0"]' ]
check "lag: another directory of the provider with the same constraints is recorded the same" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "$HP head:modules/m:hist=example/hist:<=1.7.0" ".:resource:hist_thing:example/hist modules/m:resource:hist_thing:example/hist" "")" run lag-two
[ "$RC" = 0 ] && [ "$(dv .)" = '{"latest":"1.8.0","minimum":"1.0.0","latest_not_mirrored":"1.8.0"}' ] &&
  [ "$(dv modules/m | jq -c 'has("latest_not_mirrored")')" = false ] &&
  [ "$(hmissing)" = '["resource:hist_thing@1.8.0"]' ] && [ -f "$R/facts/example/hist/1.7.0/resources/hist_thing.facts" ]
check "lag: a directory whose latest is mirrored is not recorded and keeps its sheets beside one that is" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "head:.:hist=example/hist:=1.8.0" "$HT" "")" run lag-pin
[ "$RC" = 0 ] && grep -q '^schema pass: deep partial not-in-mirror, ' "$R.out" && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.8.0"}' ] &&
  ! grep -q '^schema pass: latest_not_mirrored ' "$R.out"
check "lag: a version pinned with = that the mirror lacks is not recorded, nothing read in its place" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "head:.:hist=example/hist:>=1.8.0" "$HT" "")" run lag-min
[ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.8.0"}' ] && ! grep -q '^schema pass: latest_not_mirrored ' "$R.out"
check "lag: a declared minimum that the mirror lacks is not recorded" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "$HP base:.:hist=example/hist:>=1.8.0" "$HT" "")" run lag-floor
[ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0","old_floor":"1.8.0"}' ] && ! grep -q '^schema pass: latest_not_mirrored ' "$R.out" &&
  [ "$(hmissing)" = '["resource:hist_thing@1.0.0,1.8.0"]' ]
check "lag: an old floor equal to the missing latest is not recorded, the type is missing at every version" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "$HP" "$HT" ".:example/hist=1.8.0")" run lag-lock
[ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0"}' ] && ! grep -q '^schema pass: latest_not_mirrored ' "$R.out" &&
  [ "$(hmissing)" = '["resource:hist_thing@1.0.0,1.8.0"]' ]
check "lag: a lock version that the mirror lacks is not recorded" "$?"
mirror_away 1.2.0
DEPTH=deep D="$(DEPTH=deep mk "" "$HPF" "$HT" "")" run lag-two-min
[ "$RC" = 0 ] && [ "$(hmissing)" = '["resource:hist_thing@1.0.0,1.2.0,1.8.0"]' ] && [ "$(jq -r '.types["resource:hist_thing"]' "$R/facts/example/hist/1.0.0/index.json")" = page ] &&
  [ ! -e "$R/facts/example/hist/1.0.0/resources/hist_thing.facts" ] && [ "$(dv | jq -c 'has("latest_not_mirrored")')" = true ]
check "lag: a minimum the mirror lacks beside the latest leaves the type page at every version, none kept" "$?"
mirror_back 1.2.0
mirror_away 1.1.0
DEPTH=deep D="$(DEPTH=deep mk "" "head:.:hist=example/hist:>=1.0 base:.:hist=example/hist:>=1.1" "$HT" "")" run lag-two-floor
[ "$RC" = 0 ] && [ "$(hmissing)" = '["resource:hist_thing@1.0.0,1.1.0,1.8.0"]' ] && [ "$(jq -r '.types["resource:hist_thing"]' "$R/facts/example/hist/1.0.0/index.json")" = page ] &&
  [ "$(dv | jq -c 'has("latest_not_mirrored")')" = true ]
check "lag: an old floor the mirror lacks beside the latest leaves the type page at every version" "$?"
mirror_back 1.1.0
# The handoff of a recorded run: the registry's latest, and no schema of it.
HS="$(printf 'ab%.0s' $(seq 20))" DEPTH=deep D="$(DEPTH=deep mk "" "$HPF" "$HT" "")" run lag-handoff
h="$(gzip -dc "$R/handoff/schema-handoff.json.gz" 2> /dev/null)"
[ "$RC" = 0 ] && grep -q '^schema pass: handoff written, ' "$R.out" &&
  [ "$(jq -c '.directories[0].providers[0].versions' <<< "$h")" = '{"latest":"1.8.0","declared_minimum":"1.2.0","old_floor":"1.0.0"}' ] &&
  [ "$(jq -c '[.provider_schemas[] | select(.version == "1.8.0")] | length' <<< "$h")" = 0 ] && [ "$(jq -c '.provider_schemas | length' <<< "$h")" -gt 0 ]
check "lag: the handoff of a recorded run keeps the registry's latest and holds no provider schema of it" "$?"
unset HS
HDEMO="$SITE/mirror/example_hist-v1.8.0"
mkdir -p "$HDEMO" && cp -R "$TMP/hist-away-1.8.0/." "$HDEMO/" && sed 's/^[0-9a-f]/0/' "$TMP/hist-away-1.8.0/SHA256SUMS" > "$HDEMO/SHA256SUMS"
DEPTH=deep D="$(DEPTH=deep mk "" "$HP" "$HT" "")" run lag-checksum
[ "$RC" = 0 ] && grep -q '^schema pass: deep partial checksum, ' "$R.out" && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0"}' ] &&
  ! grep -q '^schema pass: latest_not_mirrored ' "$R.out"
check "lag: a latest the mirror has but that fails its checksum is not recorded" "$?"
rm -rf "$HDEMO"
mirror_back 1.8.0
DEPTH=deep D="$(DEPTH=deep mk "" "$HP" "$HT" "")" run lag-none
[ "$RC" = 0 ] && ! grep -q 'latest_not_mirrored' "$R.out" && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0"}' ]
check "lag: a latest the mirror has is not recorded" "$?"
capped() { # name, sed expression -> a copy of the script in its own directory
  mkdir -p "$TMP/$1" && cp "$REF/schema-facts.jq" "$REF/schema-handoff.jq" "$TMP/$1/" && sed "$2" "$SP" > "$TMP/$1/schema-pass.sh"
}
capped since-m 's/^MAX_SINCE_DOWNLOADS=12$/MAX_SINCE_DOWNLOADS=1/'
SPX="$TMP/since-m/schema-pass.sh" D="$(mk hist_thing "$HP" "$HT" "")" run since-m
[ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha unresolved overflow|since: beta unresolved overflow|since: gamma unresolved overflow|since: gamma.x unresolved overflow|' ] &&
  [ "$(hfetched 1.4.0 1.5.0 1.6.0)" = "1 0 0 " ]
check "introduced: past the bisect downloads per provider, every open path is unresolved overflow, none left out" "$?"
capped since-pv 's/^MAX_PROVIDER_VERSIONS=96$/MAX_PROVIDER_VERSIONS=3/'
SPX="$TMP/since-pv/schema-pass.sh" D="$(mk hist_thing "$HP" "$HT" "")" run since-pv
[ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha unresolved overflow|since: beta unresolved overflow|since: gamma unresolved overflow|since: gamma.x unresolved overflow|' ] &&
  grep -qx 'schema pass: introduced 4 paths, 4 unresolved, 1 bisect downloads' "$R.out"
check "introduced: bisect downloads count toward the 96 provider versions of a run" "$?"
capped since-n 's/^MAX_SINCE_PATHS=16$/MAX_SINCE_PATHS=1/'
SPX="$TMP/since-n/schema-pass.sh" D="$(mk hist_thing "$HP" "$HT" "")" run since-n
[ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: 3 more paths unresolved overflow|' ] &&
  grep -qx 'schema pass: introduced 4 paths, 3 unresolved, 3 bisect downloads' "$R.out"
check "introduced: past the paths per type, the first by name is bisected and the rest are one count line" "$?"
capped since-bytes 's/^MAX_SINCE_BYTES=8192$/MAX_SINCE_BYTES=60/'
SPX="$TMP/since-bytes/schema-pass.sh" D="$(mk hist_thing "$HP" "$HT" "")" run since-bytes
[ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: beta unresolved non_monotone|since: 2 more paths unresolved overflow|' ]
check "introduced: past the section byte cap, no more path lines, one count line for the rest" "$?"
SCHEMA_SINCE_SECONDS=0 D="$(mk hist_thing "$HP" "$HT" "")" run since-late
[ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha unresolved overflow|since: beta unresolved overflow|since: gamma unresolved overflow|since: gamma.x unresolved overflow|' ] &&
  grep -qx 'schema pass: introduced deadline of 0 s passed, open paths unresolved overflow' "$R.out" &&
  [ "$(grep -c '^URL https://github.com/.*example_hist-v.*/SHA256SUMS$' "$R.log")" = 2 ]
check "introduced: past the deadline, every open path is unresolved overflow, no bisect download, and the pass says so" "$?"
D="$(mk hist_many "$HP" ".:resource:hist_many:example/hist" "")" run since-big
fb="$(sed -n 's/^schema pass: focused, .*, 2 sheets, \([0-9]*\) bytes$/\1/p' "$R.out")"
[ "$RC" = 0 ] && [ -n "$fb" ] && [ "$(intro 1.8.0 hist_many | tr '|' '\n' | grep -c '^since: .* 1\.8\.0$')" = 16 ] &&
  [ "$(intro 1.8.0 hist_many | tr '|' '\n' | grep -c '^since: ')" = 17 ] &&
  [ "$(intro 1.8.0 hist_many | tr '|' '\n' | tail -n 1)" = 'since: 584 more paths unresolved overflow' ]
check "introduced: 600 new paths, 16 bisected lines and one count line for the 584 past the paths cap" "$?"
# The section is outside the sheet cap: a copy whose focused byte cap equals the sheets' own
# bytes still passes, though the files with their sections are larger.
capped since-cap "s/^MAX_SHEET_BYTES=49152\$/MAX_SHEET_BYTES=$fb/"
SPX="$TMP/since-cap/schema-pass.sh" D="$(mk hist_many "$HP" ".:resource:hist_many:example/hist" "")" run since-cap
[ "$RC" = 0 ] && grep -q "^schema pass: focused, .*, 2 sheets, $fb bytes\$" "$R.out" &&
  [ "$(cat "$R"/facts/example/hist/*/resources/hist_many.facts | wc -c | tr -d ' ')" -gt "$fb" ]
check "introduced: since lines past the focused byte cap do not escalate; the section is outside the sheet cap" "$?"
# The byte bound with 600 path lines: written since lines are at most 8192 bytes plus the one
# count line of the sheet.
bound() { # -> status 0 when the since lines of hist_many fit the cap plus its count lines
  local s c
  s="$(intro 1.8.0 hist_many | tr '|' '\n' | grep '^since: ' | wc -c | tr -d ' ')"
  c="$(intro 1.8.0 hist_many | tr '|' '\n' | grep -E '^since: [0-9]+ more paths unresolved overflow$' | wc -c | tr -d ' ')"
  [ "$s" -le $((8192 + c)) ] && [ "$c" -gt 0 ]
}
capped since-all 's/^MAX_SINCE_PATHS=16$/MAX_SINCE_PATHS=1000/'
SPX="$TMP/since-all/schema-pass.sh" D="$(mk hist_many "$HP" ".:resource:hist_many:example/hist" "")" run since-all
[ "$RC" = 0 ] && bound && [ "$(intro 1.8.0 hist_many | tr '|' '\n' | grep -c '^since: .* 1\.8\.0$')" -gt 100 ] &&
  grep -qx 'schema pass: introduced 600 paths, [0-9]* unresolved, 3 bisect downloads' "$R.out"
check "introduced: 600 path lines are bounded by 8192 bytes plus one count line" "$?"
DEPTH=deep D="$(DEPTH=deep mk "" "$HP" "$HT" "")" run since-deep
[ "$RC" = 0 ] && grep -qx 'schema pass: deep, mirror modulestf/terraform-schema-mirror, 2 sheets, [0-9]* bytes' "$R.out" &&
  [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: beta unresolved non_monotone|since: gamma 1.6.0|since: gamma.x 1.6.0|' ] &&
  [ "$(jq -c . "$R/facts/missing.json")" = '{"format":1,"reasons":[],"missing":[]}' ]
check "introduced: deep writes the same section, never partial for an unresolved line" "$?"
R="$TMP/run-since-normal"
STUB_LOG="$R.log" SCHEMA_PROVIDERS="$HP" SCHEMA_TYPES="$HT" MODULESTF_SCHEMA_MIRROR=modulestf/terraform-schema-mirror \
  /bin/bash "$SP" "$R/facts" "$R/work" > "$R.out" 2>&1
[ $? = 0 ] && [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: beta unresolved non_monotone|since: gamma 1.6.0|since: gamma.x 1.6.0|' ] &&
  (cd "$R/facts" && sha256 --strict -c files.sha256 > /dev/null)
check "introduced: normal mode writes the same section" "$?"
D="$(mk hist_thing "head:.:hist=example/hist:>=1.0,<1.7" "$HT" ".:example/hist=1.7.0")" run since-same
[ "$RC" = 0 ] && [ ! -e "$R/facts/example/hist/1.6.0/resources/hist_thing.facts" ] &&
  [ "$(jq -c .same_as "$R/facts/example/hist/1.6.0/index.json")" = '{"resource:hist_thing":"1.7.0"}' ] &&
  grep -qx 'versions: 1.6.0 1.7.0' "$R/facts/example/hist/1.7.0/resources/hist_thing.facts" &&
  [ "$(intro 1.7.0)" = 'introduced:|since: alpha 1.5.0|since: gamma 1.6.0|since: gamma.x 1.6.0|' ]
check "introduced: the latest 1.6.0 is same_as 1.7.0, so the section is in the 1.7.0 sheet that holds it" "$?"
grep -qxF 'MAX_SINCE_PATHS=16' "$SP" && grep -qxF 'MAX_SINCE_DOWNLOADS=12' "$SP" && grep -qF 'at most 16 paths per type and 12 bisect downloads per provider' "$DOC" &&
  grep -qxF 'MAX_SINCE_BYTES=8192' "$SP" && grep -qxF 'MAX_SINCE_SECONDS=120' "$SP" && grep -qF 'at most 8192 bytes' "$DOC" && grep -qF '120 seconds' "$DOC"
check "doc: the introduced-version caps match the script" "$?"

# --- Normal mode is unchanged: the same lock-free failure is a page type, exit 0.
R="$TMP/run-normal"
STUB_LOG="$R.log" SCHEMA_PROVIDERS="$PROV" SCHEMA_TYPES=".:resource:demo_broken:example/demo .:resource:demo_thing:example/demo" \
  MODULESTF_SCHEMA_MIRROR=example/mirror /bin/bash "$SP" "$R/facts" "$R/work" > "$R.out" 2>&1
a=$?
[ "$a" = 0 ] && ! grep -q 'escalate' "$R.out" && [ "$(jq -c '.directories["."]["example/demo"]' "$R/facts/versions.json")" = '{"latest":"1.3.0","minimum":"1.2.0"}' ]
check "normal mode: no SCHEMA_DEPTH, no escalation, any owner/name mirror as before" "$?"

# --- The script and its document.
code="$(grep -vE '^[[:space:]]*#' "$SP")"
! grep -qE '(^|[;&|(`]|then|do|\$\()[[:space:]]*(eval|source|terraform|sh -c|bash -c|exec)([[:space:]]|$)' <<< "$code" &&
  ! grep -qE '(^|[;&|]|then|do)[[:space:]]*\.[[:space:]]+["$]' <<< "$code"
check "script: no eval, source, exec, shell -c or terraform call" "$?"
grep -qxF 'TRUSTED_MIRROR="modulestf/terraform-schema-mirror"' "$SP" && grep -qxF 'MAX_SHEETS=16' "$SP" && grep -qxF 'MAX_SHEET_BYTES=49152' "$SP" &&
  grep -qF '`modulestf/terraform-schema-mirror`' "$DOC" && grep -qF 'at most 16 sheets and 49152 bytes' "$DOC"
check "doc: the trust anchor and the caps match the script" "$?"
# A module root below the repository root: the handoff names each directory under it relative
# to it, as the facts engine names its areas, and leaves out the rest; mx shares the root's
# first letter only. The fact sheets keep the repository-relative directories.
PROVR="head:m:demo=example/demo:>=1.2 head:m/a:demo=example/demo:>=1.2 head:mx:demo=example/demo:>=1.2"
TOKR="m:resource:demo_thing:example/demo m/a:resource:demo_thing:example/demo mx:resource:demo_thing:example/demo"
hdirs() { gzip -dc "$R/handoff/schema-handoff.json.gz" 2> /dev/null | jq -c '[.directories[].path]'; }
HS="$(printf 'ab%.0s' $(seq 20))" D="$(mk demo_thing "$PROVR" "$TOKR" "")" run root-none
[ "$RC" = 0 ] && [ "$(hdirs)" = '["m","m/a","mx"]' ]
check "handoff: without a module root, the directories are relative to the repository root" "$?"
HS="$(printf 'ab%.0s' $(seq 20))" HR=m D="$(mk demo_thing "$PROVR" "$TOKR" "")" run root-m
[ "$RC" = 0 ] && grep -qx 'schema pass: handoff written, 2 directories, 0 provider schemas' "$R.out" && [ "$(hdirs)" = '[".","a"]' ] &&
  [ "$(jq -c '.directories | keys' "$R/facts/versions.json")" = '["m","m/a","mx"]' ]
check "handoff: with module root m, the directories are . and a, mx is left out, versions.json is unchanged" "$?"
nbad=0
for bad in . .. m/ /m m/../m 'm n'; do
  HS="$(printf 'ab%.0s' $(seq 20))" HR="$bad" D="$(mk demo_thing "$PROVR" "$TOKR" "")" run "root-bad-$((++nbad))"
  [ "$RC" = 0 ] && grep -qx 'schema pass: no handoff, inputs' "$R.out" && [ ! -e "$R/handoff" ] && [ -f "$R/facts/versions.json" ]
  check "handoff: module root '$bad' gives no handoff, the fact sheets are written" "$?"
done

codes="$(sed -nE "s/^reason_re='\^\((.*)\)\\$'$/\1/p" "$SP" | tr '|' '\n'; grep -oE 'escalate [a-z_]+' "$SP" | cut -d ' ' -f 2)"
miss=""
for c in $codes; do grep -qF "\`${c//_/-}\`" "$DOC" || grep -qF "\`$c\`" "$DOC" || miss="$miss $c"; done
[ -n "$codes" ] && [ -z "$miss" ]
check "doc: every reason the script can escalate with is listed" "$?"
[ -z "$miss" ] || echo "       not listed:$miss"

# --- Negative self-check: each weakened copy of the script must fail the case it weakens.
mutant() { # name, sed expression, case runner (a function), case check (a function)
  local d="$TMP/mut-$1"
  rm -rf "$TMP"/run-m-*
  mkdir -p "$d" && cp "$REF/schema-facts.jq" "$REF/schema-handoff.jq" "$d/" && sed "$2" "$SP" > "$d/schema-pass.sh"
  if cmp -s "$SP" "$d/schema-pass.sh"; then check "self-check: mutation $1 changes the script" 1; return; fi
  SPX="$d/schema-pass.sh" "$3"
  "$4"; [ $? != 0 ]
  check "self-check: mutation $1 is caught" "$?"
}
c_seven() { D="$(mk "$SIX" "$PROV" "$(toks $SIX)" ".:example/demo=1.2.5")" run m-seven; }
k_seven() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate overflow' "$R.out" && [ ! -e "$R/facts" ]; }
c_big() { D="$(mk demo_big "$PROV" ".:resource:demo_big:example/demo" "")" run m-big; }
k_big() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate overflow' "$R.out"; }
c_trust() { MIRROR=example/mirror D="$(mk demo_thing "$PROV" "$TOK" "")" run m-trust; }
k_trust() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate mirror-untrusted' "$R.out"; }
c_lock() { D="$(mk demo_thing "$PROV" "$TOK" ".:example/demo=1.2.5")" run m-lock; }
k_lock() { [ "$RC" = 0 ] && [ -f "$R/facts/example/demo/1.2.5/resources/demo_thing.facts" ]; }
c_filter() { D="$(mk demo_thing "$PROV" "$TOK" "")" run m-filter; }
k_filter() { [ "$RC" = 0 ] && [ "$(jq -c .types "$R/facts/example/demo/1.3.0/index.json")" = '{"resource:demo_thing":"sheet"}' ]; }
c_unbound() { D="$(mk demo_x "$PROV" "$TOK" "")" run m-unbound; }
k_unbound() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate type-unbound' "$R.out"; }
c_miss() { D="$(mk demo_broken "$PROV" ".:resource:demo_broken:example/demo" "")" run m-miss; }
k_miss() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate page' "$R.out"; }
c_fail() { D="$(mk demo_thing "$PROV" "$TOK" ".:example/demo=1.1.0")" run m-fail; }
k_fail() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate not-in-mirror' "$R.out" && [ ! -e "$R/facts" ]; }
c_tok() { D="$(mk demo_thing "head:.:demo=Example/demo:>=1.2" "$TOK" "")" run m-tok; }
k_tok() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate inputs' "$R.out"; }
c_src() { D="$(mk demo_thing "$PROV" "$TOK" "")" run m-src; }
k_src() { [ "$RC" = 0 ] && [ "$(grep -c '^schema pass: source modulestf/terraform-schema-mirror example_demo-v1\.[23]\.0 [0-9a-f]\{64\}$' "$R.out")" = 2 ]; }
mutant sheet-cap 's/^MAX_SHEETS=16$/MAX_SHEETS=160/' c_seven k_seven
mutant byte-cap 's/^MAX_SHEET_BYTES=49152$/MAX_SHEET_BYTES=491520/' c_big k_big
mutant any-mirror 's/^    fail mirror_untrusted$/    :/' c_trust k_trust
mutant no-lock 's/^  awk -v p="\$prov" .\$1 == p { print p, \$2 }. "\$WORK\/locks"$/  :/' c_lock k_lock
mutant all-types 's/(m == "deep" || (\$4 in x))/1/' c_filter k_filter
mutant unbound-ok 's/|| escalate type_unbound$/|| :/' c_unbound k_unbound
mutant page-ok 's/|| escalate page$/|| :/' c_miss k_miss
mutant exit-0 's/rm -rf "\$OUT"; exit 3; }/rm -rf "$OUT"; exit 0; }/' c_fail k_fail
c_unp() { D="$(mk demo_thing "head:.:demo=example/demo:>=1||<2" "$TOK" "")" run m-unp; }
k_unp() { [ "$RC" = 3 ] && grep -qx 'schema pass: escalate constraint-unparsable' "$R.out"; }
mutant reasons-ok 's/^    \[ ! -s "\$WORK\/reasons" \] || escalate .*$/    :/' c_unp k_unp
mutant tokens-dropped 's/^refused_token() { .*$/refused_token() { :; }/' c_tok k_tok
mutant no-source 's/^    echo "schema pass: source .*$/    :/' c_src k_src
c_dup() { D="$(mk demo_lookup "$PROV" "$TOK" ".:example/demo=1.2.5")" run m-dup; }
k_dup() { [ "$RC" = 0 ] && [ "$(sheets)" = "example/demo/1.3.0/data-sources/demo_lookup.facts " ] &&
  grep -qx 'versions: 1.2.0 1.2.5 1.3.0' "$R/facts/example/demo/1.3.0/data-sources/demo_lookup.facts"; }
c_part() { D="$(mk demo_part "$PROV" ".:resource:demo_part:example/demo" ".:example/demo=1.2.5")" run m-part; }
k_part() { [ "$RC" = 0 ] && [ "$(sheets)" = "example/demo/1.2.5/resources/demo_part.facts example/demo/1.3.0/resources/demo_part.facts " ]; }
mutant no-dedupe 's/tail -n +7 /tail -n +1 /' c_dup k_dup
mutant keep-lowest 's/keep="\${vs##\* }"/keep="${vs%% *}"/' c_part k_part
c_deep() { DEPTH=deep D="$(DEPTH=deep mk "" "$PROV" "$DT .:resource:demo_broken:example/demo" ".:example/demo=v9")" run m-deep; }
k_deep() { [ "$RC" = 0 ] && grep -q '^schema pass: deep partial inputs, ' "$R.out" && [ -f "$R/facts/missing.json" ] &&
  [ "$(jq -c '[.missing[].type]' "$R/facts/missing.json")" = '["resource:demo_broken"]' ]; }
c_dlock() { DEPTH=deep D="$(DEPTH=deep mk "" "$PROV" "$DT" ".:example/demo=1.1.0")" run m-dlock; }
k_dlock() { [ "$RC" = 0 ] && [ "$(jq '.missing | length' "$R/facts/missing.json")" = 3 ]; }
mutant deep-escalates 's/elif \[ "\$MODE" = deep \]; then note "\$1"; fi; }/elif [ "$MODE" = deep ]; then escalate "$1"; fi; }/' c_deep k_deep
mutant no-missing 's/^\[ "\$MODE" != deep \] || cp "\$WORK\/missing.json" "\$OUT\/missing.json" || exit 1$/:/' c_deep k_deep
mutant lock-not-same-source 's/      if (s != "sheet" \&\& s != "absent") page = 1$/      s = s/' c_dlock k_dlock
c_hfloor() { HS="$(printf 'ab%.0s' $(seq 20))" D="$(mk demo_thing "$PROV base:.:demo=example/demo:>=1.0" "$TOK" "")" run m-hfloor; }
k_hfloor() { [ "$RC" = 0 ] && [ "$(gzip -dc "$R/handoff/schema-handoff.json.gz" | jq -r '.directories[0].providers[0].versions.old_floor')" = 1.0.0 ] &&
  [ "$(fetched 1.0.0)" = 0 ]; }
mutant focused-handoff-no-base 's/ || \[ -n "\$HANDOFF" \] || continue$/ || continue/' c_hfloor k_hfloor
c_root() { HS="$(printf 'ab%.0s' $(seq 20))" HR=m D="$(mk demo_thing "$PROVR" "$TOKR" "")" run m-root; }
k_root() { [ "$RC" = 0 ] && [ "$(hdirs)" = '[".","a"]' ]; }
c_rootbad() { HS="$(printf 'ab%.0s' $(seq 20))" HR=.. D="$(mk demo_thing "$PROVR" "$TOKR" "")" run m-rootbad; }
k_rootbad() { [ "$RC" = 0 ] && grep -qx 'schema pass: no handoff, inputs' "$R.out" && [ ! -e "$R/handoff" ]; }
mutant root-not-stripped 's/"\$SCHEMA_ROOT"\/\*) hd="\${dir#"\$SCHEMA_ROOT"\/}" ;;$/"$SCHEMA_ROOT"\/*) ;;/' c_root k_root
mutant root-outside-kept 's/^        \*) continue ;;$/        *) ;;/' c_root k_root
mutant root-root-not-dot 's/"\$SCHEMA_ROOT") hd=\. ;;$/"$SCHEMA_ROOT") ;;/' c_root k_root
mutant root-unchecked 's/ || hwhy=inputs$//' c_rootbad k_rootbad
mutant no-floor-none 's/(if \$mode == "deep" and/(if false and/' c_none k_none
mutant floor-none-one-kind 's/IN("null", "no_lower_bound")/IN("null")/' c_nolow k_nolow
mutant focused-floor-sheet 's/ || \[ "\$MODE" = focused \] || floor="\$f"; fi$/ || floor="$f"; fi/' c_hfloor k_hfloor
c_lag() { mirror_away 1.8.0; DEPTH=deep D="$(DEPTH=deep mk "" "$HPF" "$HT" ".:example/hist=1.7.0")" run m-lag; mirror_back 1.8.0; }
k_lag() { [ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.2.0","old_floor":"1.0.0","latest_not_mirrored":"1.8.0"}' ] &&
  [ "$(hmissing)" = '["resource:hist_thing@1.8.0"]' ] && hsheets 1.0.0 1.2.0 1.7.0 && grep -qx 'schema pass: latest_not_mirrored example/hist 1.8.0' "$R.out"; }
c_lagmin() { mirror_away 1.8.0; DEPTH=deep D="$(DEPTH=deep mk "" "head:.:hist=example/hist:>=1.8.0" "$HT" "")" run m-lagmin; mirror_back 1.8.0; }
k_lagmin() { [ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.8.0"}' ] && ! grep -q '^schema pass: latest_not_mirrored ' "$R.out"; }
c_lagfloor() { mirror_away 1.8.0; DEPTH=deep D="$(DEPTH=deep mk "" "$HP base:.:hist=example/hist:>=1.8.0" "$HT" "")" run m-lagfloor; mirror_back 1.8.0; }
k_lagfloor() { [ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0","old_floor":"1.8.0"}' ] && [ "$(hmissing)" = '["resource:hist_thing@1.0.0,1.8.0"]' ]; }
c_laglock() { mirror_away 1.8.0; DEPTH=deep D="$(DEPTH=deep mk "" "$HP" "$HT" ".:example/hist=1.8.0")" run m-laglock; mirror_back 1.8.0; }
k_laglock() { [ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0"}' ] && [ "$(hmissing)" = '["resource:hist_thing@1.0.0,1.8.0"]' ]; }
c_lagsum() { mirror_away 1.8.0; mkdir -p "$HDEMO" && cp -R "$TMP/hist-away-1.8.0/." "$HDEMO/" && sed 's/^[0-9a-f]/0/' "$TMP/hist-away-1.8.0/SHA256SUMS" > "$HDEMO/SHA256SUMS"
  DEPTH=deep D="$(DEPTH=deep mk "" "$HP" "$HT" "")" run m-lagsum; rm -rf "$HDEMO"; mirror_back 1.8.0; }
k_lagsum() { [ "$RC" = 0 ] && [ "$(dv)" = '{"latest":"1.8.0","minimum":"1.0.0"}' ] && ! grep -q '^schema pass: latest_not_mirrored ' "$R.out"; }
mutant lag-unrecorded 's/\.directories\[\$r\[0\]\]\[\$r\[1\]\]\.latest_not_mirrored = \$r\[2\]/.directories[$r[0]][$r[1]].x = $r[2]/' c_lag k_lag
mutant lag-all-versions-page 's/ || (j == 2 \&\& (ds\[i\] " " \$1) in ln)//' c_lag k_lag
c_lagtwo() { mirror_away 1.8.0 1.2.0; DEPTH=deep D="$(DEPTH=deep mk "" "$HPF" "$HT" "")" run m-lagtwo; mirror_back 1.8.0 1.2.0; }
k_lagtwo() { [ "$RC" = 0 ] && [ "$(hmissing)" = '["resource:hist_thing@1.0.0,1.2.0,1.8.0"]' ] && [ "$(jq -r '.types["resource:hist_thing"]' "$R/facts/example/hist/1.0.0/index.json")" = page ]; }
mutant lag-widened 's/ || (j == 2 \&\& (ds\[i\] " " \$1) in ln)/ || ((ds[i] " " $1) in ln)/' c_lagtwo k_lagtwo
mutant lag-missing-dropped 's/^      (\$1 " " \$2) in ln { print k, ln\[\$1 " " \$2\] }$//' c_lag k_lag
mutant lag-for-minimum 's/    \[ "\$latest" != "\$min" \] \&\& \[ "\$latest" != "\$floor" \] || continue/    [ "$latest" != "$floor" ] || continue/' c_lagmin k_lagmin
mutant lag-for-floor 's/    \[ "\$latest" != "\$min" \] \&\& \[ "\$latest" != "\$floor" \] || continue/    [ "$latest" != "$min" ] || continue/' c_lagfloor k_lagfloor
mutant lag-for-lock 's/^    ! awk -v p="\$prov" -v v="\$latest" .*|| continue$/    :/' c_laglock k_laglock
mutant lag-for-any-reason 's/\[ "\$st" = ok \] \&\& grep -qxF "\$prov \$latest" "\$WORK\/nim" || continue/[ "$st" = ok ] || continue/' c_lagsum k_lagsum
c_since() { D="$(mk hist_thing "$HP" "$HT" "")" run m-since; }
k_since() { [ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: beta unresolved non_monotone|since: gamma 1.6.0|since: gamma.x 1.6.0|' ]; }
k_sover() { [ "$RC" = 0 ] && [ "$(grep -c ' unresolved overflow$' "$R/facts/example/hist/1.8.0/resources/hist_thing.facts")" = 4 ]; }
mutant since-no-predecessor 's/ix\[P\[k\]\] - ix\[A\] == 1/1/' c_since k_since
mutant since-monotone-unchecked 's/if (ov\[k, i\] + 0 > P\[k\] + 0) bad = 1$/if (0) bad = 1/' c_since k_since
mutant since-not-written 's/^    { echo; echo "introduced:"; /    { :; /' c_since k_since
c_late() { SCHEMA_SINCE_SECONDS=0 D="$(mk hist_thing "$HP" "$HT" "")" run m-late; }
k_late() { [ "$RC" = 0 ] && grep -qx 'schema pass: introduced deadline of 0 s passed, open paths unresolved overflow' "$R.out" && [ "$(hfetched 1.4.0)" = "0 " ]; }
k_bytes() { [ "$RC" = 0 ] && [ "$(intro)" = 'introduced:|since: alpha 1.5.0|since: beta unresolved non_monotone|since: 2 more paths unresolved overflow|' ]; }
k_bound() { [ "$RC" = 0 ] && bound; }
c_many() { D="$(mk hist_many "$HP" ".:resource:hist_many:example/hist" "")" run m-big; }
k_bigok() { [ "$RC" = 0 ] && grep -q '^schema pass: focused, .*, 2 sheets, ' "$R.out"; }
mutant since-no-deadline 's/ || late=1$/ || :/' c_late k_late
mutant since-bytes-ignored 's/^MAX_SINCE_BYTES=8192$/MAX_SINCE_BYTES=60/; s/ || t + length(l) + 1 > m) {/) {/' c_since k_bytes
mutant since-unbounded 's/^MAX_SINCE_PATHS=16$/MAX_SINCE_PATHS=1000/; s/ || t + length(l) + 1 > m) {/) {/' c_many k_bound
k_many() { [ "$RC" = 0 ] && [ "$(intro 1.8.0 hist_many | tr '|' '\n' | grep -c '^since: ')" = 17 ] &&
  [ "$(intro 1.8.0 hist_many | tr '|' '\n' | tail -n 1)" = 'since: 584 more paths unresolved overflow' ]; }
mutant since-more-written 's/if (\$NF == "more" || shut/if (shut/' c_many k_many
mutant since-counted-in-cap "s/^MAX_SHEET_BYTES=49152\$/MAX_SHEET_BYTES=$fb/;"'s/^    \[ "\$sheets" -le "\$MAX_SHEETS" \] && \[ "\$bytes" -le "\$MAX_SHEET_BYTES" \] || escalate overflow$/    :/; s/^  \[ -z "\$late" \] || echo "schema pass: introduced deadline/  [ "$MODE" != focused ] || [ "$(find "$WORK\/stage" -type f -name "*.facts" -exec cat -- {} + | wc -c)" -le "$MAX_SHEET_BYTES" ] || escalate overflow; [ -z "$late" ] || echo "schema pass: introduced deadline/' c_many k_bigok
c_cache() { rm -rf "$C" "$TMP"/run-m-cache-cold && SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run m-cache-cold && c_tamper m-cache; }
c_pcache() { rm -rf "$C" "$TMP"/run-m-cache-cold && SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run m-cache-cold && c_partial m-cache; }
c_tcache() { rm -rf "$C" "$TMP"/run-m-cache-cold && SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run m-cache-cold && c_trim m-cache; }
c_rcache() { rm -rf "$C" "$TMP"/run-m-cache-cold && SCHEMA_CACHE="$C" D="$(mk hist_thing "$HP" "$HT" "")" run m-cache-cold && c_race m-cache; }
c_dbad() { SCHEMA_CACHE="$TMP/cache-link/." D="$(mk hist_thing "$HP" "$HT" "")" run m-cache-bad; }
c_sbad() { SCHEMA_CACHE="$TMP/cache-sub" D="$(mk hist_thing "$HP" "$HT" "")" run m-cache-bad; }
k_sbad() { k_croot && [ -z "$(find "$TMP/cache-sub/modulestf" -mindepth 1)" ]; }
c_bad() { SCHEMA_CACHE="$TMP/cache-shared" D="$(mk hist_thing "$HP" "$HT" "")" run m-cache-bad; }
k_bad() { k_croot && [ -z "$(find "$TMP/cache-shared" -mindepth 1)" ]; }
mutant cache-unchecked 's/^    if \[ -z "\$r" \]; then/    if :; then/' c_cache k_tamper
mutant cache-no-fallback 's/^    rm -rf "\$e"$/    echo "$r"; return/' c_cache k_tamper
mutant cache-not-stored 's/^  \[ -z "\$e" \] || cache_put "\$e" "\$d" "\$sf"$/  :/' c_cache k_tamper
mutant cache-root-unchecked 's/ && \[ -n "\$(find -H "\$1" -maxdepth 0 .*$/; }/' c_bad k_bad
mutant cache-path-not-physical 's/^physical() { .*$/physical() { :; }/' c_dbad k_croot
mutant cache-concurrent-store 's/ && \[ ! -e "\$1" \] && mv / \&\& mv /; s/^    \[ ! -e "\$1\/\${t##\*\/}" \] || rm -rf "\$1\/\${t##\*\/}"$/    :/' c_rcache k_race
mutant cache-trim-any-directory "s/ ! -name '\.\*' -name '\*_\*-v\[0-9\]\*' / ! -name '.*' /" c_tcache k_trim
mutant cache-trim-fresh-temporary 's/ -mmin +60 / /' c_tcache k_trim
mutant cache-subdirectory-unchecked 's/^      private_dir "\$SCHEMA_CACHE\/\${MODULESTF_SCHEMA_MIRROR%\/\*}" && //' c_sbad k_sbad
mutant cache-partial-used 's/^  rm -f "\$2\/manifest.json" "\$2\/\$3"$/  :/; s/^    \[ "\$f" != SHA256SUMS \] || \[ ! -f "\$d\/\$f" \] || continue/    [ ! -f "$d\/$f" ] || continue/' c_pcache k_partial
mutant cache-untrimmed 's/^    cache_trim; return 0$/    return 0/' c_tcache k_trim
mutant cache-read-not-marked 's/ touch -c "\$e" 2> \/dev\/null;//' c_tcache k_trim
mutant since-overflow-silent 's/^MAX_SINCE_DOWNLOADS=12$/MAX_SINCE_DOWNLOADS=1/; s/{ print p, \$1, "unresolved", \$3 }/{ next }/' c_since k_sover

# The unpacked schema ends in head: a write head could not do is no schema.
mkdir -p "$TMP/headfail"
printf '#!/bin/sh\n[ "$1 $2" != "-c 134217729" ] || { /usr/bin/head "$@"; exit 1; }\nexec /usr/bin/head "$@"\n' > "$TMP/headfail/head"; chmod +x "$TMP/headfail/head"
PATH="$TMP/headfail:$PATH" D="$(mk demo_thing "$PROV" "$TOK" "")" run head-fail
esc "a schema head could not write" json-shape
mkdir -p "$TMP/head-m" && cp "$REF/schema-facts.jq" "$REF/schema-handoff.jq" "$TMP/head-m/" && sed '/^  \[ "\${st\[1\]}" = 0 \] || /d' "$SP" > "$TMP/head-m/schema-pass.sh"
PATH="$TMP/headfail:$PATH" SPX="$TMP/head-m/schema-pass.sh" D="$(mk demo_thing "$PROV" "$TOK" "")" run head-fail-m
check "a schema head could not write: the mutation that ignores head parses and is caught" \
  "$( ! cmp -s "$SP" "$TMP/head-m/schema-pass.sh" && /bin/bash -n "$TMP/head-m/schema-pass.sh" && [ "$RC" = 0 ]; echo $?)"

if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
