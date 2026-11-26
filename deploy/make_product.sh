#!/bin/bash
# 发布构建：本容器内 npm run build 出 .output，再装成运行镜像（单容器 nginx + Nitro，见 deploy/Dockerfile）。
# 本脚本自身就跑在有 node_modules 的构建容器里，构建直接在脚本里做；Dockerfile 只 COPY 产物。
# 构建期变量（VITE_* / NUXT_SSR）在下面 export 给构建，烙进产物；镜像只负责装载与运行。
# 版本隔离由外层做：docker image tag 天然带 commit hash，回退 = 切 tag；OSS 走 $CDN_HOST/<hash>/。
# 所有环境差异通过环境变量注入，脚手架不绑定具体项目。脚本从【仓库根】执行：bash deploy/make_product.sh
set -e

hash=${GIT_COMMIT:-$(git rev-parse HEAD)}
repo_name=${REPO_NAME:-front}
package_name=${PACKAGE_NAME:-web}

# 避免本地操作覆盖线上，本地有未提交文件时禁止构建
if [[ -z ${SKIP_GIT_CHECK:-} && $(git status -s) ]]; then
  echo "本地有未提交文件，禁止构建"
  exit 1
fi


# 渲染形态真正的开关：Nuxt 不会拿 NUXT_SSR 自动覆盖顶层 ssr，nuxt.config 里显式读
export NUXT_SSR=${NUXT_SSR}
# 联邦身份：provider 把 src/federation/*.vue expose 为远程组件，产物多出 remoteEntry.js
export VITE_MF=${VITE_MF:-off}

export VITE_BASE_URL=${VITE_BASE_URL:-/}
# 资源前缀与路由基分开：CDN_URL 填绝对地址（常见 $CDN_HOST/$hash/，前提是资源已传上 CDN），留空 = 同源
export VITE_CDN_URL=${VITE_CDN_URL:-${CDN_URL:-}}

export VITE_API_URL=${VITE_API_URL:-/api}
export VITE_WS_URL=${VITE_WS_URL:-/ws}
export VITE_LOG_REPORT_URL=${VITE_LOG_REPORT_URL:-}

export VITE_API_MOCK=${VITE_API_MOCK:-off}

npm run build

# 渲染形态在这里定：SSR= 落到构建期的 NUXT_SSR（nuxt.config 显式读它），同时决定 tag 后缀
ssr=${NUXT_SSR:-true}
if [[ ${ssr} != "true" && ${ssr} != "false" ]]; then
  echo "SSR 只能是 true 或 false，当前：${ssr}"
  exit 1
fi
mode=ssr
if [[ ${ssr} == "false" ]]; then
  mode=csr
fi
# provider 形态与普通形态产物不同，tag 必须区分，否则同名镜像不同物
if [[ ${VITE_MF} == "provider" ]]; then
  mode=${mode}-mf
fi

# npm 可能 0 退出但没产出（配置改动、缓存问题），缺 server 入口的镜像打出来也跑不起来
if [[ ! -f .output/server/index.mjs ]]; then
  echo "构建未产出 .output/server/index.mjs，检查上面的 npm run build 输出"
  exit 1
fi



image_full_name="${repo_name}-${package_name}:${hash}-${mode}"

# 上下文已被 .dockerignore 收到 .output + 两份运行配置，构建期只剩 apk 与 COPY。
# 基座不在这里传：deploy/Dockerfile 的 ARG NODE_IMAGE 默认值就是唯一真源（要换直接改那一行）。
docker build -t "${image_full_name}" --progress=plain -f deploy/Dockerfile .

if [[ -n ${DOCKER_REPO:-} ]]; then
  if [[ -n ${REGISTRY_USER:-} && -n ${REGISTRY_PASS:-} ]]; then
    echo "${REGISTRY_PASS}" | docker login -u "${REGISTRY_USER}" --password-stdin "${DOCKER_REPO}"
  fi
  docker tag "${image_full_name}" "${DOCKER_REPO}/${image_full_name}"
  docker push "${DOCKER_REPO}/${image_full_name}"
fi

echo "镜像已就绪：${image_full_name}（形态 ${mode}）"
# 对外只有 80：Nitro 绑回环 3173，不单独暴露；--init 负责把 SIGTERM 送给 entrypoint
# 宿主清单不烤进镜像：NUXT_PUBLIC_MF_HOSTS 是运行期变量，-e 注入，远程换版不重建宿主镜像
echo "本地试跑：docker run --init -p 3173:80 -e NUXT_PUBLIC_MF_HOSTS=<name@entryUrl> ${image_full_name}"
