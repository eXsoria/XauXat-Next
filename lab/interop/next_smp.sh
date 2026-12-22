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
case "$#" in
    1) script=next_smp.py; duration=180 ;;
    3)
        test "$2" = --mixed
        [[ "$3" == full || "$3" == short ]]
        curl -fsSL --retry 3 https://github.com/simplex-chat/simplex-chat/releases/download/v7.0.2/simplex-chat-ubuntu-24_04-x86_64 -o "$tmp/old"
        echo "895fb14cfaa662d1c0947f2f871141fc89680fe3e70bff64c366cbe9e59aa4f0  $tmp/old" | sha256sum -c -
        chmod 700 "$tmp/old"
        script=mixed.py
        duration=160
        ;;
    2)
        test "$2" = --onion
        script=next_onion.py
        duration=420
        # Fetch via Ubuntu's signed archive. Do not start a system service.
        (cd "$tmp" && apt-get download tor && dpkg-deb -x tor_*.deb tor-bin)
        test -x "$tmp/tor-bin/usr/bin/tor"
        test -x "$tmp/tor-bin/usr/bin/tor-gencert"
        ;;
    *) exit 2 ;;
esac
python3 -m venv "$tmp/env"
"$tmp/env/bin/python" -m pip install --only-binary=:all: pyOpenSSL==26.5.1 cryptography==51.0.1 PyNaCl==1.6.2 websockets==15.0.1

# Never start server binaries or load the Next library outside the namespace.
sudo unshare --net --pid --fork --kill-child -- bash -ec '
  ip link set lo up
  exec setpriv --reuid "$1" --regid "$2" --clear-groups --no-new-privs env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME="$3" \
      timeout "$6" "$3/env/bin/python" -I -B -u "$5" "$3" "$4" "$7"
' run "$(id -u)" "$(id -g)" "$tmp" "$library" "$script" "$duration" "${3:-}"
