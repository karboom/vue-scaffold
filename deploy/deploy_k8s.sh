#!/bin/bash

# CI 容器不保证有 kubectl。取法与钉版（v1.37.3）都在 deploy/install_tools.sh：
# 跑一次认输出才算缓存命中，坏文件就地删掉重下；它把缓存目录（默认 TOOLS_HOME=/root/.cache）
# 软链到 /usr/local/bin，所以下面能直接敲裸命令，非 root 链不动时退回本轮 PATH。
source "$(dirname "${BASH_SOURCE[0]}")/install_tools.sh"
ensure_kubectl

# 生成kube_config
mkdir -p ~/.kube
echo $KUBECF | base64 --decode > ~/.kube/config

# 读取上阶段输出变量
#source /tmp/make_product_result

kubectl set image -n $DEPLOY_NS deployment/$DEPLOY_POD $DEPLOY_POD=$DEPLOY_IMG --record
if [ $? != 0 ]; then
exit 1
fi
#kubectl set image -n $DEPLOY_NS deployment/$DEPLOY_POD-cron $DEPLOY_POD-cron=$DEPLOY_IMG --record
#if [ $? != 0 ]; then
#exit 1
#fi