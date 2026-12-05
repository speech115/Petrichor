#!/usr/bin/env python3
"""Decide which platforms a change can affect: macos, ios, both or neither.

Usage: affected-targets.py <base-rev> <head-rev>

A changed file affects a platform when it belongs to one of that platform's
targets. Membership comes from Petrichor.xcodeproj/project.pbxproj, read at
both revisions (a file deleted by the change counts with the membership it
had): a file under a PBXFileSystemSynchronizedRootGroup belongs to every
target listing that group, minus the target's membershipExceptions; a file
the main group lists directly (PetrichorApp.swift) belongs to the targets
whose build phases name it. A listed file outside every target affects
nothing. Of the unlisted files, docs and tooling affect nothing, and anything
else (the project file, schemes, Configuration/, .github/) affects both
platforms: an unknown path never skips a build.

Prints `macos=`, `ios=` and `code=` lines for $GITHUB_OUTPUT on stdout and
the reason for each file on stderr. Any failure exits non-zero; the caller
then builds everything.
"""

import re
import subprocess
import sys

PROJECT = "Petrichor.xcodeproj/project.pbxproj"
MACOS_TARGETS = {"Petrichor", "PetrichorTests"}
IOS_TARGETS = {"PetrichoriOS", "PetrichoriOSTests", "PetrichoriOSUITests", "PetrichorWidgets"}
# Files no build reads: docs, agent and git-hook tooling. SwiftLint runs on
# every change anyway.
NO_BUILD = re.compile(r"\.md$|^docs/|^plans/|^\.scratch/|^\.github/assets/|^LICENSE$"
                      r"|^\.claude/|^\.githooks/|^\.gitignore$|^\.swiftlint\.yml$")


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def section(text, name):
    match = re.search(rf"/\* Begin {name} section \*/(.*?)/\* End {name} section \*/", text, re.S)
    return match.group(1) if match else ""


def objects(body):
    """Yield (id, object body) for the top-level objects of a section."""
    for match in re.finditer(r"^\t\t([0-9A-F]{24})(?: /\*[^*]*\*/)? = \{(.*?)^\t\t\};", body, re.S | re.M):
        yield match.group(1), match.group(2)


def id_list(body, key):
    match = re.search(rf"\b{key} = \((.*?)\);", body, re.S)
    return re.findall(r"([0-9A-F]{24})", match.group(1)) if match else []


def string_list(body, key):
    match = re.search(rf"\b{key} = \((.*?)\);", body, re.S)
    if not match:
        return []
    items = [item.strip() for item in match.group(1).split(",")]
    return [item.strip('"') for item in items if item]


def scalar(body, key):
    match = re.search(rf"\b{key} = (\"[^\"]*\"|[^;]+);", body)
    return match.group(1).strip('"') if match else None


def root_files(text, target_names):
    """Return {path: target names} for files the main group lists directly."""
    main = re.search(r"\bmainGroup = ([0-9A-F]{24})", text).group(1)
    main_body = dict(objects(section(text, "PBXGroup")))[main]
    paths = {}
    for oid, body in re.findall(r"^\t\t([0-9A-F]{24}) /\*[^*]*\*/ = \{(isa = PBXFileReference;[^\n]*)\};$",
                                section(text, "PBXFileReference"), re.M):
        if oid in id_list(main_body, "children") and scalar(body, "path"):
            paths[oid] = scalar(body, "path")
    build_files = dict(re.findall(r"^\t\t([0-9A-F]{24}) /\*[^*]*\*/ = \{isa = PBXBuildFile; fileRef = ([0-9A-F]{24})",
                                  section(text, "PBXBuildFile"), re.M))
    phase_files = {}
    for name in ("PBXSourcesBuildPhase", "PBXResourcesBuildPhase"):
        for oid, body in objects(section(text, name)):
            phase_files[oid] = id_list(body, "files")
    members = {path: set() for path in paths.values()}
    for target, phases in target_names.items():
        for phase in phases:
            for build_file in phase_files.get(phase, []):
                ref = build_files.get(build_file)
                if ref in paths:
                    members[paths[ref]].add(target)
    return members


