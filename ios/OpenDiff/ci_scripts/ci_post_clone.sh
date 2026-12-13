#!/usr/bin/env bash
set -euo pipefail

cd "${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/../../.." && pwd)}"

if [ -x /opt/homebrew/bin/brew ] && [[ ":$PATH:" != *":/opt/homebrew/bin:"* ]]; then
  export PATH="/opt/homebrew/bin:$PATH"
fi

CARGO_BIN_DIR="${CARGO_HOME:-$HOME/.cargo}/bin"
if [ -d "$CARGO_BIN_DIR" ] && [[ ":$PATH:" != *":$CARGO_BIN_DIR:"* ]]; then
  export PATH="$CARGO_BIN_DIR:$PATH"
fi

if ! command -v cargo >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
  if [ -f "${CARGO_HOME:-$HOME/.cargo}/env" ]; then
    # shellcheck source=/dev/null
    . "${CARGO_HOME:-$HOME/.cargo}/env"
  fi
  export PATH="$CARGO_BIN_DIR:$PATH"
fi

rustup target add aarch64-apple-ios aarch64-apple-ios-sim

export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
command -v xcodegen >/dev/null 2>&1 || brew install xcodegen

bash scripts/build-xcframework.sh

xcodegen generate --spec ios/OpenDiff/project.yml
