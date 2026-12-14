#!/usr/bin/env bash
#
# git-log-query.sh - Query git logs with common filters.
#
# Usage: ./git-log-query.sh [options] [-- <path>...]
# Run with -h for full help.

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: git-log-query.sh [options] [-- <path>...]

Options:
  -r, --repo DIR         Repository to query (default: current directory)
  -f, --from REF         Start ref (exclusive), e.g. a tag or commit
  -t, --to REF           End ref (inclusive) (default: HEAD)
  -s, --since DATE       Commits after DATE (e.g. "2 weeks ago", 2026-01-01)
  -u, --until DATE       Commits before DATE
  -a, --author PATTERN   Filter by author name/email (regex)
  -g, --grep PATTERN     Filter by commit message (regex, case-insensitive)
  -S, --search STRING    Commits that add/remove STRING in the code (pickaxe)
  -b, --branch NAME      Branch to query (shortcut for --to NAME)
  -n, --limit N          Max number of commits
      --all              Search all branches and refs
      --no-merges        Exclude merge commits
      --merges           Only merge commits
      --fetch            Run 'git fetch --all --tags' first
  -o, --format FMT       Output: oneline (default), full, csv, json, markdown, stats
  -T, --tickets LIST     Jira tickets expected in this release, e.g. "CDMS-12 CDMS-345".
                         Any text is accepted; ticket IDs (ABC-123) are picked out
                         of it. Commits whose message mentions none of them are
                         shown in red (oneline, markdown), or marked [NO TICKET]
                         when output isn't a terminal, with a link to the commit
                         on GitHub. csv and json get a ticket_found column instead.
  -h, --help             Show this help

Any arguments after '--' restrict the log to those paths.

Examples:
  # Everything since the last release tag
  git-log-query.sh --from v1.4.0

  # Commits between two tags as markdown release notes
  git-log-query.sh --from v1.4.0 --to v1.5.0 --no-merges -o markdown

  # Jira ticket references in the last month, as CSV
  git-log-query.sh --since "1 month ago" --grep 'BTMS-[0-9]+' -o csv

  # Highlight commits that don't mention a ticket in the release
  git-log-query.sh --from v1.4.0 --tickets "CDMS-101, CDMS-102"

  # Who changed a folder on main this year
  git-log-query.sh -b main --since 2026-01-01 -o stats -- src/api
EOF
}

die() { echo "Error: $*" >&2; exit 1; }

REPO="."
FROM=""
TO="HEAD"
SINCE=""
UNTIL=""
AUTHOR=""
GREP=""
SEARCH=""
LIMIT=""
ALL=false
MERGES=""
FETCH=false
FORMAT="oneline"
TICKETS=""
PATHS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -r|--repo)    REPO="${2:?missing value for $1}"; shift 2 ;;
    -f|--from)    FROM="${2:?missing value for $1}"; shift 2 ;;
    -t|--to|-b|--branch) TO="${2:?missing value for $1}"; shift 2 ;;
    -s|--since)   SINCE="${2:?missing value for $1}"; shift 2 ;;
    -u|--until)   UNTIL="${2:?missing value for $1}"; shift 2 ;;
    -a|--author)  AUTHOR="${2:?missing value for $1}"; shift 2 ;;
    -g|--grep)    GREP="${2:?missing value for $1}"; shift 2 ;;
    -S|--search)  SEARCH="${2:?missing value for $1}"; shift 2 ;;
    -n|--limit)   LIMIT="${2:?missing value for $1}"; shift 2 ;;
    -o|--format)  FORMAT="${2:?missing value for $1}"; shift 2 ;;
    -T|--tickets) TICKETS="${2?missing value for $1}"; shift 2 ;;
    --all)        ALL=true; shift ;;
    --no-merges)  MERGES="--no-merges"; shift ;;
    --merges)     MERGES="--merges"; shift ;;
    --fetch)      FETCH=true; shift ;;
    -h|--help)    usage; exit 0 ;;
    --)           shift; PATHS=("$@"); break ;;
    *)            die "Unknown option: $1 (use -h for help)" ;;
  esac
done

command -v git >/dev/null 2>&1 || die "git is not installed"
git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || die "'$REPO' is not a git repository"

if $FETCH; then
  git -C "$REPO" fetch --all --tags --quiet
fi

