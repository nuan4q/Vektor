#!/usr/bin/env python3
"""Static verification for the Vektor project.

This repository is authored on a machine without Xcode, so nothing here replaces
`xcodebuild`. What it does instead is fail loudly on the mistakes that a compiler would
otherwise catch much later:

1. project.pbxproj structure — objectVersion, no synchronized groups, every referenced
   object defined, every group/phase path resolving to a file that exists, and every
   source file on disk participating in a target.
2. Swift 5.9 / iOS 17.2 conformance — banned Swift 6 attributes, iOS 18+ and iOS 26 APIs,
   and unbalanced braces or `#if` blocks per file.
3. Package manifests — `// swift-tools-version: 5.9` everywhere.
4. Property lists and asset catalogs — well-formed XML/JSON.

Exit code 0 means "no structural finding". It does not mean "builds".
"""

from __future__ import annotations

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "Vektor.xcodeproj" / "project.pbxproj"

IOS_SOURCE_DIR = ROOT / "Vektor"
WATCH_SOURCE_DIR = ROOT / "VektorWatch"
PACKAGES_DIR = ROOT / "Packages"

BANNED_TOKENS = {
    "@Entry": "Swift 5.10 / iOS 18 environment-entry macro",
    "MeshGradient": "iOS 18 API",
    "onGeometryChange": "iOS 18 API",
    "onScrollGeometryChange": "iOS 18 API",
    "pointerStyle": "iOS 18 API",
    "sharedBackgroundVisibility": "iOS 26 toolbar API",
    "ToolbarSpacer": "iOS 26 toolbar API",
    "SpeechAnalyzer": "iOS 26 speech API",
    "SpeechTranscriber": "iOS 26 speech API",
    "AssetInventory": "iOS 26 API",
    "LocalizedStringResource": "forbidden without an explicit Text wrapper",
    "@concurrent": "Swift 6 attribute",
    "nonisolated(unsafe)": "Swift 5.10+ attribute",
    ".count(where:": "Swift 6 standard library",
    "SWIFT_DEFAULT_ACTOR_ISOLATION": "Swift 6 build setting",
    "PBXFileSystemSynchronizedRootGroup": "Xcode 16 project format",
}

failures: list[str] = []
notes: list[str] = []


def fail(message: str) -> None:
    failures.append(message)


# ── project.pbxproj ────────────────────────────────────────────────────────────────────


def strip_comments(text: str) -> str:
    return re.sub(r"/\*.*?\*/", "", text, flags=re.S)


def parse_blocks(text: str) -> dict[str, dict[str, str]]:
    """Parses `ID = { ... };` objects, including single-line ones.

    A regex cannot do this: project objects may contain nested dictionaries and may sit on
    one line (file references) or many (targets, groups). The scanner tracks brace depth.
    """
    blocks: dict[str, dict[str, str]] = {}
    header = re.compile(r"([0-9A-F]{24})\s*=\s*\{")
    index = 0
    length = len(text)
    while True:
        match = header.search(text, index)
        if not match:
            break
        identifier = match.group(1)
        start = match.end() - 1
        depth = 0
        cursor = start
        while cursor < length:
            character = text[cursor]
            if character == "{":
                depth += 1
            elif character == "}":
                depth -= 1
                if depth == 0:
                    break
            cursor += 1
        body = text[start + 1 : cursor]
        index = cursor + 1

        fields: dict[str, str] = {}
        isa = re.search(r"isa = (\w+);", body)
        if isa:
            fields["isa"] = isa.group(1)
        path = re.search(r"\bpath = (?:\"([^\"]*)\"|([^;]+));", body)
        if path:
            fields["path"] = path.group(1) if path.group(1) is not None else path.group(2).strip()
        children = re.search(r"\bchildren = \((.*?)\);", body, re.S)
        if children:
            fields["children"] = " ".join(re.findall(r"([0-9A-F]{24})", children.group(1)))
        files = re.search(r"\bfiles = \((.*?)\);", body, re.S)
        if files:
            fields["files"] = " ".join(re.findall(r"([0-9A-F]{24})", files.group(1)))
        file_ref = re.search(r"fileRef = ([0-9A-F]{24})", body)
        if file_ref:
            fields["fileRef"] = file_ref.group(1)
        build_phases = re.search(r"\bbuildPhases = \((.*?)\);", body, re.S)
        if build_phases:
            fields["buildPhases"] = " ".join(re.findall(r"([0-9A-F]{24})", build_phases.group(1)))
        product_ref = re.search(r"productReference = ([0-9A-F]{24})", body)
        if product_ref:
            fields["productReference"] = product_ref.group(1)
        source_tree = re.search(r"sourceTree = (\"[^\"]*\"|\w+);", body)
        if source_tree:
            fields["sourceTree"] = source_tree.group(1).strip('"')
        blocks[identifier] = fields
    return blocks


