#!/bin/bash
# The first release commit after this anchor is 0.1.1.
set -euo pipefail
cd "$(dirname "$0")/.."
anchor=ee32fc8c5664a0eb6787561278f590a452d97d36
git merge-base --is-ancestor "$anchor" HEAD || { echo "请获取包含版本起点的完整 Git 历史。" >&2; exit 1; }
patch=$(git rev-list --count "$anchor..HEAD")
if [[ "$patch" -eq 0 ]]; then patch=1; fi
case "${1:-}" in
  --build) printf '%d\n' "$((patch + 2))" ;;
  '') printf '0.1.%d\n' "$patch" ;;
  *) exit 2 ;;
esac
