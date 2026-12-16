#!/usr/bin/env python3
"""Generate Vektor.xcodeproj (objectVersion 56, Xcode 14/15 compatible).

The project file is produced from the source tree instead of being maintained by hand:
file references, groups, and build phases cannot drift away from the files on disk, and
the output stays diff-reviewable.

Usage:
    python tools/generate_project.py            # writes Vektor.xcodeproj
    python tools/generate_project.py --check    # exits 1 if regeneration changes anything
"""

from __future__ import annotations

import argparse
import hashlib
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
IOS_SOURCE_DIR = ROOT / "Vektor"
WATCH_SOURCE_DIR = ROOT / "VektorWatch"

IOS_BUNDLE_ID = "com.vektor.app"
WATCH_BUNDLE_ID = "com.vektor.app.watchkitapp"
APP_GROUP = "group.com.vektor.shared"

IOS_DEPLOYMENT_TARGET = "17.2"
WATCH_DEPLOYMENT_TARGET = "10.2"

FILE_TYPES = {
    ".swift": "sourcecode.swift",
    ".plist": "text.plist.xml",
    ".entitlements": "text.plist.entitlements",
    ".xcassets": "folder.assetcatalog",
    ".lproj": "folder",
    ".strings": "text.plist.strings",
    ".json": "text.json",
    ".md": "net.daringfireball.markdown",
}

SOURCE_SUFFIXES = {".swift"}
RESOURCE_SUFFIXES = {".xcassets", ".lproj"}


def uid(*parts: str) -> str:
    digest = hashlib.md5("::".join(parts).encode("utf-8")).hexdigest().upper()
    return digest[:24]


def quote(value: str) -> str:
    if value == "":
        return '""'
    safe = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./")
    if all(character in safe for character in value):
        return value
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


@dataclass
class Node:
    """A directory or file in the generated group tree."""

    name: str
    path: Path
    is_directory: bool
    children: list["Node"] = field(default_factory=list)

    @property
    def object_id(self) -> str:
        # Relative and POSIX-normalised: object IDs must not depend on where the checkout
        # lives or on the platform's path separator.
        return uid("node", self.path.relative_to(ROOT).as_posix())

    @property
    def file_type(self) -> str:
        return FILE_TYPES.get(self.path.suffix, "text")


def build_tree(directory: Path) -> Node:
    node = Node(name=directory.name, path=directory, is_directory=True)
    for child in sorted(directory.iterdir(), key=lambda item: (item.is_file(), item.name.lower())):
        if child.name.startswith("."):
            continue
        if child.is_dir():
            if child.suffix in RESOURCE_SUFFIXES:
                node.children.append(Node(name=child.name, path=child, is_directory=False))
            else:
                node.children.append(build_tree(child))
        elif child.suffix in FILE_TYPES:
            node.children.append(Node(name=child.name, path=child, is_directory=False))
    return node


def flatten(node: Node) -> list[Node]:
    if not node.is_directory:
        return [node]
    collected: list[Node] = []
    for child in node.children:
        collected.extend(flatten(child))
    return collected


def walk(node: Node, parent_path: Path | None) -> list[tuple[Node, Path]]:
    """Every file with the directory that contains it, which is what a file reference
    resolves its path against."""
    if not node.is_directory:
        assert parent_path is not None
        return [(node, parent_path)]
    entries: list[tuple[Node, Path]] = []
    for child in node.children:
        entries.extend(walk(child, node.path))
    return entries


def relative_path(node: Node, parent_path: Path) -> str:
    return node.path.relative_to(parent_path).as_posix() if node.path != parent_path else node.name


