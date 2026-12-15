#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export HYPERGRAVITY_REPO_ROOT="$REPO_ROOT"

exec python3 - "$@" <<'PY'
import fcntl
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(os.environ["HYPERGRAVITY_REPO_ROOT"]).resolve()
SRC_PKG = REPO_ROOT / "HypergravityKit"

if os.environ.get("HYPERGRAVITY_DIRECT_SWIFT_TEST") == "1":
    sys.exit(subprocess.call(["swift", "test", "--disable-xctest", *sys.argv[1:]], cwd=SRC_PKG))

CACHE_ROOT = Path(
    os.environ.get(
        "HYPERGRAVITY_TEST_CACHE_DIR",
        str(Path.home() / "Library" / "Caches" / "Hypergravity" / "swift-test"),
    )
)
XCFW_ROOT = CACHE_ROOT / "xcframeworks"
SLOTS_ROOT = CACHE_ROOT / "slots"
XCFW_ROOT.mkdir(parents=True, exist_ok=True)
SLOTS_ROOT.mkdir(parents=True, exist_ok=True)


def run_checked(cmd: list[str], cwd: Path | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def swift_version_signature() -> str:
    toolchain_plist = Path(
        "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/ToolchainInfo.plist"
    )
    if toolchain_plist.exists() and not os.environ.get("DEVELOPER_DIR"):
        return toolchain_plist.read_text(encoding="utf-8", errors="ignore")
    res = run_checked(["swift", "--version"])
    return res.stdout.strip()


def swiftterm_cache_key(pkg_text: str) -> str:
    h = hashlib.sha256()
    h.update(swift_version_signature().encode())
    for line in pkg_text.splitlines():
        if "SwiftTerm" in line:
            h.update(line.strip().encode())
    resolved = SRC_PKG / "Package.resolved"
    if resolved.exists():
        h.update(resolved.read_bytes())
    return h.hexdigest()[:16]


def create_xcframework_from_products(products_dir: Path, dest_xcfw: Path) -> None:
    swiftterm_o = products_dir / "SwiftTerm.o"
    swiftterm_mod = products_dir / "SwiftTerm.swiftmodule"
    if not swiftterm_o.exists() or not swiftterm_mod.exists():
        raise RuntimeError(f"Expected SwiftTerm.o and SwiftTerm.swiftmodule in {products_dir}")

    tmp_dir = Path(tempfile.mkdtemp(dir=XCFW_ROOT, prefix=".tmp-xcfw-"))
    try:
        xcfw = tmp_dir / "SwiftTerm.xcframework"
        fw = xcfw / "macos-arm64" / "SwiftTerm.framework"
        (fw / "Modules").mkdir(parents=True, exist_ok=True)
        run_checked(["ar", "rcs", str(fw / "SwiftTerm"), str(swiftterm_o)])
        shutil.copytree(swiftterm_mod, fw / "Modules" / "SwiftTerm.swiftmodule")
        (fw / "Info.plist").write_text(
            """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SwiftTerm</string>
<key>CFBundleIdentifier</key><string>org.swiftterm.SwiftTerm</string>
<key>CFBundleName</key><string>SwiftTerm</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>14.0</string>
</dict></plist>
""",
            encoding="utf-8",
        )
        (xcfw / "Info.plist").write_text(
            """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>AvailableLibraries</key><array><dict>
<key>BinaryPath</key><string>SwiftTerm.framework/SwiftTerm</string>
<key>LibraryIdentifier</key><string>macos-arm64</string>
<key>LibraryPath</key><string>SwiftTerm.framework</string>
<key>SupportedArchitectures</key><array><string>arm64</string></array>
<key>SupportedPlatform</key><string>macos</string>
</dict></array>
<key>CFBundlePackageType</key><string>XFWK</string>
<key>XCFrameworkFormatVersion</key><string>1.0</string>
</dict></plist>
""",
            encoding="utf-8",
        )
        if dest_xcfw.exists():
            shutil.rmtree(dest_xcfw)
        os.replace(xcfw, dest_xcfw)
    finally:
        if tmp_dir.exists():
            shutil.rmtree(tmp_dir, ignore_errors=True)


def ensure_swiftterm_xcframework(pkg_text: str) -> Path:
    key = swiftterm_cache_key(pkg_text)
    xcfw_dir = XCFW_ROOT / f"SwiftTerm-{key}.xcframework"
    if (xcfw_dir / "Info.plist").exists():
        return xcfw_dir

    lock_path = XCFW_ROOT / f"SwiftTerm-{key}.lock"
    with open(lock_path, "w") as lock_file:
        fcntl.flock(lock_file, fcntl.LOCK_EX)
        if (xcfw_dir / "Info.plist").exists():
            return xcfw_dir

        # Fast path: reuse already-built SwiftTerm artifacts in current worktree if present
        local_products = SRC_PKG / ".build" / "out" / "Products" / "Debug"
        if (local_products / "SwiftTerm.o").exists() and (local_products / "SwiftTerm.swiftmodule").exists():
            create_xcframework_from_products(local_products, xcfw_dir)
            return xcfw_dir

        # Otherwise build SwiftTerm once in an isolated builder directory
        print("[fast-test] Building SwiftTerm.xcframework cache (one-time)...", file=sys.stderr, flush=True)
        builder = CACHE_ROOT / f"swiftterm-builder-{key}"
        builder.mkdir(parents=True, exist_ok=True)
        shutil.copy2(SRC_PKG / "Package.swift", builder / "Package.swift")
        resolved = SRC_PKG / "Package.resolved"
        if resolved.exists():
            shutil.copy2(resolved, builder / "Package.resolved")
        # Minimal stub sources so SwiftPM can build the SwiftTerm target cleanly
        stub_src = builder / "Sources" / "HypergravityKit"
        stub_test = builder / "Tests" / "HypergravityKitTests"
        stub_src.mkdir(parents=True, exist_ok=True)
        stub_test.mkdir(parents=True, exist_ok=True)
        (stub_src / "Stub.swift").write_text("import SwiftTerm\n", encoding="utf-8")
        (stub_test / "StubTests.swift").write_text("import Testing\n", encoding="utf-8")

        subprocess.run(["swift", "build", "--target", "SwiftTerm"], cwd=builder, check=True)
        create_xcframework_from_products(builder / ".build" / "out" / "Products" / "Debug", xcfw_dir)
        return xcfw_dir


def rewrite_package_swift(original: str, rel_xcfw_path: str) -> str:
    # Remove the SwiftTerm remote package dependency entry
    rewritten = re.sub(
        r'\s*\.package\(url:\s*"https://github\.com/migueldeicaza/SwiftTerm\.git"[^\n]*\n',
        "\n",
        original,
    )
    # Replace .product(name: "SwiftTerm", package: "SwiftTerm") with "SwiftTerm"
    rewritten = re.sub(
        r'\.product\(\s*name:\s*"SwiftTerm"\s*,\s*package:\s*"SwiftTerm"\s*\)',
        '"SwiftTerm"',
        rewritten,
    )
    # Inject .binaryTarget(name: "SwiftTerm", path: ...) at the start of targets: [
    binary_entry = f'        .binaryTarget(name: "SwiftTerm", path: "{rel_xcfw_path}"),\n'
    rewritten, count = re.subn(r'(targets:\s*\[\s*\n)', r'\1' + binary_entry, rewritten, count=1)
    if count != 1:
        raise RuntimeError("Failed to inject SwiftTerm binaryTarget into Package.swift")
    return rewritten


def write_if_changed(path: Path, data: bytes) -> bool:
    if path.exists():
        try:
            if path.read_bytes() == data:
                return False
        except OSError:
            pass
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return True


def sync_file_if_changed(src_file: Path, dst_file: Path) -> bool:
    src_size = src_file.stat().st_size
    if dst_file.exists():
        try:
            if dst_file.stat().st_size == src_size and dst_file.read_bytes() == src_file.read_bytes():
                return False
        except OSError:
            pass
    dst_file.parent.mkdir(parents=True, exist_ok=True)
    dst_file.write_bytes(src_file.read_bytes())
    return True


def sync_tree(src_dir: Path, dst_dir: Path) -> bool:
    dst_dir.mkdir(parents=True, exist_ok=True)
    changed = False
    expected_rel_files: set[Path] = set()
    for root, dirs, files in os.walk(src_dir):
        dirs[:] = [d for d in dirs if d != ".build" and not d.startswith(".")]
        rel_root = Path(root).relative_to(src_dir)
        for name in files:
            if name.startswith("."):
                continue
            rel = rel_root / name
            expected_rel_files.add(rel)
            if sync_file_if_changed(Path(root) / name, dst_dir / rel):
                changed = True

    # Remove stale files and empty directories in dst_dir
    for root, dirs, files in os.walk(dst_dir, topdown=False):
        rel_root = Path(root).relative_to(dst_dir)
        for name in files:
            rel = rel_root / name
            if rel not in expected_rel_files:
                (Path(root) / name).unlink(missing_ok=True)
                changed = True
        for name in dirs:
            d = Path(root) / name
            try:
                d.rmdir()
            except OSError:
                pass
    return changed


def open_slot(idx: int, blocking: bool) -> tuple[Path, object] | None:
    f = open(SLOTS_ROOT / f"slot-{idx}.lock", "w")
    try:
        fcntl.flock(f, fcntl.LOCK_EX if blocking else (fcntl.LOCK_EX | fcntl.LOCK_NB))
    except BlockingIOError:
        f.close()
        return None
    slot_pkg = SLOTS_ROOT / f"slot-{idx}" / "HypergravityKit"
    slot_pkg.mkdir(parents=True, exist_ok=True)
    return slot_pkg, f


def acquire_slot() -> tuple[Path, object]:
    for idx in range(16):
        acquired = open_slot(idx, blocking=False)
        if acquired is not None:
            return acquired
    acquired = open_slot(0, blocking=True)
    assert acquired is not None
    return acquired


def main() -> int:
    orig_pkg = (SRC_PKG / "Package.swift").read_text(encoding="utf-8")
    xcfw = ensure_swiftterm_xcframework(orig_pkg)
    slot_pkg, lock_handle = acquire_slot()
    try:
        rel_xcfw = os.path.relpath(xcfw, slot_pkg)
        new_pkg = rewrite_package_swift(orig_pkg, rel_xcfw)
        changed = write_if_changed(slot_pkg / "Package.swift", new_pkg.encode("utf-8"))
        changed = sync_tree(SRC_PKG / "Sources", slot_pkg / "Sources") or changed
        changed = sync_tree(SRC_PKG / "Tests", slot_pkg / "Tests") or changed

        build_ok_marker = slot_pkg.parent / ".build-ok"
        if changed:
            build_ok_marker.unlink(missing_ok=True)

        user_args = sys.argv[1:]
        has_build_flag = any(
            a in ("--skip-build", "--build-system", "-c", "--configuration", "-Xswiftc", "-Xcc", "-Xlinker")
            for a in user_args
        )
        can_skip_build = (
            not changed
            and not has_build_flag
            and build_ok_marker.exists()
            and (slot_pkg / ".build" / "out" / "Products" / "Debug" / "HypergravityKitTests.xctest").exists()
        )

        cmd = ["swift", "test", "--disable-xctest"]
        if can_skip_build:
            cmd.append("--skip-build")
        cmd.extend(user_args)

        proc = subprocess.Popen(
            cmd,
            cwd=slot_pkg,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        slot_str = str(slot_pkg)
        src_str = str(SRC_PKG)
        build_succeeded = can_skip_build
        assert proc.stdout is not None
        for line in proc.stdout:
            if "Build complete!" in line:
                build_succeeded = True
            sys.stdout.write(line.replace(slot_str, src_str))
            sys.stdout.flush()
        rc = proc.wait()
        if build_succeeded:
            build_ok_marker.write_text("ok\n", encoding="utf-8")
        return rc
    finally:
        lock_handle.close()


if __name__ == "__main__":
    sys.exit(main())
PY
