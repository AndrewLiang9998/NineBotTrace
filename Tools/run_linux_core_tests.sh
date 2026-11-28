#!/usr/bin/env bash
# Swift 6.2+ on Linux; includes production storage/hash and all newly added tests.
set -euo pipefail
cd "$(dirname "$0")/.."
exec swift test "$@"
