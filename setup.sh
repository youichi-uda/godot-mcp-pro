#!/bin/sh
# Godot MCP Pro Free Edition setup for macOS and Linux:  sh setup.sh
# With arguments it passes them on:         sh setup.sh doctor --project ~/games/mygame
#
# Uses the Node.js of this computer if there is one (18 or later). If not, it
# asks and then puts the official one into runtime/ in this folder. Nothing is
# installed outside of it, no password is needed and the PATH stays as it is.
here=$(cd "$(dirname "$0")" && pwd) || exit 1
if [ ! -f "$here/server/build/setup.js" ]; then
  echo "server/build/setup.js is missing." >&2
  echo "If you downloaded the zip: extract all of it first." >&2
  echo "If you cloned the repository: cd server && npm ci && npm run build" >&2
  exit 1
fi

# The same version as the copy for Windows. The checksums belong to these
# files for good: a file that differs is not used, wherever it came from.
version=26.15.0
case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) platform=darwin-arm64 size=58 sha256=6de622de10ad1bd66a25d6d5d9cef09aafc9b9985a79e83dfa0d52f0c93be406 ;;
  Darwin/x86_64) platform=darwin-x64 size=60 sha256=4cb7bb2d4757f21159359588d340a77df31c6055af4948e0891de910474f7f06 ;;
  Linux/x86_64 | Linux/amd64) platform=linux-x64 size=64 sha256=a531f5c08156828506cb0db029ef0ed4c4411482a2961763bcb1408ff2dbc0c0 ;;
  Linux/aarch64 | Linux/arm64) platform=linux-arm64 size=63 sha256=7fee839b2ac4e5f1ed4cf56c2e484b317e9ca8e06b7829fa10ba465a98251e67 ;;
  *) platform= ;;
esac

# On stderr: the output of "doctor --json" stays readable for programs.
say() {
  printf '%s\n' "$1" >&2
}

usable() {
  [ "$("$1" -p 'parseInt(process.versions.node, 10) >= 18' 2>/dev/null)" = true ]
}

by_hand() {
  echo "$1" >&2
  echo "Install Node.js 18 or later yourself (the LTS version from https://nodejs.org, or with your package manager) and run this again." >&2
  exit 1
}

checksum() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1"
  else openssl dgst -sha256 -r "$1"
  fi | cut -d ' ' -f 1
}

# In a subshell of its own: whatever happens in it, the trap removes the
# unfinished files.
fetch_node() (
  name=node-v$version-$platform
  # A mirror for networks that cannot reach nodejs.org. The checksum decides.
  url=${GMP_NODE_MIRROR:-https://nodejs.org/dist}/v$version/$name.tar.gz
  for f in runtime "runtime/$platform" "runtime/$platform/node" "runtime/$platform/LICENSE"; do
    # A link leads out of this folder, and a folder cannot be replaced by a file.
    if [ -L "$here/$f" ] || { [ -d "$here/$f" ] && [ "${f#runtime/*/}" != "$f" ]; }; then
      echo "$here/$f is a link or a folder that does not belong there. Remove it first." >&2
      exit 1
    fi
  done
  had_runtime=
  [ -d "$here/runtime" ] && had_runtime=1
  mkdir -p "$here/runtime" && tmp=$(mktemp -d "$here/runtime/.unfinished.XXXXXX") ||
    { echo "Cannot write to $here." >&2; exit 1; }
  trap 'rm -rf "$tmp"; [ -n "$had_runtime" ] || rmdir "$here/runtime" 2>/dev/null' EXIT
  trap 'exit 130' HUP INT TERM

  say "Getting $url"
  if command -v curl >/dev/null 2>&1; then
    curl -fL --connect-timeout 20 --speed-limit 1000 --speed-time 30 --progress-bar -o "$tmp/node.tar.gz" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -T 30 -t 2 -O "$tmp/node.tar.gz" "$url"
  else
    echo "Neither curl nor wget is installed." >&2
    exit 1
  fi || { echo "The download did not finish." >&2; exit 1; }

  got=$(checksum "$tmp/node.tar.gz")
  if [ "$got" != "$sha256" ]; then
    echo "This is not the expected file, so it was deleted (SHA-256 $got, expected $sha256)." >&2
    exit 1
  fi
  tar -xzf "$tmp/node.tar.gz" -C "$tmp" "$name/bin/node" "$name/LICENSE" ||
    { echo "The file could not be unpacked." >&2; exit 1; }
  mkdir "$tmp/new" && mv "$tmp/$name/bin/node" "$tmp/$name/LICENSE" "$tmp/new/" || exit 1
  if ! usable "$tmp/new/node"; then
    echo "The official Node.js $version does not run on this system:" >&2
    "$tmp/new/node" --version >&2
    exit 1
  fi
  # Only these two files are ours; whatever else is in that folder stays.
  mkdir -p "$here/runtime/$platform" &&
    mv -f "$tmp/new/LICENSE" "$tmp/new/node" "$here/runtime/$platform/"
)

node=node
if ! usable node; then
  [ -n "$platform" ] || by_hand "Node.js is missing, and there is no official one for $(uname -s) $(uname -m)."
  node=$here/runtime/$platform/node
  if ! usable "$node"; then
    if command -v node >/dev/null 2>&1; then
      say "Your Node.js ($(node --version 2>/dev/null)) is too old; 18 or later is needed."
    else
      say "Node.js is not installed."
    fi
    say "This can put the official Node.js $version into this folder only (download of $size MB from nodejs.org):"
    say "  $here/runtime/$platform"
    say "It needs no password and leaves the rest of your system as it is."
    agreed=
    for a in "$@"; do
      case "$a" in
        --yes | -y) agreed=1 ;;
        --dry-run | --dry-run=*) by_hand "Nothing was downloaded: a dry run changes nothing, and without Node.js it cannot go on." ;;
      esac
    done
    if [ -z "$agreed" ]; then
      [ -t 0 ] || by_hand "Nothing was downloaded: there is nobody to ask. Add --yes to agree."
      printf 'Go ahead? [Y/n] ' >&2
      read -r answer || answer=n
      case "$answer" in [nN]*) by_hand "Nothing was downloaded." ;; esac
    fi
    fetch_node || by_hand "Node.js was not added; nothing was left behind."
  fi
fi

[ $# -gt 0 ] || set -- setup
exec "$node" "$here/server/build/setup.js" "$@"
