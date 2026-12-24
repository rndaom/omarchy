#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT

export HOME="$test_tmp/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME/.config/omarchy" "$test_tmp/bin"

cat >"$test_tmp/bin/omarchy-notification-send" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >>"$HOME/notified"
SH
cat >"$test_tmp/bin/omarchy-hyprland-reload-guard" <<'SH'
#!/bin/bash
printf '%s %s\n' "$1" "$(git -C "$OMARCHY_PATH" rev-parse HEAD)" >>"$HOME/reload-guard"
SH
chmod +x "$test_tmp/bin/"*

upstream="$test_tmp/upstream"
checkout="$test_tmp/checkout"
patches="$HOME/.config/omarchy/dev-patches"

g() { git -C "$upstream" "$@" >/dev/null; }
commit_file() { # branch-from, branch, file, content
  g switch -qC "$2" "$1" && printf '%s\n' "$4" >"$upstream/$3" && g add -A && g commit -qm "$2"
}

# Upstream carries the rebuild tooling, as the branch that adds it would.
git init -q -b quattro "$upstream"
mkdir -p "$upstream/bin"
printf 'one\n' >"$upstream/a"
printf 'base\n' >"$upstream/shared"
printf '#!/bin/bash\n' >"$upstream/bin/omarchy-dev-rebuild"
chmod +x "$upstream/bin/omarchy-dev-rebuild"
printf 'exec omarchy-dev-rebuild\n' >"$upstream/bin/omarchy-update-dev"
g add . && g commit -qm base

commit_file quattro fix-b b b
commit_file quattro fix-c shared c
commit_file quattro fix-d shared d
commit_file quattro landed a two
g switch -qC drop-tooling quattro && g rm -q bin/omarchy-dev-rebuild && g commit -qm drop
commit_file quattro quattro a two

git clone -q "$upstream" "$checkout"
git -C "$checkout" switch -qc patched origin/quattro

rebuild() {
  OMARCHY_PATH="$checkout" PATH="$test_tmp/bin:$ROOT/bin:$PATH" "$ROOT/bin/omarchy-dev-rebuild" "$@" >"$test_tmp/out" 2>&1
}
newer_upstream() {
  g switch -q quattro && printf '%s\n' "$1" >"$upstream/a" && g add a && g commit -qm "$1"
}

printf '# fixes\norigin/fix-b\norigin/landed\norigin/fix-c\norigin/fix-d\norigin/gone\n' >"$patches"
before=$(git -C "$checkout" rev-parse HEAD)
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ -f $checkout/b && $(cat "$checkout/shared") == "c" && $(cat "$checkout/a") == "two" ]] ||
  fail "the checkout is upstream with the listed branches merged" "$(cat "$test_tmp/out")"
grep -q "origin/landed: nothing to add" "$test_tmp/out" || fail "a branch that landed upstream is reported" "$(cat "$test_tmp/out")"
grep -q "origin/fix-d: conflicts in shared" "$test_tmp/out" || fail "a conflicting branch is left out" "$(cat "$test_tmp/out")"
grep -q "origin/fix-d origin/gone" "$HOME/notified" || fail "left-out branches are reported in a notification" "$(cat "$HOME/notified" 2>/dev/null)"
[[ -z $(git -C "$checkout" worktree list | sed 1d) ]] || fail "the build worktree is removed"
pass "a rebuild merges the listed branches onto upstream and leaves out what conflicts"

# Hyprland must not reload while the files of its config are being replaced.
[[ $(head -n 2 "$HOME/reload-guard") == "pause $before"$'\n'"resume $(git -C "$checkout" rev-parse HEAD)" ]] ||
  fail "Hyprland reloads are paused before the checkout moves and resumed after" "$(cat "$HOME/reload-guard" 2>/dev/null)"
pass "Hyprland reloads are paused while the checkout moves"

# --resolve stops at the conflict in list order; the resolution is replayed once.
rebuild --resolve origin/fix-d || fail "resolve failed" "$(cat "$test_tmp/out")"
work="$HOME/.cache/omarchy-dev-resolve"
grep -q "^  shared$" "$test_tmp/out" && [[ -d $work ]] || fail "--resolve leaves the conflicted merge to resolve" "$(cat "$test_tmp/out")"
printf 'c\nd\n' >"$work/shared"
git -C "$work" add -A && git -C "$work" commit -q --no-edit
git -C "$checkout" worktree remove "$work"
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ $(cat "$checkout/shared") == $'c\nd' ]] || fail "a resolved conflict is replayed" "$(cat "$test_tmp/out")"
pass "a conflict resolved with --resolve is replayed by the next rebuild"

# The two branches stay combined in the build; no later update merges them again.
rm -rf "$checkout/.git/rr-cache"
newer_upstream three
: >"$HOME/notified"
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ $(cat "$checkout/shared") == $'c\nd' && $(cat "$checkout/a") == "three" ]] && ! grep -q "fix-d\|landed" "$HOME/notified" ||
  fail "branches combined once stay in the build on a newer upstream" "$(cat "$test_tmp/out")"
pass "an update merges into the last build, so branches combined once stay in it"

# New work on a branch that conflicts costs only that work.
commit_file fix-c fix-c shared c2
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ $(cat "$checkout/shared") == $'c\nd' ]] && grep -q "already built in stay: origin/fix-c" "$HOME/notified" ||
  fail "a branch whose new work conflicts keeps the version built before" "$(cat "$test_tmp/out")"
pass "new work on a branch that conflicts leaves the version already built in"

