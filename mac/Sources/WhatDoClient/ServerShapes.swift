import WhatDoCore

// The server's JSON for the core's values. It lives here, not in WhatDoCore, because Embedded Swift has no Codable
// and the core builds for Wasm. Only what the app sends is Encodable.

extension Identifier: @retroactive Codable {}

extension LocalDate: @retroactive Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let date = LocalDate(text) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a YYYY-MM-DD day: \(text)")
    }
    self = date
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}

// {"_tag":"Scheduled","date":"2026-11-28"}
extension Placement: @retroactive Codable {
  private enum CodingKeys: String, CodingKey {
    case tag = "_tag"
    case date
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let date = { try container.decode(LocalDate.self, forKey: .date) }
    switch try container.decode(String.self, forKey: .tag) {
    case "Inbox": self = .inbox
    case "Scheduled": self = .scheduled(try date())
    case "Backlog": self = .backlog
    case "Waiting": self = .waiting(try date())
    case "Done": self = .done(try date())
    case "Canceled": self = .canceled
    case let tag:
      throw DecodingError.dataCorruptedError(forKey: .tag, in: container, debugDescription: "No placement \(tag)")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    let (tag, date): (String, LocalDate?) =
      switch self {
      case .inbox: ("Inbox", nil)
      case .scheduled(let date): ("Scheduled", date)
      case .backlog: ("Backlog", nil)
      case .waiting(let date): ("Waiting", date)
      case .done(let date): ("Done", date)
      case .canceled: ("Canceled", nil)
      }
    try container.encode(tag, forKey: .tag)
    try container.encodeIfPresent(date, forKey: .date)
  }
}

extension Todo: @retroactive Decodable {
  private enum CodingKeys: String, CodingKey {
    case id, title, placement, context, project, notes, createdAt, deferrals, skips, firstPlanned
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(ID.self, forKey: .id),
      title: try container.decode(String.self, forKey: .title),
      placement: try container.decode(Placement.self, forKey: .placement),
      context: try container.decodeIfPresent(String.self, forKey: .context),
      project: try container.decodeIfPresent(Project.ID.self, forKey: .project),
      notes: try container.decodeIfPresent(String.self, forKey: .notes),
      createdAt: try container.decode(Int64.self, forKey: .createdAt),
      deferrals: try container.decode(Int.self, forKey: .deferrals),
      skips: try container.decode(Int.self, forKey: .skips),
      firstPlanned: try container.decodeIfPresent(LocalDate.self, forKey: .firstPlanned)
    )
  }
}

extension Project: @retroactive Decodable {
  private enum CodingKeys: String, CodingKey {
    case id, name, closed
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(ID.self, forKey: .id),
      name: try container.decode(String.self, forKey: .name),
      closed: try container.decode(Bool.self, forKey: .closed)
    )
  }
}

// The server's status is left out: the core works it out on the server's today, from what's decoded here.
extension Habit: @retroactive Decodable {
  private enum CodingKeys: String, CodingKey {
    case id, name, rhythm, days, putOff, archived
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(ID.self, forKey: .id),
      name: try container.decode(String.self, forKey: .name),
      rhythm: try container.decodeIfPresent(Rhythm.self, forKey: .rhythm),
      days: try container.decode([LocalDate].self, forKey: .days),
      putOff: try container.decodeIfPresent(PutOff.self, forKey: .putOff),
      archived: try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
    )
  }
}

extension Habit.Rhythm: @retroactive Decodable {
  private enum CodingKeys: String, CodingKey {
    case min, max, times
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      min: try container.decode(Int.self, forKey: .min),
      max: try container.decodeIfPresent(Int.self, forKey: .max),
      times: try container.decodeIfPresent(Int.self, forKey: .times)
    )
  }
}

extension Habit.PutOff: @retroactive Decodable {
  private enum CodingKeys: String, CodingKey {
    case until, on
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      until: try container.decode(LocalDate.self, forKey: .until), on: try container.decode(LocalDate.self, forKey: .on))
  }
}
