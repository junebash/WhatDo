/// Contexts say where or with what a task gets done, like "errands". Written with a leading "@" that isn't part of
/// the name. Ported from the PWA's src/domain/Context.ts, which the server's normalization matches.
public enum Context {
  /// The context a person meant, however they typed it: "@Errands" is "errands", "phone calls" is "phone-calls".
  public static func normalize(_ raw: String) -> String? {
    let words = raw.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: "-")
    var scalars = words.unicodeScalars.filter(isNameScalar)[...]
    while let first = scalars.first, first == "-" || first == "_" { scalars.removeFirst() }
    let name = String(String.UnicodeScalarView(scalars.prefix(20)))
    return name.isEmpty ? nil : name
  }

  /// Splits what was typed into the capture field, "Buy milk @errands", into the title and its context. The last
  /// tag wins; a tag has to start the text or follow a space, so "bob@example.com" isn't one.
  public static func extract(_ text: String) -> (title: String, context: String?) {
    let scalars = Array(text.unicodeScalars)
    var tag: (start: Int, name: Range<Int>)?
    for i in scalars.indices where scalars[i] == "@" && (i == 0 || scalars[i - 1].properties.isWhitespace) {
      var end = i + 1
      while end < scalars.count, isNameScalar(scalars[end]) { end += 1 }
      if end > i + 1 { tag = (i == 0 ? 0 : i - 1, i + 1..<end) }
    }
    guard let tag, let context = normalize(string(scalars[tag.name])) else { return (text, nil) }
    let rest = (string(scalars[..<tag.start]) + " " + string(scalars[tag.name.upperBound...]))
      .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return (rest.isEmpty ? text : rest, context)
  }

  private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
    String(String.UnicodeScalarView(scalars))
  }

  /// Letters, numbers, "_" and "-": `[\p{L}\p{N}_-]`.
  private static func isNameScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
      .decimalNumber, .letterNumber, .otherNumber:
      true
    default:
      scalar == "_" || scalar == "-"
    }
  }
}
