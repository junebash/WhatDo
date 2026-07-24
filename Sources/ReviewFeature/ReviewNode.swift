import Foundation
import SharedModels
import SharedMutations
import SharedUtilities

/// One reviewable container (Area or Project) projected into the flat shape the
/// review surfaces render and act on (PRD §8.8, DO-25/DO-26).
///
/// Areas and projects carry the identical review facet but are otherwise
/// different entity types, so the needs-review list and the review session speak
/// in terms of this one unified value rather than branching on kind at every
/// row. It conforms to ``SharedModels/Reviewable`` so `needsReview(now:)` and
/// `nextReviewDate(reviewedAt:)` come straight from the shared predicate — the
/// list, the badge, and the session all decide "is this due" and "what's the
/// next date" through one definition, never a re-implementation.
public struct ReviewNode: Identifiable, Equatable, Sendable, Reviewable {
  public enum Kind: Sendable, Equatable { case area, project }

  /// The container's identity in the containment graph — the write target for
  /// ``ReviewModel``'s mutations and this node's `Identifiable` id.
  public let node: ContainerNode
  public let kind: Kind
  public let title: String
  public let reviewChecklist: [String]
  public let reviewFrequency: ReviewFrequency?
  public let reviewDate: Date?
  public let isReviewStatusTerminal: Bool

  public var id: ContainerNode { node }

  public init(
    node: ContainerNode,
    kind: Kind,
    title: String,
    reviewChecklist: [String],
    reviewFrequency: ReviewFrequency?,
    reviewDate: Date?,
    isReviewStatusTerminal: Bool
  ) {
    self.node = node
    self.kind = kind
    self.title = title
    self.reviewChecklist = reviewChecklist
    self.reviewFrequency = reviewFrequency
    self.reviewDate = reviewDate
    self.isReviewStatusTerminal = isReviewStatusTerminal
  }
}

extension ReviewNode {
  /// Project an ``SharedModels/Area`` into a review node.
  public init(area: Area) {
    self.init(
      node: .area(area.id),
      kind: .area,
      title: area.title,
      reviewChecklist: area.reviewChecklist,
      reviewFrequency: area.reviewFrequency,
      reviewDate: area.reviewDate,
      isReviewStatusTerminal: area.isReviewStatusTerminal
    )
  }

  /// Project a ``SharedModels/Project`` into a review node.
  public init(project: Project) {
    self.init(
      node: .project(project.id),
      kind: .project,
      title: project.title,
      reviewChecklist: project.reviewChecklist,
      reviewFrequency: project.reviewFrequency,
      reviewDate: project.reviewDate,
      isReviewStatusTerminal: project.isReviewStatusTerminal
    )
  }
}
