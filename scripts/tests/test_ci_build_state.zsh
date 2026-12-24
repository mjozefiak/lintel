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

# A submodule, as the local package of the repository has one.
git init -q "$tmp/upstream"
print -r -- u > "$tmp/upstream/u.swift"
print -r -- "pins upstream" > "$tmp/upstream/Package.swift"
git -C "$tmp/upstream" add -A
git -C "$tmp/upstream" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm u

mkdir -p "$repo/Sources/A" "$repo/Sources/B" "$repo/Packages/Local"
git_in init -q
git_in -c protocol.file.allow=always submodule add -q "$tmp/upstream" Sub
for f in Package.swift Package.resolved Packages/Local/Package.swift; do print -r -- "pins $f" > "$repo/$f"; done
for f in same edited moded gone; do print -r -- "$f" > "$repo/Sources/A/$f.swift"; done
print -r -- h > "$repo/Sources/B/shim.h"
ln -s shim.h "$repo/Sources/B/link.h"
print -r -- '.build/' > "$repo/.gitignore"   # as in the repository: what a build leaves is not tracked
git_in add -A

git_in commit -qm base

# What a build leaves in its folder.
built_products() {
  mkdir -p "$repo/.build/out/Intermediates.noindex/Lintel.build" "$repo/.build/out/Intermediates.noindex/GRDBCipher.build" \
    "$repo/.build/out/Intermediates.noindex/Dependency.build" "$repo/.build/out/Products" "$repo/.build/checkouts" \
    "$repo/.build/out/Intermediates.noindex/SwiftExplicitPrecompiledModules" \
    "$repo/.build/out/Intermediates.noindex/ExplicitPrecompiledModules"
  : > "$repo/.build/out/Intermediates.noindex/SwiftExplicitPrecompiledModules/Vendor.pcm"
  for f in Vendor.pcm Vendor.scan; do : > "$repo/.build/out/Intermediates.noindex/ExplicitPrecompiledModules/$f"; done
}
kept_products() {
  [[ -d "$repo/.build/out/Products" && -d "$repo/.build/out/Intermediates.noindex/Lintel.build" \
    && -d "$repo/.build/out/Intermediates.noindex/GRDBCipher.build" ]]
}
no_products() {
  [[ ! -e "$repo/.build/out/Products" && ! -e "$repo/.build/out/Intermediates.noindex/Lintel.build" \
    && ! -e "$repo/.build/out/Intermediates.noindex/GRDBCipher.build" ]]
}
# The modules compiled from headers, Swift's and clang's: they go whenever our own products do.
no_modules() {
  [[ ! -e "$repo/.build/out/Intermediates.noindex/SwiftExplicitPrecompiledModules" \
    && ! -e "$repo/.build/out/Intermediates.noindex/ExplicitPrecompiledModules/Vendor.pcm" ]]
}
# clang does not make a scan again for a dependency that is not rebuilt.
scans() { [[ -e "$repo/.build/out/Intermediates.noindex/ExplicitPrecompiledModules/Vendor.scan" ]] }

# The build that fills the cache: a push to main.
built_products
run push
assert_ok "main removes our own products, the local package's too" no_products
assert_ok "main removes the modules compiled from headers" no_modules
assert_ok "and leaves the scans of clang's folder" scans
assert_ok "a dependency's intermediates stay" test -d "$repo/.build/out/Intermediates.noindex/Dependency.build"
assert_ok "the checkouts stay" test -d "$repo/.build/checkouts"
assert_ok "the state is written into the build folder" test -s "$repo/.build/ci-build-state.json"
cp "$repo/.build/ci-build-state.json" "$tmp/unfinished.json"
assert_fails "a build that left no products where they are looked for fails the record" run built
record() { (cd "$repo" && /usr/bin/python3 -I -B "$tool" .build built) }
built_products
output="$(record)"
assert_eq "" "$output" "a build that left both module folders is recorded without a warning"
for folder in SwiftExplicitPrecompiledModules ExplicitPrecompiledModules; do
  built_products
  rm -rf "$repo/.build/out/Intermediates.noindex/$folder"
  output="$(record)"
  assert_eq 0 $? "a build without $folder is still recorded"
  assert_contains "$output" "::warning::the build left no Intermediates.noindex/$folder" "a missing $folder is said aloud"
