#!/usr/bin/env python3
"""Adds the published releases of this account's modules that the registry
hasn't got yet, each as tools/add_version.py adds one.

    tools/add_releases.py [--module NAME] [--tag TAG]
    tools/add_releases.py --check REF [--pending URL] [--module NAME] [--tag TAG]

For each module it follows (FOLLOWED, or --module), lists the releases of
the repository its metadata.json names (GitHub's API: published ones, no
drafts or prereleases) and adds the newest, when it sorts above the
module's newest entry, with `tools/add_version.py <owner/repo> <tag>
--stamped`: the tag's MODULE.bazel names its own version or, stamped by CI,
MAJOR.MINOR.0. A module kept in a directory of another's repository
(WITHIN) is added from the same releases with --path, from the first
release that has it. Only the newest: the registry has the versions
someone asked for, not every release since (two released between runs
leave the older out); --tag adds that one release, of any age.

--check adds nothing: it fails unless the registry at REF (origin/main, as
fetched) has each module's newest release, or --tag's, and names each one it
hasn't. With --pending, the pull request that has the entries added here, a
version in this checkout counts as well.

GH_TOKEN (else GITHUB_TOKEN), when set, authenticates the API's requests.
Under GitHub Actions, when anything was added, it writes `title` (e.g.
"isomer 0.40.2") and `branch` (releases/isomer-0.40.2) to GITHUB_OUTPUT,
for the release workflow's pull request. Then run tools/check_registry.py,
as CI does. Standard library only.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

sys.dont_write_bytecode = True  # no __pycache__ beside the tools
from add_version import version_key  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent

# The modules whose releases are added as they are published: a release of
# our own, from its tag (not a fork's patched commit, which someone adds by
# hand with add_version.py --fork).
FOLLOWED = ["isomer", "isomer_android", "isomer_android_maven", "isomer_apple", "isomer_frameworks", "three"]

# Modules released from a directory of another's repository, with it: the
# directory, and the first MAJOR.MINOR whose releases have it. Their
# metadata.json names that repository.
WITHIN = {
    # Isomer's Android rules (isomer's docs/platform_modules.md), from 0.59.
    "isomer_android": ("android/module", "0.59"),
    # Isomer's AndroidX (isomer's docs/android_maven.md), from 0.54.
    "isomer_android_maven": ("android/maven_module", "0.54"),
    # Isomer's iPhone and Mac apps (isomer's docs/platform_modules.md), from 0.58.
    "isomer_apple": ("apple/module", "0.58"),
    # Apple's frameworks by one name for libraries shared with Apple-only
    # graphs (isomer's docs/platform_modules.md), from 0.68.
    "isomer_frameworks": ("frameworks/module", "0.68"),
}


def releases(repository):
    """The repository's published releases' tags, newest first (GitHub's
    first hundred)."""
    request = urllib.request.Request(f"https://api.github.com/repos/{repository}/releases?per_page=100",
                                     headers={"Accept": "application/vnd.github+json",
                                              "X-GitHub-Api-Version": "2022-11-28"})
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=60) as response:
        listed = json.load(response)
    return [release["tag_name"] for release in listed if not release["draft"] and not release["prerelease"]]


def versions(name, ref=None):
    """The versions the registry has of a module: in this checkout, or at a
    commit; none when it hasn't the module."""
    path = f"modules/{name}/metadata.json"
    if ref:
        shown = subprocess.run(["git", "-C", str(ROOT), "show", f"{ref}:{path}"], capture_output=True, text=True)
        return json.loads(shown.stdout)["versions"] if shown.returncode == 0 else []
    return json.loads((ROOT / path).read_text())["versions"] if (ROOT / path).exists() else []


def newest_release(name, repository):
    """The tag of a module's newest published release; None, said why, when
    there is none to add."""
    tags = [tag for tag in releases(repository) if re.fullmatch(r"v?\d+(\.\d+)*", tag)]
    if not tags:
        print(f"{name}: {repository} has no published release")
        return None
    return max(tags, key=lambda tag: version_key(tag.removeprefix("v")))


