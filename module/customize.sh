#!/system/bin/sh
# KSU 安装阶段执行：只做权限修正，不改系统分区任何文件
MODPATH=${0%/*}

ui_print "- 极致性能与动画调校 (Bengal / sm4250)"
ui_print "- 内核侧：I/O 调度 / VM / zram / 网络栈 (BBR+fq)"
ui_print "- 运行侧：CPU-GPU 调频、动画倍率 0.5x、关闭窗口模糊"
ui_print "- 卸载模块 + 重启 = 完全回滚"

chmod 0755 "$MODPATH"/*.sh 2>/dev/null
chmod 0644 "$MODPATH/module.prop" 2>/dev/null