done
rm -rf "$repo"/.build/out/Intermediates.noindex/*PrecompiledModules
before_record="$(/usr/bin/python3 -I -c 'import time; print(time.time_ns())')"
assert_ok "the end of the build is recorded, also when it left no precompiled modules" run built
recorded="$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["built"])' "$repo/.build/ci-build-state.json")"
assert_ok "what is recorded is the time now" test "$recorded" -ge "$before_record"
cp "$repo/.build/ci-build-state.json" "$tmp/cached.json"

same="$(mtime Sources/A/same.swift)" edited="$(mtime Sources/A/edited.swift)" moded="$(mtime Sources/A/moded.swift)"
header="$(mtime Sources/B/shim.h)" link="$(mtime Sources/B/link.h)" folderB="$(mtime Sources/B)" submodule="$(mtime Sub/u.swift)"

# A pull request: a new checkout with an edited file, a changed mode, a removed and an added file.
sleep 1
print -r -- edited-2 > "$repo/Sources/A/edited.swift"   # the same length as before
chmod +x "$repo/Sources/A/moded.swift"
git_in rm -q -f Sources/A/gone.swift
print -r -- new > "$repo/Sources/A/added.swift"
git_in add -A
fresh_checkout
before="$(/usr/bin/python3 -I -c 'import time; print(time.time_ns())')"
built_products
run pull_request
assert_ok "a pull request with the same pins removes nothing" kept_products
assert_ok "nor Swift's modules" test -d "$repo/.build/out/Intermediates.noindex/SwiftExplicitPrecompiledModules"
assert_ok "nor clang's" test -e "$repo/.build/out/Intermediates.noindex/ExplicitPrecompiledModules/Vendor.pcm"
assert_eq "$submodule" "$(mtime Sub/u.swift)" "an unchanged file of a submodule gets the cached time too"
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

# The checkout the cached build saw, with its cache: what each case below changes one thing of.
as_cached() {
  git_in reset -q --hard
  git -C "$repo/Sub" checkout -q -- .   # a reset above leaves a submodule's files as they are
  git_in clean -q -f -d -e .build
  built_products
  cp "$tmp/cached.json" "$repo/.build/ci-build-state.json"
  fresh_checkout
  start="$(/usr/bin/python3 -I -c 'import time; print(time.time_ns())')"
}
# edit_state <python statement on `state`>
edit_state() {
  /usr/bin/python3 -I -c 'import json,sys,time; f=sys.argv[1]; state=json.load(open(f)); exec(sys.argv[2]); json.dump(state, open(f,"w"))' \
    "$repo/.build/ci-build-state.json" "$1"
}
assert_from_nothing() {
  assert_ok "$1: our products are removed" no_products
  assert_ok "$1: the modules compiled from headers are removed" no_modules
  assert_ok "$1: the scans of clang's folder stay" scans
  assert_ok "$1: a dependency's intermediates stay" test -d "$repo/.build/out/Intermediates.noindex/Dependency.build"
  assert_ok "$1: an unchanged file counts as new" newer Sources/A/same.swift $start
}

as_cached; run pull_request
assert_ok "the control: nothing differs, so the products stay" kept_products

# What pins everything that is built but not tracked here: a difference means our code is compiled from nothing.
for pin in Package.swift Package.resolved Packages/Local/Package.swift; do
  as_cached; print -r -- changed >> "$repo/$pin"; run pull_request
  assert_from_nothing "$pin changed"
  as_cached; edit_state "del state['files']['$pin']"; run pull_request
  assert_from_nothing "$pin not in the saved state"
done
for pin in Package.swift Package.resolved; do
  as_cached; git_in rm -q -f $pin; run pull_request
  assert_from_nothing "$pin gone"
  as_cached; git_in rm -q -f $pin; edit_state "del state['files']['$pin']"; run pull_request
  assert_from_nothing "$pin known to neither build"
done
# Every manifest counts, wherever it is, and so does one SwiftPM prefers for its own tools version.
for manifest in Packages/Other/Package.swift Elsewhere/Deeper/Package.swift Package@swift-6.4.swift \
  Packages/Local/Package@swift-6.swift; do
  as_cached; mkdir -p "$repo/${manifest:h}"; print -r -- o > "$repo/$manifest"; git_in add -A; run pull_request
  assert_from_nothing "a new $manifest"
done
# A manifest that is gone is only in the saved state.
as_cached; git_in rm -q -f Packages/Local/Package.swift; run pull_request
assert_from_nothing "a local package removed"
# A submodule's manifest too.
as_cached; print -r -- changed >> "$repo/Sub/Package.swift"; run pull_request
assert_from_nothing "the manifest of a submodule changed"

# Where a symlink points is its content.
as_cached; ln -sfn ../A/same.swift "$repo/Sources/B/link.h"; git_in add -A; run pull_request
assert_ok "a symlink that points elsewhere is new" newer Sources/B/link.h $start
assert_ok "and it removes nothing by itself" kept_products

# A binary dependency kept in the repository changes with no manifest changed.
for binary in Vendor.zip Some.xcframework/lib Some.artifactbundle/info.json; do
  as_cached; mkdir -p "$repo/${binary:h}"; print -r -- b > "$repo/$binary"; git_in add -A; run pull_request
  assert_from_nothing "a new $binary"
done

# A clock that is not past the cached build: "now" would not be newer than what is in the cache.
as_cached; edit_state "state['built'] = time.time_ns() + 3600 * 10**9"; run pull_request
assert_from_nothing "a clock behind the cached build"

# No usable state: a damaged one, or one whose build never recorded its end.
for damage in none 'not json' '[1]' '{"Sources/A/same.swift": 3}' '{"files": {"Sources/A/same.swift": 3}, "built": 1}' unfinished; do
  as_cached
  rm -f "$repo/.build/ci-build-state.json"
  case $damage in
    none) ;;
    unfinished) cp "$tmp/unfinished.json" "$repo/.build/ci-build-state.json" ;;
    *) print -r -- "$damage" > "$repo/.build/ci-build-state.json" ;;
  esac
  output="$( (cd "$repo" && /usr/bin/python3 -I -B "$tool" .build pull_request) )"
  assert_eq 0 $? "a state that is $damage does not fail the step"
  assert_contains "$output" "no usable state" "the log says why nothing is reused when the state is $damage"
  assert_from_nothing "a state that is $damage"
  assert_ok "with a state that is $damage, the time is now, not the checkout's" test "$(mtime Sources/A/same.swift)" -lt "$(( start + 3600000000000 ))"
done

# A product that cannot be removed would be reused: the step fails.
for event in pull_request push; do
  as_cached; print -r -- changed >> "$repo/Package.swift"
  : > "$repo/.build/out/Products/kept"
  chmod 500 "$repo/.build/out/Products"
  assert_fails "$event: a failed removal fails the step" run $event
  chmod 700 "$repo/.build/out/Products"
  as_cached; print -r -- changed >> "$repo/Package.swift"
  chmod 500 "$repo/.build/out/Intermediates.noindex/ExplicitPrecompiledModules"
  assert_fails "$event: a clang module that cannot be removed fails the step" run $event
  chmod 700 "$repo/.build/out/Intermediates.noindex/ExplicitPrecompiledModules"
done

# The first run of all: no cache was restored, so there is no build folder.
for event in pull_request push; do
  as_cached; rm -rf "$repo/.build"
  assert_ok "$event: a start without any cache succeeds" run $event
  assert_ok "$event: and writes the state" test -s "$repo/.build/ci-build-state.json"
done

assert_fails "no arguments" /usr/bin/python3 -I -B "$tool"
finish
