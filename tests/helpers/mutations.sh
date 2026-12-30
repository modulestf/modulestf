# Shared by suites that run a named case against mutated shell scripts or jq modules.
# Only changed files are parsed. This does not recompile jq callers or catch
# shell errors that occur only at runtime.
check_mutant() { # description, directory of originals, paths to copies
  local name="$1" originals="$2" path file changed=false
  shift 2
  for path in "$@"; do
    file="${path##*/}"
    if [ ! -s "$path" ]; then
      printf 'self-check: %s (empty mutant: %s)\n' "$name" "$file" >&2
      return 1
    fi
    cmp -s "$path" "$originals/$file" && continue
    case "$file" in
      *.sh) bash -n "$path" ;;
      *.jq) jq -n -L "${path%/*}" "include \"${file%.jq}\"; empty" ;;
    esac || {
      printf 'self-check: %s (mutant does not parse: %s)\n' "$name" "$file" >&2
      return 1
    }
    changed=true
  done
  if [ "$changed" = false ]; then
    printf 'self-check: %s (unchanged mutant)\n' "$name" >&2
    return 1
  fi
}

mutate_files() { # description, Perl substitution, originals directory, copies directory, basenames
  local name="$1" program="$2" originals="$3" copies="$4" file paths=()
  shift 4
  for file in "$@"; do paths+=("$copies/$file"); done
  if ! perl -Mstrict -Mwarnings=FATAL,all -0pi -e "$program" "${paths[@]}"; then
    printf 'self-check: %s (mutation command failed)\n' "$name" >&2
    return 1
  fi
  check_mutant "$name" "$originals" "${paths[@]}"
}
