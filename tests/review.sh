#!/bin/sh
set -eu

plugin_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
export PATH="$plugin_dir/bin:$PATH"

create_repository() {
  git init -q
  git config user.name Reviewer
  git config user.email reviewer@example.invalid
  git config commit.gpgsign false
  git config core.hooksPath /dev/null

  printf 'before\nkeep\nold\n' > sample.txt
  printf 'staged base\n' > staged.txt
  git add sample.txt staged.txt
  git commit -qm Base
  printf 'after\nkeep\nnew\n' > sample.txt
}

test_missing_sqlite() {
  if PATH="$test_dir/missing" "$plugin_dir/bin/nmin-review" check 2>missing-error; then
    echo 'review accepted a missing sqlite3 dependency' >&2
    exit 1
  fi
  grep -q 'install sqlite3' missing-error
}

read_thread_json() {
  sqlite3 :memory: "SELECT $1(readfile('threads.json'), '$2');"
}

test_parallel_replies() {
  printf 'Initial question\nsecond line\n' | nmin-review add draft sample.txt new 1 2

  reply_processes=
  for reply in 1 2 3 4 5 6; do
    printf "Reply '%s'\n" "$reply" | nmin-review reply 1 &
    reply_processes="$reply_processes $!"
  done
  for process in $reply_processes; do
    wait "$process"
  done

  nmin-review list > threads.json
  test "$(read_thread_json json_array_length '$[0].messages')" = 7
}

test_stale_selection() {
  if printf 'Wrong anchor\n' |
    NMIN_REVIEW_EXPECT=stale nmin-review add draft sample.txt new 1 2 2>stale-error
  then
    echo 'review accepted a stale anchor' >&2
    exit 1
  fi
  grep -q 'selected code changed' stale-error
}

test_commit_handoff() {
  git add sample.txt
  nmin-review list > threads.json
  test "$(read_thread_json json_extract '$[0].snapshot')" = "$(printf 'after\nkeep')"

  git commit -qm Change
  commit=$(git rev-parse --short HEAD)
  nmin-review link 1 "$commit"
  test "$(nmin-review list)" = '[]'

  nmin-review list "$commit" > threads.json
  test "$(read_thread_json json_array_length '$[0].messages')" = 7

  git worktree add -qb separate "$test_dir/other" "$commit"
  (
    cd "$test_dir/other"
    test "$(nmin-review list)" = '[]'
    test "$(nmin-review list "$commit")" = "$(cat ../threads.json)"
  )
}

test_delete_comment() {
  printf 'Delete root\n' | nmin-review add draft sample.txt new 2 2
  nmin-review list > threads.json
  thread=$(read_thread_json json_extract '$[0].id')
  printf 'Reply to delete\n' | nmin-review reply "$thread"
  nmin-review list > threads.json
  reply=$(read_thread_json json_extract '$[0].messages[1].id')

  nmin-review delete "$reply"
  nmin-review list > threads.json
  test "$(read_thread_json json_array_length '$[0].messages')" = 1
  root=$(read_thread_json json_extract '$[0].messages[0].id')

  nmin-review delete "$root"
  test "$(nmin-review list)" = '[]'
}

test_prune_comment() {
  printf 'Prune me\n' > prune.txt
  printf 'Prune thread\n' | nmin-review add draft prune.txt new 1 1
  rm prune.txt
  nmin-review prune
  test "$(nmin-review list)" = '[]'

  printf 'one\ntwo\n' > prune.txt
  printf 'Out of bounds\n' | nmin-review add draft prune.txt new 2 2
  : > prune.txt
  nmin-review prune
  test "$(nmin-review list)" = '[]'

  printf 'one\ntwo\n' > prune.txt
  printf 'Last line\n' | nmin-review add draft prune.txt new 2 2
  nmin-review prune
  test "$(nmin-review list)" != '[]'
  nmin-review list > threads.json
  root=$(read_thread_json json_extract '$[0].messages[0].id')
  nmin-review delete "$root"
}

test_neovim() {
  export XDG_CACHE_HOME="$test_dir/cache"
  export XDG_STATE_HOME="$test_dir/state"
  export NVIM_LOG_FILE="$test_dir/nvim.log"

  printf 'after\nchanged\nnew\n' > sample.txt
  printf 'staged change\nsecond line\n' > staged.txt
  git add staged.txt

  mkdir "$test_dir/tools"
  ln -s "$(command -v sqlite3)" "$test_dir/tools/sqlite3"
  ln -s "$(command -v git)" "$test_dir/tools/git"
  nvim --headless -u NONE -i NONE -n -l "$plugin_dir/tests/review.lua" \
    "$plugin_dir" "$DIFFVIEW_DIR" "$commit" "$test_dir/tools"
}

cd "$test_dir"
create_repository
test_missing_sqlite
test_parallel_replies
test_stale_selection
test_commit_handoff
test_delete_comment
test_prune_comment
if [ -n "${DIFFVIEW_DIR:-}" ]; then
  test_neovim
fi
echo 'review tests passed'
