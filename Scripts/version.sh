#!/bin/bash
# A release line starts at the commit that records VERSION. Every subsequent
# first-parent commit advances it once, including a merge of a topic branch.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() {
    printf '%s\n' "$1" '请下载 Release 下的 XTools-Source.zip，或在新目录执行：' \
        'git clone --branch main https://github.com/fengyueyugu/xtools.git' \
        'cd xtools && ./build.sh && ./Scripts/install.sh' >&2
    exit 1
}
# Never count commits in a parent repository when a ZIP was unpacked inside it.
checkout=false
if [[ -e .git ]] && [[ "$(git rev-parse --show-toplevel 2>/dev/null || :)" == "$(pwd -P)" ]]; then
    checkout=true
fi
source_label="离线源码包"
if [[ -f VERSION ]]; then
    version="$(cat VERSION)"
    offset=0
    if "$checkout"; then
        [[ "$(git rev-parse --is-shallow-repository)" == false ]] || fail '浅克隆缺少历史，请先执行 git fetch --unshallow。'
        base=$(git log -1 --first-parent --format=%H -- VERSION)
        if [[ -n "$base" ]]; then
            offset=$(git rev-list --count --first-parent "$base..HEAD")
        fi
        revision=$(git rev-parse --short=12 HEAD)
        ref=$(git symbolic-ref -q --short HEAD || git describe --tags --exact-match 2>/dev/null || echo '指定提交')
        source_label="Git $ref · $revision"
    elif [[ -f SOURCE_VERSION ]]; then
        version="$(cat SOURCE_VERSION)"
        source_label="GitHub Release 源码包"
    elif [[ -r Scripts/archive-ref ]]; then
        ref=$(head -1 Scripts/archive-ref)
        # A previous series' last tag cannot identify a snapshot after a VERSION reset.
        line="${version%.*}"
        snapshot='[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}'
        if [[ "$ref" == "v$line."* && "$ref" =~ ^v($snapshot)(-([0-9]+)-g[0-9a-f]+)?$ ]]; then
            version="${BASH_REMATCH[1]}"
            offset="${BASH_REMATCH[3]:-0}"
        elif [[ "${PWD##*/}" == "xtools-$line."* && "${PWD##*/}" =~ ^xtools-($snapshot)$ ]]; then
            version="${BASH_REMATCH[1]}"
            source_label="GitHub 标签源码目录"
        elif [[ "$ref" != '$Format:'* ]]; then
            fail '源码快照无法确定精确版本。'
        fi
    fi
    # Reserve four decimal digits per component. Keep the 0.x build numbers unchanged.
    part='0|[1-9][0-9]{0,3}'
    [[ "$version" =~ ^($part)\.($part)\.($part)$ ]] || fail 'VERSION 或 SOURCE_VERSION 格式无效。'
    major=${BASH_REMATCH[1]}
    minor=${BASH_REMATCH[2]}
    patch=$((BASH_REMATCH[3] + offset))
    (( major > 0 || minor >= 2 )) || fail 'VERSION 或 SOURCE_VERSION 格式无效。'
    (( patch < 10000 )) || fail '当前版本序列已用完，请更新版本基线。'
    version="$major.$minor.$patch"
    build=$(((major * 10000 + minor) * 10000 + patch))
else
    # Preserve the historical numbering of pre-0.2 checkouts.
    anchor=ee32fc8c5664a0eb6787561278f590a452d97d36
    "$checkout" && git merge-base --is-ancestor "$anchor" HEAD 2>/dev/null || fail '缺少源码版本元数据或 Git 历史。'
    patch=$(git rev-list --count "$anchor..HEAD")
    if [[ "$patch" -eq 0 ]]; then patch=1; fi
    version="0.1.$patch"
    build=$((patch + 2))
    source_label="Git · $(git rev-parse --short HEAD)"
fi
case "${1:-}" in
    --build) printf '%s\n' "$build" ;;
    --source) printf '%s\n' "$source_label" ;;
    '') printf '%s\n' "$version" ;;
    *) exit 2 ;;
esac