def emit_group(node: Node, parent_path: Path | None, lines: list[str]) -> None:
    children = ",\n".join(f"\t\t\t\t{c.object_id} /* {c.name} */" for c in node.children)
    if parent_path is None:
        lines.append(
            f"\t\t{node.object_id} /* {node.name} */ = {{\n"
            f"\t\t\tisa = PBXGroup;\n"
            f"\t\t\tchildren = (\n{children},\n\t\t\t);\n"
            f"\t\t\tpath = {quote(node.name)};\n"
            f"\t\t\tsourceTree = \"<group>\";\n"
            f"\t\t}};"
        )
    else:
        lines.append(
            f"\t\t{node.object_id} /* {node.name} */ = {{\n"
            f"\t\t\tisa = PBXGroup;\n"
            f"\t\t\tchildren = (\n{children},\n\t\t\t);\n"
            f"\t\t\tpath = {quote(relative_path(node, parent_path))};\n"
            f"\t\t\tsourceTree = \"<group>\";\n"
            f"\t\t}};"
        )
    for child in node.children:
        if child.is_directory:
            emit_group(child, node.path, lines)


def emit_file_reference(node: Node, parent_path: Path) -> str:
    path = relative_path(node, parent_path)
    return (
        f"\t\t{node.object_id} /* {node.name} */ = {{isa = PBXFileReference; "
        f"lastKnownFileType = {node.file_type}; path = {quote(path)}; sourceTree = \"<group>\"; }};"
    )


def build_settings(target: str, debug: bool) -> dict[str, str]:
    common = {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ANALYZER_NONNULL": "YES",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CLANG_WARN_BOOL_CONVERSION": "YES",
        "CLANG_WARN_UNREACHABLE_CODE": "YES",
        "COPY_PHASE_STRIP": "NO",
        "ENABLE_STRICT_OBJC_MSGSEND": "YES",
        "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
        "GCC_C_LANGUAGE_STANDARD": "gnu17",
        "GCC_NO_COMMON_BLOCKS": "YES",
        "GCC_WARN_UNDECLARED_SELECTOR": "YES",
        "GCC_WARN_UNUSED_FUNCTION": "YES",
        "GCC_WARN_UNUSED_VARIABLE": "YES",
        "IPHONEOS_DEPLOYMENT_TARGET": IOS_DEPLOYMENT_TARGET,
        "WATCHOS_DEPLOYMENT_TARGET": WATCH_DEPLOYMENT_TARGET,
        "SDKROOT": "iphoneos",
        "SWIFT_VERSION": "5.0",
        "SWIFT_STRICT_CONCURRENCY": "minimal",
        "ENABLE_MODULE_VERIFIER": "NO",
    }
    if debug:
        common.update(
            {
                "DEBUG_INFORMATION_FORMAT": "dwarf",
                "ENABLE_TESTABILITY": "YES",
                "GCC_OPTIMIZATION_LEVEL": "0",
                "GCC_PREPROCESSOR_DEFINITIONS": "DEBUG=1 $(inherited)",
                "ONLY_ACTIVE_ARCH": "YES",
                "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
                "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
                "MTL_ENABLE_DEBUG_INFO": "INCLUDE_SOURCE",
            }
        )
    else:
        common.update(
            {
                "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
                "ENABLE_NS_ASSERTIONS": "NO",
                "SWIFT_COMPILATION_MODE": "wholemodule",
                "SWIFT_OPTIMIZATION_LEVEL": "-O",
                "MTL_ENABLE_DEBUG_INFO": "NO",
                "VALIDATE_PRODUCT": "YES",
            }
        )
    if target == "watch":
        common["SDKROOT"] = "watchos"
        common["WATCHOS_DEPLOYMENT_TARGET"] = WATCH_DEPLOYMENT_TARGET
    return common


def settings_block(settings: dict[str, str], indent: str = "\t\t\t\t") -> str:
    return "\n".join(f"{indent}{key} = {quote(value)};" for key, value in settings.items())


