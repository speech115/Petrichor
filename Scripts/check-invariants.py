#!/usr/bin/env python3
"""Mechanical architectural, concurrency, and safety invariant checks for Petrichor.

Replaces prose rules that used to live in AGENTS.md / CODING_STANDARDS.md with
deterministic, fast (<0.2s) verification runnable locally, in pre-push, and in CI.
"""

from __future__ import annotations

import json
import pathlib
import re
import subprocess
import sys
import tempfile
from collections import Counter

# The six platform seams — the ONLY files outside Views/ and Tests/ allowed to
# branch on `#if os(...)`.
SEAM_IF_OS_ALLOWLIST = frozenset({
    "Core/Playback/PlaybackEngine.swift",
    "Core/Metadata/MetadataEngine.swift",
    "Core/Playback/PlaybackJournalFiles.swift",
    "Utilities/AppearanceApplier.swift",
    "Utilities/ImageUtils.swift",
    "Utilities/LibraryPathStore.swift",
    "Utilities/PlatformShims.swift",
})

# Legacy `#if !os(macOS)` count in Views/ — frozen so no new iOS branches creep
# into macOS-only Views/.
VIEWS_NON_MACOS_LEGACY_BUDGET: dict[str, int] = {}

APPKIT_IMPORT_ALLOWLIST_FILES = frozenset({
    "Application/AppDelegate.swift",
    "Application/WindowDelegate.swift",
    "Utilities/AppearanceApplier.swift",
    "Utilities/ImageUtils.swift",
    "Utilities/PlatformShims.swift",
})

UIKIT_IMPORT_ALLOWLIST_FILES = frozenset({
    "Utilities/AppearanceApplier.swift",
    "Utilities/ImageUtils.swift",
    "Utilities/PlatformShims.swift",
    # Legacy cross-compiled shims in Views/Components/ — frozen, no new files.
    "Views/Components/ActivityAnimation.swift",
    "Views/Components/FocusStableMaterial.swift",
    "Views/Components/Widgets/IconOnlyDropdown.swift",
    "Views/Components/Widgets/MarqueeText.swift",
    "Views/Components/Widgets/SearchInputField.swift",
    "Views/Components/Widgets/VerticalSlider.swift",
})

AVFOUNDATION_CALLBACK_FILES = (
    "iOS/AVQueuePlayerBackend.swift",
    "iOS/AudioSessionController.swift",
)

FORBIDDEN_SWIFTLINT_DISABLES = (
    "force_unwrapping",
    "force_cast",
    "no_force_cast",
    "force_try",
    "no_force_try",
)

IF_OS_RE = re.compile(r"^\s*#(if|elseif)\b.*\bos\(")
VIEWS_IOS_RE = re.compile(r"^\s*#(if|elseif)\b.*(!\s*os\(macOS\)|os\(iOS\))")
CONTAINER_PATH_ASSIGN_RE = re.compile(r"container\[\s*Columns\.path\s*\]\s*=\s*(.+)")
ENCODE_PATH_CALL_RE = re.compile(r"encode\(\s*([^,)]+),\s*forKey:\s*\.path\s*\)")
RAW_URL_PATH_RE = re.compile(r"\.(path|absoluteString)\b")
DISPLAY_FIELD_RE = re.compile(r"\bdisplay(Artist|Album|Genre|Composer|Year)\b")
DISALLOWED_DISABLE_RE = re.compile(
    r"swiftlint:disable(?::(?:next|previous|this))?\b.*\b("
    + "|".join(FORBIDDEN_SWIFTLINT_DISABLES)
    + r")\b"
)
UNINSTALL_RE = re.compile(r"\bdevicectl\s+device\s+uninstall\b")
REMOVE_EXISTING_RE = re.compile(r"--remove-existing-content\b")
# Swift treats "\r\n" as a single extended grapheme cluster (Character), so
# String.contains("\r") and String.contains("\n") silently miss CRLF.
CRLF_GRAPHEME_CONTAINS_RE = re.compile(r'(?<!unicodeScalars)\.contains\(\s*"(?:\\r|\\n)"\s*\)')

