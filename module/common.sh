#!/system/bin/sh
# ==========================================================================
# 极致性能调校 · 公共函数（post-fs-data.sh 与 service.sh 共用）
#   设计原则：全部是运行时可写节点，任何一个不存在就直接跳过（2>/dev/null），
#             不会改系统分区任何文件，卸载模块 + 重启即完全回滚。
# ==========================================================================

LOG=/data/local/tmp/oplus_turbo_perf.log
CPU_FLOOR_PCT=70      # CPU 最低频地板 = max_freq 的百分比（0=不设地板）
IO_NR_REQUESTS=512    # eMMC/UFS 队列深度
IO_READAHEAD_KB=512   # 顺序读预读
GPU_MIN_PWRLEVEL=0    # 0 = 允许跑到最高频档
GPU_IDLE_TIMER=100    # ms，GPU 高频保持时间（越大越跟手，略耗电）

log() {
  echo "[$(date '+%H:%M:%S')] $*" >> "$LOG" 2>/dev/null
}

w() {  # w <path> <value>：写节点，失败静默
  [ -f "$1" ] || return 0
  echo "$2" > "$1" 2>/dev/null
}

# --------------------------------------------------------------------------
# 1. I/O：mq-deadline 优先，加大队列深度与预读，关掉统计开销
# --------------------------------------------------------------------------
tune_io() {
  for q in /sys/block/*/queue; do
    [ -d "$q" ] || continue
    blk=${q%/queue}; blk=${blk##*/}
    case "$blk" in
      zram*|loop*|ram*|dm-*) continue ;;
    esac
    avail=$(cat "$q/scheduler" 2>/dev/null)
    [ -n "$avail" ] || continue
    pick=""
    for s in mq-deadline kyber deadline cfq noop none; do
      case " $avail " in
        *" $s "*) pick=$s; break ;;
      esac
    done
    if [ -n "$pick" ]; then
      echo "$pick" > "$q/scheduler" 2>/dev/null
    fi
    w "$q/nr_requests"   "$IO_NR_REQUESTS"
    w "$q/read_ahead_kb" "$IO_READAHEAD_KB"
    w "$q/rq_affinity"   2
    w "$q/iostats"       0
    w "$q/add_random"    0
    w "$q/rotational"    0
    w "$q/nomerges"      0
    w "$q/wbt_lat_usec"  0
    log "io: $blk scheduler=$pick nr_requests=$IO_NR_REQUESTS readahead=${IO_READAHEAD_KB}KB"
  done
}

# --------------------------------------------------------------------------
# 2. 内存 / VM：为 zram 优化的换出策略 + 平滑回写
# --------------------------------------------------------------------------
tune_vm() {
  w /proc/sys/vm/swappiness              100   # zram 场景下积极换出冷页
  w /proc/sys/vm/vfs_cache_pressure      60
  w /proc/sys/vm/dirty_ratio             20
  w /proc/sys/vm/dirty_background_ratio  10
  w /proc/sys/vm/dirty_expire_centisecs  200
  w /proc/sys/vm/dirty_writeback_centisecs 1000
  w /proc/sys/vm/page-cluster            0     # 非旋转设备，0 = 直接换入单页
  w /proc/sys/vm/overcommit_memory       0
  w /proc/sys/vm/stat_interval           5
  log "vm: swappiness=100 page-cluster=0 dirty=20/10"
}

# --------------------------------------------------------------------------
# 3. CPU：schedutil + 提升最低频地板 + 上调快/下调慢
# --------------------------------------------------------------------------
cpu_pick_freq() {   # $1=available_freqs $2=target，升序取第一个 >= target
  local f
  for f in $1; do
    [ "$f" -ge "$2" ] 2>/dev/null && { echo "$f"; return; }
  done
}

