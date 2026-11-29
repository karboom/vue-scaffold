#!/bin/bash
# 发布脚本共用的第三方 CLI 获取处：rclone / ossutil / kubectl。既可直接执行（CI 前置步骤一次预热缓存），
# 也可被发布脚本 source 后只取需要的那一个：
#   bash deploy/install_tools.sh                # 三个全装，命中缓存的跳过
#   bash deploy/install_tools.sh kubectl        # 只装指定的（可并列多个）
#   source deploy/install_tools.sh && ensure_kubectl
# 装完导出 RCLONE_BIN / OSSUTIL_BIN / KUBECTL_BIN 供调用方使用，并软链进 /usr/local/bin：
# CI 里 export 出去的 PATH 活不出单个脚本/步骤，可用性得靠软链；非 root 链不动时才退回本轮 PATH。
# 下载只有一个落盘位置（不设 .part 之类的中间文件）：每条失败分支都就地删干净，重跑必是干净重下。
tools_home=${TOOLS_HOME:-/root/.cache}

# 取包地址各占一行、架构钉死 amd64（换架构就改这三行），内网 CI 用 *_URL 整体覆盖：
#   rclone  —— 不钉版本、取 current 别名：官方只发 zip，且镜像会清掉旧版本目录（实测 v1.67.3 已 404）
rclone_url=${RCLONE_URL:-${RCLONE_DOWNLOAD_BASE:-https://downloads.rclone.org}/rclone-current-linux-amd64.zip}
#   kubectl —— 必须钉精确版本：dl.k8s.io 把 stable 拼进二进制路径实测 404（只有 /release/stable.txt
#              支持通道名），且 kubectl 与集群差 1 个 minor 以上不保证兼容
kubectl_url=${KUBECTL_URL:-https://dl.k8s.io/release/${KUBECTL_VERSION:-v1.37.3}/bin/linux/amd64/kubectl}
#   ossutil —— 留在 v1：deploy/upload_oss.sh 用的是 `cp --meta` 这套 v1 参数，v2 不兼容；1.7.19 已 404
ossutil_url=${OSSUTIL_URL:-https://gosspublic.alicdn.com/ossutil/${OSSUTIL_VERSION:-1.7.18}/ossutil64}

# 认一次身份：跑一把、把输出拿去对关键字（退码不认：0 字节的货 execve 不了，bash 按 ENOEXEC 退回当
# 空脚本 source，实测 stdout/stderr 全空、退 0）。stderr 一并收进 it_probe_out——它是调用方 _it_fetch
# 的 local，靠 bash 动态作用域透回来，报错时原样吐出去：架构不符（这里只钉 amd64）时 bash 会把二进制
# 当脚本读、吐一串"未找到命令"，吞掉 stderr 就只剩猜。
_it_probe() {
  local bin=$1 check=$2 kw=$3
  it_probe_out=$("${bin}" ${check} 2>&1)
  grep -qi "${kw}" <<<"${it_probe_out}"
}

# 通用取器：$1 工具名 $2 下载地址 $3 zip 内解包通配（裸二进制留空） $4 自证参数 $5 认的输出关键字。
# $4 不加引号是有意的：kubectl 要传成 version、--client 两个参数。
_it_fetch() {
  local name=$1 url=$2 unpack=$3 check=$4 kw=$5
  local bin=${tools_home}/${name} it_probe_out=

  # 判据是"跑一次认输出"而不是 -x：坏缓存（0 字节、半截货）带执行位照样退 0，只看文件或退出码都会
  # 把它当好缓存，接着一路静默空跑。PATH 里现成的同名命令不参与判断——基座自带的版本不可控，
  # 让它抢先命中等于绕开下面的钉版。
  if [[ -x ${bin} ]] && _it_probe "${bin}" "${check}" "${kw}"; then
    echo "${name} 命中缓存：${bin}"
  else
    # 坏缓存验不出身份就删掉：留着它下次还是"验不过 → 重下"，等于白占判据，删了才幂等
    [[ -e ${bin} ]] && rm -f "${bin}"
    mkdir -p "${tools_home}" || {
      echo "${name}：建不出缓存目录 ${tools_home}" >&2
      return 1
    }
    echo "下载 ${name} → ${bin}"
    # 故意不带任何重试：curl 一次机会，断了就非零退出、就地删干净，"重跑这一步"本身就是重试机制。
    # 别拿 --retry 系列把它糊住：--retry 连 error 56（recv failure）/35（TLS reset）都不覆盖，配了
    # --retry-all-errors 也只是在同一条命令里从头重传整包（本机取 dl.k8s.io 实测六次有五次被中途 RST，
    # 认全一次要 5 分钟），既慢又把"这网络取不动外网"这个该让人看见的事实藏进 CI 日志的沉默里。
    # 副作用是没有半途而废的货：截断必定非零退出，故下面的自证只防"200 但不是这个二进制"。
    if [[ -n ${unpack} ]]; then
      curl -fsSL "${url}" -o "${bin}.zip" || {
        echo "${name}：下载失败 ${url}（重跑本步骤即可）" >&2
        # curl 半途而废时文件已经建出来了，留着就是占着落盘位的半截货
        rm -f "${bin}.zip"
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
      curl -fsSL "${url}" -o "${bin}" || {
        echo "${name}：下载失败 ${url}（重跑本步骤即可）" >&2
        rm -f "${bin}"
        return 1
      }
    fi

    # 空响应在 curl 这儿算成功：204 或 200 带零长度 body（实测 `curl -fsSL ... -o x` 取空文件即
    # rc=0、x 是 0 字节；代理/内网镜像没这个包时就这么回）。chmod 得上、跑起来"无输出 + 退 0"，
    # 唯一的拦法是这儿先看大小——重跑治不了，要查的是 ${url}
    [[ -s ${bin} ]] || {
      echo "${name}：${url} 取回来就是 0 字节（空响应，查代理/镜像），已删 ${bin}" >&2
      rm -f "${bin}" "${bin}.zip"
      return 1
    }
    # 落盘出来的文件没有执行位（644），必须先 chmod 才谈得上"能不能跑"
    chmod +x "${bin}" 2>/dev/null
    _it_probe "${bin}" "${check}" "${kw}" || {
      # 到这儿还没重试过任何东西，货也是完整落盘的（截断必定让 curl 非零退出），所以这句只会是
      # "200 但取回来的不是这个 CLI"：门户页/旧版本目录/架构不符（这里只钉 amd64）
      echo "${name}：${url} 取回 $(wc -c <"${bin}" 2>/dev/null || echo '?') 字节，但输出里没有 '${kw}'——那不是 ${name}" >&2
      [[ -z ${it_probe_out} ]] || echo "  它自己说：${it_probe_out:0:200}" >&2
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
