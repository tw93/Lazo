#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Reject personal home paths, RFC 1918 LAN IPs, private IPv6 ULAs, and personal Notion links.
PATTERN='(/Users/[A-Za-z0-9._-]+|192\.168\.[0-9]+\.[0-9]+|10\.[0-9]+\.[0-9]+\.[0-9]+|172\.(1[6-9]|2[0-9]|3[0-1])\.[0-9]+\.[0-9]+|fc0[0-9a-f]:[0-9a-f:]+|notion\.so/)'

HITS="$(git grep -n -E "$PATTERN" -- ':!scripts/check-privacy.sh' || true)"
if [ -n "$HITS" ]; then
  echo "PRIVACY CHECK FAILED: found private paths or LAN addresses in tracked files:" >&2
  echo "$HITS" >&2
  exit 1
fi

echo "Privacy check passed (0 private paths, LAN IPs, or personal URLs in tracked files)."
