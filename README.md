# Bazel registry

A Bazel registry for this account's modules (Isomer, Visor and the forks
they need until upstream takes their changes), alongside the
[Bazel Central Registry](https://registry.bazel.build). Each version points
at a release's tag archive, with its hash.

To use it, list it before the BCR in `.bazelrc`:

```
common --registry=https://raw.githubusercontent.com/AttilaTheFun/bazel_registry/main
common --registry=https://bcr.bazel.build
```

Then depend on a module by version:

```starlark
bazel_dep(name = "isomer", version = "0.36.0")
```

## Layout

The [registry format](https://bazel.build/external/registry):

```
modules/<name>/metadata.json           the module's versions
modules/<name>/<version>/MODULE.bazel  that release's MODULE.bazel, unchanged
modules/<name>/<version>/source.json   its tag archive: url, integrity, strip_prefix
```

## Adding a version

A version is added only for a released tag. The Releases workflow
(`.github/workflows/releases.yml`) adds the newest published release of
each module `tools/add_releases.py` follows (isomer, and isomer_android,
isomer_android_maven and isomer_apple from isomer's releases) every hour, or at once
when dispatched (for one module, or one release of any age): it opens the
pull request, runs Check on it and merges it.

Any other version is added by a pull request of its own:

```
tools/add_version.py <owner/repo> <tag>      # e.g. AttilaTheFun/isomer v0.36.0
python3 tools/check_registry.py
```

`add_version.py` fetches the tag's archive and writes the version's
`source.json` and `MODULE.bazel` and its line in `metadata.json`. The tag's
own `module()` must name the release's version (`v0.36.0` is `0.36.0`). A
version, once added, is never replaced.

From 0.38 a version is MAJOR.MINOR.BUILD: a repository commits
MAJOR.MINOR.0 and CI stamps each build's own (0.38.N), so the tag v0.38.N's
`module()` says 0.38.0. Such a release is added with `--stamped`: the entry
carries one patch (`module_dot_bazel.patch`) setting `module()` to the tag's
version, and no other difference from the tag is accepted:

```
tools/add_version.py AttilaTheFun/isomer v0.38.4 --stamped
```

A module kept in a directory of another module's repository and released
with it, from its tags, is added with `--path`: its entry's `strip_prefix`
names that directory inside the archive, and its `MODULE.bazel` is the
directory's. Stamped, its dependency on the repository's own module, when
it asks for the same MAJOR.MINOR.0, is set to the tag's version too: the two
are one release. isomer_android_maven (Isomer's AndroidX, isomer's
`android/maven_module`, from 0.54), isomer_apple (Isomer's iPhone and Mac
apps, isomer's `apple/module`, from 0.58) and isomer_android (Isomer's
Android rules, isomer's `android/module`, from 0.59) are three;
`tools/add_releases.py` adds them with each isomer release (its `WITHIN`):

```
tools/add_version.py AttilaTheFun/isomer v0.54.1 --stamped --path android/maven_module
```

A fork this account carries changes to until upstream takes them is added
from a commit (or tag) of the fork, as a patched version that sorts above
upstream's (`3.6.1.isomer.1` above `3.6.1`), as the BCR's patched versions
are (`.bcr.1`):

```
tools/add_version.py AttilaTheFun/rules_swift <commit> --fork --version 3.6.1.isomer.1 \
    --patch <a.patch> --patch <b.patch> [--drop-includes]
```

The patches go in the entry (`patches/`, with their hashes in
`source.json`), the last one (`module_dot_bazel.patch`) setting `module()`'s
version; `--drop-includes` also removes `include()` lines, which only a root
module may have (for included files that declare only the fork's own
development dependencies).

CI (the Check workflow, `.github/workflows/check.yml`: `tools/check_registry.py`
on GitHub's own Ubuntu runner, on every pull request and every commit on
main) checks every version:
- its archive's hash matches `integrity`;
- its MODULE.bazel is the archive's own, naming the same version (for a
  fork's entry: its patches match their hashes, apply in order, and give
  that MODULE.bazel);
- `metadata.json` lists it.

## Patched versions as archives

A build may take a patched version (a version like `4.4.0.isomer.1`:
upstream's source and the entry's patches) without listing this registry:
each one is also released here as one archive with its patches applied,
everything under `<module>-<version>/`. A root module takes it by
`archive_override`, its other modules from the BCR:

```starlark
bazel_dep(name = "rules_swift", version = "4.4.0.isomer.1")
archive_override(
    module_name = "rules_swift",
    urls = ["https://github.com/AttilaTheFun/bazel_registry/releases/download/rules_swift-4.4.0.isomer.1/rules_swift-4.4.0.isomer.1.tar.gz"],
    integrity = "sha256-dPA0WG8UZDMMbsKEMSUhZQWvwJjwTc3pgZfKz3Xo4eU=",
    strip_prefix = "rules_swift-4.4.0.isomer.1",
)
```

Each release is tagged `<module>-<version>`, and its notes give the
archive's integrity and that snippet. A build that keeps its own fork of a
module can unpack the archive onto upstream's tag as one commit, and pin
that by `git_override`: the commit's diff is the entry's patches.

The archive's tree is the one Bazel makes from the entry (upstream's
archive at `strip_prefix`, the patches applied in order), and the archive
is the same bytes every time it is made: entries sorted by path, times 0,
owner 0, modes 0644 or 0755 (`gzip -n -9`).

`tools/patched_archives`, a Swift package, makes them:

```
swift run --package-path tools/patched_archives patched-archives list
swift run --package-path tools/patched_archives patched-archives build rules_swift@4.4.0.isomer.1 --output archives
swift run --package-path tools/patched_archives patched-archives publish --dry-run
```

Only the versions listed in `tools/patched_archives/released.txt` are
released: the patched versions isomer's own MODULE.bazel pins (today
rules_swift 4.4.0.isomer.1 and hermetic_android_toolchains 0.5.0.isomer.3).
`publish` releases nothing else, and naming a version that isn't listed is
an error. A version is added to the list when isomer moves to it.

`build` with no version makes the listed versions' archives (`--all`: every
patched version's), and writes each one's release notes beside it. The
Archives workflow (`.github/workflows/archives.yml`) runs `publish --draft`
on every commit on main that changes `modules/` or the tool: each listed
version without a release gets a draft one, published by hand (its
archive's URL answers only once it is). A version released before is made
again and its tar compared with the released one's: a difference fails the
run. A released archive, like an entry, is never replaced. On a pull
request the workflow runs the package's tests and makes the listed
versions' archives, so a listed entry whose archive can't be made is found
before it merges.