# The resolver is handed the conflict where it happens.
cat >"$HOME/.config/omarchy/dev-patches-resolve" <<'SH'
#!/bin/bash
printf 'resolved %s\n' "$1" >shared && git add shared
SH
chmod +x "$HOME/.config/omarchy/dev-patches-resolve"
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ $(cat "$checkout/shared") == "resolved origin/fix-c" ]] || fail "the resolver's resolution is built in" "$(cat "$test_tmp/out")"
pass "a conflict is handed to dev-patches-resolve and its resolution is built in"

# Upstream changing the same lines moves nothing unless it is resolved.
printf '#!/bin/bash\n' >"$HOME/.config/omarchy/dev-patches-resolve"
before=$(git -C "$checkout" rev-parse HEAD)
g switch -q quattro && printf 'theirs\n' >"$upstream/shared" && g add shared && g commit -qm theirs
: >"$HOME/notified"
rebuild || fail "an upstream conflict fails the update" "$(cat "$test_tmp/out")"
[[ $(git -C "$checkout" rev-parse HEAD) == "$before" ]] && grep -q "origin/quattro changed the same lines" "$HOME/notified" ||
  fail "an upstream conflict leaves the checkout as it was" "$(cat "$test_tmp/out")"
cat >"$HOME/.config/omarchy/dev-patches-resolve" <<'SH'
#!/bin/bash
printf 'theirs and mine\n' >shared && git add shared
SH
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ $(cat "$checkout/shared") == "theirs and mine" ]] || fail "a resolved upstream conflict is built in" "$(cat "$test_tmp/out")"
rm "$HOME/.config/omarchy/dev-patches-resolve"
pass "an upstream conflict keeps the checkout whole until it is resolved"

# A commit made on the branch itself would be lost, so the rebuild stops for it.
before=$(git -C "$checkout" rev-parse HEAD)
printf 'mine\n' >"$checkout/mine" && git -C "$checkout" add mine && git -C "$checkout" commit -qm mine
newer_upstream four
rebuild || fail "a stray commit fails the update" "$(cat "$test_tmp/out")"
[[ -f $checkout/mine && $(cat "$checkout/a") == "three" ]] || fail "a branch with its own commit is left alone" "$(cat "$test_tmp/out")"
grep -q "commit(s) of its own" "$HOME/notified" || fail "a stray commit is reported" "$(cat "$HOME/notified")"
git -C "$checkout" reset -q --hard "$before"
pass "a commit made on the branch itself stops the rebuild instead of being lost"

# A branch merged by hand comes back with the rebuild once it is listed.
commit_file quattro fix-e e e
git -C "$checkout" fetch -q origin && git -C "$checkout" merge -q --no-edit origin/fix-e
printf 'origin/fix-b\norigin/fix-c\norigin/fix-d\norigin/fix-e\n' >"$patches"
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ -f $checkout/e && $(cat "$checkout/a") == "four" ]] ||
  fail "a listed branch merged by hand does not stop the rebuild" "$(cat "$test_tmp/out")"
before=$(git -C "$checkout" rev-parse HEAD)
newer_upstream five
pass "a branch merged by hand and then listed is rebuilt rather than kept as a stray commit"

# Edits in the way of the new build keep the checkout as it was, without failing the update.
printf 'edit\n' >"$checkout/a"
rebuild || fail "edits in the way fail the update" "$(cat "$test_tmp/out")"
[[ $(git -C "$checkout" rev-parse HEAD) == "$before" && $(cat "$checkout/a") == "edit" ]] ||
  fail "a checkout with edits in the way is left where it is" "$(cat "$test_tmp/out")"
grep -q "in the way of the new build" "$test_tmp/out" || fail "edits in the way are explained" "$(cat "$test_tmp/out")"
git -C "$checkout" checkout -q -- a
pass "edits in the way of the new build leave the checkout as it was"

# A build that loses the rebuild itself is never installed.
printf 'origin/fix-b\norigin/drop-tooling\n' >"$patches"
rebuild || fail "rebuild failed" "$(cat "$test_tmp/out")"
[[ $(git -C "$checkout" rev-parse HEAD) == "$before" ]] || fail "a build without the rebuild tooling is not installed" "$(cat "$test_tmp/out")"
grep -q "lost omarchy-dev-rebuild" "$HOME/notified" || fail "losing the tooling is reported" "$(cat "$HOME/notified")"
pass "a build that loses the rebuild tooling leaves the checkout as it was"

# --fresh starts over from upstream: a branch off the list is gone, and a build
# that would leave a listed one out is not installed.
printf 'origin/fix-b\norigin/fix-c\norigin/fix-d\n' >"$patches"
rebuild --fresh || fail "a fresh build that can't finish fails" "$(cat "$test_tmp/out")"
[[ $(git -C "$checkout" rev-parse HEAD) == "$before" ]] && grep -q "would leave out origin/fix-c" "$HOME/notified" ||
  fail "a fresh build that would leave a branch out is not installed" "$(cat "$test_tmp/out")"
printf 'origin/fix-b\n' >"$patches"
rebuild --fresh || fail "fresh rebuild failed" "$(cat "$test_tmp/out")"
[[ -f $checkout/b && ! -e $checkout/e && $(cat "$checkout/shared") == "theirs" ]] ||
  fail "a fresh build holds upstream and the listed branches only" "$(cat "$test_tmp/out")"
pass "--fresh drops what is off the list, and installs nothing when a listed branch would be left out"

git -C "$checkout" switch -q --detach
rebuild || fail "a detached checkout fails the update" "$(cat "$test_tmp/out")"
grep -q "detached HEAD" "$test_tmp/out" || fail "a detached checkout is explained" "$(cat "$test_tmp/out")"
pass "a checkout off its branch is skipped without failing the update"
