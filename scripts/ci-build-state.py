#!/usr/bin/env python3
"""Prepares a restored SwiftPM build folder for a fresh checkout (ci.yml, "Prepare the restored build").

    scripts/ci-build-state.py <scratch-dir> <GitHub event name>   before the build
    scripts/ci-build-state.py <scratch-dir> built                 after it, in a job that saves the cache

The build system takes a file as changed when its size or modification time differs from what it built, and a new
checkout gives every file a new time, so every target of this repository was rebuilt on every run.

* pull_request: a tracked file whose content (and mode) is what the cached build saw gets that build's modification
  time back. Every other tracked file and folder gets the time of now. Never give a changed file an older time (a
  commit time, a time made from the content): the Swift driver and the module cache also ask "is this newer than my
  last build?", and a header changed that way was left out of a build that reported success.
  Only tracked files are compared, and some inputs are not tracked: the headers of a downloaded XCFramework keep the
  times stored in its zip, so a newer one can look older than the cache. Every such dependency is pinned in a
  manifest or in Package.resolved (or is a binary file of the repository). So our own code is compiled from
  nothing, as on main, when one of these differs from what the cached build saw or is known to only one of the two
  (the root Package.swift and Package.resolved must be known to both), when there is no usable state, or when the
  clock is not past the time the cached build ended.
* anything else (a push to main): the build products of this repository's own code are removed (OWN; `Products` as a
  whole, so the dependencies' modules, bundles and frameworks in it too), so our code is compiled from nothing. The
  dependencies' intermediates stay.

"Compiled from nothing" also removes every module compiled from a header ahead of a build (Swift's and clang's, of
frameworks and of the dependencies' C targets). A build that kept them mixed the old values of a changed framework with
the new ones, or failed on it. clang's implicit module cache (ModuleCache.noindex) stays.
The kept *.scan files can fail a build that would pass from an empty folder: a framework header that changes which system
header it includes, with the same size and file date, stops it on "include of non-modular header inside framework
module", again on a re-run, until that cache is deleted.

Both write <scratch-dir>/ci-build-state.json, the state the next build is made from; "built" adds the time the build
ended, and fails when our products are not where OWN says. The state is saved with the cache. A cache without it (or
with a damaged one) means everything of ours is compiled from nothing.
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time

# Under <scratch-dir>/out: what the repository's own code is built into. Dependencies have their own folders.
OWN = ["Intermediates.noindex/Lintel.build", "Intermediates.noindex/GRDBCipher.build", "Products"]
# The folders of the modules compiled from headers, removed with OWN. A build need not leave them, so "built" only warns
# when one is missing: under a new name they would stay, old modules and all.
SWIFT_MODULES = "Intermediates.noindex/SwiftExplicitPrecompiledModules"
# clang's folder also holds the scans its precompile steps read, and a scan is not made again for a dependency that is not
# rebuilt: with the whole folder gone, a push to main failed. So only the modules (*.pcm) go from this one.
CLANG_MODULES = "Intermediates.noindex/ExplicitPrecompiledModules"
# What pins everything that is built but not tracked here. The first two must be known to both builds.
PINS = ("Package.swift", "Package.resolved")
# Every manifest in the tree, submodules included, and the ones SwiftPM prefers for one tools version.
MANIFEST = re.compile(r"(.*/)?Package(@swift-[^/]+)?\.swift|Package\.resolved")
# A binary dependency kept in the repository would change with no manifest changed. There is none today.
BINARY = re.compile(r".*\.(zip|xcframework|artifactbundle)(/.*)?")


def tracked():
    """{path: digest} of every tracked file and of every folder that holds one (its digest names its entries)."""
    listed = subprocess.run(
        ["git", "ls-files", "-z", "--recurse-submodules"], check=True, capture_output=True
    ).stdout
    result = {}
    entries = {}
    for raw in listed.split(b"\0"):
        path = os.fsdecode(raw)
        if not path:
            continue
        if os.path.islink(path):
            result[path] = "link:" + os.readlink(path)
        elif os.path.isfile(path):
            with open(path, "rb") as handle:
                result[path] = f"{os.stat(path).st_mode:o}:{hashlib.sha256(handle.read()).hexdigest()}"
        else:
            continue
        child = path
        while child:
            parent = os.path.dirname(child)
            entries.setdefault(parent or ".", set()).add(os.path.basename(child))
            child = parent
    for folder, names in entries.items():
        result[folder] = "folder:" + hashlib.sha256(os.fsencode("\0".join(sorted(names)))).hexdigest()
    return result


def load(manifest):
    """({path: (digest, mtime)}, end of the build) of a saved state; ({}, 0) when there is none or it is damaged."""
    try:
        with open(manifest) as handle:
            saved = json.load(handle)
        files = {path: (str(digest), int(mtime)) for path, (digest, mtime) in saved["files"].items()}
        return files, int(saved["built"])
    except (OSError, ValueError, TypeError, AttributeError, KeyError):
        return {}, 0


def save(manifest, files, built=None):
    record = {"files": files} if built is None else {"files": files, "built": built}
    with open(manifest, "w") as handle:
        json.dump(record, handle)


def why_from_nothing(saved, built, state, now):
    """Why none of our products may be reused, or None."""
    if not saved:
        return "the cached build left no usable state"
    pinned = set(PINS) | {path for path in [*saved, *state] if MANIFEST.fullmatch(path) or BINARY.fullmatch(path)}
    for path in sorted(pinned):
        if path not in saved or path not in state or saved[path][0] != state[path]:
            return f"{path} is not what the cached build saw"
    if now <= built:
        return "the clock is not past the time the cached build ended"
    return None


def remove_own(scratch):
    # Raises when something cannot be removed: a product left behind must fail the step.
    for name in [*OWN, SWIFT_MODULES]:
        folder = os.path.join(scratch, "out", name)
        if os.path.lexists(folder):
            shutil.rmtree(folder)
    clang = os.path.join(scratch, "out", CLANG_MODULES)
    if os.path.lexists(clang):
        for entry in os.listdir(clang):
            if entry.endswith(".pcm"):
                os.remove(os.path.join(clang, entry))


def record_end(scratch):
    manifest = os.path.join(scratch, "ci-build-state.json")
    missing = [name for name in OWN if not os.path.isdir(os.path.join(scratch, "out", name))]
    if missing:
        sys.exit(f"the build left nothing in {', '.join(missing)}: has SwiftPM moved its folders? See OWN.")
    for name in (SWIFT_MODULES, CLANG_MODULES):
        if not os.path.isdir(os.path.join(scratch, "out", name)):
            print(f"::warning::the build left no {name}: has SwiftPM renamed it? A clean build would keep old modules.")
    with open(manifest) as handle:
        files = json.load(handle)["files"]
    save(manifest, files, time.time_ns())


def prepare(scratch, event):
    manifest = os.path.join(scratch, "ci-build-state.json")
    state = tracked()
    if event == "pull_request":
        saved, built = load(manifest)
        now = time.time_ns()
        reason = why_from_nothing(saved, built, state, now)
        if reason:
            remove_own(scratch)
            saved = {}
            print(f"our own code is compiled from nothing: {reason}")
        kept = 0
        for path, digest in state.items():
            old = saved.get(path)
            same = old is not None and old[0] == digest
            mtime = old[1] if same else now
            os.utime(path, ns=(mtime, mtime), follow_symlinks=False)
            kept += same
        print(f"{kept} of {len(state)} files and folders are as the cached build saw them")
    else:
        remove_own(scratch)
        print("removed the build products of this repository's own code: it is compiled from nothing")
    os.makedirs(scratch, exist_ok=True)
    save(manifest, {path: (digest, os.lstat(path).st_mtime_ns) for path, digest in state.items()})


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: ci-build-state.py <scratch-dir> <GitHub event name>|built")
    if sys.argv[2] == "built":
        record_end(sys.argv[1])
    else:
        prepare(sys.argv[1], sys.argv[2])