def check(wanted, ref, pending, by_tag):
    """Fails unless each (module, version) is in the registry at `ref`, or in
    this checkout when `pending` is the pull request that has its entries.
    One older than the newest entry is no gap, unless it was asked for by its
    tag."""
    if subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"],
                      capture_output=True).returncode != 0:
        sys.exit(f"add_releases.py: no commit {ref} to check")
    missing = []
    for name, version in wanted:
        listed = versions(name, ref)
        if version in listed:
            print(f"{name} {version} is in the registry")
        elif not by_tag and listed and version_key(version) < version_key(max(listed, key=version_key)):
            print(f"{name} {version} is older than the registry's newest, {max(listed, key=version_key)}")
        elif pending and version in versions(name):
            print(f"{name} {version} is in {pending}, not merged yet")
        else:
            missing.append(f"{name} {version}")
            print(f"::error::{name} {version} is released, and the registry hasn't got it")
    if missing:
        sys.exit(f"add_releases.py: not in the registry: {', '.join(missing)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--module", help="only this module (default: every one FOLLOWED names)")
    parser.add_argument("--tag", help="with --module: only this release (e.g. v0.40.1), even one older than the newest entry")
    parser.add_argument("--check", metavar="REF", help="add nothing; fail unless the registry at REF has the releases")
    parser.add_argument("--pending", metavar="URL", default="",
                        help="with --check: the open pull request that has this checkout's new entries")
    args = parser.parse_args()
    if args.tag and not args.module:
        sys.exit("add_releases.py: --tag is a release of --module's")

    added = []  # (module, version), in the order added
    wanted = []  # those --check looks for
    for name in [args.module] if args.module else FOLLOWED:
        metadata_file = ROOT / "modules" / name / "metadata.json"
        if not metadata_file.exists():
            sys.exit(f"add_releases.py: the registry has no module {name}")
        metadata = json.loads(metadata_file.read_text())
        sources = [source for source in metadata.get("repository", []) if source.startswith("github:")]
        if not sources:
            sys.exit(f"add_releases.py: {name}'s metadata.json names no GitHub repository")
        repository = sources[0].removeprefix("github:")
        listed = set(metadata["versions"])
        newest = max(listed, key=version_key) if listed else None

        if args.tag:
            tag = args.tag
        else:
            tag = newest_release(name, repository)
            if not tag:
                continue
        version = tag.removeprefix("v")
        path, first = WITHIN.get(name, (None, None))
        if first and version_key(version) < version_key(first):
            print(f"{name}: {repository}'s {tag} is older than its first release, {first}")
            continue
        if args.check:
            wanted.append((name, version))
            continue
        if version in listed:
            print(f"{name}@{version} is in the registry already")
            continue
        if not args.tag and newest and version_key(version) <= version_key(newest):
            print(f"{name}: its newest release, {tag}, is older than the newest entry, {newest}")
            continue
        command = [sys.executable, str(ROOT / "tools" / "add_version.py"), repository, tag, "--stamped"]
        if path:
            # Not added (the release lacks the directory, say) leaves the
            # others' entries to go ahead, with a warning.
            if subprocess.run(command + ["--path", path, "--module", name]).returncode != 0:
                print(f"::warning::{name}: {tag} not added (add_version.py --path {path})")
                continue
        else:
            subprocess.run(command, check=True)
        added.append((name, version))

    if args.check:
        check(wanted, args.check, args.pending, bool(args.tag))
    if added:
        title = ", ".join(f"{name} {version}" for name, version in added)
        branch = "releases/" + "_".join(f"{name}-{version}" for name, version in added)
        print(f"added: {title}")
        if os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a") as output:
                output.write(f"title={title}\nbranch={branch}\n")


if __name__ == "__main__":
    main()
