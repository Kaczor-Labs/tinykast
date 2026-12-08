#!/bin/bash
# Checks everything the fork adds on top of upstream: nothing private, nothing outside its own
# folders except the listed hooks and drops, and no upstream workflow left able to run here.
# Runs on Linux and macOS. TINYKAST_UPSTREAM_REF names the upstream commit when it is already
# fetched; TINYKAST_DENYLIST is an optional extended regex of names that must never appear.
set -euo pipefail
cd "$(dirname "$0")/.."

source tinykast/constants.sh
HOOKS="tinykast/upstream-hooks.txt"
DROPPED="tinykast/upstream-dropped.txt"
OWNED='^(tinykast/|Tinycast/Features/Tinykast/|Tests/tk-[^/]+\.swift$|\.github/workflows/(sync-upstream|tinykast-ci)\.yml$)'

failures=0
fail() {
    echo "✗ $1" >&2
    failures=$((failures + 1))
}

upstream="${TINYKAST_UPSTREAM_REF:-}"
if [ -z "$upstream" ]; then
    git fetch --quiet --no-tags "$UPSTREAM_URL" main
    upstream=FETCH_HEAD
fi
base=$(git merge-base HEAD "$upstream")

changed=$( { git diff --name-only --diff-filter=d "$base"; git ls-files --others --exclude-standard; } | sort -u)

# 1. Isolation: an upstream file changes only when the hook list names it.
while IFS= read -r file; do
    [ -n "$file" ] || continue
    if ! printf '%s\n' "$file" | grep -qE "$OWNED" && ! grep -qxF -- "$file" "$HOOKS"; then
        fail "$file: an upstream file changed outside $HOOKS"
    fi
done <<< "$changed"

# An upstream file is deleted only when the drop list names it, and a dropped file stays deleted.
while IFS= read -r file; do
    [ -n "$file" ] || continue
    grep -qxF -- "$file" "$DROPPED" || fail "$file: an upstream file was deleted outside $DROPPED"
done < <(git diff --name-only --diff-filter=D "$base")

while IFS= read -r file; do
    [ ! -e "$file" ] || fail "$file: a file $DROPPED drops is back"
done < <(grep -vE '^(#|[[:space:]]*$)' "$DROPPED")

while IFS= read -r file; do
    [ -n "$file" ] || continue
    if grep -qE '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)?import[[:space:]]+(AppKit|SwiftUI|Cocoa)([^A-Za-z]|$)' "$file"; then
        fail "$file: a Model file imports AppKit, SwiftUI or Cocoa"
    fi
done < <(git ls-files --cached --others --exclude-standard 'Tinycast/Features/Tinykast/*/Model/*.swift')

# 2. Workflows: each is gated on upstream, and GitHub refuses pull_request_target before any gate.
for workflow in .github/workflows/*.yml; do
    printf '%s\n' "$workflow" | grep -qE "$OWNED" && continue
    grep -qF "github.repository == '$UPSTREAM_REPOSITORY'" "$workflow" \
        || fail "$workflow: an upstream workflow is not gated on $UPSTREAM_REPOSITORY"
    ! grep -v '^[[:space:]]*#' "$workflow" | grep -qw pull_request_target \
        || fail "$workflow: an upstream workflow runs on pull_request_target; list it in $DROPPED"
done

# 3. Identity: a bad merge must not hand the fork upstream's bundle identifier back.
grep -qE '^    TINYCAST_BUNDLE_IDENTIFIER: app\.tinykast$' project.yml \
    || fail "project.yml: the Release bundle identifier is not app.tinykast"

# 4. Privacy: only the lines the fork adds are read, and a match is never printed.
octet='[0-9]{1,3}'
patterns=(
    "home path|/(Users|home)/[A-Za-z0-9._-]+"
    "tailnet name|[A-Za-z0-9-]+\.ts\.net"
    "private address|(^|[^0-9.])(10\.$octet|192\.168|172\.(1[6-9]|2[0-9]|3[01])|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\.$octet\.$octet([^0-9.]|$)"
    "access token|(^|[^A-Za-z0-9])(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9_-]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35})"
    "private key|-----BEGIN [A-Z ]*PRIVATE KEY-----"
    "email address|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"
)
[ -z "${TINYKAST_DENYLIST:-}" ] || patterns+=("private name|$TINYKAST_DENYLIST")

# Prints `<line number>:<text>` for each line the fork adds to the file.
added_lines() {
    if git ls-files --error-unmatch -- "$1" >/dev/null 2>&1 && git cat-file -e "$base:$1" 2>/dev/null; then
        git diff --unified=0 "$base" -- "$1" | awk '
            /^@@/ { split($3, range, ","); line = substr(range[1], 2) + 0; next }
            /^\+\+\+/ { next }
            /^\+/ { print line ":" substr($0, 2); line++ }'
    else
        grep -nI '' -- "$1" || true
    fi
}

while IFS= read -r file; do
    [ -n "$file" ] && [ -f "$file" ] || continue
    lines=$(added_lines "$file")
    [ -n "$lines" ] || continue
    for entry in "${patterns[@]}"; do
        label=${entry%%|*}
        pattern=${entry#*|}
        exempt='^$'
        [ "$label" != "email address" ] || exempt='@users\.noreply\.github\.com'
        hits=$(printf '%s\n' "$lines" | grep -iE -- "$pattern" | grep -vE -- "$exempt" | cut -d: -f1 | tr '\n' ' ' || true)
        [ -z "$hits" ] || fail "$file: $label on line(s) $hits"
    done
done <<< "$changed"

if [ "$failures" -gt 0 ]; then
    echo "$failures hygiene problem(s). See tinykast/README.md#hygiene." >&2
    exit 1
fi
echo "✓ hygiene-clean"