def resolve_group(
    group_id: str,
    base: Path,
    blocks: dict[str, dict[str, str]],
    seen: set[str] | None = None,
) -> list[tuple[str, Path]]:
    seen = seen or set()
    if group_id in seen:
        return []
    seen.add(group_id)
    entry = blocks[group_id]
    current = base / entry["path"] if entry.get("path") else base
    resolved: list[tuple[str, Path]] = []
    for child in entry.get("children", "").split():
        child_entry = blocks.get(child)
        if not child_entry:
            fail(f"pbxproj: group {group_id} references undefined child {child}")
            continue
        if child_entry.get("isa") == "PBXGroup":
            resolved.extend(resolve_group(child, current, blocks, seen))
        elif child_entry.get("sourceTree") == "BUILT_PRODUCTS_DIR":
            # Build products do not exist until Xcode builds them.
            continue
        else:
            path = current / child_entry.get("path", child)
            resolved.append((child, path))
    return resolved


def check_project() -> None:
    if not PROJECT.exists():
        fail("Vektor.xcodeproj/project.pbxproj is missing; run tools/generate_project.py")
        return

    raw = PROJECT.read_text(encoding="utf-8")
    if "objectVersion = 56;" not in raw:
        fail("pbxproj: objectVersion is not 56")
    if "PBXFileSystemSynchronizedRootGroup" in raw:
        fail("pbxproj: uses PBXFileSystemSynchronizedRootGroup (Xcode 16 format)")

    clean = strip_comments(raw)
    depth = 0
    for character in clean:
        if character == "{":
            depth += 1
        elif character == "}":
            depth -= 1
            if depth < 0:
                break
    if depth != 0:
        fail("pbxproj: unbalanced braces")

    blocks = parse_blocks(clean)
    if not blocks:
        fail("pbxproj: no objects parsed")
        return

    defined = set(blocks)
    referenced = set(re.findall(r"\b([0-9A-F]{24})\b", strip_comments(raw)))
    undefined = referenced - defined
    if undefined:
        fail(f"pbxproj: {len(undefined)} referenced object(s) undefined: {sorted(undefined)[:5]}")

    project_id = re.search(r"rootObject = ([0-9A-F]{24})", raw)
    if not project_id:
        fail("pbxproj: no rootObject")
        return
    project = blocks.get(project_id.group(1), {})
    main_group = re.search(r"mainGroup = ([0-9A-F]{24})", raw)
    if not main_group:
        fail("pbxproj: no mainGroup")
        return

    resolved = resolve_group(main_group.group(1), ROOT, blocks)
    missing = [(identifier, path) for identifier, path in resolved if not path.exists()]
    for identifier, path in missing:
        fail(f"pbxproj: file reference {identifier} points at a missing path: {path.relative_to(ROOT)}")

    on_disk = {
        path.resolve()
        for path in list(IOS_SOURCE_DIR.rglob("*.swift")) + list(WATCH_SOURCE_DIR.rglob("*.swift"))
        if not path.name.startswith("._")
    }
    in_project = {path.resolve() for _, path in resolved if path.suffix == ".swift"}
    unlisted = on_disk - in_project
    for path in sorted(unlisted):
        fail(f"pbxproj: source file not referenced by the project: {path.relative_to(ROOT)}")

    # Sources phases must cover exactly the target's files.
    targets = [identifier for identifier, fields in blocks.items() if fields.get("isa") == "PBXNativeTarget"]
    if len(targets) != 2:
        fail(f"pbxproj: expected 2 native targets, found {len(targets)}")
    for target in targets:
        fields = blocks[target]
        product_path = blocks.get(fields.get("productReference", ""), {}).get("path", "")
        expected = IOS_SOURCE_DIR if product_path == "Vektor.app" else WATCH_SOURCE_DIR
        phase_ids = fields.get("buildPhases", "").split()
        source_phase = next(
            (identifier for identifier in phase_ids if blocks.get(identifier, {}).get("isa") == "PBXSourcesBuildPhase"),
            None,
        )
        if not source_phase:
            fail(f"pbxproj: target {product_path} has no Sources phase")
            continue
        build_files = blocks[source_phase].get("files", "").split()
        compiled = set()
        for build_file in build_files:
            reference = blocks.get(build_file, {}).get("fileRef")
            path = next((p for identifier, p in resolved if identifier == reference), None)
            if path:
                compiled.add(path.resolve())
        expected_files = {path.resolve() for path in expected.rglob("*.swift") if not path.name.startswith("._")}
        for path in sorted(expected_files - compiled):
            fail(f"pbxproj: {product_path} does not compile {path.relative_to(ROOT)}")

    if "XCLocalSwiftPackageReference" not in raw:
        fail("pbxproj: no local Swift package reference for VektorCore")

    notes.append(f"pbxproj: {len(blocks)} objects, {len(resolved)} file references resolved")


