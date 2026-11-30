#if ESSENTIALS
import FoundationEssentials
#else
import Foundation
#endif

// JSON with Codable, as the Mac's WhatDoClient reads the server. Uses the Mac LocalDate's own Codable conformance.

private struct Request: Decodable {
  struct HabitJSON: Decodable {
    struct RhythmJSON: Decodable {
      var min: Int
      var max: Int?
      var times: Int?
    }
    struct PutOffJSON: Decodable {
      var until: LocalDate
      var on: LocalDate
    }
    var rhythm: RhythmJSON?
    var days: [LocalDate]
    var putOff: PutOffJSON?
  }
  var today: LocalDate
  var habits: [HabitJSON]
}

private struct StatusJSON: Encodable {
  var status: Habit.Status

  private enum CodingKeys: String, CodingKey {
    case tag = "_tag"
    case until, dueBy, days
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch status {
    case .whenever: try container.encode("Whenever", forKey: .tag)
    case .resting(let until):
      try container.encode("Resting", forKey: .tag)
      try container.encode(until, forKey: .until)
    case .putOff(let until):
      try container.encode("PutOff", forKey: .tag)
      try container.encode(until, forKey: .until)
    case .ready(let dueBy):
      try container.encode("Ready", forKey: .tag)
      try container.encodeIfPresent(dueBy, forKey: .dueBy)
    case .due: try container.encode("Due", forKey: .tag)
    case .late(let days):
      try container.encode("Late", forKey: .tag)
      try container.encode(days, forKey: .days)
    }
  }
}

func statusesJSON(_ input: UnsafeRawBufferPointer) -> [UInt8] {
  do {
    let request = try JSONDecoder().decode(Request.self, from: Data(input))
    let statuses = request.habits.map { json in
      let habit = Habit(
        rhythm: json.rhythm.map { .init(min: $0.min, max: $0.max, times: $0.times) },
        days: json.days,
        putOff: json.putOff.map { .init(until: $0.until, on: $0.on) }
      )
      return StatusJSON(status: habit.status(today: request.today))
    }
    return Array(try JSONEncoder().encode(statuses))
  } catch {
    return Array("{\"error\":\"\(error)\"}".utf8)
  }
}
