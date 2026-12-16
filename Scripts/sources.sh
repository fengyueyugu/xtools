#!/bin/bash
# Centralized Swift source discovery for build.sh, test.sh, and verification scripts.
# Sourced scripts call `xtools_collect_all_sources [--no-main]` which populates
# the bash array `XTOOLS_SOURCES`.

xtools_collect_dir_sources() {
    local dir="$1"
    local exclude_main="${2:-0}"
    [[ -d "$dir" ]] || return 0
    local file
    while IFS= read -r file; do
        [[ -n "$file" ]] || continue
        if [[ "$exclude_main" == "1" && "$(basename "$file")" == "main.swift" ]]; then
            continue
        fi
        XTOOLS_SOURCES+=("$file")
    done < <(find "$dir" -name '*.swift' \
        -not -path '*/Tests/*' \
        -not -path '*/Service/*' \
        -not -path '*/Extension/*' | LC_ALL=C sort)
}

xtools_collect_core_sources() {
    XTOOLS_SOURCES=()
    xtools_collect_dir_sources "Core" 0
}

xtools_collect_app_sources() {
    local exclude_main=0
    [[ "${1:-}" == "--no-main" ]] && exclude_main=1
    XTOOLS_SOURCES=()
    xtools_collect_dir_sources "App" "$exclude_main"
}

xtools_collect_all_sources() {
    local exclude_main=0
    [[ "${1:-}" == "--no-main" ]] && exclude_main=1
    XTOOLS_SOURCES=()
    xtools_collect_dir_sources "Core" 0
    xtools_collect_dir_sources "App" "$exclude_main"
    xtools_collect_dir_sources "Gestures" 0
    xtools_collect_dir_sources "Finder/Shared" 0
    xtools_collect_dir_sources "Finder/Host" 0
    xtools_collect_dir_sources "Selection" 0
    xtools_collect_dir_sources "Shortcuts" 0
    xtools_collect_dir_sources "Fans" 0
    xtools_collect_dir_sources "Power" 0
    xtools_collect_dir_sources "Screenshots" 0
    xtools_collect_dir_sources "WindowGather" 0
}
