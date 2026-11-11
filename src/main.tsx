import { RegistryProvider } from "@effect/atom-solid"
import { render } from "solid-js/web"
import "./ui/styles.css"
import { App } from "./ui/App.tsx"
import { followDeploys } from "./ui/updates.ts"

followDeploys()

render(
  () => (
    <RegistryProvider>
      <App />
    </RegistryProvider>
  ),
  document.getElementById("root")!
)
