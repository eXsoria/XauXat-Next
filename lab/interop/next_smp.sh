#!/usr/bin/env bash
set -euo pipefail
umask 077
library=$(realpath -e "$1")
previous=""
mode=$#
scenario=${3:-}
if [[ "$#" == 3 && "$2" == --onion ]]; then
    scenario=$(realpath -e "$3")
    [[ -f "$scenario" && -x "$scenario" ]]
    mode=2
fi
if [[ "$#" -ge 3 && "$2" == --reference-onion ]]; then
    mode=onion-reference
    reference=$3
    case "$reference:$#" in
        7.0.2:3|7.1.10:3) ;;
        xauxat-370:4)
            original=$(realpath -e "$4")
            [[ -f "$original" && -x "$original" ]]
            ;;
        *) exit 2 ;;
    esac
fi
if [[ "$#" == 4 && "$2" == --original-370 ]]; then
    [[ "$3" == next-invite-avatar || "$3" == next-invite || "$3" == short-avatar || "$3" == next-explicit-avatar ]]
    original=$(realpath -e "$4")
    test -x "$original"
    mode=original
fi
if [[ "$#" == 5 ]]; then
    [[ "$2" == --mixed && "$3" == upgrade-avatar && "$4" == 7.0.2 ]]
    previous=$(realpath -e "$5")
    [[ ! "$library" -ef "$previous" ]]
fi
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
curl -fsSL --retry 3 https://github.com/simplex-chat/simplexmq/releases/download/v7.1.0/smp-server-ubuntu-24_04-x86-64 -o "$tmp/relay"
echo "a121a139e7a5b36c9132e9b74fa0730eb23b1661e811066db5a26cd7e6e3063b  $tmp/relay" | sha256sum -c -
chmod 700 "$tmp/relay"
fetch_reference() {
    local digest
    case "$1" in
        7.0.2) digest=895fb14cfaa662d1c0947f2f871141fc89680fe3e70bff64c366cbe9e59aa4f0 ;;
        7.1.10) digest=bbfb8b691ecc2ccbe08fa262a70490634635816f1183aaa19ad44a8450e7b9ee ;;
        *) exit 2 ;;
    esac
    curl -fsSL --retry 3 "https://github.com/simplex-chat/simplex-chat/releases/download/v$1/simplex-chat-ubuntu-24_04-x86_64" -o "$tmp/old"
    echo "$digest  $tmp/old" | sha256sum -c -
    chmod 700 "$tmp/old"
}
case "$mode" in
    1) script=next_smp.py; duration=180 ;;
    original)
        echo "XauXat 0.0.1 (370), $3 invitation"
        ln -s "$original" "$tmp/old"
        reference=xauxat-370
        script=mixed.py
        duration=160
        ;;
    3|4|5)
        test "$2" = --mixed
        case "$3" in
            full|short|short-avatar) reference=${4-7.0.2} ;;
            upgrade-avatar) test -n "$previous"; reference=7.0.2 ;;
            next-invite|next-invite-avatar|next-explicit-avatar)
                # Only this pinned upstream CLI supports agent v8 invitations.
                reference=${4-7.1.10}
                test "$reference" = 7.1.10
                ;;
            *) exit 2 ;;
        esac
        echo "Reference CLI $reference, $3 invitation"
        fetch_reference "$reference"
        script=mixed.py
        duration=160
        ;;
    2|onion-reference)
        if [[ "$mode" == onion-reference ]]; then
            if [[ "$reference" == xauxat-370 ]]; then
                install -m 700 "$original" "$tmp/old"
            else
                fetch_reference "$reference"
            fi
            script=onion_reference.py
            duration=990
        else
            test "$2" = --onion
            script=next_onion.py
            duration=780
            if [[ -n "$scenario" ]]; then duration=1120; fi
        fi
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
      timeout "$6" "$3/env/bin/python" -I -B -u "$5" "$3" "$4" "$7" "$8" "$9"
' run "$(id -u)" "$(id -g)" "$tmp" "$library" "$script" "$duration" "$scenario" "${reference:-}" "$previous"
