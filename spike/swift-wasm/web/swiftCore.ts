// Loads one spike variant and wraps its exports. No JavaScriptKit: the boundary is linear memory plus UTF-8 JSON.

export interface SwiftCore {
  /** One coarse call: every habit's status for `today`, in the TS `Habit.Status` shape. */
  statuses(request: unknown): unknown[]
  /** One tiny call, to price a single crossing. Days packed as yyyymmdd. */
  daysUntil(from: number, to: number): number
  memoryBytes(): number
}

export interface Loaded {
  core: SwiftCore
  /** Milliseconds: fetch and compile (streaming) together, then instantiate plus `_initialize`. */
  compileMs: number
  instantiateMs: number
  wasmBytes: number
}

// Just enough WASI for a reactor that never touches files: no args, no env, no preopened directories.
const wasi = (memory: () => WebAssembly.Memory) => {
  const view = () => new DataView(memory().buffer)
  const ENOSYS = 52
  const EBADF = 8
  const impl: Record<string, (...args: number[]) => number> = {
    args_sizes_get: (argc, size) => (view().setUint32(argc, 0, true), view().setUint32(size, 0, true), 0),
    environ_sizes_get: (count, size) => (view().setUint32(count, 0, true), view().setUint32(size, 0, true), 0),
    args_get: () => 0,
    environ_get: () => 0,
    fd_prestat_get: () => EBADF,
    random_get: (pointer, length) => (crypto.getRandomValues(new Uint8Array(memory().buffer, pointer, length)), 0),
    clock_time_get: (_id, _precision, out) => (view().setBigUint64(out, BigInt(Date.now()) * 1_000_000n, true), 0),
    clock_res_get: (_id, out) => (view().setBigUint64(out, 1_000_000n, true), 0),
    fd_write: (fd, iovs, count, written) => {
      let text = ""
      let total = 0
      for (let i = 0; i < count; i++) {
        const base = view().getUint32(iovs + i * 8, true)
        const length = view().getUint32(iovs + i * 8 + 4, true)
        text += new TextDecoder().decode(new Uint8Array(memory().buffer, base, length))
        total += length
      }
      ;(fd === 2 ? console.error : console.log)(text)
      view().setUint32(written, total, true)
      return 0
    },
    proc_exit: (code) => {
      throw new Error(`Swift exited with ${code}`)
    }
  }
  return new Proxy(impl, { get: (target, name: string) => target[name] ?? (() => ENOSYS) })
}

export const load = async (url: string): Promise<Loaded> => {
  let memory!: WebAssembly.Memory
  const t0 = performance.now()
  const response = await fetch(url)
  const wasmBytes = Number(response.headers.get("content-length") ?? 0)
  const module = await WebAssembly.compileStreaming(response)
  const t1 = performance.now()
  const instance = await WebAssembly.instantiate(module, { wasi_snapshot_preview1: wasi(() => memory) })
  const exports = instance.exports as unknown as {
    memory: WebAssembly.Memory
    _initialize(): void
    core_alloc(count: number): number
    core_free(pointer: number): void
    core_statuses(pointer: number, count: number): number
    core_days_until(from: number, to: number): number
  }
  memory = exports.memory
  exports._initialize()
  const t2 = performance.now()

  const encoder = new TextEncoder()
  const decoder = new TextDecoder()
  const core: SwiftCore = {
    statuses(request) {
      const input = encoder.encode(JSON.stringify(request))
      const pointer = exports.core_alloc(input.length)
      new Uint8Array(memory.buffer, pointer, input.length).set(input)
      const result = exports.core_statuses(pointer, input.length)
      exports.core_free(pointer)
      const length = new DataView(memory.buffer).getUint32(result, true)
      const json = decoder.decode(new Uint8Array(memory.buffer, result + 4, length))
      exports.core_free(result)
      const parsed = JSON.parse(json)
      if (!Array.isArray(parsed)) throw new Error(json)
      return parsed
    },
    daysUntil: (from, to) => exports.core_days_until(from, to),
    memoryBytes: () => memory.buffer.byteLength
  }
  return { core, compileMs: t1 - t0, instantiateMs: t2 - t1, wasmBytes }
}
