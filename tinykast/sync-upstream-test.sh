#!/bin/bash
# Runs sync-upstream.sh against throwaway repositories and a recording `gh`, one case per function.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@users.noreply.github.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@users.noreply.github.com

failures=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        failures=$((failures + 1))
    fi
}

commit() {
    git -C "$1" add -A
    git -C "$1" commit --quiet -m "$2"
}

# Leaves $dir/work on `custom`, one fork commit ahead of an upstream that both remotes hold.
setup() {
    dir="$root/$1"
    mkdir -p "$dir/bin"
    git init --quiet --bare -b main "$dir/upstream.git"
    git init --quiet --bare -b main "$dir/origin.git"
    git init --quiet -b main "$dir/work"
    echo base > "$dir/work/file.txt"
    printf '    TINYCAST_BUNDLE_IDENTIFIER: app.tinykast\n' > "$dir/work/project.yml"
    commit "$dir/work" base
    git -C "$dir/work" remote add origin "$dir/origin.git"
    git -C "$dir/work" push --quiet origin main
    git -C "$dir/work" push --quiet "$dir/upstream.git" main
    git -C "$dir/work" checkout --quiet -b custom
    mkdir -p "$dir/work/tinykast" "$dir/work/.github/workflows"
    cp "$here/sync-upstream.sh" "$here/check-hygiene.sh" "$here/constants.sh" "$dir/work/tinykast/"
    : > "$dir/work/tinykast/upstream-hooks.txt"
    : > "$dir/work/tinykast/upstream-dropped.txt"
    echo "on: push" > "$dir/work/.github/workflows/tinykast-ci.yml"
    echo fork > "$dir/work/tinykast/fork.txt"
    commit "$dir/work" fork
    git -C "$dir/work" push --quiet origin custom
    git clone --quiet "$dir/upstream.git" "$dir/up"
    cat > "$dir/bin/gh" <<'EOF'
#!/bin/bash
log="$(dirname "$0")/../gh.log"
echo "$*" >> "$log"
command="$1 $2"
while [ $# -gt 0 ]; do
    [ "$1" != "--body-file" ] || cat "$2" >> "$log"
    shift
done
[ "$command" != "pr create" ] || echo "https://example.invalid/pull/1"
EOF
    chmod +x "$dir/bin/gh"
    : > "$dir/gh.log"
}

sync() {
    (cd "$dir/work" && PATH="$dir/bin:$PATH" TINYKAST_UPSTREAM_URL="$dir/upstream.git" tinykast/sync-upstream.sh)
}

upstream_commits() {
    mkdir -p "$(dirname "$dir/up/$1")"
    echo "$2" > "$dir/up/$1"
    commit "$dir/up" "upstream $1"
    git -C "$dir/up" push --quiet origin main
}

a_clean_merge_opens_a_pull_request() {
    setup clean
    upstream_commits new.txt upstream
    check "clean: exits 0" sync
    check "clean: main is fast-forwarded" test \
        "$(git -C "$dir/origin.git" rev-parse main)" = "$(git -C "$dir/upstream.git" rev-parse main)"
    check "clean: the sync branch holds upstream's change" git -C "$dir/origin.git" cat-file -e sync/upstream-main:new.txt
    check "clean: the sync branch keeps the fork's change" git -C "$dir/origin.git" cat-file -e sync/upstream-main:tinykast/fork.txt
    check "clean: a pull request targets custom" grep -q "^pr create --base custom --head sync/upstream-main" "$dir/gh.log"
    check "clean: auto-merge is requested" grep -q "^pr merge https://example.invalid/pull/1 --auto --merge" "$dir/gh.log"
    check "clean: no issue is filed" sh -c "! grep -q '^issue create' '$dir/gh.log'"
    : > "$dir/gh.log"
    before=$(git -C "$dir/origin.git" rev-parse sync/upstream-main)
    check "rerun: exits 0" sync
    check "rerun: the sync branch is not rewritten" test "$(git -C "$dir/origin.git" rev-parse sync/upstream-main)" = "$before"
}

a_conflict_files_one_issue_listing_the_files() {
    setup conflict
    echo fork > "$dir/work/file.txt"
    commit "$dir/work" "fork edits file"
    git -C "$dir/work" push --quiet origin custom
    upstream_commits file.txt upstream
    check "conflict: exits 0" sync
    check "conflict: an issue is filed" grep -q "^issue create --title Upstream sync needs a hand" "$dir/gh.log"
    check "conflict: the issue lists the file" grep -qx "file.txt" "$dir/gh.log"
    check "conflict: no sync branch is pushed" sh -c "! git -C '$dir/origin.git' rev-parse --verify --quiet sync/upstream-main"
    check "conflict: no pull request is opened" sh -c "! grep -q '^pr ' '$dir/gh.log'"
}

an_upstream_merge_that_fails_hygiene_is_never_pushed() {
    setup hygiene
    upstream_commits .github/workflows/leak.yml "on: push"
    check "hygiene: exits 0" sync
    check "hygiene: an issue is filed" grep -q "^issue create --title Upstream sync needs a hand" "$dir/gh.log"
    check "hygiene: the issue names the workflow" grep -q "leak.yml" "$dir/gh.log"
    check "hygiene: no sync branch is pushed" sh -c "! git -C '$dir/origin.git' rev-parse --verify --quiet sync/upstream-main"
    check "hygiene: main is not fast-forwarded" test \
        "$(git -C "$dir/origin.git" rev-parse main)" != "$(git -C "$dir/upstream.git" rev-parse main)"
    check "hygiene: no pull request is opened" sh -c "! grep -q '^pr ' '$dir/gh.log'"
}

an_upstream_edit_to_a_dropped_file_keeps_it_dropped() {
    setup dropped
    upstream_commits .github/workflows/bot.yml "if: github.repository == 'abue-ammar/tinycast'"
    git -C "$dir/work" pull --quiet --no-rebase --no-edit "$dir/upstream.git" main
    git -C "$dir/work" rm --quiet .github/workflows/bot.yml
    echo .github/workflows/bot.yml > "$dir/work/tinykast/upstream-dropped.txt"
    commit "$dir/work" "fork drops bot.yml"
    git -C "$dir/work" push --quiet origin custom
    upstream_commits .github/workflows/bot.yml "if: github.repository == 'abue-ammar/tinycast' # edited"
    check "dropped: exits 0" sync
    check "dropped: the sync branch still lacks the file" \
        sh -c "! git -C '$dir/origin.git' cat-file -e sync/upstream-main:.github/workflows/bot.yml"
    check "dropped: a pull request targets custom" grep -q "^pr create --base custom" "$dir/gh.log"
    check "dropped: no issue is filed" sh -c "! grep -q '^issue create' '$dir/gh.log'"
}

an_upstream_pull_request_target_workflow_is_never_pushed() {
    setup target
    upstream_commits .github/workflows/bot.yml \
        "$(printf 'on: pull_request_target\nif: github.repository == %s\n' "'abue-ammar/tinycast'")"
    check "target: exits 0" sync
    check "target: an issue is filed" grep -q "^issue create --title Upstream sync needs a hand" "$dir/gh.log"
    check "target: the issue names the workflow" grep -q "bot.yml.*pull_request_target" "$dir/gh.log"
    check "target: no sync branch is pushed" sh -c "! git -C '$dir/origin.git' rev-parse --verify --quiet sync/upstream-main"
}

an_up_to_date_fork_does_nothing() {
    setup current
    check "current: exits 0" sync
    check "current: gh is never called" test ! -s "$dir/gh.log"
}

a_clean_merge_opens_a_pull_request
a_conflict_files_one_issue_listing_the_files
an_upstream_merge_that_fails_hygiene_is_never_pushed
an_upstream_edit_to_a_dropped_file_keeps_it_dropped
an_upstream_pull_request_target_workflow_is_never_pushed
an_up_to_date_fork_does_nothing

[ "$failures" -eq 0 ] || exit 1
