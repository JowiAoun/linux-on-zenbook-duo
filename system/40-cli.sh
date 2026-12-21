#!/usr/bin/env bash
# 40-cli.sh — put the `duo` and `duo-cli` commands on the system.
#
# Layout: $PREFIX/lib/zenduo/{bin,lib,helper,config,presets,VERSION} plus the
# symlinks $PREFIX/bin/duo and $PREFIX/bin/duo-cli into $PREFIX/lib/zenduo/bin.
# A system-wide `duo` works from any shell AND under sudo (sudo resets PATH to
# secure_path, which includes /usr/local/bin but never the user's home).
#
# Two modes:
#   default   COPY the tree. Survives the checkout moving or being deleted.
#   --dev     SYMLINK $PREFIX/lib/zenduo to the checkout, so edits are live
#             (the daemons still need `systemctl --user restart duo-*` to pick
#             them up — a running python process has already loaded its code).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

require_root

LIBDIR="$ZENDUO_PREFIX/lib/zenduo"

if [ "${ZENDUO_DEV:-0}" = 1 ]; then
  if [ "$(readlink -f "$LIBDIR" 2>/dev/null || true)" = "$(readlink -f "$ZENDUO_SRC")" ]; then
    log "dev mode: $LIBDIR already points at $ZENDUO_SRC"
  else
    log "dev mode: linking $LIBDIR -> $ZENDUO_SRC"
    if [ -d "$LIBDIR" ] && [ ! -L "$LIBDIR" ]; then
      run rm -rf "$LIBDIR"
    fi
    run install -d -o root -g root -m 0755 "$ZENDUO_PREFIX/lib"
    run ln -sfn "$ZENDUO_SRC" "$LIBDIR"
  fi
else
  # Copy mode. The tree is built aside first and compared with what is
  # installed, so what is compared is exactly what gets copied.
  stage="$(mktemp -d)"
  trap 'rm -rf "$stage"' EXIT
  install -d -m 0755 "$stage/bin" "$stage/lib" "$stage/helper" "$stage/config" "$stage/presets/easyeffects"
  install -m 0755 "$ZENDUO_SRC/bin/duo" "$ZENDUO_SRC/bin/duo-cli" "$stage/bin/"
  install -m 0755 "$ZENDUO_SRC/helper/zenduo-helper" "$stage/helper/"
  install -m 0644 "$ZENDUO_SRC"/lib/*.py "$ZENDUO_SRC"/lib/*.sh "$stage/lib/"
  install -m 0644 "$ZENDUO_SRC/VERSION" "$stage/"
  install -m 0644 "$ZENDUO_SRC/config/zenduo.conf.example" "$stage/config/"
  install -m 0644 "$ZENDUO_SRC/presets/easyeffects/duo-speakers.json" "$stage/presets/easyeffects/"
  same=0
  if diff -rq --exclude=__pycache__ "$stage" "$LIBDIR" >/dev/null 2>&1; then
    same=1
  fi
  if [ -L "$LIBDIR" ]; then
    same=0  # switching from dev mode to a real copy
  fi
  if [ "$same" = 1 ]; then
    log "CLI up to date: $LIBDIR"
  else
    log "installing the CLI into $LIBDIR"
    if [ "$DRY_RUN" = 1 ]; then
      log "DRY RUN: would copy bin/ lib/ helper/ config/ presets/ VERSION to $LIBDIR"
      mark_change
    else
      rm -rf "$LIBDIR"
      install -d -o root -g root -m 0755 "$ZENDUO_PREFIX/lib" "$LIBDIR"
      cp -a -- "$stage/." "$LIBDIR/"
      chown -R root:root "$LIBDIR"
      chmod 0755 "$LIBDIR"
      mark_change
    fi
  fi
fi

for name in duo duo-cli; do
  binlink="$ZENDUO_PREFIX/bin/$name"
  if [ "$(readlink -f "$binlink" 2>/dev/null || true)" = "$(readlink -f "$LIBDIR/bin/$name" 2>/dev/null || true)" ] && [ -e "$binlink" ]; then
    log "$name symlink up to date: $binlink"
  else
    log "linking $binlink -> $LIBDIR/bin/$name"
    run install -d -o root -g root -m 0755 "$ZENDUO_PREFIX/bin"
    run ln -sfn "$LIBDIR/bin/$name" "$binlink"
  fi
done
