#!/bin/zsh -f
# 在 iPhone 模拟器打开播放信息，暂停正片并显示控制栏后，传入模拟器 UDID。
# 横屏要在左右两个方向各跑一次：信息卡只允许在摄像头那一侧让位，camera 字段会报出是哪一侧。
# 可选第二参数是摄像头侧的系统边距（点），用于检查与挖孔相交的锁定键。
# 只读取布局，不操作播放器。
set -eu
setopt pipefail
"${AXE:-axe}" describe-ui --udid "${1:?请指定模拟器 UDID}" | jq -e --argjson sensor "${2:-0}" '
  def right: (.x + .width) | round;
  def button($pattern):
    first(.. | objects | select((.AXLabel // "") | test($pattern)) | .frame)
    // error("没有找到控件 " + $pattern);
  .[0] | .frame.width as $width |
  button("^返回登录页$") as $back |
  button("^设置$") as $settings |
  button("^(播放|暂停|重播)$") as $play |
  button("^进度") as $track |
  button("^切换横竖屏$") as $rotate |
  button("^([0-9]+P|4K)$") as $quality |
  button("^(锁定|解锁)$") as $lock |
  button("^[0-9]+ × [0-9]+") as $info |
  (first(.. | objects | select(.AXLabel == "悬浮遥控器") | .frame) // null) as $dot |
  ($width > .frame.height and $info.x < ($back | right)) as $cameraRight |
  (if $cameraRight and $sensor > 0 and
       $lock.y + $lock.height > .frame.height / 2 - $sensor - $lock.height / 2 and
       $lock.y < .frame.height / 2 + $sensor + $lock.height / 2
   then ($width - $sensor) else ($settings | right) end) as $sensorEdge |
  (if $dot and $dot.x < ($settings | right) and ($dot | right) > $settings.x and
         $dot.y < $lock.y + $lock.height and $dot.y + $dot.height > $lock.y
   then ([$sensorEdge, ($dot.x | round)] | min) else $sensorEdge end) as $lockEdge |
  if .AXLabel == "Iris" and
    $back.x == $play.x and $back.x == ($width - ($settings | right)) and
    $back.x >= 0 and $back.x < ($back.width / 2) and
    $settings.x == $rotate.x and ($quality | right) == ($settings | right) and
    $track.x >= $back.x and $track.x <= ($back | right) and
    ($lock | right) == $lockEdge and $lock.y >= ($settings.y + $settings.height) and
    ($track | right) <= $rotate.x and ($track | right) > ($rotate.x - $rotate.width)
  then {window: $width, margin: $back.x, track: $track.width,
    camera: (if $width < .frame.height then "上" elif $info.x < ($back | right) then "右" else "左" end)}
  else error("播放器控件没有沿窗口两侧对齐") end'
