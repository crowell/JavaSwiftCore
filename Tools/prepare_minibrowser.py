#!/usr/bin/env python3
"""Build the macOS interpreter archive and apply the matching WebKit patch."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PATCH = ROOT / "Integration/WebKit/minibrowser.patch"
PAGE_SCRIPTS = ROOT / "Integration/WebKit/page-scripts.patch"
BACKGROUND = ROOT / "Integration/WebKit/background.patch"
NATIVE_MODULES = ROOT / "Integration/WebKit/native-modules.patch"
NATIVE_BACKGROUND = ROOT / "Integration/WebKit/native-background.patch"
SWIFT_BROWSER = ROOT / "Integration/WebKit/swift-browser.patch"
SWIFT_DOM = ROOT / "Integration/WebKit/swift-dom.patch"
SHARED_RUNTIME = ROOT / "Integration/WebKit/shared-runtime.patch"
APPLICATION_SCRIPTS = ROOT / "Integration/WebKit/application-scripts.patch"
SCRIPT_SOURCES = ROOT / "Integration/WebKit/script-sources.patch"
WORKER_SCRIPTS = ROOT / "Integration/WebKit/worker-scripts.patch"
DOCUMENT_MICROTASKS = ROOT / "Integration/WebKit/document-microtasks.patch"
ASYNC_APPLICATION = ROOT / "Integration/WebKit/async-application.patch"
CONTENT_WORLDS = ROOT / "Integration/WebKit/content-worlds.patch"
WK2_RUNTIME = ROOT / "Integration/WebKit/wk2-runtime.patch"
SELECTOR_POLICY = ROOT / "Integration/WebKit/selector-policy.patch"
INTERPRETER_STARTUP = ROOT / "Integration/WebKit/interpreter-startup.patch"
INSPECTOR_PROTOCOL = ROOT / "Integration/WebKit/inspector-protocol.patch"
CONTENT_RULE_REGEX = ROOT / "Integration/WebKit/content-rule-regex.patch"
SWIFT_RUNTIME = ROOT / "Integration/WebKit/swift-runtime.patch"
RUNTIME_STRINGS = ROOT / "Integration/WebKit/runtime-strings.patch"
REMOTE_INSPECTION = ROOT / "Integration/WebKit/remote-inspection.patch"
INSPECTOR_SEARCH = ROOT / "Integration/WebKit/inspector-search.patch"
CONTENT_RULE_PARSER = ROOT / "Integration/WebKit/content-rule-parser.patch"
INSPECTOR_TARGETS = ROOT / "Integration/WebKit/inspector-targets.patch"
NATIVE_PROCESS_LAUNCH = ROOT / "Integration/WebKit/native-process-launch.patch"
DETACHED_NODE_ROOTS = ROOT / "Integration/WebKit/detached-node-roots.patch"
INSPECTOR_STACKS = ROOT / "Integration/WebKit/inspector-stacks.patch"
SWIFT_CONSOLE = ROOT / "Integration/WebKit/swift-console.patch"
INSPECTOR_CONSOLE_MESSAGES = ROOT / "Integration/WebKit/inspector-console-messages.patch"
INSPECTOR_CONSOLE_AGENT = ROOT / "Integration/WebKit/inspector-console-agent.patch"
INSPECTOR_CONSOLE_OUTPUT = ROOT / "Integration/WebKit/inspector-console-output.patch"
SWIFT_IMPORT_MAP = ROOT / "Integration/WebKit/swift-import-map.patch"
WEBCONTENT_ENGINE_STARTUP = ROOT / "Integration/WebKit/webcontent-engine-startup.patch"
HOST_CLASS_DEFINITIONS = ROOT / "Integration/WebKit/host-class-definitions.patch"
SWIFT_STRING_NUMBER = ROOT / "Integration/WebKit/swift-string-number.patch"
PROPERTY_NAME_ARRAYS = ROOT / "Integration/WebKit/property-name-arrays.patch"
AUTOMATION_INITIAL_REALM = ROOT / "Integration/WebKit/automation-initial-realm.patch"
AUTOMATION_ENGINE_ENTRYPOINTS = ROOT / "Integration/WebKit/automation-engine-entrypoints.patch"
C_API_VALUE_TYPES = ROOT / "Integration/WebKit/c-api-value-types.patch"
INSPECTOR_HEAP_COLLECTION = ROOT / "Integration/WebKit/inspector-heap-collection.patch"
MODULE_ENGINE_ENTRYPOINTS = ROOT / "Integration/WebKit/module-engine-entrypoints.patch"
SCRIPT_MESSAGE_HANDLERS = ROOT / "Integration/WebKit/script-message-handlers.patch"
MICROTASK_USER_GESTURES = ROOT / "Integration/WebKit/microtask-user-gestures.patch"
LEGACY_FRAME_CONTEXT = ROOT / "Integration/WebKit/legacy-frame-context.patch"
MEDIA_CUE_VALUES = ROOT / "Integration/WebKit/media-cue-values.patch"
GENERATOR_DEPENDENCIES = ROOT / "Integration/WebKit/generator-dependencies.patch"
DETACHED_SCRIPT_CONTEXTS = ROOT / "Integration/WebKit/detached-script-contexts.patch"
SOURCE_METADATA = ROOT / "Integration/WebKit/source-metadata.patch"
INSPECTOR_SYNTAX = ROOT / "Integration/WebKit/inspector-syntax.patch"
SWIFT_ONLY_HEADERS = ROOT / "Integration/WebKit/swift-only-headers.patch"
SWIFT_ONLY_AUTOLINK = ROOT / "Integration/WebKit/swift-only-autolink.patch"
SWIFT_ONLY_PROCESS_STARTUP = ROOT / "Integration/WebKit/swift-only-process-startup.patch"
SWIFT_ONLY_ENGINE_SELECTION = ROOT / "Integration/WebKit/swift-only-engine-selection.patch"
FRAMEWORK_LINK_SELECTION = ROOT / "Integration/WebKit/framework-link-selection.patch"
MODULE_HEADER_GUARDS = ROOT / "Integration/WebKit/module-header-guards.patch"
PROPERTY_NAME_COLLECTOR = ROOT / "Integration/WebKit/property-name-collector.patch"
PARSER_STACK = ROOT / "Integration/WebKit/parser-stack.patch"
SERVICE_WORKER_ROUTES = ROOT / "Integration/WebKit/service-worker-routes.patch"
URL_PATTERN_BINDINGS = ROOT / "Integration/WebKit/url-pattern-bindings.patch"
URL_PATTERN = ROOT / "Integration/WebKit/url-pattern.patch"
SHARED_PROPERTY_KEYS = ROOT / "Integration/WebKit/shared-property-keys.patch"
HEAP_OBSERVERS = ROOT / "Integration/WebKit/heap-observers.patch"
MANIFEST_LANGUAGE_TAGS = ROOT / "Integration/WebKit/manifest-language-tags.patch"
WORKER_HEAP_COLLECTION = ROOT / "Integration/WebKit/worker-heap-collection.patch"
DOCUMENT_HEAP_COLLECTION = ROOT / "Integration/WebKit/document-heap-collection.patch"
AUTOMATION_SCRIPTS = ROOT / "Integration/WebKit/automation-scripts.patch"
AUTOMATION_REALMS = ROOT / "Integration/WebKit/automation-realms.patch"
AUTOMATION_BIDI = ROOT / "Integration/WebKit/automation-bidi.patch"
INSPECTOR_FRONTEND_AGENT = ROOT / "Integration/WebKit/inspector-frontend-agent.patch"
PROCESS_DEBUGGER_STARTUP = ROOT / "Integration/WebKit/process-debugger-startup.patch"
SWIFT_IMMEDIATE_VALUES = ROOT / "Integration/WebKit/swift-immediate-values.patch"
PROCESS_CONFIGURATION = ROOT / "Integration/WebKit/process-configuration.patch"
WASM_POLICY = ROOT / "Integration/WebKit/wasm-policy.patch"
MODULE_GRAPH_DIAGNOSTICS = ROOT / "Integration/WebKit/module-graph-diagnostics.patch"
WEBKIT_REVISION = "5e62f67e97ebccc9da92e1ab166cfe640767dea4"


def stage_background_scripts(destination):
    scripts = ROOT / "Integration/WebKit/background"
    codec = (scripts / "clone.js").read_text(encoding="ascii")
    host = "(function(portID) {\n" + codec + (scripts / "host.js").read_text(encoding="ascii") + "\n})"
    exceptions = (destination / "SwiftDOM/DOMExceptionCodes.js").read_text(encoding="ascii")
    exceptions += (scripts / "dom-exception.js").read_text(encoding="ascii")
    guest = codec + exceptions + (scripts / "wire.js").read_text(encoding="ascii") + (scripts / "bindings.js").read_text(encoding="ascii")
    native = scripts / "NativeBrowserBindings.h"
    if not (destination / native.name).exists() or (destination / native.name).read_bytes() != native.read_bytes():
        shutil.copyfile(native, destination / native.name)
    lines = ["#pragma once", "namespace WebCore {"]
    for name, source in (("backgroundHostBindings", host), ("backgroundSwiftBindings", guest)):
        if ')JavaSwiftCore"' in source:
            raise ValueError("Background bindings contain the C++ raw string delimiter")
        lines.append(f'static constexpr auto {name} = R"JavaSwiftCore({source})JavaSwiftCore"_s;')
    lines.append("}")
    header = destination / "JavaSwiftCoreBackgroundScripts.h"
    contents = "\n".join(lines) + "\n"
    if not header.exists() or header.read_text() != contents:
        header.write_text(contents)


def stage_engine_headers(webkit, destination):
    """Stage the pinned declarations and generator scripts independently of the engine."""
    core = webkit / "Source/JavaScriptCore"
    project = json.loads(subprocess.check_output([
        "plutil", "-convert", "json", "-o", "-", core / "JavaScriptCore.xcodeproj/project.pbxproj",
    ]))
    objects = project["objects"]
    target = next(obj for obj in objects.values() if obj["isa"] == "PBXNativeTarget" and obj.get("name") == "JavaScriptCore")
    phase = next(objects[key] for key in target["buildPhases"] if objects[key]["isa"] == "PBXHeadersBuildPhase")
    files = {objects[key]["fileRef"] for key in phase["files"]
             if {"Public", "Private"}.intersection(objects[key].get("settings", {}).get("ATTRIBUTES", []))}
    headers = destination / "EngineHeaders/JavaScriptCore"
    headers.mkdir(parents=True, exist_ok=True)
    installed = set()
    pending = [(objects[project["rootObject"]]["mainGroup"], core)]
    while pending:
        key, parent = pending.pop()
        entry = objects[key]
        tree = entry.get("sourceTree", "<group>")
        if tree == "SOURCE_ROOT":
            parent = core
        elif tree != "<group>":
            parent = Path("$" + tree)
        path = parent / entry.get("path", "")
        pending.extend((child, path) for child in entry.get("children", []))
        if key not in files or path.suffix not in {".h", ".py", ".pl"}:
            continue
        if path.name in installed:
            raise ValueError(f"Ambiguous JavaScriptCore header {path.name}")
        installed.add(path.name)
        if path.parts[0] == "$BUILT_PRODUCTS_DIR":
            # Xcode generates these per configuration. Its DerivedSources and
            # WebInspectorProtocol include trees provide their actual contents.
            continue
        if not path.is_file():
            raise FileNotFoundError(path)
        header = headers / path.name
        relative = Path(os.path.relpath(path, headers))
        if header.is_symlink() and header.readlink() == relative:
            continue
        temporary = header.with_suffix(".new")
        temporary.unlink(missing_ok=True)
        temporary.symlink_to(relative)
        temporary.replace(header)


def build_dom_bindings(webkit, products, destination):
    """Compile Swift against a small Clang module, independently of JavaScriptCore."""
    source = ROOT / "Integration/WebKit/DOM"
    core = webkit / "Source/WebCore"
    generated = destination / "SwiftDOM"
    generated.mkdir(exist_ok=True)
    subprocess.run(["perl", "-I" + str(core / "bindings/scripts"), source / "generate-bindings.pl",
                    core, generated], check=True)
    for name in ("SwiftDOM.h", "module.modulemap", "WebCoreDOM.cpp.in"):
        incoming, installed = source / name, generated / name
        if not installed.exists() or incoming.read_bytes() != installed.read_bytes():
            shutil.copyfile(incoming, installed)

    archive = products / "libJavaSwiftCoreWebKit.a"
    arch = subprocess.check_output(["xcrun", "lipo", "-archs", archive], text=True).strip()
    commands = subprocess.check_output(["xcrun", "otool", "-l", archive], text=True)
    minimum = re.search(r"^\s*minos (\d+(?:\.\d+)*)$", commands, re.MULTILINE)
    if not minimum or len(arch.split()) != 1:
        raise RuntimeError("Expected a single-architecture macOS Swift archive")
    obj = generated / "WebCoreBindings.o"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-O", "-whole-module-optimization",
                    "-target", f"{arch}-apple-macosx{minimum[1]}", "-swift-version", "6",
                    "-cxx-interoperability-mode=default", "-strict-memory-safety", "-warnings-as-errors",
                    "-module-name", "WebKitSwiftDOM", "-I", generated, "-I", products,
                    "-I", products / "Modules", "-emit-objc-header-path", generated / "WebKitSwiftDOM-Swift.h",
                    "-emit-object", generated / "GeneratedDOM.swift", generated / "GeneratedEnums.swift",
                    source / "WebCoreBindings.swift",
                    "-o", obj], cwd=generated, check=True)
    # WebKit clients share a single Swift engine. Only WebCore links the adapter
    # object, which calls back into its document and node implementations.
    result = destination / "libJavaSwiftCoreRuntime.a"
    temporary = result.with_suffix(".tmp.a")
    shutil.copyfile(archive, temporary)
    temporary.replace(result)


def prepare(webkit):
    import fcntl

    destination = webkit / "WebKitBuild/JavaSwiftCore"
    destination.mkdir(parents=True, exist_ok=True)
    # Determine pending patches under the same lock used to install them. Two
    # preparations may otherwise both plan to apply the same patch.
    with (destination / ".prepare.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        prepare_locked(webkit, destination)


def prepare_locked(webkit, destination):
    git = ["git", "-C", str(webkit)]
    head = subprocess.check_output([*git, "rev-parse", "HEAD"], text=True).strip()
    if head != WEBKIT_REVISION:
        sys.exit(f"Expected WebKit-7625.2.8.11.9 ({WEBKIT_REVISION}), found {head}")
    apply = [*git, "apply"]

    def applied(patch):
        return subprocess.run([*apply, "--reverse", "--check", patch], stderr=subprocess.DEVNULL).returncode == 0

    patches = [PATCH, PAGE_SCRIPTS, BACKGROUND, NATIVE_MODULES, NATIVE_BACKGROUND, SWIFT_BROWSER, SWIFT_DOM, SHARED_RUNTIME, APPLICATION_SCRIPTS, SCRIPT_SOURCES, WORKER_SCRIPTS, DOCUMENT_MICROTASKS, ASYNC_APPLICATION, CONTENT_WORLDS, WK2_RUNTIME, SELECTOR_POLICY, INTERPRETER_STARTUP, INSPECTOR_PROTOCOL, CONTENT_RULE_REGEX, SWIFT_RUNTIME, RUNTIME_STRINGS, REMOTE_INSPECTION, INSPECTOR_SEARCH, CONTENT_RULE_PARSER, INSPECTOR_TARGETS, NATIVE_PROCESS_LAUNCH, DETACHED_NODE_ROOTS, INSPECTOR_STACKS, SWIFT_CONSOLE, INSPECTOR_CONSOLE_MESSAGES, INSPECTOR_CONSOLE_AGENT, INSPECTOR_CONSOLE_OUTPUT, SWIFT_IMPORT_MAP, WEBCONTENT_ENGINE_STARTUP, HOST_CLASS_DEFINITIONS, SWIFT_STRING_NUMBER, PROPERTY_NAME_ARRAYS, MODULE_GRAPH_DIAGNOSTICS, PROCESS_CONFIGURATION, SWIFT_IMMEDIATE_VALUES, PROCESS_DEBUGGER_STARTUP, INSPECTOR_FRONTEND_AGENT, AUTOMATION_BIDI, AUTOMATION_REALMS, AUTOMATION_INITIAL_REALM, AUTOMATION_SCRIPTS, DOCUMENT_HEAP_COLLECTION, WORKER_HEAP_COLLECTION, MANIFEST_LANGUAGE_TAGS, HEAP_OBSERVERS, SHARED_PROPERTY_KEYS, URL_PATTERN, URL_PATTERN_BINDINGS, SERVICE_WORKER_ROUTES, PARSER_STACK, PROPERTY_NAME_COLLECTOR, FRAMEWORK_LINK_SELECTION, MODULE_HEADER_GUARDS, WASM_POLICY, SWIFT_ONLY_ENGINE_SELECTION, SWIFT_ONLY_PROCESS_STARTUP, SWIFT_ONLY_AUTOLINK, SWIFT_ONLY_HEADERS, INSPECTOR_SYNTAX, SOURCE_METADATA, DETACHED_SCRIPT_CONTEXTS, GENERATOR_DEPENDENCIES, MEDIA_CUE_VALUES, LEGACY_FRAME_CONTEXT, MICROTASK_USER_GESTURES, SCRIPT_MESSAGE_HANDLERS, MODULE_ENGINE_ENTRYPOINTS, INSPECTOR_HEAP_COLLECTION, C_API_VALUE_TYPES, AUTOMATION_ENGINE_ENTRYPOINTS]
    # Later patches change earlier hunks, so check the newest stage first.
    pending = patches
    for index in reversed(range(len(patches))):
        if applied(patches[index]):
            pending = patches[index + 1:]
            break
    if pending:
        subprocess.run([*apply, "--check", pending[0]], check=True)

    scratch = ROOT / ".build/minibrowser-swiftpm"
    build = ["swift", "build", "--package-path", str(ROOT), "--scratch-path", str(scratch),
             "-c", "release", "--product", "JavaSwiftCoreWebKit"]
    subprocess.run(build, check=True)
    products = Path(subprocess.check_output([*build, "--show-bin-path"], text=True).strip())
    # SwiftPM's Swift Build and native backends publish the generated header in different places.
    headers = (scratch / "out/Intermediates.noindex/GeneratedModuleMaps/Interpreter-Swift.h",
               products / "Interpreter.build/include/Interpreter-Swift.h")
    header = next((path for path in headers if path.is_file()), None)
    if header is None:
        sys.exit(f"SwiftPM did not generate the Interpreter Objective-C header in {scratch}")
    build_dom_bindings(webkit, products, destination)
    shutil.copyfile(header, destination / "JavaSwiftCoreWebKit-Swift.h")
    stage_background_scripts(destination)
    stage_engine_headers(webkit, destination)
    installed = []
    try:
        for patch in pending:
            subprocess.run([*apply, patch], check=True)
            installed.append(patch)
    except subprocess.CalledProcessError:
        # git apply is atomic per patch. Restore the original checkout if the
        # next patch conflicts with a local WebKit edit.
        for patch in reversed(installed):
            subprocess.run([*apply, "--reverse", patch], check=True)
        raise
    print(f"Prepared JavaSwiftCore for the macOS WebKit build in {webkit}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--webkit", type=Path, required=True, help="WebKit source checkout")
    args = parser.parse_args()
    if sys.platform != "darwin":
        sys.exit("This MiniBrowser integration builds on macOS.")
    prepare(args.webkit.resolve())
