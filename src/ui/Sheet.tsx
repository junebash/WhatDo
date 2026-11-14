import { createEffect, type JSX } from "solid-js"

/**
 * A panel that comes up from the bottom edge over the page. It's a modal `<dialog>`, so the browser keeps focus
 * inside it, closes it on Escape, and hands focus back to whatever opened it. A tap outside closes it too.
 */
export function Sheet(props: {
  readonly open: boolean
  readonly label: string
  /** Called however the sheet was closed; `open` should then turn false. */
  readonly onClose: () => void
  readonly children: JSX.Element
}) {
  let dialog!: HTMLDialogElement

  createEffect(() => {
    if (props.open === dialog.open) return
    if (props.open) dialog.showModal()
    else dialog.close()
  })

  return (
    <dialog
      class="sheet"
      ref={dialog}
      aria-label={props.label}
      onClose={() => props.onClose()}
      // The dialog's own box is all padding-free content, so a tap that lands on the dialog itself hit the backdrop.
      // Listened to here for the same reason as the layer in Menu.tsx.
      on:click={(e) => {
        if (e.target === dialog) dialog.close()
      }}
    >
      <div class="sheet-body">{props.children}</div>
    </dialog>
  )
}
