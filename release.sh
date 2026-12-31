#!/bin/sh
# Makes the download for a release: build/corequeue.tar.gz, with the command, the
# built menu bar app for both kinds of Mac, and the two install scripts. GitHub
# runs it for a version tag (.github/workflows/release.yml).
set -eu
cd "$(dirname "$0")"
sh build.sh --universal
out=build/corequeue
rm -rf "$out" "$out.tar.gz"
mkdir -p "$out/docs"
cp corequeue install.sh uninstall.sh README.md LICENSE "$out/"
cp docs/* "$out/docs/"
cp -R examples "$out/"
cp -R "build/CoreQueue.app" "$out/"
# Without the owner's name, and without macOS's extra files.
COPYFILE_DISABLE=1 tar -C build --uid 0 --gid 0 --uname root --gname wheel -czf "$out.tar.gz" corequeue
rm -rf "$out"
echo "Made $out.tar.gz"
