import { Schema } from "effect"
import type { Title } from "./Task.ts"

export const ProjectId = Schema.String.pipe(Schema.brand("ProjectId"))
export type ProjectId = typeof ProjectId.Type

/**
 * An outcome that takes more than one task. Its next action isn't stored: it's the project's first open task
 * in list order (see `TaskBook.projects`), so it can't point at a finished task or go missing.
 */
export interface Project {
  readonly id: ProjectId
  readonly name: Title
  /** Finished or dropped. A closed project is hidden, and its tasks read as having no project. */
  readonly closed: boolean
}
