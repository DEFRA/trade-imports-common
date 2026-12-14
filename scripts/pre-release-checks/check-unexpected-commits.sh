#!/usr/bin/env bash
#
# check-unexpected-commits.sh - Query git logs across repos. You paste the repos to check
# as three lines each: repo name, from tag, to tag. Each name is matched to a
# URL in the config file by the last part of the URL. For each repo it makes
# (or updates) a clone without file contents. It then asks for the Jira tickets
# in the release and runs git-log-query.sh for each from..to range, showing in
# red the commits that mention none of the tickets.
#
# Usage: ./check-unexpected-commits.sh [-c FILE] [-d DIR] [-- <git-log-query.sh options>]
# Run with -h for full help.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QUERY_SCRIPT="$SCRIPT_DIR/git-log-query.sh"
CONFIG="$SCRIPT_DIR/repos.txt"
CACHE_DIR="${REPO_CACHE_DIR:-$SCRIPT_DIR/.repo-cache}"
QUERY_OPTS=()

usage() {
  cat <<'EOF'
Usage: check-unexpected-commits.sh [options] [-- <git-log-query.sh options>]

Options:
  -c, --config FILE     File listing repo URLs (default: repos.txt next to this script)
  -d, --cache-dir DIR   Where clones are kept (default: .repo-cache next to this
                        script, or $REPO_CACHE_DIR if set)
  -h, --help            Show this help

Anything after '--' is passed to git-log-query.sh for every repo, e.g.:
  ./check-unexpected-commits.sh -- -o markdown --no-merges
  ./check-unexpected-commits.sh -- -g 'BTMS-[0-9]+' -o csv

You are asked to paste the repos to check: for each repo, the repo name, the
from tag (the version currently in Production) and the to tag (the version
being released), with a blank line after each line:

  btms-gateway

  0.270.0

  0.271.0

Single blank lines are ignored. Press Enter on two empty lines to finish.

You are then asked to paste the Jira tickets in the release. Any text works:
every CDMS-<number> in it is picked out. Commits whose message mentions none
of them are shown in red. Press Enter on two empty lines straight away to skip.

Each repo name is matched to a URL in the config file by the last part of the
URL, ignoring case, so "btms-gateway" matches git@github.com:DEFRA/btms-gateway.git.

Config file: one URL per line (https, ssh, or GitHub shorthand OWNER/REPO).
Blank lines and lines starting with # are ignored.
EOF
}

die() { echo "Error: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--config)    CONFIG="${2:?missing value for $1}"; shift 2 ;;
    -d|--cache-dir) CACHE_DIR="${2:?missing value for $1}"; shift 2 ;;
    -h|--help)      usage; exit 0 ;;
    --)             shift; QUERY_OPTS=("$@"); break ;;
    *)              die "Unknown option: $1 (use -h for help)" ;;
  esac
done

command -v git >/dev/null 2>&1 || die "git is not installed"
[[ -x "$QUERY_SCRIPT" ]] || die "Cannot find executable $QUERY_SCRIPT"
[[ -f "$CONFIG" ]] || die "Config file not found: $CONFIG"
[[ -r /dev/tty ]] || die "This script is interactive and needs a terminal"

# Prompts read from the terminal, so they work even if stdin is redirected.
ask() {
  # ask "Question" [default] -> prints answer
  local prompt="$1" default="${2:-}" reply
  if [[ -n "$default" ]]; then
    read -r -p "$prompt [$default]: " reply </dev/tty
    echo "${reply:-$default}"
  else
    read -r -p "$prompt: " reply </dev/tty
    echo "$reply"
  fi
}

ask_yes_no() {
  local reply
  while true; do
    read -r -p "$1 [y/n]: " reply </dev/tty
    case "$reply" in
      [Yy]|[Yy][Ee][Ss]) return 0 ;;
      [Nn]|[Nn][Oo])     return 1 ;;
      *) echo "  Please answer y or n." >&2 ;;
    esac
  done
}

