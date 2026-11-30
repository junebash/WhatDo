// JSON by hand, for builds without Foundation (and so without Codable in Embedded Swift). Reads only the request
// shape {"today": "...", "habits": [{"rhythm"?: {...}, "days": [...], "putOff"?: {...}}]} and writes the TS
// `Status` shape. Unknown keys must be scalars or absent; this is a spike, not a JSON library.

private struct Reader {
  let bytes: UnsafeRawBufferPointer
  var index = 0
  var failed = false

  init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

  mutating func skipSpace() {
    while index < bytes.count, bytes[index] == 32 || bytes[index] == 10 || bytes[index] == 13 || bytes[index] == 9 {
      index += 1
    }
  }

  mutating func peek() -> UInt8 {
    skipSpace()
    return index < bytes.count ? bytes[index] : 0
  }

  mutating func expect(_ byte: UInt8) {
    if peek() == byte { index += 1 } else { failed = true }
  }

  /// A string without escapes, as a byte range.
  mutating func string() -> Range<Int> {
    expect(UInt8(ascii: "\""))
    let start = index
    while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += 1 }
    let range = start..<index
    expect(UInt8(ascii: "\""))
    return range
  }

  mutating func key() -> [UInt8] {
    let range = string()
    expect(UInt8(ascii: ":"))
    return Array(UnsafeRawBufferPointer(rebasing: bytes[range]))
  }

  mutating func int() -> Int {
    skipSpace()
    var negative = false
    if index < bytes.count, bytes[index] == UInt8(ascii: "-") {
      negative = true
      index += 1
    }
    var value = 0
    let start = index
    while index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 {
      value = value * 10 + Int(bytes[index] - 48)
      index += 1
    }
    if index == start { failed = true }
    return negative ? -value : value
  }

  mutating func date() -> LocalDate {
    let range = string()
    guard let date = LocalDate(utf8: UnsafeRawBufferPointer(rebasing: bytes[range])) else {
      failed = true
      return LocalDate(year: 1970, month: 1, day: 1)
    }
    return date
  }

  /// Calls `body` once per member of an object, after reading the key.
  mutating func object(_ body: (inout Reader, [UInt8]) -> Void) {
    expect(UInt8(ascii: "{"))
    if peek() == UInt8(ascii: "}") {
      index += 1
      return
    }
    while !failed {
      let name = key()
      body(&self, name)
      if peek() == UInt8(ascii: ",") { index += 1 } else { break }
    }
    expect(UInt8(ascii: "}"))
  }

  mutating func array(_ body: (inout Reader) -> Void) {
    expect(UInt8(ascii: "["))
    if peek() == UInt8(ascii: "]") {
      index += 1
      return
    }
    while !failed {
      body(&self)
      if peek() == UInt8(ascii: ",") { index += 1 } else { break }
    }
    expect(UInt8(ascii: "]"))
  }

  mutating func skipValue() {
    switch peek() {
    case UInt8(ascii: "\""): _ = string()
    case UInt8(ascii: "{"): object { reader, _ in reader.skipValue() }
    case UInt8(ascii: "["): array { $0.skipValue() }
    default:
      while index < bytes.count, bytes[index] != UInt8(ascii: ","), bytes[index] != UInt8(ascii: "}"),
        bytes[index] != UInt8(ascii: "]")
      {
        index += 1
      }
    }
  }
}

private func equals(_ bytes: [UInt8], _ text: StaticString) -> Bool {
  guard bytes.count == text.utf8CodeUnitCount else { return false }
  for i in 0..<bytes.count where bytes[i] != text.utf8Start[i] { return false }
  return true
}

private func readHabit(_ reader: inout Reader) -> Habit {
  var habit = Habit(rhythm: nil, days: [], putOff: nil)
  reader.object { reader, name in
    if equals(name, "rhythm") {
      var rhythm = Habit.Rhythm(min: 1, max: nil, times: nil)
      reader.object { reader, name in
        if equals(name, "min") {
          rhythm.min = reader.int()
        } else if equals(name, "max") {
          rhythm.max = reader.int()
        } else if equals(name, "times") {
          rhythm.times = reader.int()
        } else {
          reader.skipValue()
        }
      }
      habit.rhythm = rhythm
    } else if equals(name, "days") {
      reader.array { habit.days.append($0.date()) }
    } else if equals(name, "putOff") {
      var until = LocalDate(year: 1970, month: 1, day: 1)
      var on = until
      reader.object { reader, name in
        if equals(name, "until") {
          until = reader.date()
        } else if equals(name, "on") {
          on = reader.date()
        } else {
          reader.skipValue()
        }
      }
      habit.putOff = .init(until: until, on: on)
    } else {
      reader.skipValue()
    }
  }
  return habit
}

private func append(_ text: StaticString, to out: inout [UInt8]) {
  for i in 0..<text.utf8CodeUnitCount { out.append(text.utf8Start[i]) }
}

private func appendDate(_ date: LocalDate, to out: inout [UInt8]) {
  out.append(UInt8(ascii: "\""))
  date.appendUTF8(to: &out)
  out.append(UInt8(ascii: "\""))
}

private func appendInt(_ value: Int, to out: inout [UInt8]) {
  if value < 0 { out.append(UInt8(ascii: "-")) }
  var magnitude = value < 0 ? -value : value
  var digits: [UInt8] = []
  repeat {
    digits.append(UInt8(48 + magnitude % 10))
    magnitude /= 10
  } while magnitude > 0
  out.append(contentsOf: digits.reversed())
}

func statusesJSON(_ input: UnsafeRawBufferPointer) -> [UInt8] {
  var reader = Reader(input)
  var today = LocalDate(year: 1970, month: 1, day: 1)
  var habits: [Habit] = []
  reader.object { reader, name in
    if equals(name, "today") {
      today = reader.date()
    } else if equals(name, "habits") {
      reader.array { habits.append(readHabit(&$0)) }
    } else {
      reader.skipValue()
    }
  }
  var out: [UInt8] = []
  if reader.failed {
    append("{\"error\":\"bad request\"}", to: &out)
    return out
  }
  out.reserveCapacity(habits.count * 40)
  out.append(UInt8(ascii: "["))
  for (i, habit) in habits.enumerated() {
    if i > 0 { out.append(UInt8(ascii: ",")) }
    switch habit.status(today: today) {
    case .whenever: append("{\"_tag\":\"Whenever\"}", to: &out)
    case .resting(let until):
      append("{\"_tag\":\"Resting\",\"until\":", to: &out)
      appendDate(until, to: &out)
      out.append(UInt8(ascii: "}"))
    case .putOff(let until):
      append("{\"_tag\":\"PutOff\",\"until\":", to: &out)
      appendDate(until, to: &out)
      out.append(UInt8(ascii: "}"))
    case .ready(let dueBy):
      append("{\"_tag\":\"Ready\"", to: &out)
      if let dueBy {
        append(",\"dueBy\":", to: &out)
        appendDate(dueBy, to: &out)
      }
      out.append(UInt8(ascii: "}"))
    case .due: append("{\"_tag\":\"Due\"}", to: &out)
    case .late(let days):
      append("{\"_tag\":\"Late\",\"days\":", to: &out)
      appendInt(days, to: &out)
      out.append(UInt8(ascii: "}"))
    }
  }
  out.append(UInt8(ascii: "]"))
  return out
}
