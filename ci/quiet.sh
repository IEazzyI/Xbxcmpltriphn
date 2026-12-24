#!/bin/bash
# Logs of a public repository are public, so print only error lines, never game code.
log=$(mktemp)
if ! "$@" >"$log" 2>&1; then
  grep -E 'error|Error|FAILED|Unresolved|FATAL' "$log" | head -60 | cut -c1-200
  # Names of system and library symbols the linker missed (never game functions).
  grep -E '^  "_(OBJC|objc|SDL|FC3|CG|CA|GC|UI|NS|k|dispatch|vk|_)' "$log" | head -40 | cut -c1-200
  exit 1
fi
