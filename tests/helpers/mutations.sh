# Shared by suites that run a named case against mutated shell scripts or jq modules.
check_mutant() { # description, directory of originals, paths to copies
  local name="$1" originals="$2" path file changed=false
  shift 2
  for path in "$@"; do
    file="${path##*/}"
    if [ ! -s "$path" ]; then
      check "self-check: $name (empty mutant: $file)" 1
      return 1
    fi
    cmp -s "$path" "$originals/$file" && continue
    case "$file" in
      *.sh) bash -n "$path" ;;
      *.jq) jq -n -L "${path%/*}" "include \"${file%.jq}\"; empty" ;;
    esac || {
      check "self-check: $name (mutant does not parse: $file)" 1
      return 1
    }
    changed=true
  done
  if [ "$changed" = false ]; then
    check "self-check: $name (unchanged mutant)" 1
    return 1
  fi
}

mutate_files() { # description, Perl substitution, originals directory, copies directory, basenames
  local name="$1" program="$2" originals="$3" copies="$4" file paths=()
  shift 4
  for file in "$@"; do paths+=("$copies/$file"); done
  if ! perl -0pi -e "$program" "${paths[@]}"; then
    check "self-check: $name (mutation command failed)" 1
    return 1
  fi
  check_mutant "$name" "$originals" "${paths[@]}"
}
