#!/usr/bin/env bash
#
# capture.sh [번호...] - Mac 에서 실행. VM 의 실제 명령 출력을 .txt 로 저장하고 PNG 로 렌더링한다.
# 화면 스크린샷이 아니라 저장된 터미널 출력을 Chrome 으로 그린 이미지다.

set -u -o pipefail
cd "$(dirname "$0")" || exit 1
VM=${VM:-codyssey-monitor}
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

name_of() {
    case $1 in
        01) echo 01-ssh ;;          02) echo 02-firewall ;;
        03) echo 03-accounts ;;     04) echo 04-permissions ;;
        05) echo 05-app-boot ;;     06) echo 06-monitor-run ;;
        07) echo 07-monitor-log ;;  08) echo 08-cron ;;
        *) return 1 ;;
    esac
}

# 방화벽이 실제로 막는지는 VM 밖에서만 확인할 수 있어 Mac 에서 접속해 본다.
probe_from_host() {
    local ip p
    ip=$(orb -m "$VM" hostname -I | awk '{print $1}')
    orb -m "$VM" -u root timeout 12 python3 -m http.server 8080 >/dev/null 2>&1 &
    sleep 1
    echo "## 외부(Mac 호스트)에서 접속 시험: 8080 은 리스너가 있어도 차단되어야 한다"
    echo "root@$VM:~# ss -tln | grep 8080"
    orb -m "$VM" -u root bash -c "ss -tln | grep 8080"
    echo
    for p in 20022 15034 8080; do
        echo "mac\$ nc -z -G 3 $ip $p"
        if nc -z -G 3 "$ip" "$p" >/dev/null 2>&1; then echo "$p: connected"; else echo "$p: blocked (timeout)"; fi
        echo
    done
    wait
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

# 07 은 전체 기록을 담도록 마지막에 수집한다. 06 은 앱의 메모리 사용이 커지는
# 시점(실행 약 1분 후)에 맞춰 08 다음에 둔다.
(( $# )) || set -- 01 02 03 04 05 08 06 07
for id in "$@"; do
    name=$(name_of "$id") || { echo "unknown: $id" >&2; exit 1; }
    rm -f "$name.png"
    orb -m "$VM" -u root bash "$PWD/collect.sh" "$id" 2>&1 | tr -d '\r' > "$name.txt"
    if [[ $id == 02 ]]; then probe_from_host >> "$name.txt"; fi
done
for id in "$@"; do render "$(name_of "$id")" & done
wait
