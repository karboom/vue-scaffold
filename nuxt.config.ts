import { fileURLToPath, URL } from 'node:url'
import { loadEnv } from 'vite'

const root = fileURLToPath(new URL('./', import.meta.url))
const src = fileURLToPath(new URL('./src', import.meta.url))
// envDir 与仓库根对齐：.env / .env.development（VITE_API_MOCK/VITE_WS_URL 等）
const env = loadEnv(process.env.NODE_ENV == 'production' ? 'production' : 'development', root, '')
// 显式进程变量优先：构建机没设 NODE_ENV 时也不会误读 .env.development 把 mock 打进产物
const useMock = (process.env.VITE_API_MOCK ?? env.VITE_API_MOCK) == 'on'
// 联邦身份开关：provider = 本项目作为远程组件提供方（src/federation/*.vue 自动 expose）
// 默认 off：不注册 federation 插件，产物与纯应用完全一致
const mfProvider = (process.env.VITE_MF ?? env.VITE_MF) == 'provider'

/**
 * VITE_BASE_URL 支持相对路径或 CDN 绝对地址（发布脚本会传 https://cdn.example.com/<hash>/）。
 * Nuxt 把它拆成两个字段：baseURL 只吃 pathname，cdnURL 负责资源前缀。
 */
const rawBase = env.VITE_BASE_URL || '/'
const resolvedBase = new URL(rawBase, 'http://localhost')
const baseURL = resolvedBase.pathname
const cdnURL = /^https?:\/\//.test(rawBase) ? `${resolvedBase.origin}${resolvedBase.pathname}`.replace(/\/$/, '') : ''

