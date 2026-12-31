# Shared by suites that run a named case against mutated shell scripts, jq modules or Perl files.
mutation_shard_init() { # environment variable name, i/N or empty
  local name="$1" setting="$2"
  mutation_index=0 mutation_shard_index=0 mutation_shard_count=1
  case "$setting" in
    "") return 0 ;;
    *[!0-9/]* | /* | */ | */*/* | */0* | 0[0-9]*/*) ;;
    */*)
      if [ "${setting%/*}" -lt "${setting#*/}" ] 2> /dev/null; then
        mutation_shard_index="${setting%/*}"
        mutation_shard_count="${setting#*/}"
        return 0
      fi
      ;;
  esac
  printf 'FAIL %s must be i/N with 0 <= i < N\n' "$name" >&2
  return 1
}

mutation_shard_next() {
  local index="$mutation_index"
  mutation_index=$((mutation_index + 1))
  [ "$((index % mutation_shard_count))" -eq "$mutation_shard_index" ]
}

# Only changed files are parsed. This does not recompile jq callers or catch
# shell errors that occur only at runtime. Bash 3.2 can accept an unterminated
# heredoc under -n.
check_mutant() { # description, directory of originals, paths to copies
  local name="$1" originals="$2" path file compared changed=false
  local parser=()
  shift 2
  for path in "$@"; do
    file="${path##*/}"
    if [ ! -s "$path" ]; then
      printf 'self-check: %s (empty mutant: %s)\n' "$name" "$file" >&2
      return 1
    fi
    case "$file" in
      *.sh) parser=(bash -n "$path") ;;
      *.jq) parser=(jq -n -L "${path%/*}" "include \"${file%.jq}\"; empty") ;;
      *.pl) parser=(perl -c "$path") ;;
      *)
        printf 'self-check: %s (unsupported mutant extension: %s)\n' "$name" "$file" >&2
        return 1
        ;;
    esac
    compared=0
    cmp -s "$path" "$originals/$file" || compared=$?
    case "$compared" in
      0) continue ;;
      1) ;;
      *)
        printf 'self-check: %s (cannot compare mutant: %s)\n' "$name" "$file" >&2
        return 1
        ;;
    esac
    "${parser[@]}" || {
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

mutation_control() { # description, case function and its arguments
  local control_name="$1" control_key control_before="$fails" control_status
  shift
  # Cached results assume equivalent fixtures on each invocation. Pass changed
  # fixture inputs as distinct arguments so the case is checked again.
  # Bash 3.2 has no associative arrays. %q keeps each invocation on one line.
  printf -v control_key '%q ' "$@"
  case "${mutation_controls_passed-}" in *$'\n'"$control_key"$'\n'*) return 0 ;; esac
  case "${mutation_controls_failed-}" in *$'\n'"$control_key"$'\n'*) return 1 ;; esac
  # Run in this shell so the case advances counters for fresh fixture paths.
  "$@" > "$TMP/mutation-control.log" 2>&1
  control_status=$?
  if [ "$control_status" = 0 ] && [ "$fails" = "$control_before" ]; then
    mutation_controls_passed="${mutation_controls_passed-}"$'\n'"$control_key"$'\n'
    return 0
  fi
  fails="$control_before"
  mutation_controls_failed="${mutation_controls_failed-}"$'\n'"$control_key"$'\n'
  check "self-check: $control_name (original case $1 failed)" 1
  cat "$TMP/mutation-control.log" >&2
  return 1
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
