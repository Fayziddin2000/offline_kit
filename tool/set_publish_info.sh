#!/usr/bin/env bash
# Replaces the publishing placeholders in all packages.
# Usage: tool/set_publish_info.sh https://github.com/<user>/offline_kit "Your Name"
set -euo pipefail
repo="${1:?GitHub repository URL, e.g. https://github.com/me/offline_kit}"
holder="${2:?Copyright holder for LICENSE, e.g. \"Jane Doe\"}"
repo="${repo%/}"
cd "$(dirname "$0")/.."
files=$(grep -rlE "https://github.com/USERNAME/offline_kit|COPYRIGHT_HOLDER" \
  --include='*.md' --include='*.yaml' --include=LICENSE . | grep -v '/.dart_tool/' || true)
for f in $files; do
  sed -i.bak -e "s#https://github.com/USERNAME/offline_kit#${repo}#g" \
             -e "s#COPYRIGHT_HOLDER#${holder}#g" "$f" && rm "$f.bak"
  echo "updated $f"
done
