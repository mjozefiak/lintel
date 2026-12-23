source "${0:A:h}/lib.zsh"
# scripts/ci-build-state.py: what a restored build may take as unchanged (ci.yml). A wrong "unchanged" is a stale
# product and a false green, so every kind of change must give a newer time.
tool="$ROOT/scripts/ci-build-state.py"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
git_in() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@" >/dev/null }
run() { (cd "$repo" && /usr/bin/python3 -I -B "$tool" .build "$1") >/dev/null }
mtime() { /usr/bin/python3 -I -c 'import os,sys; print(os.lstat(sys.argv[1]).st_mtime_ns)' "$repo/$1" }
newer() { [[ "$(mtime $1)" -gt "$2" ]] }
# A new checkout: every file and folder gets a time the build never saw.
fresh_checkout() { find "$repo" -not -path "$repo/.git*" -not -path "$repo/.build*" -exec touch -h -t 203001010000 {} + }

mkdir -p "$repo/Sources/A" "$repo/Sources/B"
git_in init -q
for f in same edited moded gone; do print -r -- "$f" > "$repo/Sources/A/$f.swift"; done
print -r -- h > "$repo/Sources/B/shim.h"
ln -s shim.h "$repo/Sources/B/link.h"
git_in add -A

# The build that fills the cache: a push to main.
mkdir -p "$repo/.build/out/Intermediates.noindex/Lintel.build" "$repo/.build/out/Intermediates.noindex/GRDBCipher.build" \
  "$repo/.build/out/Intermediates.noindex/Dependency.build" "$repo/.build/out/Products" "$repo/.build/checkouts"
run push
assert_fails "main removes our own intermediates" test -e "$repo/.build/out/Intermediates.noindex/Lintel.build"
assert_fails "main removes the local package's too" test -e "$repo/.build/out/Intermediates.noindex/GRDBCipher.build"
assert_fails "main removes the products" test -e "$repo/.build/out/Products"
assert_ok "a dependency's intermediates stay" test -d "$repo/.build/out/Intermediates.noindex/Dependency.build"
assert_ok "the checkouts stay" test -d "$repo/.build/checkouts"
assert_ok "the state is written into the build folder" test -s "$repo/.build/ci-build-state.json"
cp "$repo/.build/ci-build-state.json" "$tmp/cached.json"

same="$(mtime Sources/A/same.swift)" edited="$(mtime Sources/A/edited.swift)" moded="$(mtime Sources/A/moded.swift)"
header="$(mtime Sources/B/shim.h)" link="$(mtime Sources/B/link.h)" folderA="$(mtime Sources/A)" folderB="$(mtime Sources/B)"

# A pull request: a new checkout with an edited file, a changed mode, a removed and an added file.
sleep 1
print -r -- edited-2 > "$repo/Sources/A/edited.swift"   # the same length as before
chmod +x "$repo/Sources/A/moded.swift"
git_in rm -q -f Sources/A/gone.swift
print -r -- new > "$repo/Sources/A/added.swift"
git_in add -A
fresh_checkout
before="$(/usr/bin/python3 -I -c 'import time; print(time.time_ns())')"
mkdir -p "$repo/.build/out/Products"
run pull_request
assert_ok "a pull request removes nothing" test -d "$repo/.build/out/Products"
assert_eq "$same" "$(mtime Sources/A/same.swift)" "an unchanged file gets the cached build's time back"
assert_eq "$header" "$(mtime Sources/B/shim.h)" "an unchanged header too"
assert_eq "$link" "$(mtime Sources/B/link.h)" "an unchanged symlink too"
assert_eq "$folderB" "$(mtime Sources/B)" "a folder with the same entries too"
# (Not `path`: in zsh that is PATH.)
for file in Sources/A/edited.swift Sources/A/moded.swift Sources/A/added.swift Sources/A; do
  assert_ok "$file is newer than everything in the cache" newer $file $before
done
assert_ok "not the checkout's time but now" test "$(mtime Sources/A/edited.swift)" -lt "$(( before + 3600000000000 ))"

# A file that was changed and then put back is as the cached build saw it.
print -r -- edited > "$repo/Sources/A/edited.swift"
fresh_checkout
cp "$tmp/cached.json" "$repo/.build/ci-build-state.json"
run pull_request
assert_eq "$edited" "$(mtime Sources/A/edited.swift)" "the same content gets the cached time"

# No state, or a damaged one: nothing is taken as unchanged.
for damage in none 'not json' '[1]' '{"Sources/A/same.swift": 3}'; do
  rm -f "$repo/.build/ci-build-state.json"
  [[ $damage == none ]] || print -r -- "$damage" > "$repo/.build/ci-build-state.json"
  fresh_checkout
  start="$(/usr/bin/python3 -I -c 'import time; print(time.time_ns())')"
  run pull_request
  assert_eq 0 $? "a state that is $damage does not fail the step"
  assert_ok "with a state that is $damage, a file counts as new" newer Sources/A/same.swift $start
  assert_ok "with a state that is $damage, the time is now, not the checkout's" test "$(mtime Sources/A/same.swift)" -lt "$(( start + 3600000000000 ))"
done

assert_fails "no arguments" /usr/bin/python3 -I -B "$tool"
finish
