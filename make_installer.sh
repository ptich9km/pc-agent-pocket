#!/usr/bin/env bash
# Build distributable Linux installation packages from this folder.
#
# Produces in dist/:
#   pc-agent-pocket-<version>-linux.tar.gz  archive; unpack and run setup.sh
#   pc-agent-pocket-<version>-linux.run     single-file self-extracting installer
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
NAME="pc-agent-pocket"
VERSION="1.0.0"
OUT="dist"

for file in bridge.py setup.sh run.sh setup.ps1 run.ps1 install.cmd run.cmd README.md; do
    [[ -f $file ]] || { echo "ERROR: missing $file" >&2; exit 1; }
done
bash -n setup.sh
bash -n run.sh

mkdir -p "$OUT"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/${NAME}-build.XXXXXX")
WIN_STAGE=$(mktemp -d "${TMPDIR:-/tmp}/${NAME}-win.XXXXXX")
trap 'rm -rf "$STAGE" "$WIN_STAGE"' EXIT

mkdir "$STAGE/$NAME"
cp -p bridge.py setup.sh run.sh README.md "$STAGE/$NAME/"
chmod +x "$STAGE/$NAME/setup.sh" "$STAGE/$NAME/run.sh"

ARCHIVE="$OUT/$NAME-$VERSION-linux.tar.gz"
tar --owner=0 --group=0 --numeric-owner -czf "$ARCHIVE" -C "$STAGE" "$NAME"
echo "built: $ARCHIVE"

# Windows package: unzip and run install.cmd (PowerShell installer).
mkdir "$WIN_STAGE/$NAME"
cp -p bridge.py setup.ps1 run.ps1 install.cmd run.cmd README.md "$WIN_STAGE/$NAME/"
ZIP="$OUT/$NAME-$VERSION-windows.zip"
ZIP_ABS="$PWD/$ZIP"
if command -v zip >/dev/null 2>&1; then
    (cd "$WIN_STAGE" && zip -qr "$ZIP_ABS" "$NAME")
else
    python3 - "$WIN_STAGE" "$ZIP" <<'PY'
import os, sys, zipfile

stage, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
    for dirpath, _, filenames in os.walk(stage):
        for name in filenames:
            full = os.path.join(dirpath, name)
            archive.write(full, os.path.relpath(full, stage))
PY
fi
echo "built: $ZIP"

# Self-extracting installer: shell header + the same tar.gz as payload.
RUN="$OUT/$NAME-$VERSION-linux.run"
cat > "$RUN" <<'HEADER'
#!/usr/bin/env bash
# Self-extracting Linux installer for pc-agent-pocket.
# Usage:
#   ./pc-agent-pocket-VERSION-linux.run [setup.sh options]   install
#   ./pc-agent-pocket-VERSION-linux.run --check              verify only
#   ./pc-agent-pocket-VERSION-linux.run --uninstall          remove
#   ./pc-agent-pocket-VERSION-linux.run --extract-only [dir] just unpack
set -euo pipefail

SELF="$0"
MARKER="__PAYLOAD_BELOW__"
LINE=$(awk -v m="$MARKER" '$0==m {print NR+1; exit}' "$SELF")
[[ -n $LINE ]] || { echo "ERROR: corrupt installer, payload marker missing" >&2; exit 1; }

if [[ ${1:-} == "--extract-only" ]]; then
    DEST=${2:-.}
    mkdir -p "$DEST"
    tail -n +"$LINE" "$SELF" | tar -xz -C "$DEST"
    echo "extracted to $DEST/pc-agent-pocket"
    exit 0
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/pc-agent-pocket.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
tail -n +"$LINE" "$SELF" | tar -xz -C "$TMP"
bash "$TMP/pc-agent-pocket/setup.sh" "$@"
exit $?
HEADER
printf '%s\n' "__PAYLOAD_BELOW__" >> "$RUN"
cat "$ARCHIVE" >> "$RUN"
chmod +x "$RUN"
echo "built: $RUN"