def generate() -> str:
    ios_tree = build_tree(IOS_SOURCE_DIR)
    watch_tree = build_tree(WATCH_SOURCE_DIR)
    ios_entries = walk(ios_tree, None)
    watch_entries = walk(watch_tree, None)
    ios_files = [entry[0] for entry in ios_entries]
    watch_files = [entry[0] for entry in watch_entries]

    ios_target_id = uid("target", "Vektor")
    watch_target_id = uid("target", "VektorWatch")
    project_id = uid("project", "Vektor")
    main_group_id = uid("group", "main")
    products_group_id = uid("group", "products")

    ios_product_id = uid("product", "Vektor.app")
    watch_product_id = uid("product", "VektorWatch.app")

    package_ref_id = uid("package", "VektorCore")
    ios_package_product_id = uid("packageProduct", "ios", "VektorCore")
    watch_package_product_id = uid("packageProduct", "watch", "VektorCore")

    def build_file_id(target: str, node: Node) -> str:
        return uid("buildfile", target, node.path.relative_to(ROOT).as_posix())

    def build_phase_id(target: str, phase: str) -> str:
        return uid("phase", target, phase)

    def config_list_id(target: str) -> str:
        return uid("configlist", target)

    def config_id(target: str, name: str) -> str:
        return uid("config", target, name)

    lines: list[str] = []
    lines.append("// !$*UTF8*$!")
    lines.append("{")
    lines.append("\tarchiveVersion = 1;")
    lines.append("\tclasses = {\n\t};")
    lines.append("\tobjectVersion = 56;")
    lines.append("\tobjects = {")

    # ── PBXBuildFile
    lines.append("\n/* Begin PBXBuildFile section */")
    for node in ios_files:
        if node.path.suffix in SOURCE_SUFFIXES:
            lines.append(
                f"\t\t{build_file_id('ios', node)} /* {node.name} in Sources */ = "
                f"{{isa = PBXBuildFile; fileRef = {node.object_id} /* {node.name} */; }};"
            )
        elif node.path.suffix in RESOURCE_SUFFIXES:
            lines.append(
                f"\t\t{build_file_id('ios', node)} /* {node.name} in Resources */ = "
                f"{{isa = PBXBuildFile; fileRef = {node.object_id} /* {node.name} */; }};"
            )
    for node in watch_files:
        if node.path.suffix in SOURCE_SUFFIXES:
            lines.append(
                f"\t\t{build_file_id('watch', node)} /* {node.name} in Sources */ = "
                f"{{isa = PBXBuildFile; fileRef = {node.object_id} /* {node.name} */; }};"
            )
        elif node.path.suffix in RESOURCE_SUFFIXES:
            lines.append(
                f"\t\t{build_file_id('watch', node)} /* {node.name} in Resources */ = "
                f"{{isa = PBXBuildFile; fileRef = {node.object_id} /* {node.name} */; }};"
            )
    lines.append(
        f"\t\t{uid('buildfile', 'ios', 'VektorCore')} /* VektorCore in Frameworks */ = "
        f"{{isa = PBXBuildFile; productRef = {ios_package_product_id} /* VektorCore */; }};"
    )
    lines.append(
        f"\t\t{uid('buildfile', 'watch', 'VektorCore')} /* VektorCore in Frameworks */ = "
        f"{{isa = PBXBuildFile; productRef = {watch_package_product_id} /* VektorCore */; }};"
    )
    lines.append(
        f"\t\t{uid('buildfile', 'embed', 'VektorWatch.app')} /* VektorWatch.app in Embed Watch Content */ = "
        f"{{isa = PBXBuildFile; fileRef = {watch_product_id} /* VektorWatch.app */; "
        f"settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};"
    )
    lines.append("/* End PBXBuildFile section */")

    # ── PBXContainerItemProxy / target dependency
    proxy_id = uid("proxy", "VektorWatch")
    lines.append("\n/* Begin PBXContainerItemProxy section */")
    lines.append(
        f"\t\t{proxy_id} /* PBXContainerItemProxy */ = {{\n"
        f"\t\t\tisa = PBXContainerItemProxy;\n"
        f"\t\t\tcontainerPortal = {project_id} /* Project object */;\n"
        f"\t\t\tproxyType = 1;\n"
        f"\t\t\tremoteGlobalIDString = {watch_target_id};\n"
        f"\t\t\tremoteInfo = VektorWatch;\n"
        f"\t\t}};"
    )
    lines.append("/* End PBXContainerItemProxy section */")

    # ── PBXCopyFilesBuildPhase (embed watch app)
    embed_phase_id = build_phase_id("ios", "embed")
    lines.append("\n/* Begin PBXCopyFilesBuildPhase section */")
    lines.append(
        f"\t\t{embed_phase_id} /* Embed Watch Content */ = {{\n"
        f"\t\t\tisa = PBXCopyFilesBuildPhase;\n"
        f"\t\t\tbuildActionMask = 2147483647;\n"
        f"\t\t\tdstPath = \"$(CONTENTS_FOLDER_PATH)/Watch\";\n"
        f"\t\t\tdstSubfolderSpec = 16;\n"
        f"\t\t\tfiles = (\n"
        f"\t\t\t\t{uid('buildfile', 'embed', 'VektorWatch.app')} /* VektorWatch.app in Embed Watch Content */,\n"
        f"\t\t\t);\n"
        f"\t\t\tname = \"Embed Watch Content\";\n"
        f"\t\t\trunOnlyForDeploymentPostprocessing = 0;\n"
        f"\t\t}};"
    )
    lines.append("/* End PBXCopyFilesBuildPhase section */")

    # ── PBXFileReference
    lines.append("\n/* Begin PBXFileReference section */")
    for node, parent in ios_entries:
        lines.append(emit_file_reference(node, parent))
    for node, parent in watch_entries:
        lines.append(emit_file_reference(node, parent))
    lines.append(
        f"\t\t{ios_product_id} /* Vektor.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; "
        f"includeInIndex = 0; path = Vektor.app; sourceTree = BUILT_PRODUCTS_DIR; }};"
    )
    lines.append(
        f"\t\t{watch_product_id} /* VektorWatch.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; "
        f"includeInIndex = 0; path = VektorWatch.app; sourceTree = BUILT_PRODUCTS_DIR; }};"
    )
    lines.append("/* End PBXFileReference section */")

    # ── PBXFrameworksBuildPhase
    lines.append("\n/* Begin PBXFrameworksBuildPhase section */")
    for target, target_id in (("ios", ios_target_id), ("watch", watch_target_id)):
        lines.append(
            f"\t\t{build_phase_id(target, 'frameworks')} /* Frameworks */ = {{\n"
            f"\t\t\tisa = PBXFrameworksBuildPhase;\n"
            f"\t\t\tbuildActionMask = 2147483647;\n"
            f"\t\t\tfiles = (\n"
            f"\t\t\t\t{uid('buildfile', target, 'VektorCore')} /* VektorCore in Frameworks */,\n"
            f"\t\t\t);\n"
            f"\t\t\trunOnlyForDeploymentPostprocessing = 0;\n"
            f"\t\t}};"
        )
    lines.append("/* End PBXFrameworksBuildPhase section */")

    # ── PBXGroup
    lines.append("\n/* Begin PBXGroup section */")
    emit_group(ios_tree, None, lines)
    emit_group(watch_tree, None, lines)

    # Repair the root groups: they are top-level, so their path must stay "<group>".
    lines.append(
        f"\t\t{main_group_id} = {{\n"
        f"\t\t\tisa = PBXGroup;\n"
        f"\t\t\tchildren = (\n"
        f"\t\t\t\t{ios_tree.object_id} /* Vektor */,\n"
        f"\t\t\t\t{watch_tree.object_id} /* VektorWatch */,\n"
        f"\t\t\t\t{products_group_id} /* Products */,\n"
        f"\t\t\t);\n"
        f"\t\t\tsourceTree = \"<group>\";\n"
        f"\t\t}};"
    )
    lines.append(
        f"\t\t{products_group_id} /* Products */ = {{\n"
        f"\t\t\tisa = PBXGroup;\n"
        f"\t\t\tchildren = (\n"
        f"\t\t\t\t{ios_product_id} /* Vektor.app */,\n"
        f"\t\t\t\t{watch_product_id} /* VektorWatch.app */,\n"
        f"\t\t\t);\n"
        f"\t\t\tname = Products;\n"
        f"\t\t\tsourceTree = \"<group>\";\n"
        f"\t\t}};"
    )
    lines.append("/* End PBXGroup section */")

    # ── PBXNativeTarget
    lines.append("\n/* Begin PBXNativeTarget section */")
    lines.append(
        f"\t\t{ios_target_id} /* Vektor */ = {{\n"
        f"\t\t\tisa = PBXNativeTarget;\n"
        f"\t\t\tbuildConfigurationList = {config_list_id('ios')} /* Build configuration list for PBXNativeTarget \"Vektor\" */;\n"
        f"\t\t\tbuildPhases = (\n"
        f"\t\t\t\t{build_phase_id('ios', 'sources')} /* Sources */,\n"
        f"\t\t\t\t{build_phase_id('ios', 'frameworks')} /* Frameworks */,\n"
        f"\t\t\t\t{build_phase_id('ios', 'resources')} /* Resources */,\n"
        f"\t\t\t\t{embed_phase_id} /* Embed Watch Content */,\n"
        f"\t\t\t);\n"
        f"\t\t\tbuildRules = (\n\t\t\t);\n"
        f"\t\t\tdependencies = (\n\t\t\t\t{uid('dependency', 'VektorWatch')} /* PBXTargetDependency */,\n\t\t\t);\n"
        f"\t\t\tname = Vektor;\n"
        f"\t\t\tpackageProductDependencies = (\n\t\t\t\t{ios_package_product_id} /* VektorCore */,\n\t\t\t);\n"
        f"\t\t\tproductName = Vektor;\n"
        f"\t\t\tproductReference = {ios_product_id} /* Vektor.app */;\n"
        f"\t\t\tproductType = \"com.apple.product-type.application\";\n"
        f"\t\t}};"
    )
    lines.append(
        f"\t\t{watch_target_id} /* VektorWatch */ = {{\n"
        f"\t\t\tisa = PBXNativeTarget;\n"
        f"\t\t\tbuildConfigurationList = {config_list_id('watch')} /* Build configuration list for PBXNativeTarget \"VektorWatch\" */;\n"
        f"\t\t\tbuildPhases = (\n"
        f"\t\t\t\t{build_phase_id('watch', 'sources')} /* Sources */,\n"
        f"\t\t\t\t{build_phase_id('watch', 'frameworks')} /* Frameworks */,\n"
        f"\t\t\t\t{build_phase_id('watch', 'resources')} /* Resources */,\n"
        f"\t\t\t);\n"
        f"\t\t\tbuildRules = (\n\t\t\t);\n"
        f"\t\t\tdependencies = (\n\t\t\t);\n"
        f"\t\t\tname = VektorWatch;\n"
        f"\t\t\tpackageProductDependencies = (\n\t\t\t\t{watch_package_product_id} /* VektorCore */,\n\t\t\t);\n"
        f"\t\t\tproductName = VektorWatch;\n"
        f"\t\t\tproductReference = {watch_product_id} /* VektorWatch.app */;\n"
        f"\t\t\tproductType = \"com.apple.product-type.application\";\n"
        f"\t\t}};"
    )
    lines.append("/* End PBXNativeTarget section */")

    # ── PBXProject
    lines.append("\n/* Begin PBXProject section */")
    lines.append(
        f"\t\t{project_id} /* Project object */ = {{\n"
        f"\t\t\tisa = PBXProject;\n"
        f"\t\t\tattributes = {{\n"
        f"\t\t\t\tBuildIndependentTargetsInParallel = 1;\n"
        f"\t\t\t\tLastSwiftUpdateCheck = 1520;\n"
        f"\t\t\t\tLastUpgradeCheck = 1520;\n"
        f"\t\t\t\tTargetAttributes = {{\n"
        f"\t\t\t\t\t{ios_target_id} = {{\n"
        f"\t\t\t\t\t\tCreatedOnToolsVersion = 15.2;\n"
        f"\t\t\t\t\t}};\n"
        f"\t\t\t\t\t{watch_target_id} = {{\n"
        f"\t\t\t\t\t\tCreatedOnToolsVersion = 15.2;\n"
        f"\t\t\t\t\t}};\n"
        f"\t\t\t\t}};\n"
        f"\t\t\t}};\n"
        f"\t\t\tbuildConfigurationList = {config_list_id('project')} /* Build configuration list for PBXProject \"Vektor\" */;\n"
        f"\t\t\tcompatibilityVersion = \"Xcode 14.0\";\n"
        f"\t\t\tdevelopmentRegion = ru;\n"
        f"\t\t\thasScannedForEncodings = 0;\n"
        f"\t\t\tknownRegions = (\n\t\t\t\ten,\n\t\t\t\tru,\n\t\t\t\tBase,\n\t\t\t);\n"
        f"\t\t\tmainGroup = {main_group_id};\n"
        f"\t\t\tpackageReferences = (\n\t\t\t\t{package_ref_id} /* XCLocalSwiftPackageReference \"Packages/VektorCore\" */,\n\t\t\t);\n"
        f"\t\t\tproductRefGroup = {products_group_id} /* Products */;\n"
        f"\t\t\tprojectDirPath = \"\";\n"
        f"\t\t\tprojectRoot = \"\";\n"
        f"\t\t\ttargets = (\n"
        f"\t\t\t\t{ios_target_id} /* Vektor */,\n"
        f"\t\t\t\t{watch_target_id} /* VektorWatch */,\n"
        f"\t\t\t);\n"
        f"\t\t}};"
    )
    lines.append("/* End PBXProject section */")

    # ── PBXResourcesBuildPhase
    lines.append("\n/* Begin PBXResourcesBuildPhase section */")
    for target, files in (("ios", ios_files), ("watch", watch_files)):
        resource_lines = [
            f"\t\t\t\t{build_file_id(target, node)} /* {node.name} in Resources */,"
            for node in files
            if node.path.suffix in RESOURCE_SUFFIXES
        ]
        body = "\n".join(resource_lines)
        lines.append(
            f"\t\t{build_phase_id(target, 'resources')} /* Resources */ = {{\n"
            f"\t\t\tisa = PBXResourcesBuildPhase;\n"
            f"\t\t\tbuildActionMask = 2147483647;\n"
            f"\t\t\tfiles = (\n{body}\n\t\t\t);\n"
            f"\t\t\trunOnlyForDeploymentPostprocessing = 0;\n"
            f"\t\t}};"
        )
    lines.append("/* End PBXResourcesBuildPhase section */")

    # ── PBXSourcesBuildPhase
    lines.append("\n/* Begin PBXSourcesBuildPhase section */")
    for target, files in (("ios", ios_files), ("watch", watch_files)):
        source_lines = [
            f"\t\t\t\t{build_file_id(target, node)} /* {node.name} in Sources */,"
            for node in files
            if node.path.suffix in SOURCE_SUFFIXES
        ]
        body = "\n".join(source_lines)
        lines.append(
            f"\t\t{build_phase_id(target, 'sources')} /* Sources */ = {{\n"
            f"\t\t\tisa = PBXSourcesBuildPhase;\n"
            f"\t\t\tbuildActionMask = 2147483647;\n"
            f"\t\t\tfiles = (\n{body}\n\t\t\t);\n"
            f"\t\t\trunOnlyForDeploymentPostprocessing = 0;\n"
            f"\t\t}};"
        )
    lines.append("/* End PBXSourcesBuildPhase section */")

    # ── PBXTargetDependency
    lines.append("\n/* Begin PBXTargetDependency section */")
    lines.append(
        f"\t\t{uid('dependency', 'VektorWatch')} /* PBXTargetDependency */ = {{\n"
        f"\t\t\tisa = PBXTargetDependency;\n"
        f"\t\t\ttarget = {watch_target_id} /* VektorWatch */;\n"
        f"\t\t\ttargetProxy = {proxy_id} /* PBXContainerItemProxy */;\n"
        f"\t\t}};"
    )
    lines.append("/* End PBXTargetDependency section */")

    # ── XCBuildConfiguration
    lines.append("\n/* Begin XCBuildConfiguration section */")
    project_settings_debug = build_settings("ios", debug=True)
    project_settings_release = build_settings("ios", debug=False)
    ios_debug = dict(project_settings_debug)
    ios_debug.update(
        {
            "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
            "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
            "CODE_SIGN_ENTITLEMENTS": "Vektor/Vektor.entitlements",
            "CODE_SIGN_STYLE": "Automatic",
            "CURRENT_PROJECT_VERSION": "1",
            "DEVELOPMENT_ASSET_PATHS": "",
            "ENABLE_PREVIEWS": "YES",
            "GENERATE_INFOPLIST_FILE": "NO",
            "INFOPLIST_FILE": "Vektor/Info.plist",
            "INFOPLIST_KEY_CFBundleDisplayName": "Vektor",
            "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
            "MARKETING_VERSION": "1.0",
            "PRODUCT_BUNDLE_IDENTIFIER": IOS_BUNDLE_ID,
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "SWIFT_EMIT_LOC_STRINGS": "YES",
            "TARGETED_DEVICE_FAMILY": "1,2",
            "SUPPORTS_MACCATALYST": "NO",
            "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO",
        }
    )
    ios_release = dict(project_settings_release)
    ios_release.update(ios_debug)
    ios_release.update({"SWIFT_COMPILATION_MODE": "wholemodule", "SWIFT_OPTIMIZATION_LEVEL": "-O"})

    watch_debug = dict(project_settings_debug)
    watch_debug.update(
        {
            "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
            "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
            "CODE_SIGN_ENTITLEMENTS": "VektorWatch/VektorWatch.entitlements",
            "CODE_SIGN_STYLE": "Automatic",
            "CURRENT_PROJECT_VERSION": "1",
            "GENERATE_INFOPLIST_FILE": "NO",
            "INFOPLIST_FILE": "VektorWatch/Info.plist",
            "INFOPLIST_KEY_CFBundleDisplayName": "Vektor",
            "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
            "MARKETING_VERSION": "1.0",
            "PRODUCT_BUNDLE_IDENTIFIER": WATCH_BUNDLE_ID,
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "SDKROOT": "watchos",
            "SKIP_INSTALL": "YES",
            "SWIFT_EMIT_LOC_STRINGS": "YES",
            "TARGETED_DEVICE_FAMILY": "4",
            "WATCHOS_DEPLOYMENT_TARGET": WATCH_DEPLOYMENT_TARGET,
        }
    )
    watch_release = dict(project_settings_release)
    watch_release.update(watch_debug)
    watch_release.update({"SWIFT_COMPILATION_MODE": "wholemodule", "SWIFT_OPTIMIZATION_LEVEL": "-O"})

    for target, name, settings in (
        ("project", "Debug", project_settings_debug),
        ("project", "Release", project_settings_release),
        ("ios", "Debug", ios_debug),
        ("ios", "Release", ios_release),
        ("watch", "Debug", watch_debug),
        ("watch", "Release", watch_release),
    ):
        lines.append(
            f"\t\t{config_id(target, name)} /* {name} */ = {{\n"
            f"\t\t\tisa = XCBuildConfiguration;\n"
            f"\t\t\tbuildSettings = {{\n{settings_block(settings)}\n\t\t\t}};\n"
            f"\t\t\tname = {name};\n"
            f"\t\t}};"
        )
    lines.append("/* End XCBuildConfiguration section */")

    # ── XCConfigurationList
    lines.append("\n/* Begin XCConfigurationList section */")
    for target, label in (
        ("project", 'Build configuration list for PBXProject "Vektor"'),
        ("ios", 'Build configuration list for PBXNativeTarget "Vektor"'),
        ("watch", 'Build configuration list for PBXNativeTarget "VektorWatch"'),
    ):
        lines.append(
            f"\t\t{config_list_id(target)} /* {label} */ = {{\n"
            f"\t\t\tisa = XCConfigurationList;\n"
            f"\t\t\tbuildConfigurations = (\n"
            f"\t\t\t\t{config_id(target, 'Debug')} /* Debug */,\n"
            f"\t\t\t\t{config_id(target, 'Release')} /* Release */,\n"
            f"\t\t\t);\n"
            f"\t\t\tdefaultConfigurationIsVisible = 0;\n"
            f"\t\t\tdefaultConfigurationName = Release;\n"
            f"\t\t}};"
        )
    lines.append("/* End XCConfigurationList section */")

    # ── XCLocalSwiftPackageReference / XCSwiftPackageProductDependency
    lines.append("\n/* Begin XCLocalSwiftPackageReference section */")
    lines.append(
        f"\t\t{package_ref_id} /* XCLocalSwiftPackageReference \"Packages/VektorCore\" */ = {{\n"
        f"\t\t\tisa = XCLocalSwiftPackageReference;\n"
        f"\t\t\trelativePath = Packages/VektorCore;\n"
        f"\t\t}};"
    )
    lines.append("/* End XCLocalSwiftPackageReference section */")

    lines.append("\n/* Begin XCSwiftPackageProductDependency section */")
    lines.append(
        f"\t\t{ios_package_product_id} /* VektorCore */ = {{\n"
        f"\t\t\tisa = XCSwiftPackageProductDependency;\n"
        f"\t\t\tpackage = {package_ref_id} /* XCLocalSwiftPackageReference \"Packages/VektorCore\" */;\n"
        f"\t\t\tproductName = VektorCore;\n"
        f"\t\t}};"
    )
    lines.append(
        f"\t\t{watch_package_product_id} /* VektorCore */ = {{\n"
        f"\t\t\tisa = XCSwiftPackageProductDependency;\n"
        f"\t\t\tpackage = {package_ref_id} /* XCLocalSwiftPackageReference \"Packages/VektorCore\" */;\n"
        f"\t\t\tproductName = VektorCore;\n"
        f"\t\t}};"
    )
    lines.append("/* End XCSwiftPackageProductDependency section */")

    lines.append("\t};")
    lines.append(f"\trootObject = {project_id} /* Project object */;")
    lines.append("}")
    return "\n".join(lines) + "\n"


