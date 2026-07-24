// TagPicker.swift
//
// DO-23: a minimal, reusable "attach a tag" combobox — a search field over
// live Tags with resolve-or-create-inline — plus the chip that displays (and
// removes) an already-applied tag. ActionFieldsView's Tags section is the
// first host.
//
// Deliberately dependency-free beyond SharedModels/SwiftUI: no
// ActionFieldsModel, no DatabaseClient, no write path of its own. Full tag
// *management* (rename, per-tag coefficient, delete — PRD's tag-config
// surface) is DO-20's scope, not this component's; DO-20's author is expected
// to reuse ``TagPickerButton`` as-is for its own "add a tag" affordance rather
// than build a second combobox, which is why the API below is intentionally
// narrow: a list of candidate tags plus two closures, nothing about *how* a
// tag got attached or how the caller stores the result.

import SharedModels
import SwiftUI
import Tagged

// MARK: - TagChip

/// One applied-tag chip: its name, plus a ✕ that fires `onRemove`. No opinion
/// about layout — callers arrange chips in whatever row/wrap they want.
public struct TagChip: View {
  let name: String
  let onRemove: () -> Void

  public init(name: String, onRemove: @escaping () -> Void) {
    self.name = name
    self.onRemove = onRemove
  }

  public var body: some View {
    HStack(spacing: 4) {
      Text(name).font(.caption)
      Button(action: onRemove) { Image(systemName: "xmark.circle.fill").font(.caption2) }
        .buttonStyle(.plain).accessibilityLabel("Remove \(name)")
    }.padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary, in: Capsule())
  }
}

// MARK: - TagPickerButton

/// The "add a tag" affordance: a small button that presents a popover with a
/// search field over `tags`. Typing filters the list; a name with no live
/// (case-insensitive) match offers an inline "Create "<name>"" row. Which
/// affordance renders is purely a presentation decision — the caller's
/// `onSelect`/`onCreate` own the actual resolve-or-create semantics (see
/// ``AppFeature/ActionFieldsModel/createAndAddTag(named:for:)`` for why the
/// model re-checks rather than trusting this view's read).
public struct TagPickerButton: View {
  let tags: [Tag]
  let excluding: Set<Tag.ID>
  let onSelect: (Tag) -> Void
  let onCreate: (String) -> Void

  @State private var isPresented = false
  @State private var query = ""

  /// - Parameters:
  ///   - tags: every live tag the picker may offer.
  ///   - excluding: ids to omit from the offered list — typically the tags
  ///     already applied to whatever `tags` is being edited for, so a re-pick
  ///     can't suggest a duplicate membership.
  ///   - onSelect: fired when an existing tag row is tapped.
  ///   - onCreate: fired with the trimmed query when the inline "Create…" row
  ///     is tapped.
  public init(
    tags: [Tag],
    excluding: Set<Tag.ID> = [],
    onSelect: @escaping (Tag) -> Void,
    onCreate: @escaping (String) -> Void
  ) {
    self.tags = tags
    self.excluding = excluding
    self.onSelect = onSelect
    self.onCreate = onCreate
  }

  public var body: some View {
    Button {
      isPresented = true
    } label: {
      Label("Add Tag", systemImage: "plus.circle").font(.caption)
    }.buttonStyle(.plain).popover(isPresented: $isPresented) { popoverContent }
  }

  private var popoverContent: some View {
    VStack(alignment: .leading, spacing: 0) {
      TextField("Find or create a tag", text: $query).textFieldStyle(.plain).padding(8)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(matches) { tag in
            Button {
              select(tag)
            } label: {
              Text(tag.name).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 6)
          }
          if showsCreateRow {
            Button {
              create()
            } label: {
              Text("Create \u{201C}\(trimmedQuery)\u{201D}").frame(
                maxWidth: .infinity,
                alignment: .leading
              )
            }.buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 6)
          }
          if matches.isEmpty && !showsCreateRow {
            Text(alreadyAppliedMatch != nil ? "Already added." : "No tags found.").font(.caption)
              .foregroundStyle(.secondary).padding(8)
          }
        }
      }.frame(maxHeight: 200)
    }.frame(width: 240).padding(.vertical, 4)
  }

  private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Live, not-yet-applied tags whose name contains the query
  /// (case-insensitive), or every not-yet-applied tag when the query is
  /// blank.
  private var matches: [Tag] {
    let available = tags.filter { !excluding.contains($0.id) }
    guard !trimmedQuery.isEmpty else { return available }
    return available.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }
  }

  /// The inline-create row shows only when the query names no LIVE tag
  /// exactly (case-insensitively) — an exact match should be picked, not
  /// duplicated. This is the view-layer half of resolve-or-create; the
  /// caller's `onCreate` re-checks against its own live data before writing
  /// (a tag can be created concurrently between this render and the tap).
  private var showsCreateRow: Bool {
    !trimmedQuery.isEmpty
      && !tags.contains { $0.name.localizedCaseInsensitiveCompare(trimmedQuery) == .orderedSame }
  }

  /// The already-applied (excluded) tag whose name exactly matches the typed
  /// query, if any. `matches` filters `excluding` out before matching, so an
  /// exact hit here never shows up in `matches` and (since the name already
  /// exists) never trips `showsCreateRow` either — the empty-results branch
  /// needs this to tell "you already added this" apart from "this doesn't
  /// exist," which the plain `matches`/`showsCreateRow` pair can't
  /// distinguish on its own.
  private var alreadyAppliedMatch: Tag? {
    guard !trimmedQuery.isEmpty else { return nil }
    return tags.first {
      excluding.contains($0.id)
        && $0.name.localizedCaseInsensitiveCompare(trimmedQuery) == .orderedSame
    }
  }

  private func select(_ tag: Tag) {
    onSelect(tag)
    isPresented = false
    query = ""
  }

  private func create() {
    onCreate(trimmedQuery)
    isPresented = false
    query = ""
  }
}

// MARK: - Preview

#Preview("Tag picker") {
  @Previewable @State var applied: [Tag] = [Tag(name: "@errands")]
  let allTags = [Tag(name: "@errands"), Tag(name: "@calls"), Tag(name: "waiting-for")]

  VStack(alignment: .leading, spacing: 8) {
    HStack(spacing: 6) {
      ForEach(applied) { tag in TagChip(name: tag.name) { applied.removeAll { $0.id == tag.id } } }
    }
    TagPickerButton(
      tags: allTags,
      excluding: Set(applied.map(\.id)),
      onSelect: { applied.append($0) },
      onCreate: { name in applied.append(Tag(name: name)) }
    )
  }.padding().frame(width: 320)
}
