#!/bin/sh
# Build a shareable zip of the committed addon: the .toc, bindings, every Lua file the .toc
# loads, the icon, guide, changelog and notices, without tests or development files.
#   ./package.sh [output-dir]    (default: dist)
set -eu
cd "$(dirname "$0")"

# The zip comes from HEAD. Packaging over uncommitted work would quietly ship an older addon.
if [ -n "$(git status --porcelain)" ]; then
    echo "Commit or stash these changes first; the zip is built from HEAD:" >&2
    git status --short >&2
    exit 1
fi

version=$(sed -n 's/^## Version: *//p' KwikCraft.toc | tr -d '\r')
revision=$(git rev-parse --short HEAD)
outdir=${1:-dist}
out="$outdir/KwikCraft-$version-$revision.zip"

# The .toc is the load list, so it decides which Lua files ship.
set -- KwikCraft.toc Bindings.xml Art/KwikCraft.tga GUIDE.txt CHANGELOG.md LICENSE NOTICE LICENSE-WhatsTraining.txt \
    RECIPE-SOURCES.md tools/generate_recipe_sources.lua tools/WhatsTraining-11.4.8.sha256 \
    $(tr -d '\r' < KwikCraft.toc | grep -v '^#' | grep '[^[:space:]]')
for file in "$@"; do
    if ! git cat-file -e "HEAD:$file" 2>/dev/null; then
        echo "Missing from HEAD: $file" >&2
        exit 1
    fi
done

mkdir -p "$outdir"
git archive --format=zip --prefix=KwikCraft/ -o "$out" HEAD -- "$@"
echo "$out"
