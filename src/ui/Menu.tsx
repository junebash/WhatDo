import { createUniqueId, type JSX } from "solid-js"

/**
 * A button that opens a short menu under itself. The menu sits in a browser popover that covers the screen: it
 * draws above everything, Escape closes it, and a tap anywhere else closes it without reaching what's underneath.
 */
export function Menu(props: {
  /** The button's class. */
  readonly class: string
  /** What the button is for, when its content doesn't say. */
  readonly label?: string | undefined
  readonly button: JSX.Element
  /** The menu's items. `close` is for an item to call once it's chosen. */
  readonly children: (close: () => void) => JSX.Element
}) {
  const id = createUniqueId()
  let button!: HTMLButtonElement
  let layer!: HTMLDivElement
  let menu!: HTMLDivElement

  // The layer is laid out against the screen, not the button, so the menu is put under the button each time it opens.
  const place = (e: ToggleEvent) => {
    if (e.newState !== "open") return
    const { bottom, right } = button.getBoundingClientRect()
    menu.style.top = `${bottom + 6}px`
    menu.style.right = `${document.documentElement.clientWidth - right}px`
  }

  return (
    <>
      <button type="button" class={props.class} ref={button} popovertarget={id} aria-label={props.label}>
        {props.button}
      </button>
      <div
        class="menu-layer"
        id={id}
        ref={layer}
        popover
        onBeforeToggle={place}
        // On the layer itself, not Solid's shared listener: iOS Safari sends no click for a tap on a plain element
        // unless that element listens for one.
        on:click={(e) => {
          if (e.target === layer) layer.hidePopover()
        }}
      >
        <div class="menu" ref={menu}>
          {props.children(() => layer.hidePopover())}
        </div>
      </div>
    </>
  )
}