def parse(text):
    """Return ([(group path, {target name: excluded relative paths})], {root file: target names})."""
    exception_sets = {}
    for oid, body in objects(section(text, "PBXFileSystemSynchronizedBuildFileExceptionSet")):
        target = re.search(r"\btarget = ([0-9A-F]{24})", body)
        if target is None:
            raise SystemExit(f"exception set {oid} names no target")
        exception_sets[oid] = (target.group(1), string_list(body, "membershipExceptions"))

    target_names = {}
    target_groups = {}
    target_phases = {}
    for oid, body in objects(section(text, "PBXNativeTarget")):
        target_names[oid] = scalar(body, "name")
        target_groups[oid] = id_list(body, "fileSystemSynchronizedGroups")
        target_phases[target_names[oid]] = id_list(body, "buildPhases")

    groups = []
    for oid, body in objects(section(text, "PBXFileSystemSynchronizedRootGroup")):
        excluded = {}
        for set_id in id_list(body, "exceptions"):
            target, paths = exception_sets[set_id]
            excluded.setdefault(target_names[target], set()).update(paths)
        members = {target_names[t]: excluded.get(target_names[t], set())
                   for t, gs in target_groups.items() if oid in gs}
        groups.append((scalar(body, "path"), members))
    if not groups or not target_names:
        raise SystemExit(f"no synchronized groups or targets parsed from {PROJECT}")
    return groups, root_files(text, target_phases)


def targets_of(path, project):
    """Targets building `path`, or None when the project does not list it."""
    groups, roots = project
    if path in roots:
        return roots[path]
    for group_path, members in groups:
        prefix = group_path.rstrip("/") + "/"
        if not path.startswith(prefix):
            continue
        if not members:
            # A group no target lists (Configuration/) is read through build
            # settings (Info.plist, entitlements), not membership.
            return None
        relative = path[len(prefix):]
        return {target for target, excluded in members.items()
                if not any(relative == e or relative.startswith(e.rstrip("/") + "/") for e in excluded)}
    return None


def platforms(targets):
    unknown = targets - MACOS_TARGETS - IOS_TARGETS
    if unknown:
        return {"macos", "ios"}, f"unknown target {sorted(unknown)}"
    found = set()
    if targets & MACOS_TARGETS:
        found.add("macos")
    if targets & IOS_TARGETS:
        found.add("ios")
    return found, "targets " + (", ".join(sorted(targets)) or "none")


def classify(path, projects):
    if path == PROJECT or path.startswith("Petrichor.xcodeproj/"):
        return {"macos", "ios"}, "project file"
    memberships = [targets_of(path, project) for project in projects]
    known = [m for m in memberships if m is not None]
    if known:
        return platforms(set().union(*known))
    if NO_BUILD.search(path):
        return set(), "no build reads it"
    return {"macos", "ios"}, "not in the project"


def main():
    base, head = sys.argv[1], sys.argv[2]
    changed = [p for p in git("diff", "--name-only", "--no-renames", base, head).splitlines() if p]
    projects = []
    for rev in (base, head):
        try:
            projects.append(parse(git("show", f"{rev}:{PROJECT}")))
        except subprocess.CalledProcessError:
            pass  # project file absent at this revision
    if not projects:
        raise SystemExit(f"{PROJECT} missing at both revisions")

    affected = set()
    for path in changed:
        found, reason = classify(path, projects)
        affected |= found
        print(f"{path}: {'+'.join(sorted(found)) or '-'} ({reason})", file=sys.stderr)
    print(f"macos={'true' if 'macos' in affected else 'false'}")
    print(f"ios={'true' if 'ios' in affected else 'false'}")
    print(f"code={'true' if affected else 'false'}")


if __name__ == "__main__":
    main()
