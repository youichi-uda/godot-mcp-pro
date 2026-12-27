#!/bin/sh
# Godot MCP Pro Free Edition setup for macOS and Linux:  sh setup.sh
# With arguments it passes them on:         sh setup.sh doctor --project ~/games/mygame
#
# Uses the Node.js of this computer if there is one (18 or later, but not 26.0.0
# to 26.15.0, which have a critical fault: CVE-2026-143945). If not, it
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
version=26.15.1
case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) platform=darwin-arm64 size=58 sha256=61736b6519adcc3142aba5a7cffe0763cd750f96b58a27ea4c95f109d9fe6515 ;;
  Darwin/x86_64) platform=darwin-x64 size=60 sha256=e03baed9ebdf74d98987bff133984d3546458ace517fe6669c6e995ff0c61a32 ;;
  Linux/x86_64 | Linux/amd64) platform=linux-x64 size=64 sha256=1866b4e5a0116e006cdffd40c32980429760613406df18fa5e8900efd0a662cd ;;
  Linux/aarch64 | Linux/arm64) platform=linux-arm64 size=63 sha256=445cbe20f8dd106dabd470c81bcb0f7758684dac81dc2b68dffcb8af6de927b5 ;;
  *) platform= ;;
esac

# On stderr: the output of "doctor --json" stays readable for programs.
say() {
  printf '%s\n' "$1" >&2
}

# The first line is for a Node.js too old for the second one.
usable() {
  [ "$("$1" -p 'parseInt(process.versions.node, 10) >= 18' 2>/dev/null)" = true ] && ! faulty "$1"
}

# CVE-2026-143945: 26.0.0 to 26.15.0, corrected in 26.15.1.
faulty() {
  [ "$("$1" -p 'var v = process.versions.node.split("."); +v[0] === 26 && v[1] * 1000 + parseInt(v[2], 10) < 15001' 2>/dev/null)" = true ]
}

by_hand() {
  echo "$1" >&2
  echo "Install Node.js 18 or later yourself (the LTS version from https://nodejs.org, or with your package manager; of 26 only 26.15.1 or later) and run this again." >&2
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
  mine=
  if faulty node; then
    mine=1
    say "Your Node.js ($(node --version 2>/dev/null)) has a critical fault (CVE-2026-143945), corrected in 26.15.1."
    say "This setup does not use it. Please update it for your other programs, too."
  fi
  [ -n "$platform" ] || by_hand "Node.js is missing, and there is no official one for $(uname -s) $(uname -m)."
  node=$here/runtime/$platform/node
  if ! usable "$node"; then
    if [ -n "$mine" ]; then
      :
    elif faulty "$node"; then
      say "The Node.js in this folder ($("$node" --version 2>/dev/null)) has a critical fault (CVE-2026-143945), corrected in 26.15.1."
    elif command -v node >/dev/null 2>&1; then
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
        --dry-run | --dry-run=*) by_hand "Nothing was downloaded: a dry run changes nothing, and without a usable Node.js it cannot go on." ;;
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