normalise_url() {
  local url="$1"
  if [[ "$url" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    url="https://github.com/$url.git"
  fi
  echo "$url"
}

# Last part of a URL or path, lower-cased, e.g. git@github.com:DEFRA/Foo.git -> foo
repo_name() {
  local name="$1"
  name="${name%/}"
  name="${name%.git}"
  name="${name##*[/:]}"
  echo "$name" | tr '[:upper:]' '[:lower:]'
}

# Turn a URL into a safe cache folder name, e.g. github.com_DEFRA_some-repo
cache_path_for() {
  local name="$1"
  name="${name#*://}"      # strip scheme
  name="${name#*@}"        # strip user@
  name="${name%.git}"
  name="${name//[:\/]/_}"
  echo "$CACHE_DIR/$name"
}

# Clone without file contents, or fetch if already cloned.
sync_repo() {
  local url="$1" dir="$2"
  if [[ -d "$dir/.git" ]]; then
    echo "  Fetching updates..."
    git -C "$dir" fetch --tags --prune --force --quiet origin
  else
    echo "  Cloning (no file contents)..."
    mkdir -p "$CACHE_DIR"
    git clone --filter=blob:none --no-checkout --quiet "$url" "$dir"
  fi
}

ref_exists() {
  git -C "$1" rev-parse --verify --quiet "$2^{commit}" >/dev/null
}

ask_ref() {
  # ask_ref DIR "Label" default -> prints a ref that exists in the repo
  local dir="$1" label="$2" default="$3" ref
  while true; do
    ref="$(ask "  $label" "$default")"
    if [[ -z "$ref" ]]; then
      echo "  A value is required." >&2
    elif ref_exists "$dir" "$ref"; then
      echo "$ref"
      return
    else
      echo "  '$ref' was not found in this repo." >&2
    fi
  done
}

# --- Read the config file -------------------------------------------------

URLS=()
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line//$'\r'/}"                    # drop Windows line endings
  line="${line%%#*}"                        # drop comments
  line="${line#"${line%%[![:space:]]*}"}"   # trim leading whitespace
  line="${line%"${line##*[![:space:]]}"}"   # trim trailing whitespace
  [[ -n "$line" ]] && URLS+=("$(normalise_url "$line")")
done <"$CONFIG"

[[ ${#URLS[@]} -gt 0 ]] || die "No repo URLs found in $CONFIG"

# --- Read the repos and tags to check -------------------------------------
# The paste has three values per repo, each on its own line, usually with a
# blank line after each one:
#   repo name
#   from tag
#   to tag
# Repo names are matched to the config file on the last part of the URL,
# ignoring case, so "btms-gateway" matches git@github.com:DEFRA/btms-gateway.git.
# Full URLs and OWNER/REPO work too, as only the last part is used.

NAMES=()
for url in "${URLS[@]}"; do
  NAMES+=("$(repo_name "$url")")
done

# Reads pasted lines from the terminal until two empty lines in a row (or
# Ctrl-D). Single blank lines are ignored. Prints one trimmed
# line per entry, without any leading list bullet.
read_paste() {
  local line blanks=0
  while IFS= read -r line </dev/tty; do
    line="${line//$'\r'/}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    if [[ -z "$line" ]]; then
      blanks=$((blanks + 1))
      if [[ $blanks -ge 2 ]]; then break; fi
      continue
    fi
    blanks=0
    line="${line#[-*] }"
    echo "$line"
  done
}

while true; do
  echo "Paste the repos to check. For each repo, give the repo name, the from tag"
  echo "(the version currently in Production) and the to tag (the version being"
  echo "released), with a blank line after each line. For example:"
  echo
  echo "  btms-gateway"
  echo
  echo "  0.270.0"
  echo
  echo "  0.271.0"
  echo
  echo "Press Enter on two empty lines to finish."

  ENTRIES=()
  while IFS= read -r entry; do
    ENTRIES+=("$entry")
  done < <(read_paste)

  if [[ ${#ENTRIES[@]} -eq 0 ]]; then
    echo "Nothing entered."
    exit 0
  fi

  if (( ${#ENTRIES[@]} % 3 != 0 )); then
    echo
    echo "Expected 3 values per repo (name, from tag, to tag), but got ${#ENTRIES[@]}:"
    printf '  %s\n' "${ENTRIES[@]}"
    echo "Please paste again."
    echo
    continue
  fi

  SEL_URLS=(); SEL_FROMS=(); SEL_TOS=(); UNKNOWN=()
  for ((i = 0; i < ${#ENTRIES[@]}; i += 3)); do
    name="$(repo_name "${ENTRIES[$i]}")"
    match=""
    for j in "${!NAMES[@]}"; do
      if [[ "${NAMES[$j]}" == "$name" ]]; then match="${URLS[$j]}"; break; fi
    done
    if [[ -z "$match" ]]; then
      UNKNOWN+=("${ENTRIES[$i]}")
    else
      SEL_URLS+=("$match")
      SEL_FROMS+=("${ENTRIES[$((i + 1))]}")
      SEL_TOS+=("${ENTRIES[$((i + 2))]}")
    fi
  done

  if [[ ${#SEL_URLS[@]} -gt 0 ]]; then
    echo
    echo "Repos to check:"
    for i in "${!SEL_URLS[@]}"; do
      printf '  %-34s %s -> %s\n' "$(repo_name "${SEL_URLS[$i]}")" "${SEL_FROMS[$i]}" "${SEL_TOS[$i]}"
    done
  fi

  if [[ ${#UNKNOWN[@]} -eq 0 ]]; then
    break
  fi

  echo
  echo "Not found in $CONFIG:"
  printf '  %s\n' "${UNKNOWN[@]}"
  echo "Available repos:"
  printf '  %s\n' "${NAMES[@]}" | sort
  echo
  if [[ ${#SEL_URLS[@]} -gt 0 ]] && ask_yes_no "Continue with the matched repos only?"; then
    break
  fi
  echo
done

# --- Sync each repo and check the tags ------------------------------------
# A tag that doesn't exist in the repo is asked for again, so a typo doesn't
# stop the whole run.

DIRS=(); FROMS=(); TOS=()
for i in "${!SEL_URLS[@]}"; do
  url="${SEL_URLS[$i]}"; from="${SEL_FROMS[$i]}"; to="${SEL_TOS[$i]}"
  echo
  echo "== $url"
  dir="$(cache_path_for "$url")"
  if ! sync_repo "$url" "$dir"; then
    echo "  Could not clone or fetch this repo; skipping." >&2
    continue
  fi

  if ! ref_exists "$dir" "$from" || ! ref_exists "$dir" "$to"; then
    echo "  Most recent tags:"
    git -C "$dir" tag --sort=-v:refname --sort=-creatordate | head -10 | sed 's/^/    /'
    if ! ref_exists "$dir" "$from"; then
      echo "  From tag '$from' was not found in this repo." >&2
      from="$(ask_ref "$dir" "From tag" "")"
    fi
    if ! ref_exists "$dir" "$to"; then
      echo "  To tag '$to' was not found in this repo." >&2
      to="$(ask_ref "$dir" "To tag" "")"
    fi
  fi

  DIRS+=("$dir"); FROMS+=("$from"); TOS+=("$to")
done

[[ ${#DIRS[@]} -gt 0 ]] || { echo; echo "No repos could be queried."; exit 1; }

# --- Read the Jira tickets in the release ---------------------------------
# Any text can be pasted (a Jira export, release notes, a list); every CDMS-<n>
# in it is picked out. Commits that mention none of them are highlighted.

TICKETS=""
while true; do
  echo
  echo "Paste the Jira tickets in this release. Any text is fine: every ticket"
  echo "number like CDMS-123 in it is picked out. Press Enter on two empty lines"
  echo "to finish. To skip ticket checking, press Enter twice without pasting."

  pasted="$(read_paste)"
  if [[ -z "$pasted" ]]; then
    echo "No tickets entered, so commits won't be checked against tickets."
    break
  fi

  TICKETS="$(printf '%s\n' "$pasted" | grep -oiE 'CDMS-[0-9]+' |
    tr '[:lower:]' '[:upper:]' | awk '!seen[$0]++' || true)"
  if [[ -n "$TICKETS" ]]; then
    echo
    echo "Found $(printf '%s\n' "$TICKETS" | wc -l | tr -d ' ') ticket(s):"
    printf '%s\n' "$TICKETS" | sed 's/^/  /'
    echo "Commits that mention none of these are shown in red."
    break
  fi
  echo "No ticket numbers like CDMS-123 were found in that text. Please paste again."
done

# --- Run the queries ------------------------------------------------------

TICKET_OPTS=()
[[ -n "$TICKETS" ]] && TICKET_OPTS=(--tickets "$TICKETS")

for i in "${!DIRS[@]}"; do
  echo
  echo "################################################################"
  echo "# $(basename "${DIRS[$i]}")  (${FROMS[$i]} -> ${TOS[$i]})"
  echo "################################################################"
  GIT_PAGER=cat "$QUERY_SCRIPT" -r "${DIRS[$i]}" --from "${FROMS[$i]}" --to "${TOS[$i]}" \
    ${TICKET_OPTS[@]+"${TICKET_OPTS[@]}"} ${QUERY_OPTS[@]+"${QUERY_OPTS[@]}"} || echo "  Query failed for ${DIRS[$i]}" >&2
done