DECLARATION_RE = re.compile(
    r"^\s*((?:@\w+(?:\([^)]*\))?\s+)*(?:\w+(?:\(\w+\))?\s+)*?)"
    r"(func|var|let|class|struct|enum|actor|protocol|typealias)\s+`?(\w+)"
)
PROTOCOL_RE = re.compile(r"^\s*(?:\w+\s+)*protocol\s+(\w+)")
CONFORMANCE_RE = re.compile(r"\b(?:class|struct|enum|actor|extension)\s+[\w.]+(?:<[^{]*>)?\s*:\s*([^{]+)\{")
# Named only by their declaration because a framework calls them.
FRAMEWORK_ENTRY_RE = re.compile(
    r"^(application|window|tableView|player|menu|gesture|control|(make|update|dismantle)(UI|NS))[A-Z]"
    r"|(Intent|Shortcuts|Previews)$"
    r"|^(animatableData|appDelegate|appShortcuts|callAsFunction|caseDisplayRepresentations"
    r"|databaseSelection|dropEntered|dropExited|performDrop|handleUIGestureRecognizerAction|package|PetrichorWidgets)$"
)


def strip_comment(line: str) -> str:
    # `://` inside a URL literal is not a comment.
    return re.split(r"(?<!:)//", line, maxsplit=1)[0]


def iter_swift_files(root: pathlib.Path) -> list[pathlib.Path]:
    excluded = {".git", ".build", "DerivedData", ".scratch", ".spm", ".claude"}
    files: list[pathlib.Path] = []
    for path in sorted(root.rglob("*.swift")):
        if any(part in excluded for part in path.parts):
            continue
        files.append(path)
    return files


def check_abstractions(root: pathlib.Path) -> list[str]:
    """Code must earn its place: no unused declarations, no protocol with a single conformer."""
    words: Counter[str] = Counter()
    conformances: Counter[str] = Counter()
    declarations: list[tuple[str, int, str]] = []
    protocols: list[tuple[str, int, str]] = []
    for path in iter_swift_files(root):
        rel = path.relative_to(root).as_posix()
        lines = [strip_comment(line) for line in path.read_text(encoding="utf-8", errors="ignore").splitlines()]
        source = "\n".join(lines)
        words.update(re.findall(r"\w+", source))
        for m in CONFORMANCE_RE.finditer(source):
            conformances.update(set(re.findall(r"\w+", m.group(1))))
        if rel.startswith("Tests/") or "/Tests/" in rel:
            continue
        for lineno, line in enumerate(lines, 1):
            if m := PROTOCOL_RE.match(line):
                protocols.append((rel, lineno, m.group(1)))
            m = DECLARATION_RE.match(line)
            if m and "override" not in m.group(1) and not FRAMEWORK_ENTRY_RE.search(m.group(3)):
                declarations.append((rel, lineno, m.group(3)))
    return [
        f"{rel}:{lineno}: `{name}` is never used. Delete it."
        for rel, lineno, name in declarations if words[name] == 1
    ] + [
        f"{rel}:{lineno}: protocol `{name}` has {conformances[name]} conformer(s). "
        f"Use the concrete type, or an enum when the cases are known."
        for rel, lineno, name in protocols if conformances[name] < 2
    ]


