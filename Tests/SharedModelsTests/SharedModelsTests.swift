import Foundation
import TestSupport
import Testing

@testable import SharedModels
@testable import SharedUtilities

@Suite("SharedModels") struct SharedModelsTests {
  /// A whole-second date survives the shared ISO-8601 wire format's
  /// millisecond precision, so JSON round-trips stay exactly equal.
  private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

  @Test("Action init applies slice defaults") func actionDefaults() {
    var context = Context.current
    context.uuid = incrementingUUID()
    let action = Context.$current.withValue(context) {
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
    var context = Context.current
    context.uuid = incrementingUUID()
    let action = Context.$current.withValue(context) {
      Action(title: "Deterministic", createdAt: Self.fixedDate)
    }

    #expect(action.id.rawValue == UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
  }

  @Test("Minimal Action round-trips through the shared JSON coders") func roundTripMinimal() throws
  {
    let action = Action(
      id: EntityID(rawValue: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID()),
      title: "Triage me",
      createdAt: Self.fixedDate
    )

    let data = try JSONEncoder.whatDo.encode(action)
    let decoded = try JSONDecoder.whatDo.decode(Action.self, from: data)

    #expect(decoded == action)
  }

  @Test("Fully-populated Action round-trips through the shared JSON coders") func roundTripFull()
    throws
  {
    let action = Action(
      id: EntityID(rawValue: UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID()),
      title: "Ship the slice",
      status: .toDo,
      priority: .high,
      parent: .project(
        EntityID(rawValue: UUID(uuidString: "33333333-3333-3333-3333-333333333333") ?? UUID())
      ),
      dueDate: Self.fixedDate.addingTimeInterval(86_400),
      deferDate: Self.fixedDate.addingTimeInterval(-86_400),
      plannedDate: Self.fixedDate,
      createdAt: Self.fixedDate,
      timeAvailable: 1_800
    )

    let data = try JSONEncoder.whatDo.encode(action)
    let decoded = try JSONDecoder.whatDo.decode(Action.self, from: data)

    #expect(decoded == action)
    #expect(decoded.timeAvailable == 1_800)
  }

  @Test("Area parent round-trips and stays distinct from a project parent")
  func roundTripAreaParent() throws {
    let action = Action(
      id: EntityID(rawValue: UUID(uuidString: "44444444-4444-4444-4444-444444444444") ?? UUID()),
      title: "Filed in an area",
      status: .backlog,
      parent: .area(
        EntityID(rawValue: UUID(uuidString: "55555555-5555-5555-5555-555555555555") ?? UUID())
      ),
      createdAt: Self.fixedDate
    )

    let data = try JSONEncoder.whatDo.encode(action)
    let decoded = try JSONDecoder.whatDo.decode(Action.self, from: data)

    #expect(decoded == action)
    #expect(decoded.parent != nil)
  }

  @Test(
    "Every ActionStatusCategory round-trips through JSON",
    arguments: ActionStatusCategory.allCases
  ) func statusRoundTrip(_ category: ActionStatusCategory) throws {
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
    var context = Context.current
    context.uuid = incrementingUUID()
    let project = Context.$current.withValue(context) {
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
    #expect(project.reviewChecklist == [])
    #expect(project.reviewFrequency == nil)
    #expect(project.reviewDate == nil)
  }

  @Test("Project id defaults to a generated, injectable UUID") func projectGeneratedID() {
    var context = Context.current
    context.uuid = incrementingUUID()
    let project = Context.$current.withValue(context) {
      Project(title: "Deterministic", createdAt: Self.fixedDate)
    }

    #expect(project.id.rawValue == UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
  }

  @Test("Minimal Project round-trips through the shared JSON coders") func projectRoundTripMinimal()
    throws
  {
    let project = Project(
      id: EntityID(rawValue: UUID(uuidString: "66666666-6666-6666-6666-666666666666") ?? UUID()),
      title: "Someday/maybe",
      createdAt: Self.fixedDate
    )

    let data = try JSONEncoder.whatDo.encode(project)
    let decoded = try JSONDecoder.whatDo.decode(Project.self, from: data)

    #expect(decoded == project)
  }

  @Test("Fully-populated Project round-trips through the shared JSON coders")
  func projectRoundTripFull() throws {
    let project = Project(
      id: EntityID(rawValue: UUID(uuidString: "77777777-7777-7777-7777-777777777777") ?? UUID()),
      title: "Ship the expansion",
      status: .active,
      parent: .area(
        EntityID(rawValue: UUID(uuidString: "88888888-8888-8888-8888-888888888888") ?? UUID())
      ),
      dueDate: Self.fixedDate.addingTimeInterval(86_400),
      deferDate: Self.fixedDate.addingTimeInterval(-86_400),
      plannedDate: Self.fixedDate,
      createdAt: Self.fixedDate,
      urgencyCoefficient: 2.5,
      reviewChecklist: ["Still on track?", "Blockers?"],
      reviewFrequency: .weekly,
      reviewDate: Self.fixedDate.addingTimeInterval(86_400)
    )

    let data = try JSONEncoder.whatDo.encode(project)
    let decoded = try JSONDecoder.whatDo.decode(Project.self, from: data)

    #expect(decoded == project)
    #expect(decoded.urgencyCoefficient == 2.5)
    #expect(decoded.reviewChecklist == ["Still on track?", "Blockers?"])
    #expect(decoded.reviewFrequency == .weekly)
    #expect(decoded.reviewDate == Self.fixedDate.addingTimeInterval(86_400))
  }

  @Test("Sub-project parent round-trips and stays distinct from an area parent")
  func projectRoundTripProjectParent() throws {
    let project = Project(
      id: EntityID(rawValue: UUID(uuidString: "99999999-9999-9999-9999-999999999999") ?? UUID()),
      title: "Nested under a project",
      parent: .project(
        EntityID(rawValue: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA") ?? UUID())
      ),
      createdAt: Self.fixedDate
    )

    let data = try JSONEncoder.whatDo.encode(project)
    let decoded = try JSONDecoder.whatDo.decode(Project.self, from: data)

    #expect(decoded == project)
    #expect(decoded.parent != nil)
  }

  @Test(
    "Every ProjectStatusCategory round-trips through JSON",
    arguments: ProjectStatusCategory.allCases
  ) func projectStatusRoundTrip(_ category: ProjectStatusCategory) throws {
    let data = try JSONEncoder.whatDo.encode(category)
    let decoded = try JSONDecoder.whatDo.decode(ProjectStatusCategory.self, from: data)

    #expect(decoded == category)
  }

  @Test("Area init applies domain defaults") func areaDefaults() {
    var context = Context.current
    context.uuid = incrementingUUID()
    let area = Context.$current.withValue(context) {
      Area(title: "Health", createdAt: Self.fixedDate)
    }

    #expect(area.title == "Health")
    #expect(area.status == .active)
    #expect(area.parent == nil)
    #expect(area.createdAt == Self.fixedDate)
    #expect(area.urgencyCoefficient == nil)
    #expect(area.reviewChecklist == [])
    #expect(area.reviewFrequency == nil)
    #expect(area.reviewDate == nil)
  }

  @Test("Area id defaults to a generated, injectable UUID") func areaGeneratedID() {
    var context = Context.current
    context.uuid = incrementingUUID()
    let area = Context.$current.withValue(context) {
      Area(title: "Deterministic", createdAt: Self.fixedDate)
    }

    #expect(area.id.rawValue == UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
  }

  @Test("Minimal Area round-trips through the shared JSON coders") func areaRoundTripMinimal()
    throws
  {
    let area = Area(
      id: EntityID(rawValue: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB") ?? UUID()),
      title: "Someday/maybe",
      createdAt: Self.fixedDate
    )

    let data = try JSONEncoder.whatDo.encode(area)
    let decoded = try JSONDecoder.whatDo.decode(Area.self, from: data)

    #expect(decoded == area)
  }

  @Test("Fully-populated Area round-trips through the shared JSON coders") func areaRoundTripFull()
    throws
  {
    let area = Area(
      id: EntityID(rawValue: UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC") ?? UUID()),
      title: "Sub-area",
      status: .onHold,
      parent: EntityID(
        rawValue: UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD") ?? UUID()
      ),
      createdAt: Self.fixedDate,
      urgencyCoefficient: 1.75,
      reviewChecklist: ["Balanced?"],
      reviewFrequency: .monthly,
      reviewDate: Self.fixedDate
    )

    let data = try JSONEncoder.whatDo.encode(area)
    let decoded = try JSONDecoder.whatDo.decode(Area.self, from: data)

    #expect(decoded == area)
    #expect(decoded.parent != nil)
    #expect(decoded.urgencyCoefficient == 1.75)
    #expect(decoded.reviewChecklist == ["Balanced?"])
    #expect(decoded.reviewFrequency == .monthly)
    #expect(decoded.reviewDate == Self.fixedDate)
  }

  @Test("Every AreaStatusCategory round-trips through JSON", arguments: AreaStatusCategory.allCases)
  func areaStatusRoundTrip(_ category: AreaStatusCategory) throws {
    let data = try JSONEncoder.whatDo.encode(category)
    let decoded = try JSONDecoder.whatDo.decode(AreaStatusCategory.self, from: data)

    #expect(decoded == category)
  }

  // MARK: Relationship links (DO-51)

  @Test("BlocksLink round-trips through JSON") func blocksLinkJSONRoundTrip() throws {
    var context = Context.current
    context.uuid = incrementingUUID()
    let link = Context.$current.withValue(context) { () -> BlocksLink in
      let blockerID = EntityID<Project>.generate()
      let blockedID = EntityID<Action>.generate()
      return BlocksLink(
        from: .project(blockerID),
        to: .action(blockedID),
        createdAt: Self.fixedDate
      )
    }

    let data = try JSONEncoder.whatDo.encode(link)
    let decoded = try JSONDecoder.whatDo.decode(BlocksLink.self, from: data)
    #expect(decoded == link)
  }

  @Test("RelatesToLink round-trips through JSON") func relatesToLinkJSONRoundTrip() throws {
    var context = Context.current
    context.uuid = incrementingUUID()
    let link = Context.$current.withValue(context) { () -> RelatesToLink in
      let areaID = EntityID<Area>.generate()
      let projectID = EntityID<Project>.generate()
      return RelatesToLink(from: .area(areaID), to: .project(projectID), createdAt: Self.fixedDate)
    }

    let data = try JSONEncoder.whatDo.encode(link)
    let decoded = try JSONDecoder.whatDo.decode(RelatesToLink.self, from: data)
    #expect(decoded == link)
  }

  /// DO-51's type-level "done when": an Area blocks-edge must fail to
  /// **compile**, not merely be rejected at runtime. Two proofs:
  ///
  /// 1. The commented line below does not compile if uncommented —
  ///    `BlocksEndpoint` has no `.area` case to construct. (Left commented so
  ///    this file keeps building; that is the point of the demonstration.)
  ///
  ///        let illegal = BlocksEndpoint.area(EntityID<Area>.generate())
  ///
  /// 2. `blocksEndpointHasExactlyTwoCases(_:)` below is an exhaustive switch
  ///    over `BlocksEndpoint` with no `default:` arm. If a future edit ever
  ///    added a `.area` case to `BlocksEndpoint` (defeating the restriction),
  ///    this switch would fail to compile until a matching arm were added —
  ///    a compiler-enforced tripwire on the exact invariant this ticket
  ///    requires, not just a passing assertion that could silently stop
  ///    testing anything.
  @Test("BlocksEndpoint admits only {project, action} — an Area endpoint is unrepresentable")
  func blocksEndpointIsRestrictedToProjectAndAction() {
    func blocksEndpointHasExactlyTwoCases(_ endpoint: BlocksEndpoint) -> Bool {
      switch endpoint {
      case .project: return true
      case .action: return true
      }
    }
    let projectEndpoint = BlocksEndpoint.project(EntityID(rawValue: UUID()))
    let actionEndpoint = BlocksEndpoint.action(EntityID(rawValue: UUID()))
    #expect(blocksEndpointHasExactlyTwoCases(projectEndpoint))
    #expect(blocksEndpointHasExactlyTwoCases(actionEndpoint))
  }

  @Test("RelatesToEndpoint admits {area, project, action}")
  func relatesToEndpointAdmitsAllThreeContainerKinds() {
    func relatesToEndpointHasExactlyThreeCases(_ endpoint: RelatesToEndpoint) -> Bool {
      switch endpoint {
      case .area: return true
      case .project: return true
      case .action: return true
      }
    }
    #expect(relatesToEndpointHasExactlyThreeCases(.area(EntityID(rawValue: UUID()))))
    #expect(relatesToEndpointHasExactlyThreeCases(.project(EntityID(rawValue: UUID()))))
    #expect(relatesToEndpointHasExactlyThreeCases(.action(EntityID(rawValue: UUID()))))
  }

  // MARK: Blocks adjacency (DO-51)

  @Test(
    "blocking(from:)/blockedBy(_:) read the correct one-hop neighbors, ignoring unrelated links"
  ) func blocksAdjacencyReadsOneHopNeighbors() {
    let a = EntityID<Project>(rawValue: UUID())
    let b = EntityID<Action>(rawValue: UUID())
    let c = EntityID<Action>(rawValue: UUID())
    let unrelated = EntityID<Project>(rawValue: UUID())

    func linkID(_ n: UInt8) -> EntityID<BlocksLink> {
      EntityID(rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n)))
    }

    // a blocks b; a blocks c; unrelated blocks unrelated (a disjoint edge that
    // must not leak into either query).
    let links: [BlocksLink] = [
      BlocksLink(id: linkID(1), from: .project(a), to: .action(b), createdAt: Self.fixedDate),
      BlocksLink(id: linkID(2), from: .project(a), to: .action(c), createdAt: Self.fixedDate),
      BlocksLink(
        id: linkID(3),
        from: .project(unrelated),
        to: .project(unrelated),
        createdAt: Self.fixedDate
      ),
    ]

    #expect(Set(links.blocking(from: .project(a))) == [.action(b), .action(c)])
    #expect(links.blockedBy(.action(b)) == [.project(a)])
    #expect(links.blocking(from: .action(b)).isEmpty)
    #expect(links.blockedBy(.project(a)).isEmpty)
  }

  // MARK: Status lifecycle (DO-40)

  @Test("ActionStatusCategory.isTerminal is true only for Done/Cancelled")
  func actionStatusIsTerminal() {
    #expect(!ActionStatusCategory.triage.isTerminal)
    #expect(!ActionStatusCategory.backlog.isTerminal)
    #expect(!ActionStatusCategory.toDo.isTerminal)
    #expect(ActionStatusCategory.done.isTerminal)
    #expect(ActionStatusCategory.cancelled.isTerminal)
  }

  @Test("ProjectStatusCategory.isTerminal is true only for Done/Cancelled")
  func projectStatusIsTerminal() {
    #expect(!ProjectStatusCategory.active.isTerminal)
    #expect(!ProjectStatusCategory.onHold.isTerminal)
    #expect(ProjectStatusCategory.done.isTerminal)
    #expect(ProjectStatusCategory.cancelled.isTerminal)
  }

  @Test("AreaStatusCategory.isTerminal is true only for Retired") func areaStatusIsTerminal() {
    #expect(!AreaStatusCategory.active.isTerminal)
    #expect(!AreaStatusCategory.onHold.isTerminal)
    #expect(AreaStatusCategory.retired.isTerminal)
  }

  @Test(
    "ActionStatusCategory.nextStatuses: Triage/Backlog/To Do form a mesh, each reaching Done/Cancelled directly; terminal states have none"
  ) func actionNextStatuses() {
    #expect(ActionStatusCategory.triage.nextStatuses == [.backlog, .toDo, .done, .cancelled])
    #expect(ActionStatusCategory.backlog.nextStatuses == [.triage, .toDo, .done, .cancelled])
    #expect(ActionStatusCategory.toDo.nextStatuses == [.triage, .backlog, .done, .cancelled])
    #expect(ActionStatusCategory.done.nextStatuses.isEmpty)
    #expect(ActionStatusCategory.cancelled.nextStatuses.isEmpty)
  }

  @Test(
    "ProjectStatusCategory.nextStatuses: Active/On Hold mesh, each reaching Done/Cancelled directly; terminal states have none"
  ) func projectNextStatuses() {
    #expect(ProjectStatusCategory.active.nextStatuses == [.onHold, .done, .cancelled])
    #expect(ProjectStatusCategory.onHold.nextStatuses == [.active, .done, .cancelled])
    #expect(ProjectStatusCategory.done.nextStatuses.isEmpty)
    #expect(ProjectStatusCategory.cancelled.nextStatuses.isEmpty)
  }

  @Test(
    "AreaStatusCategory.nextStatuses: Active/On Hold mesh, each reaching Retired directly; Retired has none"
  ) func areaNextStatuses() {
    #expect(AreaStatusCategory.active.nextStatuses == [.onHold, .retired])
    #expect(AreaStatusCategory.onHold.nextStatuses == [.active, .retired])
    #expect(AreaStatusCategory.retired.nextStatuses.isEmpty)
  }
}
