#!/usr/bin/env bash
# Collect *.rej files (and their originals) from the kernel tree into patch-rejects/.
# Idempotent; safe to run on both the success and failure paths.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

CONFIG_DIR="$WORKSPACE/kernel"
REJECTS_DIR="$WORKSPACE/patch-rejects"
mkdir -p "$REJECTS_DIR"

mapfile -t REJS < <(find "$CONFIG_DIR" -type f -name '*.rej')
echo "Found ${#REJS[@]} .rej files under $CONFIG_DIR"
if [ "${#REJS[@]}" -eq 0 ]; then
  exit 0
fi

for REJ in "${REJS[@]}"; do
  REL="${REJ#"$CONFIG_DIR"/}"
  # Rejects that are not ours to fix: common/mm/rmap.c.rej ships with the
  # factory tree, and i2c-nomadik.c.rej is a known stale one. Keep identical
  # to the GH scan-patch-rejects action's filter, or a green build still
  # collects rejects that upstream deliberately ignores.
  if [ "$(basename "$REL")" = "i2c-nomadik.c.rej" ] || [ "$REL" = "common/mm/rmap.c.rej" ]; then
    echo "Skipping $REL because it matches the ignored reject file"
    continue
  fi
  DEST="$REJECTS_DIR/$REL"
  mkdir -p "$(dirname "$DEST")"
  cp "$REJ" "$DEST"
  ORIG="${REJ%.rej}"
  if [ -f "$ORIG" ]; then
    ORIG_DEST="$REJECTS_DIR/${REL%.rej}"
    mkdir -p "$(dirname "$ORIG_DEST")"
    cp "$ORIG" "$ORIG_DEST"
  fi
  echo "$REL" >> "$REJECTS_DIR/index.txt"
done