def check_repo(root: pathlib.Path, *, check_git: bool = True) -> list[str]:
    errors = check_abstractions(root)

    for path in iter_swift_files(root):
        rel = path.relative_to(root).as_posix()
        lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
        in_tests = rel.startswith("Tests/")
        in_views = rel.startswith("Views/")
        in_ios = rel.startswith("iOS/") or rel.startswith("PetrichorWidgets/")

        # 1. Six seams only for `#if os(...)` outside Views/ and Tests/.
        if not in_tests and not in_views and rel not in SEAM_IF_OS_ALLOWLIST:
            for lineno, line in enumerate(lines, 1):
                if IF_OS_RE.match(line):
                    errors.append(
                        f"{rel}:{lineno}: `#if os(...)` outside the 6 platform seams "
                        f"and Views/. Route platform differences through a seam."
                    )

        # 2. No new `#if os(iOS)` / `#if !os(macOS)` inside macOS-only Views/.
        if in_views:
            non_mac_hits = [
                (lineno, line.strip())
                for lineno, line in enumerate(lines, 1)
                if VIEWS_IOS_RE.match(line)
            ]
            budget = VIEWS_NON_MACOS_LEGACY_BUDGET.get(rel, 0)
            if len(non_mac_hits) > budget:
                lineno, text = non_mac_hits[budget]
                errors.append(
                    f"{rel}:{lineno}: `{text}` adds an iOS branch inside macOS-only Views/ "
                    f"(legacy budget: {budget}). Put iOS screens in iOS/."
                )

        # 3. Platform framework import boundaries.
        if not in_tests:
            for lineno, line in enumerate(lines, 1):
                stripped = line.strip()
                if stripped == "import AppKit":
                    if not in_views and rel not in APPKIT_IMPORT_ALLOWLIST_FILES:
                        errors.append(
                            f"{rel}:{lineno}: `import AppKit` outside Views/ and platform seams."
                        )
                elif stripped == "import UIKit":
                    if not in_ios and rel not in UIKIT_IMPORT_ALLOWLIST_FILES:
                        errors.append(
                            f"{rel}:{lineno}: `import UIKit` outside iOS/ and platform seams."
                        )

        # 4. DB path writes must go through LibraryPathStore.storedPath(for:).
        if rel.startswith(("Models/", "Managers/Database/")):
            for lineno, line in enumerate(lines, 1):
                code = strip_comment(line)
                assigned_value = None
                if m := CONTAINER_PATH_ASSIGN_RE.search(code):
                    assigned_value = m.group(1)
                elif m := ENCODE_PATH_CALL_RE.search(code):
                    assigned_value = m.group(1)
                if (
                    assigned_value is not None
                    and "LibraryPathStore.storedPath" not in assigned_value
                    and RAW_URL_PATH_RE.search(assigned_value)
                ):
                    errors.append(
                        f"{rel}:{lineno}: direct `.path`/`.absoluteString` written to DB; "
                        f"use `LibraryPathStore.storedPath(for:)`."
                    )

        # 5. Forbidden swiftlint:disable on safety rules in production code.
        if not in_tests:
            for lineno, line in enumerate(lines, 1):
                if DISALLOWED_DISABLE_RE.search(line):
                    errors.append(
                        f"{rel}:{lineno}: disabling force-unwrap/cast/try SwiftLint rules "
                        f"is forbidden."
                    )

        # 6. `display*` localized sentinel fields are UI-only (not DB/Core logic).
        if rel.startswith(("Managers/Database/", "Core/")):
            for lineno, line in enumerate(lines, 1):
                code = strip_comment(line)
                if DISPLAY_FIELD_RE.search(code):
                    errors.append(
                        f"{rel}:{lineno}: `display*` sentinel field used in DB/Core logic; "
                        f"use raw fields for sorting/grouping/queries."
                    )

        # 7. AVFoundation `@objc` callbacks must be `nonisolated`.
        if rel in AVFOUNDATION_CALLBACK_FILES or rel.startswith("Core/Playback/"):
            for lineno, line in enumerate(lines, 1):
                code = strip_comment(line)
                if "@objc" in code and "nonisolated" not in code:
                    errors.append(
                        f"{rel}:{lineno}: `@objc` playback/audio-session callback must be "
                        f"`nonisolated` so AVFoundation threads cannot touch @MainActor state."
                    )

        # 8. String.contains("\r") / .contains("\n") misses CRLF ("\r\n") grapheme clusters.
        if not in_tests:
            for lineno, line in enumerate(lines, 1):
                code = strip_comment(line)
                if CRLF_GRAPHEME_CONTAINS_RE.search(code):
                    errors.append(
                        f"{rel}:{lineno}: `String.contains(\"\\r\"/\"\\n\")` misses CRLF "
                        f"grapheme clusters (`\"\\r\\n\"`); inspect `.unicodeScalars` or `CharacterSet.newlines`."
                    )

    # 8. Tracked scripts must never uninstall the phone app or wipe Documents.
    script_roots = (".claude/skills", "Scripts", ".github", ".githooks")
    for rel_dir in script_roots:
        base = root / rel_dir
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.suffix not in {".sh", ".py", ".yml", ".yaml", ""}:
                continue
            rel = path.relative_to(root).as_posix()
            if rel == "Scripts/check-invariants.py":
                continue
            for lineno, line in enumerate(
                path.read_text(encoding="utf-8", errors="ignore").splitlines(), 1
            ):
                stripped = line.lstrip()
                if stripped.startswith("#"):
                    continue
                if UNINSTALL_RE.search(line):
                    errors.append(
                        f"{rel}:{lineno}: `devicectl device uninstall` wipes the iPhone music library."
                    )
                if REMOVE_EXISTING_RE.search(line):
                    errors.append(
                        f"{rel}:{lineno}: `--remove-existing-content` wipes container destination."
                    )

    # 9. Secrets & Claude Code permission guardrails.
    gitignore = root / ".gitignore"
    if gitignore.exists():
        if "Configuration/Secrets.xcconfig" not in gitignore.read_text(encoding="utf-8"):
            errors.append(".gitignore: missing `Configuration/Secrets.xcconfig`.")

    settings_path = root / ".claude/settings.json"
    if settings_path.exists():
        settings = json.loads(settings_path.read_text(encoding="utf-8"))
        denies = set(settings.get("permissions", {}).get("deny", []))
        required_denies = {
            "Read(./Configuration/Secrets.xcconfig)",
            "Edit(./Configuration/Secrets.xcconfig)",
            "Bash(xcrun devicectl device uninstall:*)",
            "Bash(devicectl device uninstall:*)",
        }
        missing = sorted(required_denies - denies)
        if missing:
            errors.append(
                f".claude/settings.json: missing required safety deny rules: {', '.join(missing)}"
            )

    if check_git:
        tracked = subprocess.run(
            ["git", "ls-files", "Configuration/Secrets.xcconfig"],
            cwd=root,
            capture_output=True,
            text=True,
            check=False,
        )
        if tracked.stdout.strip():
            errors.append("Configuration/Secrets.xcconfig is tracked in git; remove it immediately.")

    # 10. No Sparkle; Crescendo must stay excluded from PetrichoriOS.
    pbxproj = root / "Petrichor.xcodeproj/project.pbxproj"
    if pbxproj.exists():
        pbx = pbxproj.read_text(encoding="utf-8", errors="ignore")
        if "Sparkle" in pbx:
            errors.append("Petrichor.xcodeproj/project.pbxproj: Sparkle reference found.")
        ios_target_match = re.search(
            r"/\* PetrichoriOS \*/ = \{(.*?)\n\t\t\};",
            pbx,
            re.DOTALL,
        )
        if ios_target_match:
            ios_target_body = ios_target_match.group(1)
            pkg_match = re.search(
                r"packageProductDependencies = \((.*?)\);",
                ios_target_body,
                re.DOTALL,
            )
            if pkg_match and "Crescendo" in pkg_match.group(1):
                errors.append(
                    "Petrichor.xcodeproj/project.pbxproj: Crescendo package product linked into PetrichoriOS."
                )
            phases_match = re.search(
                r"buildPhases = \((.*?)\);",
                ios_target_body,
                re.DOTALL,
            )
            if phases_match:
                fw_phase_match = re.search(
                    r"([A-F0-9]+)\s+/\*\s*Frameworks\s*\*/",
                    phases_match.group(1),
                )
                if fw_phase_match:
                    phase_id = fw_phase_match.group(1)
                    phase_match = re.search(
                        rf"{phase_id} /\* Frameworks \*/ = \{{(.*?)\n\t\t\}};",
                        pbx,
                        re.DOTALL,
                    )
                    if phase_match and "Crescendo" in phase_match.group(1):
                        errors.append(
                            "Petrichor.xcodeproj/project.pbxproj: Crescendo framework linked into PetrichoriOS."
                        )

    # 11. Every XCTestCase class in Tests/PetrichoriOSUITests/ must be listed in
    # `.github/workflows/ci.yml`'s `ios-ui-tests` shard matrix so new UI test
    # classes can never be silently skipped.
    uitests_dir = root / "Tests/PetrichoriOSUITests"
    ci_workflow = root / ".github/workflows/ci.yml"
    if uitests_dir.exists() and ci_workflow.exists():
        ci_text = ci_workflow.read_text(encoding="utf-8", errors="ignore")
        class_re = re.compile(
            r"^\s*(?:@[A-Za-z_][A-Za-z0-9_]*\s+)*(?:final\s+)?class\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*XCTestCase\b"
        )
        for swift_file in sorted(uitests_dir.glob("*.swift")):
            for line in swift_file.read_text(encoding="utf-8", errors="ignore").splitlines():
                if m := class_re.match(line):
                    cls_name = m.group(1)
                    if f"PetrichoriOSUITests/{cls_name}" not in ci_text:
                        rel = swift_file.relative_to(root).as_posix()
                        errors.append(
                            f"{rel}: `{cls_name}` is not listed in `.github/workflows/ci.yml` "
                            f"`ios-ui-tests` matrix shards (would be silently skipped in CI)."
                        )

    return errors


