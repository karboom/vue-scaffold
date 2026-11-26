#!/bin/bash
# 发布脚本共用的第三方 CLI 获取处：rclone / ossutil / kubectl。既可直接执行（CI 前置步骤一次预热缓存），
# 也可被发布脚本 source 后只取需要的那一个：
#   bash deploy/install_tools.sh                # 三个全装，命中缓存的跳过
#   bash deploy/install_tools.sh kubectl        # 只装指定的（可并列多个）
#   source deploy/install_tools.sh && ensure_kubectl
# 装完导出 RCLONE_BIN / OSSUTIL_BIN / KUBECTL_BIN 供调用方使用，并软链进 /usr/local/bin：
# CI 里 export 出去的 PATH 活不出单个脚本/步骤，可用性得靠软链；非 root 链不动时才退回本轮 PATH。
# 下载只有一个落盘位置（不设 .part 之类的中间文件）：验不过就地删掉，重跑必是干净重下。
tools_home=${TOOLS_HOME:-/root/.cache}

# 取包地址各占一行、架构钉死 amd64（换架构就改这三行），内网 CI 用 *_URL 整体覆盖：
#   rclone  —— 不钉版本、取 current 别名：官方只发 zip，且镜像会清掉旧版本目录（实测 v1.67.3 已 404）
rclone_url=${RCLONE_URL:-${RCLONE_DOWNLOAD_BASE:-https://downloads.rclone.org}/rclone-current-linux-amd64.zip}
#   kubectl —— 必须钉精确版本：dl.k8s.io 把 stable 拼进二进制路径实测 404（只有 /release/stable.txt
#              支持通道名），且 kubectl 与集群差 1 个 minor 以上不保证兼容
kubectl_url=${KUBECTL_URL:-https://dl.k8s.io/release/${KUBECTL_VERSION:-v1.37.3}/bin/linux/amd64/kubectl}
#   ossutil —— 留在 v1：deploy/upload_oss.sh 用的是 `cp --meta` 这套 v1 参数，v2 不兼容；1.7.19 已 404
ossutil_url=${OSSUTIL_URL:-https://gosspublic.alicdn.com/ossutil/${OSSUTIL_VERSION:-1.7.18}/ossutil64}

# 通用取器：$1 工具名 $2 下载地址 $3 zip 内解包通配（裸二进制留空） $4 自证参数 $5 认的输出关键字。
# $4 不加引号是有意的：kubectl 要传成 version、--client 两个参数。
_it_fetch() {
  local name=$1 url=$2 unpack=$3 check=$4 kw=$5
  local bin=${tools_home}/${name}

  # 判据是"跑一次认输出"：本机实测 0 字节但带执行位的文件跑起来是"无输出 + 退 0"，
  # 只看 -x 或退出码都会把坏缓存当好缓存，接着一路静默空跑。PATH 里现成的同名命令不参与判断——
  # 基座自带的版本不可控，让它抢先命中等于绕开钉版。
  if [[ -x ${bin} ]] && ${bin} ${check} 2>/dev/null | grep -qi "${kw}"; then
    echo "${name} 命中缓存：${bin}"
  else
    # 坏缓存验不出身份就删掉：留着它下次还是"验不过 → 重下"，等于白占判据，删了才幂等
    [[ -e ${bin} ]] && rm -f "${bin}"
    mkdir -p "${tools_home}" || {
      echo "${name}：建不出缓存目录 ${tools_home}" >&2
      return 1
    }
    echo "下载 ${name} → ${bin}"
    # --retry 覆盖不了 error 56（recv failure），得配 --retry-all-errors（curl ≥ 7.71）
    if [[ -n ${unpack} ]]; then
      curl -fsSL --retry 3 --retry-all-errors --retry-delay 3 "${url}" -o "${bin}.zip" || {
        echo "${name}：下载失败 ${url}" >&2
        return 1
      }
      # zip 内层目录带版本号（current.zip 解出来是 rclone-v1.76.0-linux-amd64/），硬拼目录名会
      # filename not matched 并静默产出空文件，所以解包路径走通配
      unzip -p "${bin}.zip" "${unpack}" > "${bin}" || {
        echo "${name}：${bin}.zip 里取不到 ${unpack}" >&2
        rm -f "${bin}" "${bin}.zip"
        return 1
      }
      rm -f "${bin}.zip"
    else
      curl -fsSL --retry 3 --retry-all-errors --retry-delay 3 "${url}" -o "${bin}" || {
        echo "${name}：下载失败 ${url}" >&2
        return 1
      }
    fi
    # 重定向出来的文件没有执行位（644），必须先 chmod 才谈得上"能不能跑"
    chmod +x "${bin}" 2>/dev/null
    ${bin} ${check} 2>/dev/null | grep -qi "${kw}" || {
      echo "${name} 拿到的东西跑不起来（${bin} 只有 $(stat -c %s "${bin}" 2>/dev/null || echo 0) 字节），重跑本步骤即可" >&2
      rm -f "${bin}"
      return 1
    }
  fi

  # /usr/local/bin 本来就在 PATH 上，软链过去后续 CI 步骤才用得上；链不动时退回本轮 PATH
  ln -sf "${bin}" "/usr/local/bin/${name}" 2>/dev/null || export PATH="${tools_home}:${PATH}"
  export "${name^^}_BIN=${bin}"
}

ensure_rclone() { _it_fetch rclone "${rclone_url}" '*/rclone' version '^rclone v'; }
ensure_kubectl() { _it_fetch kubectl "${kubectl_url}" '' 'version --client' 'Client Version'; }
ensure_ossutil() { _it_fetch ossutil "${ossutil_url}" '' --version '^ossutil version'; }

_it_main() {
  local all=(rclone ossutil kubectl) name t ok
  local tools=("$@")
  [[ ${#tools[@]} -gt 0 ]] || tools=("${all[@]}")
  for name in "${tools[@]}"; do
    ok=0
    for t in "${all[@]}"; do
      [[ ${name} == "${t}" ]] && ok=1
    done
    [[ ${ok} == 1 ]] || {
      echo "未知工具 ${name}：只认 ${all[*]}" >&2
      return 1
    }
    "ensure_${name}"
  done
}

# 被 source 时到此为止：脚本级的 set -e 与安装动作只属于独立执行这条路径
if [[ ${BASH_SOURCE[0]} == ${0} ]]; then
  set -e
  _it_main "$@"
fi
