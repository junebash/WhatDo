// The Wasm boundary: plain exports over linear memory, no JavaScriptKit. JS writes UTF-8 JSON into a buffer from
// core_alloc and gets back a buffer laid out as [byte count: UInt32 LE][UTF-8 JSON], which it frees.

@_expose(wasm, "core_alloc")
@_cdecl("core_alloc")
public func coreAlloc(_ count: Int32) -> UnsafeMutableRawPointer {
  .allocate(byteCount: Int(count), alignment: 8)
}

@_expose(wasm, "core_free")
@_cdecl("core_free")
public func coreFree(_ pointer: UnsafeMutableRawPointer) {
  pointer.deallocate()
}

/// One coarse call: {"today", "habits": [...]} in, an array of statuses in the TS `Status` shape out.
@_expose(wasm, "core_statuses")
@_cdecl("core_statuses")
public func coreStatuses(_ input: UnsafeRawPointer, _ count: Int32) -> UnsafeMutableRawPointer {
  let output = statusesJSON(UnsafeRawBufferPointer(start: input, count: Int(count)))
  let buffer = UnsafeMutableRawPointer.allocate(byteCount: 4 + output.count, alignment: 8)
  buffer.storeBytes(of: UInt32(output.count).littleEndian, as: UInt32.self)
  output.withUnsafeBytes { buffer.advanced(by: 4).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
  return buffer
}

/// A fine-grained call, to price one crossing: days between two days packed as yyyymmdd.
@_expose(wasm, "core_days_until")
@_cdecl("core_days_until")
public func coreDaysUntil(_ from: Int32, _ to: Int32) -> Int32 {
  func unpack(_ packed: Int32) -> LocalDate {
    LocalDate(year: Int(packed / 10000), month: Int(packed / 100 % 100), day: Int(packed % 100))
  }
  return Int32(unpack(from).days(until: unpack(to)))
}
