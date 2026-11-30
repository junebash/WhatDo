import { Schema } from "effect"
import * as Core from "./wasm.ts"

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

/** The context a person meant by `raw`, however they typed it: "@Errands", "phone calls". */
export const normalize = (raw: string): Context | undefined => Core.normalize(raw) as Context | undefined

/** Splits what was typed into an add box, "Buy milk @errands", into the title and its context. The last tag wins. */
export const extract = (text: string): { readonly title: string; readonly context: Context | undefined } => {
  const { title, context } = Core.extract(text)
  return { title, context: context as Context | undefined }
}

const unfinished = new RegExp(String.raw`(?:^|\s)@(${letter}*)$`, "u")

/** The part of a context typed so far at the end of `text`: "" right after "@", undefined when not typing one. */
export const typing = (text: string): string | undefined => unfinished.exec(text)?.[1]?.toLowerCase()

/** Finishes the context being typed at the end of `text`. */
export const complete = (text: string, context: Context): string =>
  text.replace(new RegExp(`@${letter}*$`, "u"), `@${context} `)
