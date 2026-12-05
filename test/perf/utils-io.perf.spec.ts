// @vitest-environment node
/**
 * IOCtx 性能账：改完顺手跑一下 `npm run test:perf` 看数字，不做阈值判定（口径见 ./benchkit.ts）。
 *
 * 为什么值得给它一份基准：`run()` 是全项目 IO 的漏斗——列表翻页、详情重取、聊天流式占位都在调，
 * 而它每次都要换一个新的 AbortController。这类"每次一点点、乘上调用次数就不一点点"的成本，
 * 单测（`test/unit/utils/io.spec.ts`）钉不住：它只证明语义对，不证明没变钝。
 *
 * 本机的账（Intel Core 5 220H / node v24，p50）：
 * - 一次完整 run ≈ 0.004–0.008ms；拆开看，`abort()` 派发 ≈ 0.004ms、`new AbortController()` ≈ 0.00007ms
 *   → run 的固定开销基本全在那一次派发上，对象分配可以忽略；
 * - 发起侧 ≈ 17–25 万次/秒，用户连点刷新远够不到主线程瓶颈；
 * - payload 2000 行与 1 行同价（run 只对 data 做引用赋值，不碰内容）；
 * - 失败/取消分支约为成功分支的 2–3×，大头是 `new Error()` 的堆栈捕获（≈ 0.002ms），不是 `isCancel` 判定。
 *
 * 换机器或换 node 后数字会整倍漂移，先跟输出第一行的环境账比对再下结论。
 * 要加渲染类基准就在文件顶部写自己的 `@vitest-environment`，别改共享配置。
 */
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { CanceledError } from 'axios'
import { IOCtx } from '@/utils/io'
import { measure, printEnv } from './benchkit'

/** 采样轮数：21 轮够算 p95，整个文件也就 1s 上下 */
const RUNS = 21
/** 抢占风暴的规模：模拟"用户狂点刷新 + 多张表同时重取"的瞬时并发 */
const STORM = 500
/** payload 规模：首页表格一页的 20 倍，够把深拷贝这类成本放大出来 */
const ROWS = 2000

/** 让在途 run 的 settle 分支走完：计时窗口之外的收尾，不参与任何数字 */
const tick = () => new Promise(resolve => setImmediate(resolve))

