#!/bin/bash
# 静态整站发布（S3 兼容）：产物目录传任意 S3 协议对象存储（OSS / COS / MinIO / RustFS / Ceph…）。
# 目录与缓存语义和 deploy/upload_oss.sh 一致，只是把私有的 ossutil 换成通用 rclone：
#   1) 非 HTML → $S3_DIR（版本目录），Cache-Control: public, max-age=31536000
#   2) HTML → $S3_ENTRY_DIR（入口目录），Cache-Control: no-cache；该变量不给就跳过这一步
# `*.html` 在 rclone 里按 basename 匹配、任意深度都命中（等价 ossutil 的 --include "*.html"），
# 所以 login/index.html 这类子路由页一并覆盖，不用额外 find。
# 内外网端点、provider、path-style 这些部署侧事实由 CI 直接写死（S3_ENDPOINT / S3_PROVIDER /
# S3_FORCE_PATH_STYLE），脚本不猜域名后缀，也不做连通性探测——猜错的代价比配错更难看。
# set -eu：必填变量一个都不兜默认值，CI 漏配就让 bash 当场报 "S3_XXX: unbound variable" 退 1，
# 静默兜上来的值才是更难查的那种错。
# 脚本从【仓库根】执行：bash deploy/upload_s3.sh
set -eu

[[ -d ${DIST_DIR} ]] || {
  echo "找不到产物目录 ${DIST_DIR}：先 npm run generate" >&2
  exit 1
}

# 前导 / 补齐（源是目录时 rclone 就把目的当目录，尾斜杠不用加）
[[ ${S3_DIR} == /* ]] || S3_DIR="/${S3_DIR}"

# 工具获取统一在 deploy/install_tools.sh：为什么不看 command -v、zip 解包为什么走通配、
# 验不过为什么就地删掉重下，那边的注释是正本，这里只负责用导出的绝对路径
source "$(dirname "${BASH_SOURCE[0]}")/install_tools.sh"
ensure_rclone

# remote 只能走环境变量：连接字符串 `:s3,endpoint=host:9000,...:` 里的端口冒号会撞上它自己的
# 分隔符，rclone 把 host 切坏后报 "is a file not a directory"（实测）。
# 阿里云走 S3 协议要 S3_PROVIDER=Alibaba + S3_FORCE_PATH_STYLE=false，OSS 拒绝 path-style 请求。
export RCLONE_CONFIG_S3UPLOAD_TYPE=s3
export RCLONE_CONFIG_S3UPLOAD_PROVIDER=Alibaba
export RCLONE_CONFIG_S3UPLOAD_ENDPOINT=${S3_ENDPOINT}
export RCLONE_CONFIG_S3UPLOAD_ACCESS_KEY_ID=${S3_ACCESS_KEY}
export RCLONE_CONFIG_S3UPLOAD_SECRET_ACCESS_KEY=${S3_SECRET_KEY}
export RCLONE_CONFIG_S3UPLOAD_FORCE_PATH_STYLE=false
# 桶端点写错时 rclone 会顺手 CreateBucket（实测），发布凭证不该有这权限，也不该静默造桶
export RCLONE_CONFIG_S3UPLOAD_NO_CHECK_BUCKET=true
export AWS_EC2_METADATA_DISABLED=true   # 别让 rclone 去 EC2 元数据服务推 region

# --ignore-times + --no-check-dest = ossutil `-f` 的无条件覆盖：不比目标端，也不为比对去 ListBucket
# --low-level-retries 是 rclone 默认 10，配上退避能让"端点写错"这种必然失败的作业挂满十几分钟；
# 收到 3，配合 --contimeout 5s，配错在一分钟内就炸给 CI 看
rclone_opts=(--transfers "16" --checkers "32" --contimeout 5s --timeout 300s
  --retries 3 --low-level-retries 3 --ignore-times --no-check-dest --stats-one-line --stats 15s)
[[ -z ${S3_DRY_RUN:-} ]] || rclone_opts+=(--dry-run)

# 端点/DNS 解析不出来时 rclone 报的是 "is a file not a directory"（实测），跟配置错哪儿毫无关系，
# 所以这句提示直接写在失败分支里，不为它单独包一层函数
echo "上传资源 → ${S3_BUCKET}${S3_DIR}"
"${RCLONE_BIN}" copy "${DIST_DIR}" "s3upload:${S3_BUCKET}${S3_DIR}" \
  --exclude "*.html" --header-upload "Cache-Control: public, max-age=31536000" "${rclone_opts[@]}" || {
  echo "上传资源失败：rclone 报 \"is a file not a directory\" 时查 S3_ENDPOINT=${S3_ENDPOINT} 是否可达、S3_BUCKET=${S3_BUCKET}、S3_FORCE_PATH_STYLE=${S3_FORCE_PATH_STYLE}（阿里云 OSS 要 false）" >&2
  exit 1
}

# S3_ENTRY_DIR 不给就整段跳过（只发资源的一轮，HTML 由别处发布）。注意此时 HTML 哪儿都不去：
# 上面那步是 --exclude "*.html"，版本目录里也不会有它。
if [[ -n ${S3_ENTRY_DIR:-} ]]; then
  [[ ${S3_ENTRY_DIR} == /* ]] || S3_ENTRY_DIR="/${S3_ENTRY_DIR}"
  echo "上传入口 HTML → ${S3_BUCKET}${S3_ENTRY_DIR}"
  "${RCLONE_BIN}" copy "${DIST_DIR}" "s3upload:${S3_BUCKET}${S3_ENTRY_DIR}" \
    --include "*.html" --header-upload "Cache-Control: no-cache" "${rclone_opts[@]}" || {
    echo "上传入口 HTML 失败：rclone 报 \"is a file not a directory\" 时查 S3_ENDPOINT=${S3_ENDPOINT}、S3_BUCKET=${S3_BUCKET}、S3_FORCE_PATH_STYLE=${S3_FORCE_PATH_STYLE}" >&2
    exit 1
  }
else
  echo "S3_ENTRY_DIR 未设置，跳过 HTML 上传"
fi
