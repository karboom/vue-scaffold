# 唯一发布形态：把发布脚本构建好的 `.output` 装成 nginx + Nitro 双进程的运行镜像。
# 这里不再 npm ci / nuxt build：构建由 make_product.sh 在带 node_modules 的容器里完成，
# 镜像内再重建一次等于把依赖层、构建耗时和 lockfile 漂移整套复制一遍。
# 构建期变量（VITE_* / NUXT_SSR）在 make_product.sh 里 export 给 npm run build，已烙进产物；
# 版本隔离走 image tag（`make_product.sh` 拼 `${hash}-${mode}`），资源文件名自带内容 hash 已经保证不撞车。
# 不写 `# syntax=`：只用内建 frontend 就支持的多阶段与 COPY --from，加了反而让 BuildKit 先去拉语法镜像。
# 分工按实测划定：`.output/public` 里没有任何 HTML，页面必须反代给 Nitro，运行期 `NUXT_*` 注入才保得住。
ARG NODE_IMAGE=docker.1ms.run/library/node:26-alpine
FROM ${NODE_IMAGE} AS runtime

WORKDIR /srv/app

# 基座选 node 而不是 nginx：node 版本由 ${NODE_IMAGE} 一处钉死，
# 反过来（nginx 基座 + 从 node 镜像拷二进制）要两个 alpine 版本的 musl/openssl 对得上才行。
# bash 只为 entrypoint 的 `wait -n`（busybox ash 没有它）；nginx 走 alpine 仓库。
# 实测 node:26-alpine + apk = nginx 1.30.8，带 --with-http_gzip_static_module，
# 且 /etc/nginx/nginx.conf 在第 102 行 include /etc/nginx/http.d/*.conf。
RUN apk add --no-cache nginx bash

# alpine 的 nginx 在 http.d/ 下挂 server 块，默认那份直出 /www 的样例整份替换
COPY deploy/nginx.conf /etc/nginx/http.d/default.conf
COPY deploy/entrypoint.sh /usr/local/bin/entrypoint.sh
# 产物由 make_product.sh 构建：.dockerignore 已把上下文收敛到 .output + 这两份配置
COPY .output /srv/app/.output

ENV NODE_ENV=production \
    HOST=127.0.0.1 \
    PORT=3173

# 对外只有 80：Nitro 绑回环，任何直连它的口子都不留
EXPOSE 80

# 探活打的是经 nginx 反代的首页：node 挂 → 502、nginx 挂 → 连不上，两种故障共用一条判据
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
    CMD wget --spider -q "http://127.0.0.1/" || exit 1

ENTRYPOINT ["/bin/bash", "/usr/local/bin/entrypoint.sh"]
