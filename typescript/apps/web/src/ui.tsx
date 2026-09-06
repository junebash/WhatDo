import {
  createContext,
  useContext,
  useLayoutEffect,
  useRef,
  type ReactNode,
} from "react";
import { type Entity, type Mutation } from "@whatdo/core/workspace";
import { type Snapshot } from "./store";

export type Commit = (build: (s: Snapshot) => Mutation[]) => Promise<boolean>;
export const WorkspaceContext = createContext<{
  snapshot: Snapshot;
  commit: Commit;
  select: (e: Entity | null) => void;
  now: Date;
  error: string;
} | null>(null);
export const useWorkspace = () => useContext(WorkspaceContext)!;
export const labels: Record<string, string> = {
  triage: "Inbox",
  toDo: "To do",
  backlog: "Backlog",
  done: "Done",
  cancelled: "Cancelled",
  active: "Active",
  onHold: "On hold",
  retired: "Retired",
  none: "None",
  low: "Low",
  medium: "Medium",
  high: "High",
  rankedList: "Ranked list",
  tree: "Container paths",
  dueDate: "Due date",
  plannedDate: "Planned date",
  dateAdded: "Date added",
  timeAvailable: "Effort",
  topUrgency: "Top urgency",
  energyOption: "Energy",
  relatesToLink: "Related",
};
export const label = (key: string) =>
  labels[key] ?? key[0].toUpperCase() + key.slice(1).replace(/([A-Z])/g, " $1");
export function Options({ values }: { values: readonly string[] }) {
  return values.map((v) => (
    <option key={v} value={v}>
      {label(v)}
    </option>
  ));
}
export function Empty({
  title,
  children,
}: {
  title: string;
  children: ReactNode;
}) {
  return (
    <div className="empty">
      <span aria-hidden="true">◎</span>
      <h2>{title}</h2>
      <p>{children}</p>
    </div>
  );
}
export function Modal({
  title,
  close,
  children,
}: {
  title: string;
  close: () => void;
  children: ReactNode;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const { error } = useWorkspace();
  useLayoutEffect(() => {
    const dialog = ref.current!;
    const trigger = document.activeElement;
    dialog.showModal();
    return () => {
      dialog.close();
      if (trigger instanceof HTMLElement && trigger.isConnected)
        trigger.focus();
    };
  }, []);
  return (
    <dialog ref={ref} onCancel={close} aria-label={title}>
      <div className="dialog-heading">
        <h2>{title}</h2>
        <button type="button" onClick={close} aria-label="Close dialog">
          ×
        </button>
      </div>
      {error && (
        <p role="alert" className="error">
          {error}
        </p>
      )}
      {children}
    </dialog>
  );
}
export function localDate(value?: string | null) {
  if (!value) return "";
  const d = new Date(value);
  return new Date(+d - d.getTimezoneOffset() * 60000)
    .toISOString()
    .slice(0, 16);
}
export function dateValue(value: FormDataEntryValue | null) {
  return value ? new Date(String(value)).toISOString() : null;
}
