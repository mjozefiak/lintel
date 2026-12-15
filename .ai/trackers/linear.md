# Tracker provider: Linear issues + GitHub pull requests

This is the split-provider implementation of the tracker operations contract for teams that keep issues in Linear and source code on GitHub. Issue operations use [`schpet/linear-cli`](https://github.com/schpet/linear-cli); repository, pull-request, review, CI, and PR-label operations delegate to the companion `.ai/trackers/github.md` descriptor.

## CLI version

This copy is written for **linear-cli 4.2.2** (the version installed on the owner's Mac, `/opt/homebrew/bin/linear`), adapted from the shipped `om-setup-agent-pipeline` descriptor, which targets 2.4+. Changes, each checked against `linear <command> --help` and read-only output:

- `linear auth` has no `status` subcommand: **auth-check** uses `linear auth whoami` (the GitHub half of the same function stays).
- `linear issue create` has no flag for non-interactive mode under the old name: autonomous runs pass the global `--no-input` ("never prompt; fail instead when a required value is missing") and `-y, --yes` (only skips the confirmation).
- `linear label list --all` is not a documented flag (it only works as an abbreviation): use `--team` (team plus workspace labels) or `--all-teams`. Its JSON is a plain array of `{id,name,description,color,team}`, not `{nodes:[…]}`; a workspace label has `team: null`.
- `linear issue view --json` returns `labels` and `comments` as plain arrays, not `{nodes:[…]}`, and names the identifier `identifier` (there is no `id`).
- `linear issue query` rejects a limit of zero: use `--limit all`. An undocumented all-states flag is accepted but not relied on, so "any state" lists the state types and `Duplicate` explicitly.
- `--assignee self` is replaced by the documented `@me`.
- `linear api` exits 0 on a non-paginated GraphQL error and prints `{"errors":…,"data":null}`; with `--paginate` it exits non-zero. Every GraphQL read below goes through `linear_graphql`, which rejects a failed CLI, an empty answer and any `errors` entry.
- `linear issue comment list --json --limit all` exists, but its fields are unverified (no comments existed to read), so comment reads keep the explicit GraphQL query.

At runtime, `om-setup-agent-pipeline` installs both files and sets `"tracker": "linear"`. The repository's copies are authoritative: teams may add flags or project conventions without editing installed skills.

## Prerequisites

- Install the `linear` CLI from its upstream releases or package instructions (Homebrew: `/opt/homebrew/bin/linear`), then authenticate with `linear auth login` (OAuth). Prefer the native keyring; `LINEAR_API_KEY` is the CI fallback. Never commit an API key to `.linear.toml`.
- Lintel's team is `LIN` in the workspace `lintelapp` (`.linear.toml` at the repository root holds `workspace`, `team_id` and `issue_sort`, no secret; validate it with `linear config check`; `linear team id` prints the configured team). Elsewhere run `linear config`, or set `LINEAR_TEAM_ID` to a Linear team key. Reads default to the configured team; a cross-team read is opt-in (`--all-teams`), and mutations need an explicit issue identifier or team.
- Install and authenticate the `gh` CLI, and keep the companion `.ai/trackers/github.md` descriptor. Pull-request and CI operations fail loudly when either is missing.
- This descriptor is verified against `linear` 4.2.2 and requires at least that command surface (`issue update --add-label` / `--remove-label`, the global `--no-input`, `issue create --yes`, `auth whoami`, `label list --team`). The **auth-check** operation verifies availability, authentication, and the required command surface before mutating tracker state.
- Shell snippets are Bash (they use arrays; macOS `/bin/bash` 3.2 is enough). Placeholders in angle brackets or `$UPPER_CASE` are data: pass them as quoted variables, never splice them into the command text.

## Conventions

- **Identifiers.** Linear issue identifiers are the team key plus a number: `LIN-123`. The key goes in branch names and PR bodies as text. The installed `om-*` skills recognise an issue only as a bare number, `#number` or **a tracker issue URL**, and treat anything else (`LIN-123` included) as a free-form brief, which files a new issue. So every `om-*` skill is given the **Linear issue URL** (`https://linear.app/lintelapp/issue/LIN-123/...`), never a bare `LIN-123`. A skill that builds a branch name or a chaining line from a number (`Issue: #<number>`, `Refs #{issueId}`) still cannot carry the key: the author writes the `LIN-123` text into the branch name and the PR body by hand. `SDLC.md` lists the known gaps.
- GitHub does not close Linear issues from `Fixes LIN-123`. The PR body names every issue the PR fixes with a closing keyword and the key on its own (`Fixes LIN-123`); after the merge the merging agent runs **reconcile-merged-pr** (which calls **close-issue** with the merged PR URL). `om-close-fixed-issues` matches `#N` only and cannot see Linear keys; no automation is claimed.
- `{repo}` means a Linear team key for issue creation/search and `owner/name` for delegated GitHub operations. When omitted, issue commands use `LINEAR_TEAM_ID` or the team in `.linear.toml`; GitHub commands infer the repository from the checkout.
- Linear has no pull-request object. Drafts, reviews, mergeability, CI status, and PR labels are GitHub concepts and always delegate to `.ai/trackers/github.md`.
- **Item kind.** Operations on comments are shared by issues (Linear) and PR conversations (GitHub). `linear_item_kind` below decides which provider answers: a Linear key or URL is an `issue`, a number, `#number` or a GitHub URL is a `pr`, anything else is rejected. Never send a GitHub comment id to a Linear command or the reverse.
- The issue claim signals are: assignee = the Linear automation user, the `in-progress` issue label (it exists in team `LIN`; keep it mandatory, as the claim protocol requires), and a `🤖`-prefixed timestamped comment. All three are readable: `linear issue view <id> --json --no-download` returns labels, state and a bounded comment list, and **list-issue-comments** returns the complete history.
- Use file flags for multi-line Markdown: `--description-file` for descriptions and `--body-file` for comments. Add `--no-input --yes` to issue creation so autonomous runs never wait for a prompt or a confirmation (a missing required value then fails the command).
- Mutations are read back with `linear issue view <id> --json --no-download` when a later decision depends on success.
- **Lintel statuses** (team `LIN`; `linear team states` lists them): `Backlog` = an idea, not decided; `Needs decision` (a backlog-type status) = waits for the owner's **choice**, with the options and a recommendation in the issue; `Todo` = specified enough, an agent may take it; `In Progress` and `In Review` = being worked on; `Done`, `Canceled` and `Duplicate` are closed. They replace the GitHub `state:idea`, `state:needs-decision` and `state:agent-ready` labels. A status is set with `linear issue update <id> --state "<name>"`.
- **Lintel issue labels:** `type:bug`, `type:feature`, `type:chore`, `area:dictation`, `area:meetings`, `area:notes`, `area:app`, `area:web`, `in-progress` (the claim) and `owner-action` (the ticket waits for the owner's **work**: a measurement, a manual test, data only the owner has; such a ticket is also assigned to the owner, unlike `Needs decision`, which waits for a choice). `risk-low`, `risk-medium` and `risk-high` exist in Linear but are for PRs only: `apply_issue_label` skips them, as the GitHub descriptor does. `do-not-close` and `cez-autofix` do **not** exist (owner decision of 2026-12-15): the guards skip them and never create them. The workspace labels `Bug`, `Feature` and `Improvement` are Linear's defaults and are not used.
- **Repository process rules** (`SDLC.md`; the PR-side ones are in the Conventions of `.ai/trackers/github.md` and apply unchanged):
  - **Priority is not a label and not a GitHub milestone.** `priority-*` names are a no-op in the guards below. Order comes from Linear: the project (project `Później` = later), the priority field and the weekly cycle; work inside a project is grouped with project milestones, not parent tickets. **set-milestone** is `UNSUPPORTED` for issues.
  - **Categories are the `type:*` labels.** The guards map the upstream category names a skill passes (`bug`, `feature`, `refactor`, `documentation`, `dependencies`) onto them.
  - **Review nits are never filed as issues.** Only a real bug becomes a new issue (`type:bug` + `area:*`). A flaky test is a checklist line in the "Flaky tests" umbrella issue, which is GitHub `#240` until it is migrated (do not invent a `LIN-` number for it).
  - **No label-rationale prose.** A step that posts a comment explaining why labels were applied posts only its marker line.
  - **Ticket format:** see "Linear ticket format" in `SDLC.md`.

## Label guards

Linear labels can be workspace-wide or team-scoped. The guard looks at the team's labels plus the workspace labels (`linear label list --team`), so a label that exists only in another team is not a match. A lookup that fails is an error, never "label missing"; a label that is really absent is skipped and logged, not created during ordinary work.

```bash
# Upstream category names -> this repository's labels. Prints nothing for a label that issues do
# not carry (priority-*, risk-*); every other name passes through unchanged.
resolve_issue_label() {
  case "$1" in
    bug)                                 printf '%s' 'type:bug' ;;
    feature|enhancement)                 printf '%s' 'type:feature' ;;
    refactor|documentation|dependencies) printf '%s' 'type:chore' ;;
    priority-*|risk-*)                   ;;
    *)                                   printf '%s' "$1" ;;
  esac
}

# 0 = label exists, 1 = label is absent, 2 = the lookup itself failed.
linear_issue_label_exists() {
  local json
  json=$(linear label list --team "$(linear team id)" --json) || return 2
  printf '%s' "$json" | jq -e 'type == "array"' >/dev/null || return 2
  printf '%s' "$json" | jq -e --arg label "$1" 'any(.[]; .name == $label)' >/dev/null
  case $? in 0) return 0 ;; 1) return 1 ;; *) return 2 ;; esac
}

# $1 = label, $2 = issue key. Fails when a mutation or the read-back fails.
apply_issue_label() {
  local label rc
  if [ "$LABELS_ENABLED" != "true" ]; then return 0; fi
  label=$(resolve_issue_label "$1")
  if [ -z "$label" ]; then
    echo "Skipping label '$1' (not used on issues, see Conventions)"
    return 0
  fi
  linear_issue_label_exists "$label"; rc=$?
  case $rc in
    0) ;;
    1) echo "Skipping Linear label '$label' (not defined in team $(linear team id))"; return 0 ;;
    *) echo "Could not read the Linear labels; '$label' not applied" >&2; return 1 ;;
  esac
  linear issue update "$2" --add-label "$label" >/dev/null || return 1
  linear issue view "$2" --json --no-download \
    | jq -e --arg label "$label" 'any(.labels[]; .name == $label)' >/dev/null
}

# $1 = label, $2 = issue key. A label that does not exist cannot be on the issue.
remove_issue_label() {
  local label rc
  if [ "$LABELS_ENABLED" != "true" ]; then return 0; fi
  label=$(resolve_issue_label "$1")
  [ -n "$label" ] || return 0
  linear_issue_label_exists "$label"; rc=$?
  case $rc in
    0) ;;
    1) return 0 ;;
    *) echo "Could not read the Linear labels; '$label' not removed" >&2; return 1 ;;
  esac
  linear issue update "$2" --remove-label "$label" >/dev/null || return 1
  linear issue view "$2" --json --no-download \
    | jq -e --arg label "$label" 'all(.labels[]; .name != $label)' >/dev/null
}
```

PR label helpers (`label_exists`, `apply_label`, `remove_label`, and `set_pipeline_label`) execute exactly as defined in `.ai/trackers/github.md`. Setup's **list-labels** and **ensure-label-taxonomy** operations provision the GitHub PR taxonomy. Linear issue labels are team-owned and already exist (see Conventions); `do-not-close` and `cez-autofix` are deliberately absent, so the guard skips them.

## Shared helpers

```bash
# Run a GraphQL document read from stdin. "$@" = extra `linear api` arguments
# (--variable, --paginate). Prints the CLI's output only when the CLI succeeded, printed at
# least one JSON value and no value carries a GraphQL `errors` entry.
linear_graphql() {
  local out
  out=$(linear api "$@") || { echo "linear api failed" >&2; return 1; }
  printf '%s' "$out" | jq -es '
    if length == 0 then error("empty Linear response")
    elif any(.[]; type == "object" and ((.errors // []) | length > 0)) then error("Linear GraphQL error")
    else . end' >/dev/null || { echo "Linear returned an error" >&2; return 1; }
  printf '%s\n' "$out"
}

# issue | pr | unknown, from an item reference (a comment-bearing item).
linear_item_kind() {
  if printf '%s' "$1" | grep -Eq '^([A-Z][A-Z0-9]*-[0-9]+|https://linear\.app/[a-z0-9-]+/issue/[A-Z][A-Z0-9]*-[0-9]+(/[A-Za-z0-9._-]*)?)$'; then echo issue
  elif printf '%s' "$1" | grep -Eq '^(#?[0-9]+|https://github\.com/[^/]+/[^/]+/(pull|issues)/[0-9]+)$'; then echo pr
  else echo unknown; fi
}

# The issue key (LIN-123) from a key or a Linear issue URL.
linear_issue_key() { printf '%s' "$1" | grep -Eo '[A-Z][A-Z0-9]*-[0-9]+' | head -n 1; }

# issue | pr | unknown, from a comment id: Linear comment ids are UUIDs, GitHub's are numbers.
linear_comment_kind() {
  case "$1" in
    *[!0-9]*) printf '%s' "$1" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' && echo issue || echo unknown ;;
    '') echo unknown ;;
    *) echo pr ;;
  esac
}
```

## Operations

### Identity and repository

#### auth-check

Verify both halves before a batch run:

```bash
linear_tracker_auth_check() {
  command -v linear >/dev/null || {
    echo "linear CLI is not installed: https://github.com/schpet/linear-cli" >&2
    return 1
  }
  linear --version
  linear auth whoami || {
    echo "linear is not authenticated: run 'linear auth login'" >&2
    return 1
  }
  linear issue create --help | grep -Fq -- '--yes' &&
    linear issue create --help | grep -Fq -- '--description-file' &&
    linear issue update --help | grep -Fq -- '--add-label' &&
    linear issue update --help | grep -Fq -- '--remove-label' &&
    linear issue update --help | grep -Fq -- '--unassign' &&
    linear issue comment update --help | grep -Fq -- '--body-file' &&
    linear label list --help | grep -Fq -- '--team' &&
    linear api --help | grep -Fq -- '--paginate' &&
    linear --help | grep -Fq -- '--no-input' || {
    echo "Installed linear CLI lacks the required 4.2.2 command surface; upgrade it." >&2
    return 1
  }
  linear config check || return 1
  [ -f .ai/trackers/github.md ] || {
    echo "Missing companion .ai/trackers/github.md" >&2
    return 1
  }
  gh auth status
}
linear_tracker_auth_check
```

#### current-user

For an issue claim, the identity is the authenticated Linear user's **stable id** (`viewer.id`), with the name for display. A claim names its actor by that id, and comment authors and the assignee are compared by id, never by a display name two people could share. For a PR claim, execute **current-user** from `.ai/trackers/github.md` instead.

```bash
# Prints "<id>\t<name>" of the authenticated user.
linear_graphql <<'GRAPHQL' | jq -er '.data.viewer | select(.id != null) | [.id, .name] | @tsv'
query { viewer { id name } }
GRAPHQL
```

The assignee of an issue is read through the same helper, because the shape of `assignee` in `linear issue view --json` is unverified (the only issue that existed had none):

```bash
# $1 = issue key. Prints the assignee id, or "null" when unassigned.
linear_graphql --variable id="$1" <<'GRAPHQL' | jq -er '.data.issue | .assignee.id // "null"'
query($id: String!) { issue(id: $id) { assignee { id } } }
GRAPHQL
```

#### repo-info

Repository identity comes from **repo-info** in `.ai/trackers/github.md`. For issue scope, resolve the Linear workspace with `linear auth whoami` and the configured team with `linear team id`; never silently substitute a GitHub repository name for a Linear team key.

#### default-branch

Execute **default-branch** from `.ai/trackers/github.md`.

### Issues

An issue operation takes a Linear key or issue URL. A bare number is a GitHub reference, not a Linear issue: report it as invalid instead of guessing (an old GitHub issue such as `#240` is read with `gh` until it is migrated).

#### get-issue

`{issueId}` and requested fields → structured issue data. `--no-download` prevents a read from writing remote images into the worktree.

```bash
linear issue view "$ISSUE" --json --no-download
```

The view command's embedded comment list is bounded. When the caller needs complete comment history (claim/stale-lock detection or marker idempotency), also run **list-issue-comments**.

#### search-issues

Text query, state, optional team → matching issues. Searches are limited to the configured team (`LIN`); a cross-team search is opt-in. The three state variants are mutually exclusive; `Duplicate` is a status of its own (verified: `--state Duplicate` is accepted), so it belongs to "closed".

```bash
ISSUE_QUERY="${ISSUE_QUERY:-}"   # empty = no text filter
SCOPE=(--team "$(linear team id)")   # cross-team, opt-in: SCOPE=(--all-teams)
args=("${SCOPE[@]}")
[ -z "$ISSUE_QUERY" ] || args+=(--search "$ISSUE_QUERY")   # add --search-comments only when asked

# open
linear issue query "${args[@]}" \
  --state triage --state backlog --state unstarted --state started --limit all --json

# closed
linear issue query "${args[@]}" \
  --state completed --state canceled --state Duplicate --limit all --json

# any state
linear issue query "${args[@]}" \
  --state triage --state backlog --state unstarted --state started \
  --state completed --state canceled --state Duplicate --limit all --json
```

#### create-issue

Title, description body file, assignee, labels, and optional team → created issue URL. Every label goes through the guard first (a mapped, existing label only), and a lookup failure stops the creation. Capture the final URL line, then resolve the identifier from that URL or the command output.

```bash
# TITLE, BODY_FILE: data. LABELS: bash array. ASSIGNEE, STATE: optional.
args=(--team "${TEAM:-$(linear team id)}" --title "$TITLE" --description-file "$BODY_FILE"
      --assignee "${ASSIGNEE:-@me}" --no-input --yes)
[ -z "${STATE:-}" ] || args+=(--state "$STATE")
for label in ${LABELS[@]+"${LABELS[@]}"}; do
  resolved=$(resolve_issue_label "$label")
  [ -n "$resolved" ] || continue
  linear_issue_label_exists "$resolved"; rc=$?
  case $rc in 0) args+=(--label "$resolved") ;; 1) echo "Skipping label '$resolved' (not defined)" ;; *) exit 1 ;; esac
done
linear issue create "${args[@]}"
```

The ticket body follows "Linear ticket format" in `SDLC.md`.

#### close-issue

`{issueId}`, the closing comment file, and the reason (`completed`, `not-planned` or `duplicate`) → the issue in the matching terminal status. The team's statuses are used by name (`Done`, `Canceled`, `Duplicate`; confirmed with `linear team states`). The closing comment is posted at most once, even after a retry (its first line is the marker), each mutation must succeed, and the result is verified.

```bash
linear_close_issue() {   # $1 = issue key, $2 = closing comment file, $3 = reason
  local issue=$1 file=$2 reason=${3:-completed} target current marker
  case "$reason" in
    completed)   target=Done ;;
    not-planned) target=Canceled ;;
    duplicate)   target=Duplicate ;;
    *) echo "Unknown close reason '$reason'" >&2; return 2 ;;
  esac
  [ -s "$file" ] || { echo "Closing comment file is missing or empty" >&2; return 2; }
  current=$(linear issue view "$issue" --json --no-download | jq -er '.state.name') || return 1
  [ "$current" != "$target" ] || return 0
  marker=$(head -n 1 "$file")
  if ! linear_list_issue_comments "$issue" \
      | jq -e --arg m "$marker" 'any(.[]; .body | startswith($m))' >/dev/null; then
    linear issue comment add "$issue" --body-file "$file" --yes || return 1
  fi
  linear issue update "$issue" --state "$target" >/dev/null || return 1
  linear issue view "$issue" --json --no-download \
    | jq -e --arg s "$target" '.state.name == $s' >/dev/null
}
```

(`linear_list_issue_comments` is the snippet under **list-issue-comments**.)

#### reconcile-merged-pr

Repository operation for a PR that is already merged (merged by hand, or by a skill that does not call **merge-pr**). `om-close-fixed-issues` cannot see Linear keys, so this is the recovery path. `{prNumber}` → closes every Linear issue the PR names with a closing keyword, after verifying that the PR is merged into the default branch. Only a line that starts with the keyword counts (`Fixes LIN-12`, `- Closes LIN-12, LIN-13`); a key in the branch name, after other words (`Refs LIN-14`, "does not fix LIN-17") or in lower case is a reference, not a fix, and stays open.

```bash
linear_reconcile_merged_pr() {   # $1 = PR number; a closing comment file is written per issue
  local pr=$1 info base default url key tmp
  info=$(gh pr view "$pr" --json state,mergedAt,baseRefName,url,title,body) || return 1
  default=$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name) || return 1
  printf '%s' "$info" | jq -e --arg d "$default" \
    '.state == "MERGED" and .mergedAt != null and .baseRefName == $d' >/dev/null \
    || { echo "PR #$pr is not merged into $default; nothing closed" >&2; return 1; }
  url=$(printf '%s' "$info" | jq -r .url)
  printf '%s' "$info" | jq -r '.title + "\n" + .body' \
    | grep -Eio '^[[:space:]]*([-*][[:space:]]+)?(fix(es|ed)?|close[sd]?|resolve[sd]?):?[[:space:]]+LIN-[0-9]+(,[[:space:]]*LIN-[0-9]+)*' \
    | grep -Eo 'LIN-[0-9]+' | sort -u | while read -r key; do
      tmp=$(mktemp) || return 1
      printf '🤖 Closed by %s (merged).\n' "$url" > "$tmp"
      linear_close_issue "$key" "$tmp" completed
      rm -f "$tmp"
    done
}
```

The PR body line that makes an issue closeable is `Fixes LIN-123` (the key alone after the keyword). Link to a Linear issue by URL in the body for readers; the keyword line is for this operation.

#### comment-issue

```bash
linear issue comment add "$ISSUE" --body-file "$BODY_FILE" --yes
```

For a PR (`kind` = `pr`, see **Item kind**), delegate to GitHub **comment-pr**.

#### update-issue

Pass only the fields that changed, one command per field set; file-based description input preserves Markdown.

```bash
linear issue update "$ISSUE" --title "$NEW_TITLE" || exit 1
```

```bash
linear issue update "$ISSUE" --description-file "$BODY_FILE" || exit 1
```

#### set-milestone

`UNSUPPORTED` for issues (owner decision of 2026-12-15): GitHub milestones `beta.2` and `later` are dropped. Ordering comes from Linear projects (project `Później` = later), the priority field and weekly cycles; grouping inside a project uses project milestones. Report `UNSUPPORTED` and change nothing; never fall back to GitHub milestones for a Linear issue.

#### assign-issue / unassign-issue

```bash
linear issue update "$ISSUE" --assignee "$ASSIGNEE_OR_ME" || exit 1   # @me for the authenticated user
linear issue update "$ISSUE" --unassign || exit 1
```

#### label-issue / unlabel-issue

Always use `apply_issue_label "<label>" "$ISSUE"` / `remove_issue_label "<label>" "$ISSUE"` from the guard above.

#### get-issue-comment

`{commentId}` → body, author, URL. A PR conversation comment (a numeric id) is answered by GitHub **get-issue-comment**; a Linear comment (a UUID) by the query below. The dedicated CLI has list/update but no single-comment read, so use its documented GraphQL fallback. The answer is accepted only when the CLI succeeded, there are no GraphQL errors (a partial answer is an error) and the returned id is the one asked for.

```bash
linear_get_issue_comment() {   # $1 = Linear comment id
  [ "$(linear_comment_kind "$1")" = issue ] || { echo "Not a Linear comment id: $1" >&2; return 2; }
  linear_graphql --variable id="$1" <<'GRAPHQL' \
    | jq -e --arg id "$1" '.data.comment | select(.id == $id and .body != null)'
query($id: String!) {
  comment(id: $id) {
    id
    body
    createdAt
    updatedAt
    url
    user { id name displayName }
    externalUser { name displayName }
  }
}
GRAPHQL
}
```

#### list-issue-comments

`{issueId or prNumber}` → conversation comments. A PR number (or `#number`, or a GitHub URL) is answered by GitHub **list-issue-comments** with the repository preserved; a Linear key or URL by the read below; anything else is rejected (`linear_item_kind`). `linear issue comment list --json --limit all` exists in 4.2.2 but its fields are unverified, so lock and marker detection keeps the explicit GraphQL read through `api --paginate`; an issue URL is reduced to its key first. The result must be arrays only (one or several pages), each comment must carry `id`, `body`, `createdAt` and the author's id; the original comments are printed as one array. Following every page is the CLI's job and was verified only for an issue without comments (`[]`).

```bash
linear_list_issue_comments() {   # $1 = issue key
  [ "$(linear_item_kind "$1")" = issue ] || { echo "Not a Linear issue: $1" >&2; return 2; }
  local out key
  key=$(linear_issue_key "$1")
  out=$(linear_graphql --variable id="$key" --paginate <<'GRAPHQL'
query($id: String!, $after: String) {
  issue(id: $id) {
    comments(first: 100, after: $after, orderBy: createdAt) {
      nodes {
        id
        body
        createdAt
        updatedAt
        url
        user { id name displayName }
        externalUser { name displayName }
        parent { id }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}
GRAPHQL
  ) || return 1
  printf '%s' "$out" | jq -es '
    if all(.[]; type == "array") then add
    else error("unexpected comments shape") end
    | if all(.[]; has("id") and has("body") and has("createdAt") and has("user")) then . 
      else error("comment without required fields") end'
}
```

#### update-comment

`{commentId}`, new body file → rewrite an existing comment in place. The provider is decided by the comment id (`linear_comment_kind`): a numeric id is a GitHub conversation comment and goes to GitHub **update-comment**; a UUID is a Linear comment; anything else is rejected.

```bash
linear_update_comment() {   # $1 = Linear comment id, $2 = body file
  [ "$(linear_comment_kind "$1")" = issue ] || { echo "Not a Linear comment id: $1" >&2; return 2; }
  [ -s "$2" ] || { echo "Body file is missing or empty" >&2; return 2; }
  linear issue comment update "$1" --body-file "$2" --yes
}
```

#### get-lock

For a PR, delegate to the companion `.ai/trackers/github.md` **get-lock**,
including repository/kind/item, owner identity, exact SHA and failure semantics.
For a Linear issue, return explicit `UNSUPPORTED`: the shared protocol
uses comment election for these issues, never for GitHub PRs.

#### acquire-lock

For a PR, delegate to the companion `.ai/trackers/github.md` **acquire-lock**,
including repository/kind/item, owner identity, exact SHA and failure semantics.
For a Linear issue, return explicit `UNSUPPORTED`: the shared protocol
uses comment election for these issues, never for GitHub PRs.

#### release-lock

For a PR, delegate to the companion `.ai/trackers/github.md` **release-lock**,
including repository/kind/item, owner identity, exact SHA and failure semantics.
For a Linear issue, return explicit `UNSUPPORTED`: the shared protocol
uses comment election for these issues, never for GitHub PRs.

#### get-claim-reset

`{kind}`, `{item}` → latest tracker-audited human `claim-reset` label application
as `{id,createdAt,actor}`, or `null` if none. Read every event page, including past
applications after label removal. Verify the event actor is a human permitted to
manage item labels; bot applications and comment/body text never authorize reset.
A failed/unsupported audit read is not `null`: stop recovery and report the gap.
This cutoff permanently retires claim comments created strictly before it;
same-second/unknown timestamps are uncertain and remain blocking. It does not
relax QA, merge, scheduler reservations or command/process isolation.

For PRs delegate to the companion `.ai/trackers/github.md` **get-claim-reset**.
For tracker issues return an explicit `UNSUPPORTED` recovery result unless this
repository's descriptor implements an authenticated human label-history read.
Do not infer reset authority from an issue's current labels or text. Normal
claim election remains available without reset; a requested but unverifiable
reset blocks takeover and names the missing provider capability.

#### claim-winner

`{kind}`, `{item}`, `LIVE_CLAIM_IDS` (JSON array of comment handles from a complete
fresh **list-issue-comments** read, selected by the skill's live/stale policy) →
`{id,user,body}` for the lowest server creation-order candidate, or `null` when
none is visible. Missing/unreadable/incomplete data is an error, never an empty
success. Require the caller's own id in the fresh candidate set before proceeding.
Ignore explicitly `released`/`withdrawn` comments even if passed as live. Do not
filter by actor: two contenders may share one bot account. Numeric ids compare
numerically; opaque ids use creation time then stable id. The caller repeats the
read/election and performs the post-label ownership check; this is not atomic.
**Remaining race (Linear issues):** two runs on the same account can each see only
their own candidate during delayed visibility and both elect themselves. The
repeated read after a settle interval narrows this, it does not close it. Lintel
serialises issue work (one run per issue; the orchestrator hands out issues) rather
than relying on the election alone. Compare claim authors by `user.id`, never by a
display name.

For a PR, delegate to the companion `.ai/trackers/github.md` **claim-winner**.
For a Linear issue, use this descriptor's paginated **list-issue-comments**,
intersect UUID handles with `LIVE_CLAIM_IDS`, exclude terminal comments, and sort
by UTC `createdAt` then UUID (Linear UUIDs are not monotonic). Return the original
UUID, authenticated user identity and body. Tied creation timestamps remain a
visibility race; UUID order is deterministic once both comments are visible.

#### withdraw-claim

`{kind}`, `{item}`, `{commentId}`, full terminal body file, expected authenticated
actor and `Claim-Run` → rewrite only that run's original candidate through **update-comment**,
then read it back through **list-issue-comments**. Retain its legacy first line,
marker and run id; change `Claim-State: active` to `withdrawn` (loser) or `released`
(owner after cleanup), with the reason/winner. Before writing, verify exact item,
comment id, authenticated author and run id; a mismatch stops cleanup. Do not
edit a foreign candidate or delete its label. Return the same id and verified
terminal state; failed update/read-back is a blocker. Never fall back to a new
comment leaving the old active candidate in place.

For a PR, delegate to the companion `.ai/trackers/github.md` **withdraw-claim**,
passing the repository, PR number, GitHub conversation comment id, run identity
and terminal body unchanged. Perform both ownership verification and read-back
against GitHub; never pass a GitHub id to this descriptor's issue comment commands.
For a Linear issue, use this descriptor's own **update-comment** and complete
**list-issue-comments**, preserving the original issue-specific handle and actor.
If the companion predates **withdraw-claim**, perform the same checks using its
GitHub **update-comment** and **list-issue-comments** operations. Missing safe
listing/editing remains a blocker; do not fall back to the issue tracker.

### Pull requests

Every operation in this section executes the same-named operation from `.ai/trackers/github.md`, preserving its inputs, outputs, guards, pagination, and cross-repository rules.

#### get-pr
Delegate to GitHub **get-pr**.

#### list-prs
Delegate to GitHub **list-prs**.

#### search-prs
Delegate to GitHub **search-prs**. Search for a Linear key such as `LIN-123` as plain text rather than a GitHub `#123` reference.

#### create-pr
Delegate to GitHub **create-pr**. Write `Fixes LIN-123` (a closing keyword and the key alone) in the body for every issue the PR fixes, and the key as text in the branch name; then use **comment-issue** to attach the resulting PR URL to the Linear issue.

#### update-pr
Delegate to GitHub **update-pr**.

#### close-pr
Delegate to GitHub **close-pr**. Keep linked Linear issues unchanged.

#### comment-pr
Delegate to GitHub **comment-pr**.

#### attach-image-evidence
For a PR, delegate to GitHub **attach-image-evidence** (it uploads to an evidence branch of the repository and comments on the PR). For a Linear issue return `UNSUPPORTED`: issue screenshots must not go to GitHub PR infrastructure, and no Linear upload operation is defined yet (`linear issue comment add --attach` is a candidate, unverified). Never send issue evidence to GitHub.

#### assign-pr / unassign-pr
Delegate both operations to GitHub.

#### label-pr / unlabel-pr
Delegate both operations and all PR label guards to GitHub.

#### get-pr-diff
Delegate to GitHub **get-pr-diff**.

#### get-pr-files
Delegate to GitHub **get-pr-files**.

#### get-pr-author-association
Delegate to GitHub **get-pr-author-association**.

#### checkout-pr
Delegate to GitHub **checkout-pr**.

#### review-pr
Delegate to GitHub **review-pr**.

#### merge-pr
Delegate to GitHub **merge-pr**. After a successful merge, run **reconcile-merged-pr** for the merged PR (it closes the Linear issues named with `Fixes LIN-123` through **close-issue**, with the merged PR URL). For a PR merged without this operation, run **reconcile-merged-pr** afterwards; `om-close-fixed-issues` cannot see Linear keys.

#### mark-pr-ready
Delegate to GitHub **mark-pr-ready**.

#### get-pr-checks
Delegate to GitHub **get-pr-checks**.

#### get-required-checks
Delegate to GitHub **get-required-checks**.

#### get-pr-comment / get-review-comment
Delegate both operations to GitHub.

#### list-review-comments
Delegate to GitHub **list-review-comments**.

### CI runs

#### list-runs
Delegate to GitHub **list-runs**.

#### get-run
Delegate to GitHub **get-run**.

#### get-run-failed-logs
Delegate to GitHub **get-run-failed-logs**.

#### rerun-failed
Delegate to GitHub **rerun-failed**.

#### approve-pending-runs
Delegate to GitHub **approve-pending-runs**.

**Reviewed-SHA binding:** `sha-bound` — inherited from the GitHub operation it delegates to.

#### watch-run
Delegate to GitHub **watch-run**.

### Labels

#### list-labels
Delegate to GitHub **list-labels**; this is the PR label taxonomy setup inspects.

#### create-label
Delegate to GitHub **create-label**.

#### ensure-label-taxonomy
Delegate to GitHub **ensure-label-taxonomy**. Linear issue-label provisioning remains an explicit team-owned setup step described under Label guards. Lintel's Linear team deliberately has no `cez-autofix` label (owner decision of 2026-12-15), so issue-triage proposals that need it are skipped by the guard; do not create it.
