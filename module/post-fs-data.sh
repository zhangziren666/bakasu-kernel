#!/system/bin/sh
# post-fs-data 阶段：文件系统已挂载、system_server 还没起，适合压 I/O / VM / 网络
MODDIR=${0%/*}
. "$MODDIR/common.sh"

log "=== post-fs-data 开始 ==="
tune_io
tune_vm
tune_net
log "=== post-fs-data 完成 ==="
