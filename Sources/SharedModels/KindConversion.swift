import Foundation
import SharedUtilities
import Tagged

// Clarify-time kind conversion (PRD §8.4): an action that turns out to be a
// multi-step outcome becomes a project — and the reverse — **keeping its
// UUID**, so relationship links and sync history survive the change of kind.
//
// These two initializers are the single, shared definition of the field
// mapping. The mutation layer's convert ops carry no payload; every fold
// (the reference `WorldState`, the client's SQLite projection, and the
// server's Postgres projection) derives the converted snapshot from the
// entity's *current* state through exactly this mapping, so the three folds
// cannot disagree about what a conversion produces.
//
// ## The status mapping (both directions)
//
// | Action      | Project     |
// |-------------|-------------|
// | `toDo`      | `active`    |
// | `backlog`   | `onHold`    |
// | `triage`    | `onHold`    | (forward only — projects have no Triage)
// | `done`      | `done`      |
// | `cancelled` | `cancelled` |
//
// Reverse-direction exception: a **top-level** project (nil parent) always
// converts to a **Triage** action regardless of its status, because §8.4
// forbids a parentless action in any other category — there are no floating
// actions — and Triage is exactly the "needs re-filing" state the clarify
// flow already handles. A parented project maps per the table above.

extension Project {
  /// The project an ``Action`` becomes when clarify decides it is really a
  /// multi-step outcome (PRD §8.4), keeping the same raw UUID.
  ///
  /// Field mapping:
  /// - `id`: the identical UUID, re-typed `EntityID<Action>` → `EntityID<Project>`, so
  ///   every link and log entry naming this entity keeps resolving.
  /// - `title`, `dueDate`, `deferDate`, `plannedDate`, `createdAt`: carried
  ///   over unchanged (`createdAt` keeps age accrual and stable ordering
  ///   anchored to the original capture).
  /// - `status`: mapped to the project workflow per the table in this file's
  ///   header — `toDo` → `active`, `backlog`/`triage` → `onHold`, and the
  ///   terminal `done`/`cancelled` map to themselves.
  /// - `parent`: the project-or-area container carries over case-wise
  ///   (``ActionParent`` and ``ProjectParent`` admit the same two kinds).
  /// - `priority` is dropped — projects carry no priority field.
  /// - `timeAvailable` (DO-83) is likewise dropped — an effort estimate is an
  ///   action-scoped scalar with no project-level equivalent.
  public init(converting action: Action) {
    let status: ProjectStatusCategory
    switch action.status {
    case .triage, .backlog: status = .onHold
    case .toDo: status = .active
    case .done: status = .done
    case .cancelled: status = .cancelled
    }
    let parent: ProjectParent? = action.parent.map { (parent: ActionParent) -> ProjectParent in
      switch parent {
      case .project(let id): return .project(id)
      case .area(let id): return .area(id)
      }
    }
    self.init(
      id: EntityID(rawValue: action.id.rawValue),
      title: action.title,
      notes: action.notes,
      status: status,
      parent: parent,
      dueDate: action.dueDate,
      deferDate: action.deferDate,
      plannedDate: action.plannedDate,
      createdAt: action.createdAt
    )
  }
}

extension Action {
  /// The action a ``Project`` becomes when clarify decides it is really a
  /// single step (PRD §8.4) — the reverse of ``Project/init(converting:)``,
  /// keeping the same raw UUID.
  ///
  /// Field mapping:
  /// - `id`: the identical UUID, re-typed `EntityID<Project>` → `EntityID<Action>`.
  /// - `title`, `dueDate`, `deferDate`, `plannedDate`, `createdAt`: carried
  ///   over unchanged.
  /// - `status`: mapped to the action workflow per the table in this file's
  ///   header — `active` → `toDo`, `onHold` → `backlog`, and the terminal
  ///   `done`/`cancelled` map to themselves — **unless** the project is
  ///   top-level (nil parent), in which case the action is `triage`: §8.4
  ///   forbids a parentless action in any other category, and Triage is the
  ///   re-filing state the clarify flow already handles.
  /// - `parent`: the project-or-area container carries over case-wise.
  /// - `priority`: ``Priority/none`` — projects carry no priority to inherit.
  /// - `timeAvailable`: `nil` (DO-83) — projects carry no effort estimate to
  ///   inherit either.
  public init(converting project: Project) {
    let parent: ActionParent? = project.parent.map { (parent: ProjectParent) -> ActionParent in
      switch parent {
      case .project(let id): return .project(id)
      case .area(let id): return .area(id)
      }
    }
    let status: ActionStatusCategory
    if parent == nil {
      status = .triage
    } else {
      switch project.status {
      case .active: status = .toDo
      case .onHold: status = .backlog
      case .done: status = .done
      case .cancelled: status = .cancelled
      }
    }
    self.init(
      id: EntityID(rawValue: project.id.rawValue),
      title: project.title,
      notes: project.notes,
      status: status,
      priority: .none,
      parent: parent,
      dueDate: project.dueDate,
      deferDate: project.deferDate,
      plannedDate: project.plannedDate,
      createdAt: project.createdAt
    )
  }
}
