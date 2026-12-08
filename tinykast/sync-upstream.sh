#!/bin/bash
# Merges upstream `main` into `custom` through one pull request, or reports why it could not in
# one issue. Run by .github/workflows/sync-upstream.yml; needs `gh` and GH_TOKEN.
set -euo pipefail
cd "$(dirname "$0")/.."

source tinykast/constants.sh
UPSTREAM_URL="${TINYKAST_UPSTREAM_URL:-$UPSTREAM_URL}"
BRANCH="sync/upstream-main"
PR_TITLE="Sync upstream main into custom"
ISSUE_TITLE="Upstream sync needs a hand"

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

git remote remove upstream 2>/dev/null || true
git remote add upstream "$UPSTREAM_URL"
git fetch --quiet --no-tags upstream main
git fetch --quiet --no-tags origin main custom
git fetch --quiet --no-tags origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" 2>/dev/null || true

upstream_sha=$(git rev-parse --short upstream/main)
custom_sha=$(git rev-parse --short origin/custom)
marker="<!-- sync $upstream_sha onto $custom_sha -->"

# Files one issue, then comments on it; the marker keeps a daily rerun from repeating itself.
report() {
    local body issue
    body=$(mktemp)
    { cat; echo; echo "$marker"; } > "$body"
    issue=$(gh issue list --state open --search "in:title \"$ISSUE_TITLE\"" --json number,title \
        --jq "map(select(.title == \"$ISSUE_TITLE\")) | first | .number // empty")
    if [ -z "$issue" ]; then
        gh issue create --title "$ISSUE_TITLE" --body-file "$body"
    elif ! gh issue view "$issue" --json body,comments --jq '.body, .comments[].body' | grep -qF -- "$marker"; then
        gh issue comment "$issue" --body-file "$body"
    else
        echo "Issue #$issue already reports $upstream_sha."
    fi
    rm -f "$body"
}

# Resolves a merge whose only conflicts are upstream edits to files the fork dropped.
keep_dropped_files_dropped() {
    local conflicts unresolved
    conflicts=$(git diff --name-only --diff-filter=U)
    unresolved=$(printf '%s\n' "$conflicts" | grep -vxF -f tinykast/upstream-dropped.txt || true)
    [ -n "$conflicts" ] && [ -z "$unresolved" ] || return 1
    while IFS= read -r file; do
        git rm --quiet -- "$file"
    done <<< "$conflicts"
    git commit --quiet --no-edit
}

# Runs only once upstream is known clean: custom already holds it, or its merge passed hygiene.
fast_forward_main() {
    if git merge-base --is-ancestor origin/main upstream/main; then
        if [ "$(git rev-parse origin/main)" != "$(git rev-parse upstream/main)" ]; then
            git push origin refs/remotes/upstream/main:refs/heads/main \
                || echo "::warning::Could not fast-forward main to upstream $upstream_sha."
        fi
    else
        echo "::warning::origin/main has diverged from upstream/main, so it was left alone."
    fi
}

if git merge-base --is-ancestor upstream/main origin/custom; then
    echo "custom already contains upstream $upstream_sha."
    fast_forward_main
    exit 0
fi

# An open sync branch that already holds both tips needs no new merge commit.
if git rev-parse --quiet --verify "origin/$BRANCH" >/dev/null \
    && git merge-base --is-ancestor upstream/main "origin/$BRANCH" \
    && git merge-base --is-ancestor origin/custom "origin/$BRANCH"; then
    echo "$BRANCH already merges upstream $upstream_sha onto custom $custom_sha."
    git checkout --quiet -B "$BRANCH" "origin/$BRANCH"
    push=false
else
    push=true
    git checkout --quiet -B "$BRANCH" origin/custom
    if ! git merge --no-edit -m "Merge upstream main ($upstream_sha) into custom" upstream/main \
        && ! keep_dropped_files_dropped; then
        conflicts=$(git diff --name-only --diff-filter=U)
        git merge --abort
        report <<EOF
Merging \`upstream/main\` (\`$upstream_sha\`) into \`custom\` (\`$custom_sha\`) hit conflicts.

Conflicting files:

\`\`\`
${conflicts:-(none reported)}
\`\`\`

To merge by hand: fetch upstream, check out \`$BRANCH\` from \`origin/custom\`, merge \`upstream/main\`,
resolve, push the branch and open a pull request against \`custom\`.
EOF
        exit 0
    fi
fi

# A merge that fails hygiene, such as an ungated upstream workflow, never reaches the remote.
if ! hygiene_log=$(TINYKAST_UPSTREAM_REF=upstream/main tinykast/check-hygiene.sh 2>&1); then
    report <<EOF
The merge of \`upstream/main\` (\`$upstream_sha\`) into \`custom\` (\`$custom_sha\`) is clean, but
\`tinykast/check-hygiene.sh\` fails on the merged tree, so neither \`main\` nor \`$BRANCH\` was pushed and no
pull request was opened:

\`\`\`
$(printf '%s\n' "$hygiene_log" | tail -n 20)
\`\`\`

Gate or fix what it names, then push the merge and open the pull request by hand.
EOF
    exit 0
fi
fast_forward_main

if $push; then
    if ! push_log=$(git push --force-with-lease origin "$BRANCH" 2>&1); then
        report <<EOF
The merge of \`upstream/main\` (\`$upstream_sha\`) into \`custom\` (\`$custom_sha\`) is clean, but the push
of \`$BRANCH\` was refused:

\`\`\`
$(printf '%s\n' "$push_log" | tail -n 5)
\`\`\`

A refusal that names a workflow file means upstream changed \`.github/workflows/\`: set the
\`TINYKAST_SYNC_TOKEN\` secret to a token with the \`workflow\` scope, or push the merge by hand.
EOF
        exit 0
    fi
fi

body="Automated merge of \`upstream/main\` (\`$upstream_sha\`) into \`custom\`."
pr=$(gh pr list --head "$BRANCH" --base custom --state open --json number --jq 'first | .number // empty')
if [ -z "$pr" ]; then
    pr=$(gh pr create --base custom --head "$BRANCH" --title "$PR_TITLE" --body "$body")
else
    gh pr edit "$pr" --body "$body"
fi
gh pr merge "$pr" --auto --merge || echo "::notice::Auto-merge is not enabled here, so $pr waits for a merge."
