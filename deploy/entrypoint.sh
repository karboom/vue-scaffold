#!/bin/bash
# 一容器两进程：nginx（:80，对外唯一入口）+ Nitro（127.0.0.1:3173，只接本机）。
# 为什么用 wait -n 而不是 wait：任一进程退出就得整体退出，让编排器立刻重建容器。
# 若只 wait 全部，node 崩了而 nginx 还活着，容器会停在"502 但进程在"的半死状态，
# 最坏要等一个 HEALTHCHECK 周期（30s）才被判定不健康。
# busybox ash 没有 wait -n，所以 runtime 阶段显式 apk add bash。
set -uo pipefail
# 作业控制：每个后台作业自成一个进程组，退出时能整组收（只 kill 直接子进程会漏掉
# nginx master 拉起的 worker，实测残留）。非交互脚本里开它不影响 wait -n。
set -m

node_pid=""
nginx_pid=""

cleanup() {
    for pid in ${node_pid} ${nginx_pid}; do
        [ -n "${pid}" ] || continue
        # 负号 = 发给整个进程组；进程已没就忽略
        kill -TERM -- "-${pid}" 2>/dev/null || true
    done
    wait 2>/dev/null || true
}
trap cleanup EXIT
# docker stop（含 --init 转发的 SIGTERM）走常规退出码，别把正常下线报成崩溃
trap 'exit 143' TERM INT

node /srv/app/.output/server/index.mjs &
node_pid=$!

nginx -g 'daemon off;' &
nginx_pid=$!

wait -n ${node_pid} ${nginx_pid}
code=$?
echo "entrypoint: nitro(${node_pid}) 或 nginx(${nginx_pid}) 已退出（code=${code}），整体收摊" >&2
exit ${code}