# ── Swift sources ─────────────────────────────────────────────────────────────────────


def strip_swift_literals_and_comments(text: str) -> str:
    output: list[str] = []
    index = 0
    length = len(text)
    state = "code"
    while index < length:
        character = text[index]
        two = text[index : index + 2]
        if state == "code":
            if two == "//":
                state = "line-comment"
                index += 2
                continue
            if two == "/*":
                state = "block-comment"
                index += 2
                continue
            if character == '"':
                if text[index : index + 3] == '"""':
                    state = "multiline-string"
                    index += 3
                    continue
                state = "string"
                index += 1
                continue
            output.append(character)
            index += 1
            continue
        if state == "line-comment":
            if character == "\n":
                state = "code"
                output.append("\n")
            index += 1
            continue
        if state == "block-comment":
            if two == "*/":
                state = "code"
                index += 2
                continue
            index += 1
            continue
        if state == "string":
            if character == "\\":
                index += 2
                continue
            if character == "\n":
                state = "code"
                output.append(character)
                index += 1
                continue
            if character == '"':
                state = "code"
            index += 1
            continue
        if state == "multiline-string":
            if text[index : index + 3] == '"""':
                state = "code"
                index += 3
                continue
            index += 1
            continue
    return "".join(output)


def check_swift_file(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    relative = path.relative_to(ROOT)
    stripped = strip_swift_literals_and_comments(text)

    # Scan code only: documentation is allowed to name the API it avoids.
    for token, reason in BANNED_TOKENS.items():
        if token == "LocalizedStringResource" and "import AppIntents" in stripped:
            continue
        if token in stripped:
            fail(f"{relative}: uses {token!r} ({reason})")

    for opener, closer, label in (("{", "}", "braces"), ("(", ")", "parentheses"), ("[", "]", "brackets")):
        if stripped.count(opener) != stripped.count(closer):
            fail(
                f"{relative}: unbalanced {label} "
                f"({stripped.count(opener)} {opener} vs {stripped.count(closer)} {closer})"
            )

    ifs = len(re.findall(r"^\s*#if\b", stripped, re.M))
    endifs = len(re.findall(r"^\s*#endif\b", stripped, re.M))
    if ifs != endifs:
        fail(f"{relative}: unbalanced conditional compilation ({ifs} #if vs {endifs} #endif)")

    if re.search(r"^\s*import\s+VektorCore\b", stripped, re.M):
        notes.append(f"{relative}: depends on VektorCore")


def check_sources() -> None:
    files = sorted(IOS_SOURCE_DIR.rglob("*.swift")) + sorted(WATCH_SOURCE_DIR.rglob("*.swift"))
    files += sorted(PACKAGES_DIR.rglob("*.swift"))
    files = [p for p in files if not p.name.startswith("._")]
    if not files:
        fail("no Swift sources found")
    for path in files:
        check_swift_file(path)
    notes.append(f"scanned {len(files)} Swift files")


# ── Packages ─────────────────────────────────────────────────────────────────────────


def check_packages() -> None:
    manifests = sorted(PACKAGES_DIR.glob("*/Package.swift"))
    if len(manifests) != 2:
        fail(f"expected 2 local packages under Packages/, found {len(manifests)}")
    for manifest in manifests:
        first_line = manifest.read_text(encoding="utf-8").splitlines()[0]
        if first_line.strip() != "// swift-tools-version: 5.9":
            fail(f"{manifest.relative_to(ROOT)}: tools version is {first_line!r}, expected 5.9")
        body = manifest.read_text(encoding="utf-8")
        if ".iOS(.v17)" not in body:
            fail(f"{manifest.relative_to(ROOT)}: iOS 17 platform not declared")
        if ".watchOS(.v10)" not in body:
            fail(f"{manifest.relative_to(ROOT)}: watchOS 10 platform not declared")

    math = PACKAGES_DIR / "SwiftUIMath"
    if not (math / "VENDORING.md").exists():
        fail("Packages/SwiftUIMath/VENDORING.md is missing")
    required = (
        "Math.swift",
        "TypesettingStyle.swift",
        "RenderingMode.swift",
        "Font.swift",
        "Internal/Display/Typesetter.swift",
        "Internal/Syntax/Parser.swift",
        "Internal/Font/FontRegistry.swift",
        "mathFonts.bundle/latinmodern-math.otf",
        "mathFonts.bundle/latinmodern-math.plist",
    )
    for name in required:
        if not (math / "Sources" / "SwiftUIMath" / name).exists():
            fail(f"Packages/SwiftUIMath/Sources/SwiftUIMath/{name} is missing")
    for name in ("TypesettingStyle.swift", "RenderingMode.swift", "Font.swift"):
        source = math / "Sources" / "SwiftUIMath" / name
        if source.exists():
            text = source.read_text(encoding="utf-8")
            if "@Entry" in text or "EnvironmentKey" not in text:
                fail(f"SwiftUIMath: {name}: the @Entry replacement (EnvironmentKey) is wrong")
    registry = math / "Sources" / "SwiftUIMath" / "Internal/Font/FontRegistry.swift"
    if registry.exists() and "Bundle.module" in registry.read_text(encoding="utf-8"):
        fail("SwiftUIMath: FontRegistry.swift still uses Bundle.module")


# ── Resources ────────────────────────────────────────────────────────────────────────


def check_resources() -> None:
    for plist in sorted(ROOT.rglob("Info.plist")) + sorted(ROOT.rglob("*.entitlements")):
        if plist.name.startswith("._"):
            continue
        try:
            ET.parse(plist)
        except ET.ParseError as error:
            fail(f"{plist.relative_to(ROOT)}: invalid XML ({error})")

    for catalog in sorted(ROOT.rglob("*.xcassets")):
        for path in sorted(catalog.rglob("*.json")):
            if path.name.startswith("._"):
                continue
            try:
                json.loads(path.read_text(encoding="utf-8"))
            except json.JSONDecodeError as error:
                fail(f"{path.relative_to(ROOT)}: invalid JSON ({error})")

    ios_plist = IOS_SOURCE_DIR / "Info.plist"
    watch_plist = WATCH_SOURCE_DIR / "Info.plist"
    if ios_plist.exists():
        text = ios_plist.read_text(encoding="utf-8")
        for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"):
            if key not in text:
                fail(f"Vektor/Info.plist: {key} missing")
    if watch_plist.exists():
        text = watch_plist.read_text(encoding="utf-8")
        for key in ("WKApplication", "WKCompanionAppBundleIdentifier", "NSMicrophoneUsageDescription"):
            if key not in text:
                fail(f"VektorWatch/Info.plist: {key} missing")


def main() -> int:
    check_project()
    check_sources()
    check_packages()
    check_resources()

    for note in notes:
        if note.startswith("scanned") or note.startswith("pbxproj:"):
            print(f"  - {note}")

    if failures:
        print(f"\n{len(failures)} finding(s):")
        for message in failures:
            print(f"  x {message}")
        return 1

    print("\nStatic verification passed.")
    print("Not verified here: compilation, linking, asset compilation, code signing, and runtime behaviour.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
