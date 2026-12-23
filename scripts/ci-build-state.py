#!/usr/bin/env python3
"""Prepares a restored SwiftPM build folder for a fresh checkout (ci.yml, "Prepare the restored build").

    scripts/ci-build-state.py <scratch-dir> <GitHub event name>

The build system takes a file as changed when its size or modification time differs from what it built, and a new
checkout gives every file a new time, so every target of this repository was rebuilt on every run.

* pull_request: a tracked file whose content (and mode) is what the cached build saw gets that build's modification
  time back. Every other tracked file and folder gets the time of now, which is later than anything in the cache.
  Never give a changed file an older time (a commit time, a time made from the content): the Swift driver and the
  module cache also ask "is this newer than my last build?", and a header changed that way was left out of a build
  that reported success.
* anything else (a push to main): the build products of this repository's own code are removed, so they are compiled
  from nothing; the dependencies' products stay.

Both end by writing <scratch-dir>/ci-build-state.json, the state the next build is made from. It is saved with the
cache. A cache without it (or with a damaged one) means every file is new and everything of ours is rebuilt.
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

# Under <scratch-dir>/out: what the repository's own code is built into. Dependencies have their own folders.
OWN = ["Intermediates.noindex/Lintel.build", "Intermediates.noindex/GRDBCipher.build", "Products"]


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
    try:
        with open(manifest) as handle:
            saved = json.load(handle)
        return {path: (str(digest), int(mtime)) for path, (digest, mtime) in saved.items()}
    except (OSError, ValueError, TypeError, AttributeError):
        return {}


def main(scratch, event):
    manifest = os.path.join(scratch, "ci-build-state.json")
    state = tracked()
    if event == "pull_request":
        saved = load(manifest)
        now = time.time_ns()
        kept = 0
        for path, digest in state.items():
            old = saved.get(path)
            same = old is not None and old[0] == digest
            mtime = old[1] if same else now
            os.utime(path, ns=(mtime, mtime), follow_symlinks=False)
            kept += same
        print(f"{kept} of {len(state)} files and folders are as the cached build saw them")
    else:
        for name in OWN:
            shutil.rmtree(os.path.join(scratch, "out", name), ignore_errors=True)
        print("removed the build products of this repository's own code: it is compiled from nothing")
    record = {path: (digest, os.lstat(path).st_mtime_ns) for path, digest in state.items()}
    os.makedirs(scratch, exist_ok=True)
    with open(manifest, "w") as handle:
        json.dump(record, handle)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: ci-build-state.py <scratch-dir> <GitHub event name>")
    main(sys.argv[1], sys.argv[2])
