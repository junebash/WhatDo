import { Schema } from "effect"

const letter = String.raw`[\p{L}\p{N}_-]`

/**
 * Where or with what a task gets done, like `errands` or `calls`. Written with a leading "@", which isn't part
 * of the name. Contexts are never declared: one exists while tasks carry it (see `TaskBook.contexts`).
 */
export const Context = Schema.String.pipe(
  Schema.check(Schema.isPattern(new RegExp(`^(?![-_])${letter}{1,20}$`, "u")), Schema.isLowercased()),
  Schema.brand("Context")
)
export type Context = typeof Context.Type

const isContext = Schema.is(Context)

/** The context a person meant by `raw`, however they typed it: "@Errands", "phone calls". */
export const normalize = (raw: string): Context | undefined => {
  const name = raw.trim().toLowerCase().replace(/\s+/g, "-").replace(/[^\p{L}\p{N}_-]/gu, "").replace(/^[-_]+/, "")
  const clipped = Array.from(name).slice(0, 20).join("")
  return isContext(clipped) ? clipped : undefined
}

const tags = new RegExp(String.raw`(?:^|\s)@(${letter}+)`, "gu")

/** Splits what was typed into an add box, "Buy milk @errands", into the title and its context. */
export const extract = (text: string): { readonly title: string; readonly context: Context | undefined } => {
  // The last tag, since that's the one suggestions complete.
  const tag = Array.from(text.matchAll(tags)).at(-1)
  const context = tag === undefined ? undefined : normalize(tag[1]!)
  if (tag === undefined || context === undefined) return { title: text, context: undefined }
  const rest = `${text.slice(0, tag.index)} ${text.slice(tag.index + tag[0].length)}`.replace(/\s+/g, " ").trim()
  return { title: rest === "" ? text : rest, context }
}

const unfinished = new RegExp(String.raw`(?:^|\s)@(${letter}*)$`, "u")

/** The part of a context typed so far at the end of `text`: "" right after "@", undefined when not typing one. */
export const typing = (text: string): string | undefined => unfinished.exec(text)?.[1]?.toLowerCase()

/** Finishes the context being typed at the end of `text`. */
export const complete = (text: string, context: Context): string =>
  text.replace(new RegExp(`@${letter}*$`, "u"), `@${context} `)
