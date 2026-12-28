#!/usr/bin/env bash
#
# capture.sh [번호...] - Mac 에서 실행. VM 의 실제 명령 출력을 .txt 로 저장하고 PNG 로 렌더링한다.
# 화면 스크린샷이 아니라 저장된 터미널 출력을 Chrome 으로 그린 이미지다.
# 나머지 증거(01~08)는 터미널을 직접 캡처했다.

set -u -o pipefail
cd "$(dirname "$0")" || exit 1
VM=${VM:-codyssey-monitor}
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

name_of() {
    case $1 in
        09) echo 09-log-rotation ;;
        *) return 1 ;;
    esac
}

render() {
    local name=$1 lines cols
    lines=$(wc -l < "$name.txt")
    cols=$(LC_ALL=en_US.UTF-8 awk '{ if (length($0) > m) m = length($0) } END { print m }' "$name.txt")
    (( cols < 80 )) && cols=80
    {
        echo '<!doctype html><meta charset="utf-8"><style>
body{margin:0;background:#1e1e1e;color:#d4d4d4}
pre{margin:0;padding:20px;font:14px/20px Menlo,"Apple SD Gothic Neo",monospace}
.p{color:#6cb6ff}.o{color:#7ee787}.w{color:#e3b341}.e{color:#ff7b72}.n{color:#a0a0a0}</style><pre>'
        sed -E -e 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g' \
            -e 's/^((root|agent-[a-z]+)@[^ ]+:~[#$]|mac\$) .*/<span class=p>&<\/span>/' \
            -e 's/^##.*/<span class=n>&<\/span>/' \
            -e 's/\[OK\]/<span class=o>&<\/span>/; s/^\[WARNING\].*/<span class=w>&<\/span>/' \
            -e 's/\[FAIL\]|^\[ERROR\].*|.*Permission denied.*/<span class=e>&<\/span>/' "$name.txt"
        echo '</pre>'
    } > "$TMP/$name.html"
    "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
        --user-data-dir="$TMP/$name" --window-size=$(( cols * 9 + 40 )),$(( lines * 20 + 40 )) \
        --screenshot="$PWD/$name.png" "file://$TMP/$name.html" >/dev/null 2>&1
    [[ -s $name.png ]] && echo "ok $name.png"
}

(( $# )) || set -- 09
for id in "$@"; do
    name=$(name_of "$id") || { echo "unknown: $id" >&2; exit 1; }
    rm -f "$name.png"
    orb -m "$VM" -u root bash "$PWD/collect.sh" "$id" 2>&1 | tr -d '\r' > "$name.txt"
done
for id in "$@"; do render "$(name_of "$id")" & done
wait
