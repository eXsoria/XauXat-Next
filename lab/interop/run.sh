#!/usr/bin/env bash
set -euo pipefail
umask 077
case "$#:${1:-}" in
  0:) entry=reference.py ;;
  1:--group) entry=reference_group.py ;;
  2:--original-370)
    original=$(realpath -e "$2")
    [[ -f "$original" && -x "$original" ]]
    entry=reference_original.py
    ;;
  *) exit 2 ;;
esac
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
fetch() {
  curl -fsSL --retry 3 "https://github.com/simplex-chat/$2/releases/download/v$3/$4" -o "$tmp/$1"
  echo "$5  $tmp/$1" | sha256sum -c -
  chmod 700 "$tmp/$1"
}
fetch old simplex-chat 7.0.2 simplex-chat-ubuntu-24_04-x86_64 895fb14cfaa662d1c0947f2f871141fc89680fe3e70bff64c366cbe9e59aa4f0
if [[ "$entry" == reference_original.py ]]; then
  # Supplied only by the original-370 build, never label the stock CLI as XauXat.
  install -m 700 "$original" "$tmp/new"
else
  fetch new simplex-chat 7.1.10 simplex-chat-ubuntu-24_04-x86_64 bbfb8b691ecc2ccbe08fa262a70490634635816f1183aaa19ad44a8450e7b9ee
fi
fetch relay simplexmq 7.1.0 smp-server-ubuntu-24_04-x86-64 a121a139e7a5b36c9132e9b74fa0730eb23b1661e811066db5a26cd7e6e3063b
sudo unshare --net --pid --fork --kill-child -- bash -ec '
  ip link set lo up
  exec setpriv --reuid "$1" --regid "$2" --clear-groups --no-new-privs env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME="$3" timeout 220 /usr/bin/python3 -B -u "$4" "$3"
' run "$(id -u)" "$(id -g)" "$tmp" "$entry"
