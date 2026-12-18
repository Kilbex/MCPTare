#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
PREFIX="${MCPTARE_INSTALL_DIR:-$HOME/.local/bin}"
if [ "$PREFIX" != "/" ]; then
  PREFIX="${PREFIX%/}"
fi
cd "$ROOT"
swift build -c release --product mcptare
BIN_DIR="$(swift build -c release --show-bin-path)"
mkdir -p "$PREFIX"
install -m 0755 "$BIN_DIR/mcptare" "$PREFIX/mcptare"
echo "Installed mcptare to $PREFIX/mcptare"
case ":${PATH:-}:" in
  *":$PREFIX:"*) ;;
  *) echo "Add $PREFIX to your PATH to run 'mcptare' directly." ;;
esac
