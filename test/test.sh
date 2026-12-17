#!/usr/bin/env bash
# bash test/test.sh
set -euo pipefail
cd "$(dirname "$0")/.."
node test/model-test.js
bash test/scripts-test.sh
