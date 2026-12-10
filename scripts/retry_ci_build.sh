#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
# Retry only observed transient build-tool errors; never retry test assertions.
set -euo pipefail
mode="${1:?expected gradle or xcode}"
shift
case "$mode" in
  gradle|xcode) ;;
  *) echo "Unsupported build retry mode" >&2; exit 2 ;;
esac
test "$#" -gt 0
log=$(mktemp)
trap 'rm -f "$log"' EXIT
for attempt in 1 2 3; do
  echo "Build attempt $attempt/3 ($mode)"
  set +e
  "$@" 2>&1 | tee "$log"
  codes=("${PIPESTATUS[@]}")
  set -e
  if [[ "${codes[1]}" != 0 ]]; then
    echo "Unable to capture build diagnostics" >&2
    exit 1
  fi
  status="${codes[0]}"
  if [[ "$status" == 0 ]]; then exit 0; fi
  if [[ "$attempt" == 3 ]]; then exit "$status"; fi
  case "$mode" in
    gradle)
      if ! grep -Eq 'Received status code 429 from server|HTTP (Error )?429' "$log"; then
        exit "$status"
      fi
      ;;
    xcode)
      if ! grep -Fq 'NSMutableArray insertObjects:atIndexes:' "$log" ||
         ! grep -Fq 'Xcode failed to resolve Swift Package Manager dependencies' "$log"; then
        exit "$status"
      fi
      ;;
  esac
  echo "Recognized transient build-tool failure; retrying after bounded delay."
  sleep "$((attempt * 45))"
done
exit 1
