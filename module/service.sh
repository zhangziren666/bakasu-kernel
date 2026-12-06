#!/system/bin/sh
# service 阶段：开机完成后应用动画倍率，并在 init / thermal-engine 起完之后
# 再压一次 CPU-GPU 调频（它们会在启动后期重置 governor 与 min_freq）
MODDIR=${0%/*}
. "$MODDIR/common.sh"

ANIM_SCALE=0.5   # 0.5 = 过渡动画快一倍（ColorOS「快而不飘」手感）；0 = 完全无动画

log "=== service 开始 ==="

i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 60 ]; do
  sleep 2
  i=$((i + 1))
done

# ---------------------------------------------------------------- 动画调校
if command -v settings >/dev/null 2>&1; then
  settings --user 0 put global window_animation_scale     "$ANIM_SCALE" 2>/dev/null
  settings --user 0 put global transition_animation_scale "$ANIM_SCALE" 2>/dev/null
  settings --user 0 put global animator_duration_scale    "$ANIM_SCALE" 2>/dev/null
  # 关窗口/背景模糊（ColorOS 12 上属于额外 GPU 开销，关掉明显更跟手）
  settings --user 0 put global disable_window_blurs 1 2>/dev/null
  # 长按/多击判定更短，交互延迟更低
  settings --user 0 put secure long_press_timeout  300 2>/dev/null
  settings --user 0 put secure multi_press_timeout 300 2>/dev/null
  log "anim: scale=$ANIM_SCALE window=$(settings --user 0 get global window_animation_scale 2>/dev/null)"
fi

# ------------------------------------------------- 等 init/热控稳定后再压一次
sleep 30
apply_all

sleep 90
apply_all

log "=== service 完成 ==="