def run_self_test() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        cases = {
            "Core/BadSeam.swift": "#if os(iOS)\n#endif\n",
            "Views/BadView.swift": "#if os(iOS)\n#endif\n",
            "Core/BadImport.swift": "import AppKit\n",
            "Managers/BadUIKit.swift": "import UIKit\n",
            "Models/Core/BadModel.swift": "container[Columns.path] = url.path\n",
            "Models/Core/GoodModel.swift": "container[Columns.path] = storedPath\n",
            "Core/BadDisable.swift": "// swiftlint:disable:next force_unwrapping\n",
            "Core/BadDisplay.swift": "let x = track.displayArtist\n",
            "iOS/AVQueuePlayerBackend.swift": "@objc private func handleEnd() {}\n",
            "Core/BadCRLF.swift": 'let bad = path.contains("\\n")\n',
            "Core/BadProtocol.swift": "protocol Lonely {}\nstruct OnlyOne: Lonely {}\n",
            "Core/GoodProtocol.swift": (
                "protocol Shared {}\nstruct First: Shared {}\nstruct Second: Shared {}\nlet pair = (First(), Second())\n"
            ),
            "Scripts/bad.sh": "xcrun devicectl device uninstall app --device X org.Petrichor.ios\n",
            "Tests/PetrichoriOSUITests/UnlistedUITests.swift": "final class UnlistedUITests: XCTestCase {}\n",
            ".github/workflows/ci.yml": "tests: PetrichoriOSUITests/AccessibilityAuditUITests\n",
            ".gitignore": "",
            ".claude/settings.json": json.dumps({"permissions": {"deny": []}}),
            "Petrichor.xcodeproj/project.pbxproj": (
                "\t\t55A000000000000000000023 /* Frameworks */ = {\n"
                "\t\t\tisa = PBXFrameworksBuildPhase;\n"
                "\t\t\tfiles = (\n"
                "\t\t\t\t55A000000000000000000099 /* Crescendo in Frameworks */,\n"
                "\t\t\t);\n"
                "\t\t};\n"
                "\t\t55A000000000000000000020 /* PetrichoriOS */ = {\n"
                "\t\t\tisa = PBXNativeTarget;\n"
                "\t\t\tbuildPhases = (\n"
                "\t\t\t\t55A000000000000000000023 /* Frameworks */,\n"
                "\t\t\t);\n"
                "\t\t\tpackageProductDependencies = (\n"
                "\t\t\t\t552CE3E42FE3263900A5C93D /* Crescendo */,\n"
                "\t\t\t);\n"
                "\t\t};\n"
            ),
        }
        for rel, content in cases.items():
            p = root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content, encoding="utf-8")

        errs = check_repo(root, check_git=False)
        expected_substrings = [
            "Core/BadSeam.swift:1:",
            "Views/BadView.swift:1:",
            "Core/BadImport.swift:1:",
            "Managers/BadUIKit.swift:1:",
            "Models/Core/BadModel.swift:1:",
            "Core/BadDisable.swift:1:",
            "Core/BadDisplay.swift:1:",
            "iOS/AVQueuePlayerBackend.swift:1:",
            "Core/BadCRLF.swift:1:",
            "Core/BadProtocol.swift:1: protocol `Lonely`",
            "Core/BadProtocol.swift:2: `OnlyOne` is never used",
            "Scripts/bad.sh:1:",
            ".gitignore:",
            ".claude/settings.json:",
            "Crescendo package product linked into PetrichoriOS.",
            "Crescendo framework linked into PetrichoriOS.",
            "Tests/PetrichoriOSUITests/UnlistedUITests.swift:",
        ]
        missing = [s for s in expected_substrings if not any(s in e for e in errs)]
        false_positives = [e for e in errs if "GoodModel.swift" in e or "protocol `Shared`" in e]
        if missing or false_positives:
            print(
                "SELF-TEST FAILED",
                {"missing": missing, "false_positives": false_positives},
                file=sys.stderr,
            )
            return 1
        print(f"check-invariants self-test passed ({len(errs)} synthetic violations caught).")
        return 0


def main() -> int:
    if "--self-test" in sys.argv:
        return run_self_test()
    root = pathlib.Path(__file__).resolve().parent.parent
    errors = check_repo(root)
    if errors:
        for err in errors:
            print(f"error: {err}", file=sys.stderr)
        print(f"check-invariants: {len(errors)} violation(s) found.", file=sys.stderr)
        return 1
    print("check-invariants: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
