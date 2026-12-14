# Pre-release checks

Shell scripts for reviewing what has changed in BTMS repositories between two releases.

| File | Purpose |
| --- | --- |
| [`check-unexpected-commits.sh`](check-unexpected-commits.sh) | Interactive. You paste each repo to check with its from and to tags. It matches the names to `repos.txt` and prints the commits between the tags for each repo. |
| [`git-log-query.sh`](git-log-query.sh) | Queries the git log of a single local repo, with filters and a choice of output formats. `check-unexpected-commits.sh` uses it to run each query. |
| [`repos.txt`](repos.txt) | The list of repositories that `check-unexpected-commits.sh` can check. Pasted names are looked up here. |

## Requirements

- macOS, Linux, or Windows with Git Bash or WSL (see [Running on Windows](#running-on-windows))
- `bash` and `git` (git 2.19 or later, for clones without file contents)
- Read access to the repositories, using your normal git login (SSH key or credential helper). The URLs in `repos.txt` use SSH.

### Running on Windows

The scripts are bash scripts, so they won't run from Command Prompt or PowerShell. Use one of these instead:

- **Git Bash (recommended).** It comes with [Git for Windows](https://git-scm.com/download/win) and includes everything the scripts need. Open Git Bash in this folder and run `./check-unexpected-commits.sh`. It uses the same SSH key as git on your machine.
- **WSL (Windows Subsystem for Linux).** The scripts run the same as on Linux. WSL has its own git and SSH setup, so you need an SSH key set up inside WSL with access to the DEFRA repos.

**Line endings:** the scripts must have Unix line endings, or bash fails with errors such as `$'\r': command not found`. The `.gitattributes` file in this folder makes git check them out that way, even when git is set to convert line endings. If you copied the files some other way (for example, from a zip or after editing them in a Windows editor), convert them back with `sed -i 's/\r$//' *.sh` in Git Bash. `repos.txt` works with either kind of line ending.

**Prompts:** the prompts read from the terminal directly. They work in Git Bash's own window and in Windows Terminal. If they don't appear or don't accept input in an older console, run the script from one of those instead.

## Quick start

```bash
./check-unexpected-commits.sh
```

Paste the repos to check. For each repo, give the repo name, the `From` tag (the current version in Production), and the `To` tag (the version intended for the release), with a blank line after each line. For example:

```text
btms-gateway

0.270.0

0.271.0

trade-imports-processor

0.118.0

0.120.0
```

Then press Enter on two empty lines to finish.

Next, paste the Jira tickets in the release. Any text works, such as a Jira export or a list copied from a release page: every ticket number like `CDMS-123` in it is picked out. Press Enter on two empty lines to finish.

For each repo, the main branch commits after the `From` version, up to and including the `To` version, are printed. Commits whose message doesn't mention any of the tickets are shown in red, with a link to the commit on GitHub.

To get release-notes-style output instead:

```bash
./check-unexpected-commits.sh -- -o markdown --no-merges
```

## check-unexpected-commits.sh

### How it works

1. **Reads `repos.txt`.** Each line holds one repository, as an https URL, an SSH URL, or GitHub shorthand (`DEFRA/btms-gateway`). Blank lines and anything after a `#` are ignored.
2. **Asks you to paste the repos to check, with their tags.** Each repo takes three values, each on its own line: the repo name, then the From tag, then the To tag, with a blank line after each line (see the [Quick start](#quick-start) example). Single blank lines are ignored, so the paste also works without them. Press Enter on two empty lines in a row to finish. Don't put two blank lines in a row inside the paste, because that ends the input early. Spaces around each line and leading list bullets (`- ` or `* `) are ignored.
   - Each repo name is matched to a URL in `repos.txt` by the last part of the URL, ignoring case. For example, `btms-portal-frontend` matches `git@github.com:DEFRA/btms-portal-frontend.git`. You can also paste a full URL or `OWNER/REPO`, because only the last part is used.
   - The script then shows the repos and tag ranges it read, so you can check them.
   - If the number of values isn't a multiple of three, it shows the values it received and asks you to paste again.
   - If a repo name isn't in `repos.txt`, the script lists the names it didn't recognise and the ones that are available. If some of your repos did match, you can carry on with just those. Otherwise you are asked to paste again. To check a repo that isn't listed, add its URL to `repos.txt` first.
   - If you press Enter twice without pasting anything, the script exits.
3. **Clones or updates each chosen repo.** The first time, it clones the repo into `.repo-cache/` without file contents (`git clone --filter=blob:none --no-checkout`). This downloads only the commit history, so it is quick even for large repos. On later runs it fetches the latest commits and tags instead of cloning again.
4. **Checks the tags.** If a pasted From or To tag doesn't exist in the repo (for example, because of a typo), it lists the 10 most recent tags and asks you to enter that tag again. Otherwise it doesn't ask anything. Instead of a tag, you can give a branch or a commit hash.
5. **Asks you to paste the Jira tickets in the release.** Any text works: every `CDMS-` followed by a number is picked out, ignoring case and duplicates. Other text, including tickets from other projects, is ignored. Press Enter on two empty lines to finish.
   - The script lists the tickets it found.
   - If the text contains no `CDMS-` tickets, it asks you to paste again.
   - To skip ticket checking, press Enter twice without pasting anything.
6. **Runs the queries.** It runs `git-log-query.sh` for each repo, passing the tickets with `--tickets`, and prints the results under a header with the repo name and tag range. Commits that mention none of the tickets are shown in red, and each repo ends with a count of them. See [Ticket highlighting](#ticket-highlighting) for how commits are matched to tickets.

The commits shown are those in the To tag that are not in the From tag (`git log FROM..TO`).

### Usage

```text
./check-unexpected-commits.sh [options] [-- <git-log-query.sh options>]

  -c, --config FILE     File listing repo URLs (default: repos.txt next to the script)
  -d, --cache-dir DIR   Where the clones are kept (default: .repo-cache next to the
                        script, or $REPO_CACHE_DIR if set)
  -h, --help            Show help
```

Anything after `--` is passed to `git-log-query.sh` for every repo, so you can apply any of its filters or output formats.

### Examples

```bash
# Commits between two tags for each chosen repo
./check-unexpected-commits.sh

# Markdown list without merge commits, saved to a file
./check-unexpected-commits.sh -- -o markdown --no-merges | tee release-notes.md

# Only commits that mention a Jira ticket, as CSV
./check-unexpected-commits.sh -- -g 'CDMS-[0-9]+' -o csv

# A different repo list and a shared cache location
./check-unexpected-commits.sh -c hotfix-repos.txt -d ~/.cache/btms-repos
```

Using `tee` keeps the prompts on screen and saves the output. The prompts themselves are not written to the file. Because the output then goes to a file rather than straight to the terminal, commits without a ticket are marked `[NO TICKET]` instead of being shown in red.

### Tips

- **Comparing against a branch:** use `origin/main` rather than `main`. The local `main` in the cached clone is not updated when the script fetches, so it would show old history.
- **Cache:** delete `.repo-cache/`, or a single repo's folder in it, to force a fresh clone. `.repo-cache/` is listed in `.gitignore`, so it is never committed.
- **Failures:** if a repo can't be cloned or fetched (for example, no access), the script skips it and carries on with the others.

## git-log-query.sh

Runs `git log` on one local repository with common filters and output formats. You can use it on its own with any local clone.

### Usage

```text
./git-log-query.sh [options] [-- <path>...]

  -r, --repo DIR         Repository to query (default: current directory)
  -f, --from REF         Start ref, not included (e.g. a tag or commit)
  -t, --to REF           End ref, included (default: HEAD)
  -b, --branch NAME      Branch to query (same as --to NAME)
      --all              Search all branches and refs
  -s, --since DATE       Commits after DATE (e.g. "2 weeks ago", 2026-01-01)
  -u, --until DATE       Commits before DATE
  -a, --author PATTERN   Filter by author name or email (regex)
  -g, --grep PATTERN     Filter by commit message (regex, case-insensitive)
  -S, --search STRING    Commits that added or removed STRING in the code
  -n, --limit N          Maximum number of commits
      --no-merges        Leave out merge commits
      --merges           Show only merge commits
      --fetch            Run 'git fetch --all --tags' first
  -o, --format FMT       oneline (default), full, csv, json, markdown, stats
  -T, --tickets LIST     Jira tickets expected in the release; commits that mention
                         none of them are highlighted (see below)
  -h, --help             Show help
```

Paths after `--` limit the results to commits that touched those files or folders.

### Output formats

| Format | Output |
| --- | --- |
| `oneline` | One coloured line per commit: short hash, date, author, subject, tags and branches |
| `full` | Full commit details with a summary of the files changed |
| `csv` | Hash, date, author, email and subject, with a header row |
| `json` | An array of commits with the same fields as CSV, plus the short hash |
| `markdown` | A bulleted list under a heading, suitable for release notes |
| `stats` | Total commits, commits per author, and the 20 most-changed files |

### Ticket highlighting

With `--tickets`, each commit is checked against a list of Jira tickets. The value can be any text: every ticket ID in it (letters, a hyphen, then a number, such as `CDMS-123`) is picked out.

- **What counts as a match:** the commit's full message (subject and body) mentions one of the tickets, ignoring case. This includes merge commits whose branch name contains the ticket, such as `Merge pull request #9 from DEFRA/feature/CDMS-34-foo`. Matches are exact, so `CDMS-12` doesn't match `CDMS-123`.
- **`oneline` and `markdown`:** commits that mention none of the tickets are shown in red, followed by a count. Commits that do mention a ticket look the same as without `--tickets`, with the usual colours in `oneline`. Each unmatched line ends with a link to the commit on GitHub (for example `https://github.com/DEFRA/btms-gateway/commit/<hash>`), so you can open it to see what changed. The link is built from the repo's `origin` remote and is left out for repos that aren't on GitHub. When the output isn't going straight to a terminal (for example, it's piped to `tee` or a file), those lines are marked `[NO TICKET]` instead, so the result is still readable in a file.
- **`csv` and `json`:** a `ticket_found` column is added (`yes`/`no` in CSV, `true`/`false` in JSON).
- **`full` and `stats`:** ticket highlighting isn't applied, and a note says so.

Commits that only mention a ticket in a pull request description, and not in the commit message itself, aren't matched, because git doesn't store pull request descriptions.

### Examples

```bash
# Everything since the last release tag, in the current repo
./git-log-query.sh --from v1.4.0

# Commits between two tags in a cached clone, as markdown
./git-log-query.sh -r .repo-cache/github.com_DEFRA_btms-gateway --from v1.4.0 --to v1.5.0 -o markdown

# Highlight commits that don't mention any of the release's tickets
./git-log-query.sh --from v1.4.0 --tickets "CDMS-101, CDMS-102, CDMS-110"

# Who changed the src folder this year
./git-log-query.sh --since 2026-01-01 -o stats -- src

# Commits that added or removed a config key
./git-log-query.sh -S 'FeatureFlags__' --from v1.4.0
```

In a clone without file contents, `-S`, `full` and `stats` download file contents the first time they need them, so they are slower on the first run. The other options use only the commit history and stay fast.
