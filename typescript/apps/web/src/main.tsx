import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import {
  actionSliceCapabilities,
  actionSlicePullResponseV1Schema,
  foldActionSlice,
} from "@whatdo/core";
import fixture from "@whatdo/core/fixtures/action-slice-v1.json";
import "./style.css";

const response = actionSlicePullResponseV1Schema.parse(fixture.pullResponse);
const state = foldActionSlice(response.mutations);

function App() {
  return (
    <main>
      <p className="eyebrow">WhatDo web pivot</p>
      <h1>Action protocol skeleton</h1>
      <p className="boundary">
        Fixture only · {actionSliceCapabilities.protocol} · no persistence or
        live sync
      </p>
      <section aria-labelledby="fixture-heading">
        <h2 id="fixture-heading">Swift fixture projection</h2>
        {state.liveActions.map((action) => (
          <article key={action.id}>
            <strong>{action.title}</strong>
            <span>{action.status}</span>
            <span>{action.priority} priority</span>
          </article>
        ))}
      </section>
      <p className="summary">
        Decoded {response.mutations.length} mutations; retained{" "}
        {state.liveActions.length} action; observed{" "}
        {state.tombstonedActionIDs.length} tombstone.
      </p>
    </main>
  );
}

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);
