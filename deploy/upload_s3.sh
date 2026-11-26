#!/bin/bash
# 静态整站发布（S3 兼容）：产物目录传任意 S3 协议对象存储（OSS / COS / MinIO / RustFS / Ceph…）。
# 目录与缓存语义和 deploy/upload_oss.sh 一致，只是把私有的 ossutil 换成通用 rclone：
#   1) 非 HTML → $S3_DIR（版本目录），Cache-Control: public, max-age=31536000
#   2) 全部 HTML → $S3_ENTRY_DIR（入口目录），Cache-Control: no-cache
# `*.html` 在 rclone 里按 basename 匹配、任意深度都命中（等价 ossutil 的 --include "*.html"），
# 所以 login/index.html 这类子路由页一并覆盖，不用额外 find。
# 内外网端点、provider、path-style 这些部署侧事实由 CI 直接写死（S3_ENDPOINT / S3_PROVIDER /
# S3_FORCE_PATH_STYLE），脚本不猜域名后缀，也不做连通性探测——猜错的代价比配错更难看。
# 脚本从【仓库根】执行：bash deploy/upload_s3.sh
set -e

# 新名优先，旧 ossutil 那套名字兜底，外部 CI 不必同步改
s3_access_key=${S3_ACCESS_KEY:-${ACCESS_KEY:-}}
s3_secret_key=${S3_SECRET_KEY:-${ACCESS_SECRET:-}}
s3_endpoint=${S3_ENDPOINT:-${TARGET_HOST:-}}
s3_bucket=${S3_BUCKET:-${TARGET_BUCKET:-}}
s3_dir=${S3_DIR:-${UPLOAD_DIR:-}}
s3_entry_dir=${S3_ENTRY_DIR:-${UPLOAD_ENTRY_DIR:-}}
s3_provider=${S3_PROVIDER:-Other}
s3_transfers=${S3_TRANSFERS:-16}
dist_dir=${DIST_DIR:-./dist}

fail() {
  echo "$*" >&2
  exit 1
}

[[ -n ${s3_endpoint} ]] || fail "缺少 S3_ENDPOINT（或旧名 TARGET_HOST）：如 oss-cn-hangzhou.aliyuncs.com、minio.example.com:9000、http://127.0.0.1:9000"
[[ -n ${s3_bucket} ]] || fail "缺少 S3_BUCKET（或旧名 TARGET_BUCKET），只填桶名，路径写进 S3_DIR / S3_ENTRY_DIR"
[[ -n ${s3_access_key} && -n ${s3_secret_key} ]] || fail "缺少 S3_ACCESS_KEY / S3_SECRET_KEY（或旧名 ACCESS_KEY / ACCESS_SECRET）"
[[ -n ${s3_dir} ]] || fail "缺少 S3_DIR（或旧名 UPLOAD_DIR）：版本资源目录，如 /<hash>/"
[[ -n ${s3_entry_dir} ]] || fail "缺少 S3_ENTRY_DIR（或旧名 UPLOAD_ENTRY_DIR）：入口 HTML 目录，如 /"
[[ -d ${dist_dir} ]] || fail "找不到产物目录 ${dist_dir}：先 npm run generate，或用 DIST_DIR 指定"