export default defineNuxtConfig({
    /**
     * 渲染模式开关：true = 首屏 SSR + 站内 CSR，false = 纯客户端渲染。
     * 两侧所需的适配（cookie 存储、每请求 i18n、IOCtx payload 适配）都已内置，切换不需要改其他文件。
     * 部署侧临时切形态用 `NUXT_SSR=false`（发布脚本的 SSR= 变量落到这里）；
     * 必须显式读——Nuxt 不会拿 `NUXT_SSR` 覆盖顶层 `ssr`，光设环境变量是空枪（实测）。
     */
    ssr: true,
    srcDir: 'src',
    // Tailwind + Nuxt UI 主题入口：没有这个文件，产物里一张 CSS 都不会生成
    css: ['~/main.css'],
    features: {
        /**
         * 关掉 Nuxt 默认的 SSR 样式内联（true 会把本次渲染命中的样式块写进 head）。
         * 主题样式全在 ~/main.css → 外链 entry.css 里，内联那份只是把同样的工具类换成
         * `[data-v-xxx]` 选择器重复下发，还捎带 Nuxt 内置 error-404/500 的 scoped 样式（每页 ~4.7KB 死重）。
         * 实测首页 HTML 32.9KB→27.7KB（gz 7.6KB→6.5KB），内联块 6 个 15.3KB → 2 个 10KB；
         * 剩下的 2 块是 Nuxt UI 运行期注入（colors 变量表 + 图标 layer），不受本开关影响。
         */
        inlineStyles: false,
    },
    // import.meta.env.VITE_* 取仓库根的 .env
    vite: {
        envDir: root,
        environments: {
            client: {
                build: {
                    rolldownOptions: {
                        output: {
                            /**
                             * Rolldown 默认把「被 ≥2 个入口引用的模块」独立切块且不合并小块，
                             * nullish / defu / tv / Presence / useForwardExpose 这些几百字节的
                             * node_modules 内部模块都会落地成独立 chunk（实测 50 个 client js）。
                             * 一条 vendor 规则塌成一个块；src/ 下的 pages / layouts / federation
                             * 仍是 dynamic entry，按需加载语义不变。仅 client：服务端跑同一条规则
                             * 会把 Nuxt 的 *-styles.mjs 虚拟模块一起吞进 vendor，nitro 二次 rollup
                             * 报 "Could not resolve ./entry-styles-2.mjs"（实测）。
                             * provider 构建留空：@module-federation/vite 靠 chunk 边界把 shared
                             * 模块的入口签名烙进 remoteEntry，加规则会挪签名落点，宿主按老签名
                             * import 拿不到，e2e federation 用例首帧渲染不出远程组件（实测）。
                             */
                            codeSplitting: mfProvider
                                ? undefined
                                : {
                                      groups: [
                                          {
                                              name: 'vendor',
                                              test: /[\\/]node_modules[\\/]/,
                                              minSize: 20_000,
                                          },
                                      ],
                                  },
                        },
                    },
                },
            },
        },
    },
    modules: [
        '@nuxt/ui',
        '@pinia/nuxt',
        './src/adapter/modules/route-blocks',
        ['./src/adapter/modules/federation', { provider: mfProvider }],
        // 路由表直写远程：path 归宿主路由体系（守卫/标题/404 全通用），mf 坐标交给 RemotePage 桩加载
        [
            './src/adapter/modules/remote-routes',
            {
                routes: [
                    {
                        path: '/remote-about',
                        mf: 'vue_scaffold/AboutCard',
                        meta: { titleKey: 'pages.remoteAbout.title', requiresAuth: false },
                    },
                ],
            },
        ],
    ],

    // 页面/布局仍在 src/ 下，与 store、api 同级；宿主适配与 Nuxt 接线统一收在 src/adapter
    dir: {
        pages: 'pages',
        layouts: 'components/layouts',
        plugins: 'adapter/plugins',
        middleware: 'adapter/middleware',
    },

    // 只扫 action（交互封装）与 federation（远程组件壳）两个子目录：Nuxt UI 注册的非自动组件入口；
    // layouts 归 dir.layouts 专管，扫组件会撞 default 保留名；
    // RemotePage.vue 排除自动注册——它是路由桩（读当前 route.meta），注册成通用组件会诱导误用
    components: [
        { path: fileURLToPath(new URL('./src/components/action', import.meta.url)) },
        { path: fileURLToPath(new URL('./src/components/federation', import.meta.url)), ignore: ['**/RemotePage.vue'] },
    ],

    ui: {
        // 离线构建：不走 Google Fonts 拉取，字体链路回落系统栈
        fonts: false,
    },

    // 对象键序不可靠（Nuxt 默认 '@'→srcDir 可能抢先命中 '@/api/xxx'），顺序由 adapter/modules/route-blocks 重排
    alias: {
        // 宿主能力出口：契约 + 浏览器默认实现都在 src/adapter/platform.ts，必须排在 '@' 之前
        '@/platform': fileURLToPath(new URL('./src/adapter/platform.ts', import.meta.url)),
        // client 与类型目录跟 real/mock 无关，必须排在 '@/api' 之前
        '@/api/client': fileURLToPath(new URL('./src/api/client.ts', import.meta.url)),
        '@/api/types': fileURLToPath(new URL('./src/api/types', import.meta.url)),
        // 业务代码始终 import '@/api/xxx'，指向 real 还是 mock 由开关决定
        '@/api': fileURLToPath(new URL(useMock ? './src/api/mock' : './src/api/real', import.meta.url)),
        '@': src,
    },

    runtimeConfig: {
        public: {
            /**
             * 联邦宿主清单：`name@entryUrl` 逗号分隔（如 crm@https://cdn.example.com/crm/<hash>/remoteEntry.js）。
             * 设计目的：入口地址走运行期配置（NUXT_PUBLIC_MF_HOSTS 覆盖），
             * 远程方发新版 = 换环境变量重启，宿主不必重新构建——这是宿主/远程发版解耦的根。
             */
            mfHosts: (process.env.VITE_MF_HOSTS ?? env.VITE_MF_HOSTS) ?? '',
        },
    },

    app: {
        baseURL,
        cdnURL,
        head: {
            title: 'vue-scaffold',
        },
    },

    devServer: { port: 3173 },
})