# ── Schemes

IOS_SCHEME = """<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1520" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{ios_target}"
               BuildableName = "Vektor.app"
               BlueprintName = "Vektor"
               ReferencedContainer = "container:Vektor.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{ios_target}"
            BuildableName = "Vektor.app"
            BlueprintName = "Vektor"
            ReferencedContainer = "container:Vektor.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolsVersion = "15200" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{ios_target}"
            BuildableName = "Vektor.app"
            BlueprintName = "Vektor"
            ReferencedContainer = "container:Vektor.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug"></AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"></ArchiveAction>
</Scheme>
"""

WATCH_SCHEME = IOS_SCHEME.replace("{ios_target}", "{watch_target}").replace(
    'BuildableName = "Vektor.app"', 'BuildableName = "VektorWatch.app"'
).replace('BlueprintName = "Vektor"', 'BlueprintName = "VektorWatch"')


def write_if_changed(path: Path, content: str, check: bool) -> bool:
    if path.exists() and path.read_text(encoding="utf-8").replace("\r\n", "\n") == content:
        return False
    if check:
        print(f"out of date: {path}")
        return True
    path.parent.mkdir(parents=True, exist_ok=True)
    # Explicit LF: the same repository is edited on Windows and built on macOS.
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(content)
    print(f"wrote {path.relative_to(ROOT)}")
    return True


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    arguments = parser.parse_args()

    project_dir = ROOT / "Vektor.xcodeproj"
    project = generate()
    changed = write_if_changed(project_dir / "project.pbxproj", project, arguments.check)

    ios_target = uid("target", "Vektor")
    watch_target = uid("target", "VektorWatch")
    schemes_dir = project_dir / "xcshareddata" / "xcschemes"
    changed |= write_if_changed(
        schemes_dir / "Vektor.xcscheme", IOS_SCHEME.replace("{ios_target}", ios_target), arguments.check
    )
    changed |= write_if_changed(
        schemes_dir / "VektorWatch.xcscheme",
        WATCH_SCHEME.replace("{watch_target}", watch_target),
        arguments.check,
    )
    changed |= write_if_changed(
        project_dir / "project.xcworkspace" / "contents.xcworkspacedata",
        """<?xml version="1.0" encoding="UTF-8"?>
<Workspace version = "1.0">
   <FileRef location = "self:">
   </FileRef>
</Workspace>
""",
        arguments.check,
    )

    if arguments.check and changed:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
