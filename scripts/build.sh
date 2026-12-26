#!/usr/bin/env bash
set -euo pipefail

# Xcode の Compilation Cache を worktree 間で再利用するための xcodebuild ラッパー。
# project.pbxproj の Prefix Mapping 設定は SwiftPM ターゲットに伝播しないため、CLI 引数で渡す。
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

DERIVED_DATA_PATH=""
prev=""
for arg in "$@"; do
    if [[ "$prev" == "-derivedDataPath" ]]; then
        DERIVED_DATA_PATH="$arg"
        prev=""
        continue
    fi
    prev="$arg"
done

if [[ -n "$DERIVED_DATA_PATH" ]]; then
    # 相対パスや末尾スラッシュを正規化（未作成でもそのまま文字列として扱う）
    if [[ -d "$DERIVED_DATA_PATH" ]]; then
        DERIVED_DATA_PATH="$(cd "$DERIVED_DATA_PATH" && pwd)"
    else
        DERIVED_DATA_PATH="${DERIVED_DATA_PATH%/}"
        [[ "$DERIVED_DATA_PATH" == /* ]] || DERIVED_DATA_PATH="$PWD/$DERIVED_DATA_PATH"
    fi
else
    # -derivedDataPath を渡さないことで Xcode GUI と DerivedData および共有キャッシュ
    # （CompilationCache / ModuleCache / SDKStatCaches / SDKExplicitPrecompiledModules）を共有する。
    DERIVED_DATA_PATH="$(python3 - "$REPO_ROOT/Hypergravity.xcodeproj" "$HOME/Library/Developer/Xcode/DerivedData" <<'PY'
import hashlib, struct, sys
from pathlib import Path

proj, base = sys.argv[1], sys.argv[2]
digest = hashlib.md5(proj.encode("utf-8")).digest()
def enc(n: int) -> str:
    chars = []
    for _ in range(14):
        chars.append(chr(ord("a") + (n % 26)))
        n //= 26
    return "".join(reversed(chars))
suffix = enc(struct.unpack(">Q", digest[:8])[0]) + enc(struct.unpack(">Q", digest[8:])[0])
print(Path(base) / f"Hypergravity-{suffix}")
PY
)"
fi

PREFIX_MAPPINGS="$REPO_ROOT=/^workspace $DERIVED_DATA_PATH=/^dd"

exec xcodebuild \
    -project "$REPO_ROOT/Hypergravity.xcodeproj" \
    -scheme Hypergravity \
    CODE_SIGNING_ALLOWED=NO \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    SWIFT_ENABLE_PREFIX_MAPPING=YES \
    SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
    CLANG_ENABLE_PREFIX_MAPPING=YES \
    CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
    "SWIFT_OTHER_PREFIX_MAPPINGS=$PREFIX_MAPPINGS" \
    "CLANG_OTHER_PREFIX_MAPPINGS=$PREFIX_MAPPINGS" \
    "$@"
