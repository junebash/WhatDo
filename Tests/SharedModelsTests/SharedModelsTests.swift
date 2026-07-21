import Dependencies
import Foundation
import Testing

@testable import SharedModels
@testable import SharedUtilities

@Suite("SharedModels") struct SharedModelsTests {
  /// A whole-second date survives the shared ISO-8601 wire format's
  /// millisecond precision, so JSON round-trips stay exactly equal.
  private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

  @Test("Action init applies slice defaults") func actionDefaults() {
    let action = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Action(title: "Buy milk", createdAt: Self.fixedDate)
    }

    #expect(action.title == "Buy milk")
    #expect(action.status == .triage)
    #expect(action.priority == .none)
    #expect(action.parent == nil)
    #expect(action.dueDate == nil)
    #expect(action.deferDate == nil)
    #expect(action.plannedDate == nil)
    #expect(action.createdAt == Self.fixedDate)
    #expect(action.timeAvailable == nil)
  }

  @Test("Action id defaults to a generated, injectable UUID") func generatedID() {
    let action = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Action(title: "Deterministic", createdAt: Self.fixedDate)
    }

    #expect(action.id.rawValue == UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
  }

  @Test("Minimal Action round-trips through the shared JSON coders") func roundTripMinimal() throws
  {
    let action = Action(
      id: EntityID(rawValue: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID()),
      title: "Triage me", createdAt: Self.fixedDate)

    let data = try JSONEncoder.whatDo.encode(action)
    let decoded = try JSONDecoder.whatDo.decode(Action.self, from: data)

    #expect(decoded == action)
  }

  @Test("Fully-populated Action round-trips through the shared JSON coders") func roundTripFull()
    throws
  {
    let action = Action(
      id: EntityID(rawValue: UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID()),
      title: "Ship the slice", status: .toDo, priority: .high,
      parent: .project(
        EntityID(rawValue: UUID(uuidString: "33333333-3333-3333-3333-333333333333") ?? UUID())),
      dueDate: Self.fixedDate.addingTimeInterval(86_400),
      deferDate: Self.fixedDate.addingTimeInterval(-86_400), plannedDate: Self.fixedDate,
      createdAt: Self.fixedDate, timeAvailable: 1_800)

    let data = try JSONEncoder.whatDo.encode(action)
    let decoded = try JSONDecoder.whatDo.decode(Action.self, from: data)

    #expect(decoded == action)
    #expect(decoded.timeAvailable == 1_800)
  }

  @Test("Area parent round-trips and stays distinct from a project parent")
  func roundTripAreaParent() throws {
    let action = Action(
      id: EntityID(rawValue: UUID(uuidString: "44444444-4444-4444-4444-444444444444") ?? UUID()),
      title: "Filed in an area", status: .backlog,
      parent: .area(
        EntityID(rawValue: UUID(uuidString: "55555555-5555-5555-5555-555555555555") ?? UUID())),
      createdAt: Self.fixedDate)

    let data = try JSONEncoder.whatDo.encode(action)
    let decoded = try JSONDecoder.whatDo.decode(Action.self, from: data)

    #expect(decoded == action)
    #expect(decoded.parent != nil)
  }

  @Test(
    "Every ActionStatusCategory round-trips through JSON", arguments: ActionStatusCategory.allCases)
  func statusRoundTrip(_ category: ActionStatusCategory) throws {
    let data = try JSONEncoder.whatDo.encode(category)
    let decoded = try JSONDecoder.whatDo.decode(ActionStatusCategory.self, from: data)

    #expect(decoded == category)
  }

  @Test("Every Priority round-trips through JSON", arguments: Priority.allCases)
  func priorityRoundTrip(_ priority: Priority) throws {
    let data = try JSONEncoder.whatDo.encode(priority)
    let decoded = try JSONDecoder.whatDo.decode(Priority.self, from: data)

    #expect(decoded == priority)
  }

  @Test("Project init applies domain defaults") func projectDefaults() {
    let project = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Project(title: "Renovate kitchen", createdAt: Self.fixedDate)
    }

    #expect(project.title == "Renovate kitchen")
    #expect(project.status == .onHold)
    #expect(project.parent == nil)
    #expect(project.dueDate == nil)
    #expect(project.deferDate == nil)
    #expect(project.plannedDate == nil)
    #expect(project.createdAt == Self.fixedDate)
    #expect(project.urgencyCoefficient == nil)
  }

  @Test("Project id defaults to a generated, injectable UUID") func projectGeneratedID() {
    let project = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Project(title: "Deterministic", createdAt: Self.fixedDate)
    }

    #expect(project.id.rawValue == UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
  }

  @Test("Minimal Project round-trips through the shared JSON coders") func projectRoundTripMinimal()
    throws
  {
    let project = Project(
      id: EntityID(rawValue: UUID(uuidString: "66666666-6666-6666-6666-666666666666") ?? UUID()),
      title: "Someday/maybe", createdAt: Self.fixedDate)

    let data = try JSONEncoder.whatDo.encode(project)
    let decoded = try JSONDecoder.whatDo.decode(Project.self, from: data)

    #expect(decoded == project)
  }

  @Test("Fully-populated Project round-trips through the shared JSON coders")
  func projectRoundTripFull() throws {
    let project = Project(
      id: EntityID(rawValue: UUID(uuidString: "77777777-7777-7777-7777-777777777777") ?? UUID()),
      title: "Ship the expansion", status: .active,
      parent: .area(
        EntityID(rawValue: UUID(uuidString: "88888888-8888-8888-8888-888888888888") ?? UUID())),
      dueDate: Self.fixedDate.addingTimeInterval(86_400),
      deferDate: Self.fixedDate.addingTimeInterval(-86_400), plannedDate: Self.fixedDate,
      createdAt: Self.fixedDate, urgencyCoefficient: 2.5)

    let data = try JSONEncoder.whatDo.encode(project)
    let decoded = try JSONDecoder.whatDo.decode(Project.self, from: data)

    #expect(decoded == project)
    #expect(decoded.urgencyCoefficient == 2.5)
  }

  @Test("Sub-project parent round-trips and stays distinct from an area parent")
  func projectRoundTripProjectParent() throws {
    let project = Project(
      id: EntityID(rawValue: UUID(uuidString: "99999999-9999-9999-9999-999999999999") ?? UUID()),
      title: "Nested under a project",
      parent: .project(
        EntityID(rawValue: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA") ?? UUID())),
      createdAt: Self.fixedDate)

    let data = try JSONEncoder.whatDo.encode(project)
    let decoded = try JSONDecoder.whatDo.decode(Project.self, from: data)

    #expect(decoded == project)
    #expect(decoded.parent != nil)
  }

  @Test(
    "Every ProjectStatusCategory round-trips through JSON",
    arguments: ProjectStatusCategory.allCases) func projectStatusRoundTrip(
      _ category: ProjectStatusCategory
    ) throws
  {
    let data = try JSONEncoder.whatDo.encode(category)
    let decoded = try JSONDecoder.whatDo.decode(ProjectStatusCategory.self, from: data)

    #expect(decoded == category)
  }

  @Test("Area init applies domain defaults") func areaDefaults() {
    let area = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Area(title: "Health", createdAt: Self.fixedDate)
    }

    #expect(area.title == "Health")
    #expect(area.status == .active)
    #expect(area.parent == nil)
    #expect(area.createdAt == Self.fixedDate)
    #expect(area.urgencyCoefficient == nil)
  }

  @Test("Area id defaults to a generated, injectable UUID") func areaGeneratedID() {
    let area = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Area(title: "Deterministic", createdAt: Self.fixedDate)
    }

    #expect(area.id.rawValue == UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
  }

  @Test("Minimal Area round-trips through the shared JSON coders") func areaRoundTripMinimal()
    throws
  {
    let area = Area(
      id: EntityID(rawValue: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB") ?? UUID()),
      title: "Someday/maybe", createdAt: Self.fixedDate)

    let data = try JSONEncoder.whatDo.encode(area)
    let decoded = try JSONDecoder.whatDo.decode(Area.self, from: data)

    #expect(decoded == area)
  }

  @Test("Fully-populated Area round-trips through the shared JSON coders") func areaRoundTripFull()
    throws
  {
    let area = Area(
      id: EntityID(rawValue: UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC") ?? UUID()),
      title: "Sub-area", status: .onHold,
      parent: EntityID(
        rawValue: UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD") ?? UUID()),
      createdAt: Self.fixedDate, urgencyCoefficient: 1.75)

    let data = try JSONEncoder.whatDo.encode(area)
    let decoded = try JSONDecoder.whatDo.decode(Area.self, from: data)

    #expect(decoded == area)
    #expect(decoded.parent != nil)
    #expect(decoded.urgencyCoefficient == 1.75)
  }

  @Test("Every AreaStatusCategory round-trips through JSON", arguments: AreaStatusCategory.allCases)
  func areaStatusRoundTrip(_ category: AreaStatusCategory) throws {
    let data = try JSONEncoder.whatDo.encode(category)
    let decoded = try JSONDecoder.whatDo.decode(AreaStatusCategory.self, from: data)

    #expect(decoded == category)
  }
}
