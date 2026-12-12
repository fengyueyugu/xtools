#!/bin/bash
# Non-destructive workflow suites. Live GUI and resource comparisons are independent checks.
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/test-experience.sh
for suite in App/Tests/{ConfigurationMigration,OnlineUpdate,ToolCommands,Shelf} \
             Screenshots/Tests/{OCR,ShortRecording} Shortcuts/Tests/FrontApp WindowGather/Tests/Workspaces; do
    printf '\n== %s ==\n' "$suite"
    bash "$suite/run.sh"
done
