#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cxx=${CXX:-c++}
"$cxx" -std=c++17 -Wall -Wextra -Werror -O2 -fPIC -shared Core/Graph.cpp -o "$work/compiler.so"
python3 Tests/fixtures.py "$work"
"$cxx" -std=c++17 -O2 "$work/programs.cpp" Tests/GraphCheck.cpp -o "$work/check"
"$work/check"
if [[ $(uname -sm) == "Darwin arm64" ]]; then
    "$cxx" -std=c++17 "$work/programs.s" Tests/GraphCheck.cpp -o "$work/native"
    "$work/native"
fi
