#!/usr/bin/env bash
# Runs a command, and runs it again each time Nix loses its connection to the
# remote builder. A failed build is not run again.
# Usage: retry-lost-builder.sh <command> [<argument>...]
set -euo pipefail

attempts=3

# Nix's own message starts the line. A build's log lines start with its name.
lost_builder='^(could not copy /nix/store/[^ ]+: )?error: unexpected end-of-file$'

output=$(mktemp)
trap 'rm -f "$output"' EXIT

for ((attempt = 1; ; attempt++)); do
  status=0
  "$@" 2>&1 | tee "$output" || status=$?
  if [ "$status" -eq 0 ] || [ "$attempt" -eq "$attempts" ] || ! grep -Eq "$lost_builder" "$output"; then
    exit "$status"
  fi
  echo "::warning::Attempt $attempt of $attempts lost its connection to the remote builder."
  sleep 60
done