tune_cpu() {
  for d in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$d" ] || continue
    gov=""
    for g in schedutil interactive ondemand performance; do
      case " $(cat "$d/scaling_available_governors" 2>/dev/null) " in
        *" $g "*) gov=$g; break ;;
      esac
    done
    [ -n "$gov" ] && echo "$gov" > "$d/scaling_governor" 2>/dev/null

    max=$(cat "$d/cpuinfo_max_freq" 2>/dev/null)
    if [ -n "$max" ] && [ "$CPU_FLOOR_PCT" -gt 0 ] 2>/dev/null; then
      floor=$(cpu_pick_freq "$(cat "$d/scaling_available_frequencies" 2>/dev/null)" \
                           $((max * CPU_FLOOR_PCT / 100)))
      [ -n "$floor" ] && echo "$floor" > "$d/scaling_min_freq" 2>/dev/null
    fi

    if [ "$gov" = "schedutil" ]; then
      w "$d/schedutil/up_rate_limit_us"     500
      w "$d/schedutil/down_rate_limit_us"   20000
      w "$d/schedutil/hispeed_freq"         "$max"
      w "$d/schedutil/iowait_boost_enable"  1
    fi
    log "cpu: ${d##*/} governor=$gov min=$floor max=$max"
  done

  # Qualcomm WALT 相关：性能优先（不关深度睡眠，避免待机耗电崩）
  w /proc/sys/kernel/sched_enable_power_aware 0
  w /proc/sys/kernel/sched_initial_task_util 256
  w /sys/module/msm_performance/parameters/touchboost 1
}

# --------------------------------------------------------------------------
# 4. GPU（Adreno 610 / kgsl）：允许高频档、延长高频驻留
# --------------------------------------------------------------------------
tune_gpu() {
  local g=/sys/class/kgsl/kgsl-3d0
  [ -d "$g" ] || return 0
  w "$g/min_pwrlevel"     "$GPU_MIN_PWRLEVEL"
  w "$g/default_pwrlevel" 0
  w "$g/idle_timer"       "$GPU_IDLE_TIMER"
  w "$g/bus_split"        1
  if [ -w "$g/devfreq/min_freq" ] && [ -r "$g/devfreq/available_frequencies" ]; then
    top=$(cat "$g/devfreq/available_frequencies" 2>/dev/null | tr ' ' '\n' | sort -n | tail -n 1)
    [ -n "$top" ] && w "$g/devfreq/min_freq" "$top"
  fi
  log "gpu: min_pwrlevel=$GPU_MIN_PWRLEVEL idle_timer=$GPU_IDLE_TIMER min_freq=$top"
}

# --------------------------------------------------------------------------
# 5. 网络栈：BBR + fq（内核已编入 CONFIG_TCP_CONG_BBR / NET_SCH_FQ）
# --------------------------------------------------------------------------
set_default_qdisc() {
  local q
  for q in fq fq_codel; do
    grep -qw "$q" /proc/sys/net/core/default_qdisc 2>/dev/null && return 0
    modprobe "sch_$q" 2>/dev/null
    echo "$q" > /proc/sys/net/core/default_qdisc 2>/dev/null && return 0
  done
}

tune_net() {
  if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    w /proc/sys/net/ipv4/tcp_congestion_control bbr
  else
    w /proc/sys/net/ipv4/tcp_congestion_control cubic
  fi
  set_default_qdisc
  w /proc/sys/net/core/rmem_max        8388608
  w /proc/sys/net/core/wmem_max        8388608
  w /proc/sys/net/core/rmem_default    1048576
  w /proc/sys/net/core/wmem_default    1048576
  w /proc/sys/net/core/optmem_max      262144
  w /proc/sys/net/ipv4/tcp_fastopen    3
  w /proc/sys/net/ipv4/tcp_low_latency 1
  w /proc/sys/net/ipv4/tcp_window_scaling 1
  w /proc/sys/net/ipv4/tcp_mtu_probing 1
  log "net: cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null) qdisc=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)"
}

apply_all() {
  tune_io
  tune_vm
  tune_cpu
  tune_gpu
  tune_net
}
