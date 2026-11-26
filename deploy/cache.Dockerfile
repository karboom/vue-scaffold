# 依赖缓存镜像：只装 node_modules，供 CI 预热镜像仓库。
# 同 deploy/Dockerfile：不写 `# syntax=`，免让 BuildKit 先去拉语法镜像。
# 与 deploy/Dockerfile 的 deps 阶段逐行同构（同样的 ARG / WORKDIR / ENV / COPY / RUN），
# 因此那边的 RUN npm ci 在 CI 预热后能直接命中层缓存——基座与改法必须两处同步。
# 基座走 docker.1ms.run 镜像源（docker.io 直连在构建机上超时）。
ARG NODE_IMAGE=docker.1ms.run/library/node:26-alpine
FROM ${NODE_IMAGE} AS deps

WORKDIR /srv/app

# cypress 二进制只在本地跑 e2e，构建镜像不需要
ENV CYPRESS_INSTALL_BINARY=0

COPY package.json package-lock.json .npmrc ./
RUN npm ci --no-audit --no-fund