# Validate refs early for a clearer error message.
if [[ -n "$FROM" ]]; then
  git -C "$REPO" rev-parse --verify --quiet "$FROM^{commit}" >/dev/null || die "Unknown ref: $FROM"
fi
if ! $ALL; then
  git -C "$REPO" rev-parse --verify --quiet "$TO^{commit}" >/dev/null || die "Unknown ref: $TO"
fi
if [[ -n "$LIMIT" && ! "$LIMIT" =~ ^[0-9]+$ ]]; then
  die "--limit must be a number"
fi

# Build the git log arguments.
ARGS=()
[[ -n "$SINCE"  ]] && ARGS+=("--since=$SINCE")
[[ -n "$UNTIL"  ]] && ARGS+=("--until=$UNTIL")
[[ -n "$AUTHOR" ]] && ARGS+=("--author=$AUTHOR")
[[ -n "$GREP"   ]] && ARGS+=("--grep=$GREP" "--regexp-ignore-case" "--extended-regexp")
[[ -n "$SEARCH" ]] && ARGS+=("-S$SEARCH")
[[ -n "$LIMIT"  ]] && ARGS+=("--max-count=$LIMIT")
[[ -n "$MERGES" ]] && ARGS+=("$MERGES")

if $ALL; then
  ARGS+=("--all")
elif [[ -n "$FROM" ]]; then
  ARGS+=("$FROM..$TO")
else
  ARGS+=("$TO")
fi

run_log() {
  if [[ ${#PATHS[@]} -gt 0 ]]; then
    git -C "$REPO" log "${ARGS[@]}" "$@" -- "${PATHS[@]}"
  else
    git -C "$REPO" log "${ARGS[@]}" "$@"
  fi
}

# Field/record separators unlikely to appear in commit data.
FS=$'\x1f'

# --- Ticket highlighting ----------------------------------------------------
# TICKET_RE matches any of the given ticket IDs, not followed by another digit,
# so CDMS-12 doesn't match CDMS-123. MATCHED holds the hashes of the commits
# whose full message (subject or body) mentions one of them.

TICKET_RE=""
MATCHED=" "
if [[ -n "$TICKETS" ]]; then
  ids="$(printf '%s\n' "$TICKETS" | grep -oE '[A-Za-z][A-Za-z0-9]*-[0-9]+' |
    tr '[:lower:]' '[:upper:]' | sort -u | paste -sd'|' - || true)"
  [[ -n "$ids" ]] || die "No ticket IDs (like CDMS-123) found in --tickets"
  TICKET_RE="($ids)([^0-9]|\$)"
  MATCHED=" $(run_log --all-match --regexp-ignore-case --extended-regexp \
    --grep="$TICKET_RE" --pretty=tformat:%H | tr '\n' ' ') "
  case "$FORMAT" in
    full|stats) echo "Note: --tickets has no effect with the $FORMAT format." >&2 ;;
  esac
fi

has_ticket() { [[ "$MATCHED" == *" $1 "* ]]; }

# GitHub web address of the repo, from its origin remote, e.g.
# git@github.com:DEFRA/btms-gateway.git -> https://github.com/DEFRA/btms-gateway
# Empty if the remote isn't on GitHub.
github_url() {
  local u
  u="$(git -C "$REPO" remote get-url origin 2>/dev/null)" || return 0
  case "$u" in
    git@github.com:*)        u="https://github.com/${u#git@github.com:}" ;;
    ssh://git@github.com/*)  u="https://github.com/${u#ssh://git@github.com/}" ;;
    https://*@github.com/*)  u="https://github.com/${u#*@github.com/}" ;;
    https://github.com/*|http://github.com/*) u="https://github.com/${u#*://github.com/}" ;;
    *) return 0 ;;
  esac
  u="${u%/}"
  echo "${u%.git}"
}
GITHUB_URL=""
[[ -n "$TICKET_RE" ]] && GITHUB_URL="$(github_url)"

if [[ -t 1 ]]; then
  RED=$'\033[31m'; RESET=$'\033[0m'; USE_COLOR=true
else
  RED=""; RESET=""; USE_COLOR=false
fi