describe('IOCtx 状态机开销', () => {
    beforeAll(() => {
        printEnv()
    })

    afterAll(async () => {
        await tick()
    })

    it('顺序往返：一次完整 run 的状态机成本', async () => {
        const io = new IOCtx<number>(0)
        await measure('run 顺序往返（含收敛）', () => io.run(async () => 1), { runs: RUNS, ops: 500 })
        await measure('裸 Promise 基线', () => Promise.resolve(1), { runs: RUNS, ops: 500 })

        // 锚点：证明计的是那条路径而不是空转
        expect(io.status).toBe('success')
        expect(io.hasLoaded).toBe(true)
        expect(io.data).toBe(1)
    })

    it('抢占风暴：后一个 run 立刻 abort 前一个（发起侧不等收敛）', async () => {
        const io = new IOCtx<number>(0)
        let counter = 0

        // 同步发起、不在计时窗口内等收敛：这段计的是 abort + 新建 controller + 状态复位
        await measure(
            'run 抢占风暴（发起侧）',
            () => {
                void io.run(async () => ++counter)
            },
            { runs: 11, ops: STORM },
        )
        await tick()

        // 风暴后只剩最后一个 run 有记账权：这条不变量崩了，数字再好看也没意义
        expect(counter).toBeGreaterThan(1)
        expect(io.data).toBe(counter)
        expect(io.status).toBe('success')

        // 全量收敛：每个在途 run 都要跑完各自的 settle 分支（过期结果被丢弃、不改写状态）
        const converged = await measure(
            `run 风暴后全量收敛（${STORM} 个在途）`,
            () => {
                const pending: Promise<void>[] = []
                for (let index = 0; index < STORM; index++) {
                    pending.push(io.run(async () => ++counter))
                }
                return Promise.allSettled(pending)
            },
            { runs: 11, ops: 1 },
        )

        // 摊回单次看：整批耗时除以 STORM，与发起侧同量级说明丢弃过期结果只是几个引用比较
        console.info(`  ${'每 run 收敛成本'} ≈ ${(converged.mean / STORM).toFixed(5)}ms`)
    })

    it('失败路径：取消与抛错的额外成本在哪', async () => {
        const io = new IOCtx<number>(0)
        await io.run(async () => 1)

        await measure('run 成功分支', () => io.run(async () => 1), { runs: RUNS, ops: 500 })
        await measure(
            'run 取消分支（CanceledError）',
            () =>
                io.run(async () => {
                    throw new CanceledError()
                }),
            { runs: RUNS, ops: 500 },
        )
        await measure(
            'run 失败分支（Error）',
            () =>
                io.run(async () => {
                    throw new Error('boom')
                }),
            { runs: RUNS, ops: 500 },
        )
        // 对照组：失败分支多出来的成本主要是 Error 构造（V8 捕获堆栈），不是 catch 里的判定
        await measure('Error 构造基线（含堆栈捕获）', () => new Error('boom'), { runs: RUNS, ops: 1000 })

        expect(io.status).toBe('error')
        expect(io.hasLoaded).toBe(true)
    })

    it('成本构成：run 的固定项是 abort 派发，不是 controller 分配', async () => {
        await measure('new AbortController()', () => new AbortController(), { runs: RUNS, ops: 1000 })
        await measure(
            'controller.abort()（无人监听）',
            () => {
                const controller = new AbortController()
                controller.abort()
            },
            { runs: RUNS, ops: 1000 },
        )
        // 每请求挂一个 abort 监听是 http / mock 侧的既有姿势：这条是它的成本，
        // 哪天要挂到多个，派发会按监听者数量线性放大，那时才需要考虑复用 controller
        await measure(
            'abort()（挂一个监听者）',
            () => {
                const controller = new AbortController()
                controller.signal.addEventListener('abort', () => undefined, { once: true })
                controller.abort()
            },
            { runs: RUNS, ops: 1000 },
        )
    })

    it('payload 无关性：run 只换引用，不碰内容', async () => {
        const seed = Array.from({ length: ROWS }, (unused, index) => ({ id: `c_${index}`, name: `客户 ${index}` }))
        // 小 payload 在计时外切好：把 slice 漏进 executor，量到的就是"每次多拷一遍数组"，比值立刻虚高——
        // 基准用例最容易在这种地方骗过自己
        const oneRow = seed.slice(0, 1)
        const tiny = new IOCtx<{ id: string; name: string }[]>([])
        const heavy = new IOCtx<{ id: string; name: string }[]>([])

        await measure('run 写入 1 行', () => tiny.run(async () => oneRow), { runs: RUNS, ops: 200 })
        await measure(`run 写入 ${ROWS} 行`, () => heavy.run(async () => seed), { runs: RUNS, ops: 200 })

        // 两条数字该基本相等。若哪天在 run 里加了 normalize / 深拷贝 / 去重，这里会先分叉而单测依旧全绿
        expect(heavy.data.length).toBe(ROWS)
        expect(tiny.data.length).toBe(1)
    })

    it('页面级场景：一次刷新加上 ReadData 的派生态读取', async () => {
        const io = new IOCtx<{ id: string; name: string }[]>([])
        const seed = Array.from({ length: ROWS }, (unused, index) => ({ id: `c_${index}`, name: `客户 ${index}` }))

        // ReadData 每帧要读 status / hasLoaded / refreshing / data：这条量的是
        // "派生 getter 能不能放心摆在模板里反复取"
        await measure(
            '刷新 + 读派生态 200 次',
            async () => {
                await io.run(async () => seed)
                for (let index = 0; index < 200; index++) {
                    if (!io.refreshing && io.status != 'success') {
                        throw new Error('unreachable')
                    }
                }
            },
            { runs: 11, ops: 5 },
        )

        expect(io.status).toBe('success')
        expect(io.data.length).toBe(ROWS)
    })
})
