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
const iconPaths = {
  engage: "m13 2-9 12h7l-1 8 10-12h-7l1-8Z",
  inbox: "M4 4h16l2 10v6H2v-6L4 4Zm-2 10h6l2 3h4l2-3h6",
  planning: "M4 3v18M4 7h7m-7 10h7M11 4h9v6h-9V4Zm0 10h9v6h-9v-6Z",
  review: "M20 7a9 9 0 1 0 1 9M20 2v6h-6M12 7v5l3 2",
  tags: "M3 3h8l10 10-8 8L3 11V3Zm4 4h.01",
  settings: "M4 3v7m0 4v7M12 3v11m0 4v3M20 3v3m0 4v11M1 10h6m2 8h6m2-12h6",
  area: "M3 7h7l2-3h9v16H3V7Z",
  search: "M21 21l-5-5M18 10a8 8 0 1 1-16 0 8 8 0 0 1 16 0",
} as const;
export function Icon({ name }: { name: keyof typeof iconPaths }) {
  return (
    <svg
      className="icon"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.6"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <path d={iconPaths[name]} />
    </svg>
  );
}

export function urgencyHeat(value: number) {
  return value >= 30
    ? "critical"
    : value >= 20
      ? "high"
      : value >= 10
        ? "medium"
        : "low";
}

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
