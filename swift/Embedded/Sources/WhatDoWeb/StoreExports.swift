import WhatDoCore
import WhatDoSync
import WhatDoWire

// Device stores (WhatDoSync.Store) for src/store/SwiftStore.ts, under handles as books are: a page has one, tests
// several. The app writes an input as JSON into `core_input` and calls `store_input`; the output is `{"commands":[…],"changes":…}`, the commands for the app to run in
// order, and the book's changes (as `core_apply` reports them) when it changed.
//
// Inputs: {"type":"loaded","entries":[…],"pending":[ids],"cursor":n}, {"type":"write","event":…,"id":…,"now":n},
// {"type":"imported","entries":[…]}, {"type":"connected"}, {"type":"received","text":…}, {"type":"disconnected"}.
// Commands: {"type":"save","entries":[…],"pending":bool}, {"type":"acked","ids":[…]}, {"type":"cursor","seq":n},
// {"type":"send","text":…}.

nonisolated(unsafe) private var stores: [Int32: Store] = [:]
nonisolated(unsafe) private var nextStore: Int32 = 1

@_expose(wasm, "store_open")
@_cdecl("store_open")
func storeOpen() -> Int32 {
  let handle = nextStore
  nextStore += 1
  stores[handle] = Store()
  return handle
}

@_expose(wasm, "store_close")
@_cdecl("store_close")
func storeClose(_ handle: Int32) {
  stores[handle] = nil
}

private func entries(_ json: JSON?) -> [Entry]? {
  var decoded: [Entry] = []
  for item in json?.array ?? [] {
    guard let entry = Entry(item) else { return nil }
    decoded.append(entry)
  }
  return decoded
}

private func input(_ json: JSON) -> Store.Input? {
  switch json["type"]?.string {
  case "loaded":
    guard let loaded = entries(json["entries"]), let cursor = json["cursor"]?.int64 else { return nil }
    return .loaded(entries: loaded, pending: (json["pending"]?.array ?? []).compactMap { $0.string }, cursor: cursor)
  case "write":
    guard let event = json["event"].flatMap(decodeEvent), let id = json["id"]?.string, let now = json["now"]?.int64
    else { return nil }
    return .write(event, id: id, now: now)
  case "imported": return entries(json["entries"]).map { .imported($0) }
  case "connected": return .connected
  case "disconnected": return .disconnected
  case "received":
    // A message that isn't of this protocol changes nothing.
    return .received(json["text"]?.string.flatMap { Message($0) } ?? .ack([]))
  default: return nil
  }
}

/// The handle of the store's book when the input changed it, 0 when it didn't, -1 when the input doesn't decode.
@_expose(wasm, "store_input")
@_cdecl("store_input")
func storeInput(_ handle: Int32, _ size: Int32) -> Int32 {
  guard var store = stores[handle], let json = request(size), let input = input(json) else { return -1 }
  let before = store.book
  let commands = store.handle(input)
  stores[handle] = store
  var writer = JSONWriter()
  writer.beginObject()
  writer.key("commands")
  writer.beginArray()
  var changed = false
  for command in commands {
    switch command {
    case .bookChanged:
      changed = true
      continue
    case let .save(saved, pending):
      writer.beginObject()
      writer.key("type")
      writer.string("save")
      writer.key("entries")
      writer.beginArray()
      for entry in saved { writer.entry(entry) }
      writer.endArray()
      writer.key("pending")
      writer.bool(pending)
    case .acked(let ids):
      writer.beginObject()
      writer.key("type")
      writer.string("acked")
      writer.key("ids")
      writer.beginArray()
      for id in ids { writer.string(id) }
      writer.endArray()
    case .saveCursor(let seq):
      writer.beginObject()
      writer.key("type")
      writer.string("cursor")
      writer.key("seq")
      writer.int(seq)
    case .send(let message):
      writer.beginObject()
      writer.key("type")
      writer.string("send")
      writer.key("text")
      writer.string(message.text)
    }
    writer.endObject()
  }
  writer.endArray()
  var bookHandle: Int32 = 0
  if changed {
    let book = store.book
    bookHandle = nextHandle
    nextHandle += 1
    books[bookHandle] = book
    writer.key("changes")
    writer.beginObject()
    writer.key("tasks")
    writeChanged(before.tasks, book.tasks, &writer) { $0.task($1) }
    writer.key("projects")
    writeChanged(before.projects, book.projects, &writer) { $0.project($1) }
    writer.key("routines")
    writeChanged(before.routines, book.routines, &writer) { $0.routine($1) }
    writer.endObject()
  }
  writer.endObject()
  output = writer.bytes
  return bookHandle
}
