#!/bin/sh
# Copies the engine and a standalone Python with its packages into a folder.
# Usage: bundle_engine.sh <folder, which is made new>
set -eu
engine="$(cd "$(dirname "$0")/../engine" && pwd)"
target="$1"
rm -rf "$target"
mkdir -p "$target"
for file in "$engine"/*.py "$engine"/vocab.json; do
    case "$file" in */test_*) ;; *) cp "$file" "$target" ;; esac
done

# uv's own Pythons run from any folder. Its folder for one is a symlink, which must not be copied as one.
uv python install --quiet 3.12
home="$(cd "$(dirname "$(dirname "$(uv python find --no-project --managed-python 3.12)")")" && pwd -P)"
# It stands where the app looks for the checkout's virtual environment.
cp -R "$home" "$target/.venv"
python="$target/.venv/bin/python3.12"
rm -f "$target"/.venv/lib/python3.12/EXTERNALLY-MANAGED
requirements="$(mktemp)"
uv export --quiet --project "$engine" --frozen --no-header > "$requirements"
uv pip install --quiet --python "$python" --link-mode copy --no-deps -r "$requirements"
rm -f "$requirements"
cd "$target/.venv"
find bin ! -type d ! -name 'python*' -delete  # scripts that name this Mac's folders
rm -rf include share lib/python3.12/test lib/python3.12/idlelib lib/python3.12/tkinter lib/python3.12/ensurepip

# All bytecode now: Python writing it later would break the app's signature.
find .. -name __pycache__ -type d -prune -exec rm -rf {} +
bin/python3.12 -m compileall -q -j 0 --invalidation-mode unchecked-hash .. > /dev/null 2>&1 || true  # some packages ship broken samples
echo "bundled engine: $(du -sh .. | cut -f1)"