# Reads "hash<FS>prefix<FS>text[<FS>plain]" lines and prints "prefix text".
# Commits that mention a ticket keep their normal (possibly coloured) text.
# Commits that mention none are shown in red using the plain version of the
# text (so its own colours don't override the red), or marked [NO TICKET]
# when not writing to a terminal. If the repo is on GitHub, a link to the
# commit is added to the end of those lines. Ends with a count.
highlight_lines() {
  local hash prefix text plain total=0 missing=0
  while IFS="$FS" read -r hash prefix text plain; do
    total=$((total + 1))
    [[ -n "$plain" ]] || plain="$text"
    if has_ticket "$hash"; then
      printf '%s%s\n' "$prefix" "$text"
    else
      missing=$((missing + 1))
      [[ -n "$GITHUB_URL" ]] && plain+="  $GITHUB_URL/commit/$hash"
      if $USE_COLOR; then
        printf '%s%s%s%s\n' "$RED" "$prefix" "$plain" "$RESET"
      else
        printf '%s[NO TICKET] %s\n' "$prefix" "$plain"
      fi
    fi
  done
  echo
  printf '%s of %s commits mention none of the tickets.\n' "$missing" "$total"
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\r'/}"
  printf '%s' "$s"
}

csv_escape() {
  local s="${1//\"/\"\"}"
  printf '"%s"' "$s"
}

case "$FORMAT" in
  oneline)
    if [[ -n "$TICKET_RE" ]]; then
      $USE_COLOR && color=always || color=never
      run_log --date=short --color="$color" \
        --pretty=tformat:"%H${FS}${FS}%C(yellow)%h%Creset %C(cyan)%ad%Creset %C(green)%<(20,trunc)%an%Creset %s%C(auto)%d%Creset${FS}%h %ad %<(20,trunc)%an %s%d" |
        highlight_lines
    else
      run_log --date=short --pretty=format:'%C(yellow)%h%Creset %C(cyan)%ad%Creset %C(green)%<(20,trunc)%an%Creset %s%C(auto)%d%Creset' --color=auto
      echo
    fi
    ;;

  full)
    run_log --date=iso --stat
    ;;

  csv)
    header='"hash","date","author","email","subject"'
    [[ -n "$TICKET_RE" ]] && header+=',"ticket_found"'
    echo "$header"
    run_log --date=iso-strict --pretty=tformat:"%H${FS}%ad${FS}%an${FS}%ae${FS}%s" |
      while IFS="$FS" read -r hash date author email subject; do
        row="$(csv_escape "$hash"),$(csv_escape "$date"),$(csv_escape "$author"),$(csv_escape "$email"),$(csv_escape "$subject")"
        if [[ -n "$TICKET_RE" ]]; then
          if has_ticket "$hash"; then row+=',"yes"'; else row+=',"no"'; fi
        fi
        printf '%s\n' "$row"
      done
    ;;

  json)
    echo "["
    first=true
    run_log --date=iso-strict --pretty=tformat:"%H${FS}%h${FS}%ad${FS}%an${FS}%ae${FS}%s" |
      while IFS="$FS" read -r hash short date author email subject; do
        $first || echo ","
        first=false
        extra=""
        if [[ -n "$TICKET_RE" ]]; then
          if has_ticket "$hash"; then extra=',"ticket_found":true'; else extra=',"ticket_found":false'; fi
        fi
        printf '  {"hash":"%s","short":"%s","date":"%s","author":"%s","email":"%s","subject":"%s"%s}' \
          "$hash" "$short" "$date" \
          "$(json_escape "$author")" "$(json_escape "$email")" "$(json_escape "$subject")" "$extra"
      done
    echo
    echo "]"
    ;;

  markdown)
    range_desc="${FROM:+$FROM..}$TO"
    $ALL && range_desc="all refs"
    echo "## Changes ($range_desc)"
    echo
    if [[ -n "$TICKET_RE" ]]; then
      run_log --date=short --pretty=tformat:"%H${FS}- ${FS}%s (\`%h\`, %an, %ad)" | highlight_lines
    else
      run_log --date=short --pretty=format:'- %s (`%h`, %an, %ad)'
      echo
    fi
    ;;

  stats)
    total=$(run_log --pretty=format:'%H' | grep -c . || true)
    echo "Total commits: $total"
    echo
    echo "Commits by author:"
    run_log --pretty=format:'%an' | sort | uniq -c | sort -rn
    echo
    echo "Most changed files:"
    run_log --pretty=format: --name-only | grep -v '^$' | sort | uniq -c | sort -rn | head -20
    ;;

  *)
    die "Unknown format: $FORMAT (oneline|full|csv|json|markdown|stats)"
    ;;
esac
