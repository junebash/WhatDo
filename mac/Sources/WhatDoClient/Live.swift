import Dependencies
import Foundation
import WhatDoCore

extension WhatDoClient: DependencyKey {
  public static let liveValue: WhatDoClient = {
    let connection = Connection(storage: .keychain)
    return WhatDoClient(
      server: { Connection.Storage.keychain.load()?.server },
      signIn: { server in try await connection.signIn(to: server, authenticate: WebAuthenticator.authenticate) },
      signOut: { await connection.signOut() },
      book: {
        let open = try await connection.query("list_tasks", as: TaskList.self)
        let today = JSON.encoded(open.today)
        async let done = connection.query(
          "list_tasks", ["placements": ["Done"], "from": today, "to": today], as: TaskList.self)
        async let habits = connection.query("list_habits", as: HabitList.self)
        return try await Book(
          today: open.today, tasks: open.tasks + done.tasks, projects: open.projects, habits: habits.habits)
      },
      addTask: { title, context, placement in
        var arguments: [String: JSON] = ["title": .string(title)]
        if let context { arguments["context"] = .string(context) }
        if let placement { arguments["placement"] = .encoded(placement) }
        return Todo.ID(rawValue: try await connection.perform("add_task", arguments))
      },
      renameTask: { id, title in
        try await connection.perform("rename_task", ["id": .string(id.rawValue), "title": .string(title)])
      },
      moveTask: { id, placement in
        try await connection.perform("move_task", ["id": .string(id.rawValue), "to": .encoded(placement)])
      },
      setNotes: { id, notes in
        try await connection.perform("set_task_notes", ["id": .string(id.rawValue), "notes": notes.map(JSON.string) ?? .null])
      },
      setContext: { id, context in
        try await connection.perform(
          "set_task_context", ["id": .string(id.rawValue), "context": context.map(JSON.string) ?? .null])
      },
      logHabit: { id, date, undone in
        try await connection.perform(
          "log_habit", ["habit": .string(id.rawValue), "date": .encoded(date), "undone": .bool(undone)])
      }
    )
  }()
}

/// What list_tasks returns.
private struct TaskList: Decodable, Sendable {
  var today: LocalDate
  var tasks: [Todo]
  var projects: [Project]
}

/// What list_habits returns.
private struct HabitList: Decodable, Sendable {
  var habits: [Habit]
}
