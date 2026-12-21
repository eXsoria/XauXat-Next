#!/usr/bin/env bash
set -euo pipefail
umask 077
library=$(realpath -e "$1")
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
curl -fsSL --retry 3 https://github.com/simplex-chat/simplexmq/releases/download/v7.1.0/smp-server-ubuntu-24_04-x86-64 -o "$tmp/relay"
echo "a121a139e7a5b36c9132e9b74fa0730eb23b1661e811066db5a26cd7e6e3063b  $tmp/relay" | sha256sum -c -
chmod 700 "$tmp/relay"
python3 -m venv "$tmp/env"
"$tmp/env/bin/python" -m pip install --only-binary=:all: pyOpenSSL==26.5.1 cryptography==51.0.1 PyNaCl==1.6.2

# Never start server binaries or load the Next library outside the namespace.
sudo unshare --net -- bash -ec '
  ip link set lo up
  exec setpriv --reuid "$1" --regid "$2" --clear-groups --no-new-privs env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME="$3" \
      timeout 180 "$3/env/bin/python" -I -B -u next_smp.py "$3" "$4"
' run "$(id -u)" "$(id -g)" "$tmp" "$library"
