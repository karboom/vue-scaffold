/**
 * 基准采样：跑一批、打印一行账。**刻意不做阈值判定。**
 *
 * 为什么不断言：绝对耗时随机器频率、供电策略、并发邻居整倍漂移，把它写成 CI 闸门的下场
 * 一定是阈值越调越宽、最后谁都能过，闸门只剩仪式。真要上回归门禁，得先谈采样协议
 * （绑机器、绑基线、绑分支），那是另一件事，不该由一个工具文件顺手决定。
 *
 * 采样口径的两个要点：
 * - µs 级被测必须成批计时（`ops`）：单次计时的噪声比被测量本身还大；多轮（`runs`）取分位数，
 *   p50 看典型成本、p95 看偶发抖动（GC、去优化）。
 * - 返回 thenable 才 await：同步被测若强行走一次 `await`，计进来的就是微任务调度而不是被测本身。
 *
 * 想看干净数字用 `npm run test:perf`（已带 `--no-file-parallelism`）：
 * 与单测并发跑时多个 worker 抢同一批核，p95 量到的是邻居负载。
 */
import { arch, cpus, platform } from 'node:os'

/** 一组采样：单位一律是"每次操作多少毫秒"，不是批的总时长 */
export type Samples = {
    label: string
    p50: number
    p95: number
    p99: number
    min: number
    max: number
    mean: number
    runs: number
    ops: number
    opsPerSec: number
}

export type MeasureOptions = {
    /** 采样轮数（每轮一个独立计时窗口），默认 21 */
    runs?: number
    /** 预热轮数：让 JIT 完成分层编译再开始计时，默认 5 */
    warmup?: number
    /** 批内操作次数，默认 1 */
    ops?: number
}

/** 分位数：最近秩法（批采样场景够用，不值得为此引统计库） */
const percentile = (sorted: number[], q: number): number => {
    if (sorted.length == 0) {
        return 0
    }
    const rank = Math.ceil(q * sorted.length) - 1
    return sorted[Math.min(sorted.length - 1, Math.max(0, rank))]!
}

/** 中文标签按两列宽折算，ASCII 一列：不然表格在 CJK 标签下必然错位 */
const displayWidth = (value: string): number =>
    [...value].reduce((width, char) => width + (/[\u3000-\u9fff\uff00-\uffef]/u.test(char) ? 2 : 1), 0)

const pad = (value: string, width: number): string => value + ' '.repeat(Math.max(1, width - displayWidth(value)))

const fmtMs = (ms: number): string => (ms < 0.01 ? ms.toFixed(5) : ms < 1 ? ms.toFixed(4) : ms.toFixed(2))

const fmtInt = (value: number): string => Math.round(value).toLocaleString('en-US')

const LABEL_WIDTH = 34

/** thenable 才 await：同步 fn 保持同步，计时窗口里不留额外微任务边界 */
const settle = (value: unknown): unknown => {
    return typeof (value as PromiseLike<unknown> | null)?.then == 'function' ? value : undefined
}

/** 环境一行账：数字对不上时先确认还是同一台机器、同一个 node */
export const printEnv = () => {
    const list = cpus()
    console.info(
        `\n  node ${process.version} | ${platform()}-${arch()} | ${list[0]?.model ?? 'cpu n/a'} × ${list.length}`,
    )
}

/**
 * 采样一个被测函数并打印一行账。返回值被丢弃（基准要的是耗时不是结果），
 * 需要证明"跑的就是那条路径"的地方请在用例里单独 `expect`——锚点不是闸门，但它防的是给空转记账。
 */
export const measure = async (
    label: string,
    fn: (index: number) => unknown | Promise<unknown>,
    options: MeasureOptions = {},
): Promise<Samples> => {
    const ops = options.ops ?? 1
    const runs = options.runs ?? 21
    const warmup = options.warmup ?? 5

    for (let round = 0; round < warmup; round++) {
        for (let index = 0; index < ops; index++) {
            await settle(fn(index))
        }
    }

    const samples: number[] = []
    for (let round = 0; round < runs; round++) {
        const start = performance.now()
        for (let index = 0; index < ops; index++) {
            await settle(fn(index))
        }
        samples.push((performance.now() - start) / ops)
    }

    const sorted = [...samples].sort((a, b) => a - b)
    const mean = samples.reduce((sum, value) => sum + value, 0) / samples.length
    const result: Samples = {
        label,
        p50: percentile(sorted, 0.5),
        p95: percentile(sorted, 0.95),
        p99: percentile(sorted, 0.99),
        min: sorted[0] ?? 0,
        max: sorted[sorted.length - 1] ?? 0,
        mean,
        runs,
        ops,
        opsPerSec: mean > 0 ? 1000 / mean : Number.POSITIVE_INFINITY,
    }

    console.info(
        `  ${pad(label, LABEL_WIDTH)} p50 ${pad(fmtMs(result.p50) + 'ms', 11)} p95 ${pad(
            fmtMs(result.p95) + 'ms',
            11,
        )} p99 ${pad(fmtMs(result.p99) + 'ms', 11)} ${pad(fmtInt(result.opsPerSec) + ' ops/s', 16)} ` +
            `(${fmtInt(runs)} runs × ${fmtInt(ops)} ops)`,
    )

    return result
}
