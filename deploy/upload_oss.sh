#!/bin/bash

oss_key=${ACCESS_KEY}
oss_secret=${ACCESS_SECRET}
oss_host=${TARGET_HOST}
oss_bucket=${TARGET_BUCKET}
oss_dir=${UPLOAD_DIR}
oss_entry_dir=${UPLOAD_ENTRY_DIR}

delimiter="."
# 使用IFS设置分隔符为-
IFS=$delimiter read -ra arr <<< "$oss_host"
# 将第一个片段增加-x后缀
arr[0]="${arr[0]}-internal"
# 将分割后的片段重新拼接回去
oss_host_internal=$(IFS=$delimiter; echo "${arr[*]}")
echo "对应内网域名为 $oss_host_internal"


# 测试内网是否通畅

curl -m 1 "$oss_host_internal"
if [ $? != 0 ]; then
  echo "相对于docker镜像仓库，当前使用外网上传，速度较慢"
else
  echo "启用内网加速"
  oss_host=${oss_host_internal}
fi


# ossutil 的获取统一走 deploy/install_tools.sh：钉 v1（下面用的是 `cp --meta` 这套 v1 参数）、
# 跑一次认输出才算命中，验不过就地删掉重下。原来的 wget + /tmp/ossutil 只认"文件在不在"，
# 半截文件会被当好货一路静默失败。
source "$(dirname "${BASH_SOURCE[0]}")/install_tools.sh"
ensure_ossutil || exit 1
ossutil_bin=${OSSUTIL_BIN}


echo "上传 dist 到 oss://${oss_bucket}${oss_dir}"
# 上传所有内容
"${ossutil_bin}" cp -rf -j 1000 --meta "Cache-Control: public, max-age=31536000" -i ${oss_key} -k ${oss_secret} -e "${oss_host}" ./dist oss://${oss_bucket}${oss_dir}
# 上传失败报错
if [ $? != 0 ]; then
exit 1
fi

# 上传环境占位符
"${ossutil_bin}" cp -rf --include "*.html" --disable-dir-object --meta "Cache-Control:no-cache" -i ${oss_key} -k ${oss_secret} -e "${oss_host}" ./dist oss://${oss_bucket}${oss_entry_dir}
# 上传失败报错
if [ $? != 0 ]; then
exit 1
fi