# 前导 / 补齐（源是目录时 rclone 就把目的当目录，尾斜杠不用加）
[[ ${s3_dir} == /* ]] || s3_dir="/${s3_dir}"
[[ ${s3_entry_dir} == /* ]] || s3_entry_dir="/${s3_entry_dir}"

# 工具获取统一在 deploy/install_tools.sh：为什么不看 command -v、zip 解包为什么走通配、
# 验不过为什么就地删掉重下，那边的注释是正本，这里只负责拿它导出的绝对路径
source "$(dirname "${BASH_SOURCE[0]}")/install_tools.sh"
ensure_rclone
rclone_bin=${RCLONE_BIN}

# remote 只能走环境变量：连接字符串 `:s3,endpoint=host:9000,...:` 里的端口冒号会撞上它自己的
# 分隔符，rclone 把 host 切坏后报 "is a file not a directory"（实测）。
# 阿里云走 S3 协议要 S3_PROVIDER=Alibaba + S3_FORCE_PATH_STYLE=false，OSS 拒绝 path-style 请求。
export RCLONE_CONFIG_S3UPLOAD_TYPE=s3
export RCLONE_CONFIG_S3UPLOAD_PROVIDER=${s3_provider}
export RCLONE_CONFIG_S3UPLOAD_ENDPOINT=${s3_endpoint}
export RCLONE_CONFIG_S3UPLOAD_ACCESS_KEY_ID=${s3_access_key}
export RCLONE_CONFIG_S3UPLOAD_SECRET_ACCESS_KEY=${s3_secret_key}
export RCLONE_CONFIG_S3UPLOAD_FORCE_PATH_STYLE=${S3_FORCE_PATH_STYLE:-true}
# 桶端点写错时 rclone 会顺手 CreateBucket（实测），发布凭证不该有这权限，也不该静默造桶
export RCLONE_CONFIG_S3UPLOAD_NO_CHECK_BUCKET=true
export AWS_EC2_METADATA_DISABLED=true   # 别让 rclone 去 EC2 元数据服务推 region

remote=s3upload
# 源是目录时 rclone 把目的当目录，不必补尾斜杠，日志里的 key 就是传出去的那串
target_assets="${remote}:${s3_bucket}${s3_dir}"
target_entry="${remote}:${s3_bucket}${s3_entry_dir}"

# --ignore-times + --no-check-dest = ossutil `-f` 的无条件覆盖：不比目标端，也不为比对去 ListBucket
# --low-level-retries 是 rclone 默认 10，配上退避能让"端点写错"这种必然失败的作业挂满十几分钟；
# 收到 3，配合 --contimeout 5s，配错在一分钟内就炸给 CI 看
rclone_opts=(--transfers "${s3_transfers}" --checkers "$((s3_transfers * 2))" --contimeout 5s --timeout 300s
  --retries 3 --low-level-retries 3 --ignore-times --no-check-dest --stats-one-line --stats 15s)
[[ -z ${S3_DRY_RUN} ]] || rclone_opts+=(--dry-run)

# rclone 端点/DNS 解析不出来时报的是 "is a file not a directory"（实测），跟配置错哪儿毫无关系，
# 所以那一种失败要换成一句能照着改的话——取 deploy_k8s 里"报错要说清下一步做什么"的路子
rclone_copy() {
  local target=$1; shift
  local log rc=0
  log=$("${rclone_bin}" copy "${dist_dir}" "${target}" "$@" "${rclone_opts[@]}" 2>&1) || rc=$?
  echo "${log}"
  # 只认建不出 remote 这一种失败（DNS 不通、端口没人听、vhost 配错都归到这里）；
  # 传到一半的失败（403 之类）走 rclone 自己的文案，不在这儿乱指
  if [[ ${rc} != 0 && ${log} == *"Failed to create file system"* ]]; then
    echo "rclone 建不出/连不上这个 remote：查 S3_ENDPOINT=${s3_endpoint} 是否可达、S3_BUCKET=${s3_bucket}、S3_FORCE_PATH_STYLE=${S3_FORCE_PATH_STYLE:-true}（阿里云 OSS 要 false）" >&2
  fi
  return ${rc}
}

# 1) 静态资源进版本目录
echo "上传资源 → ${target_assets#${remote}:}"
rclone_copy "${target_assets}" \
  --exclude "*.html" --header-upload "Cache-Control: public, max-age=31536000" ||
  fail "上传资源失败"

# 2) 全部 HTML 进入口目录（子路由页一起，no-cache 保住回退能力）
echo "上传入口 HTML → ${target_entry#${remote}:}"
rclone_copy "${target_entry}" \
  --include "*.html" --header-upload "Cache-Control: no-cache" ||
  fail "上传入口 HTML 失败"
