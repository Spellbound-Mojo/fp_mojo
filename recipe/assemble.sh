# Core precompilation sees only src/fp. Forge installs the optional modules
# in that same package so clients can import them directly from source.
set -eu
mkdir -p "$1/fp"
cp -R src/fp/. "$1/fp/"
cp -R src/optional/fp/. "$1/fp/"
