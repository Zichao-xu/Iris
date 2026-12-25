#!/bin/zsh -f
# Run on a disposable booted iPhone simulator with the current Iris build installed.
# Uses AXe, jq, and the same loopback fixture as WebDAVTests. Never targets a phone.
set -euo pipefail
umask 077
device=${1:?Pass a booted iPhone simulator UDID}
bundle=io.github.zichao-xu.iris
xcrun simctl list devices booted -j | jq -e --arg d "$device" '[.devices[][] | select(.udid == $d and (.name | startswith("iPhone")))] | length == 1' >/dev/null
xcrun simctl get_app_container "$device" "$bundle" app >/dev/null
command -v axe >/dev/null
tmp=$(mktemp -d)
mkdir -p "$tmp/root/中文目录"
if [[ -n ${IRIS_TEST_TS:-} ]]; then cp "$IRIS_TEST_TS" "$tmp/root/中文目录/测试片段.ts"; fi
python3 "${0:A:h:h}/Core/Tests/webdav.py" "$tmp/root" > "$tmp/port" &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true; rm -rf "$tmp"' EXIT ZERR
while [[ ! -s "$tmp/port" ]]; do kill -0 "$fixture"; sleep 0.1; done
endpoint="127.0.0.1:$(cat "$tmp/port")"
iris_ui() { axe "$@" --udid "$device"; }
iris_tap() { iris_ui tap --label "$1" --wait-timeout 6 >/dev/null || return 1; sleep 0.4; }
iris_type() { iris_ui type "$1" >/dev/null; sleep 0.8; }
iris_expect() {
    local deadline=$((SECONDS+8))
    while (( SECONDS < deadline )); do
        if iris_ui describe-ui | jq -e --arg label "$1" --arg value "${2:-}" \
            '[.. | objects | select(.AXLabel == $label and ($value == "" or .AXValue == $value))] | length > 0' >/dev/null; then return; fi
        sleep 0.2
    done
    print -u2 "Expected $1 ${2:-}"
    return 1
}
iris_launch() {
    xcrun simctl launch --terminate-running-process "$device" "$bundle" >/dev/null
    iris_expect "${1:-新建连接}"
}
iris_reopen() {
    iris_launch 中文目录
    iris_tap 上一级 || iris_expect 新建连接
    iris_expect 新建连接
}
iris_launch
iris_tap 新建连接
iris_type "$endpoint"
iris_expect 'WebDAV 地址和端口' "$endpoint"
iris_tap 用户名
iris_expect 'WebDAV 地址和端口' "$endpoint"
iris_type iris
iris_expect 用户名 iris
iris_tap 密码
iris_expect 用户名 iris
iris_type wrong
iris_tap 连接
iris_expect 用户名或密码不对
iris_tap 密码
iris_tap 清空密码
iris_type iris
iris_tap 连接
iris_expect 中文目录
# Rotation can interrupt AXe after the tap. Verify the destination instead of tapping twice.
iris_tap 上一级 || iris_expect 新建连接
iris_expect 新建连接
if [[ -n ${IRIS_TEST_TS:-} ]]; then
    iris_launch 中文目录
    iris_tap 中文目录
    iris_tap 测试片段.ts
    sleep 1
    iris_ui tap -x 200 -y 150 >/dev/null
    iris_expect 暂停
    sleep 7
    iris_ui tap -x 200 -y 150 >/dev/null
    iris_tap 返回登录页 || iris_expect 新建连接
    iris_expect 新建连接
    iris_launch 中文目录
    iris_tap 中文目录
    iris_tap 测试片段.ts
    sleep 1
    iris_ui tap -x 200 -y 150 >/dev/null
    iris_tap 暂停
    iris_ui describe-ui | jq -e '[.. | objects | .AXLabel? | strings | select(test("^[0-9]+:[0-9]{2}$")) | split(":") | map(tonumber) | .[0]*60+.[1]] | length == 2 and min >= 6' >/dev/null
    iris_tap 返回登录页 || iris_expect 新建连接
    iris_expect 新建连接
else
    iris_reopen
fi
iris_expect 'WebDAV 地址和端口' "$endpoint"
iris_expect 密码 有可用密码
iris_tap 显示密码
iris_expect 隐藏密码
iris_tap 隐藏密码
iris_tap 用户名
iris_type x
iris_expect 密码 未输入
iris_reopen
iris_tap 'HTTPS 安全访问'
iris_expect 密码 未输入
iris_reopen
iris_tap 密码
iris_type new
iris_expect 密码 已输入
iris_tap 清空密码
iris_expect 密码 未输入
iris_reopen
iris_expect 密码 有可用密码
iris_tap 记住密码
iris_expect 记住密码 未勾选
iris_tap 连接
iris_expect 中文目录
iris_tap 上一级 || iris_expect 新建连接
iris_expect 密码 有可用密码
iris_launch
iris_expect 密码 未输入
iris_expect 记住密码 未勾选
iris_expect 'WebDAV 地址和端口' "$endpoint"
iris_ui tap --id connectionHistory >/dev/null
iris_tap 忘记此连接
iris_tap 忘记
iris_expect 新建连接
print 'Iris login checks passed'
