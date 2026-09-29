import { expect, test, type Page } from "@playwright/test";

const suffix = () => `${Date.now()}-${Math.random().toString(16).slice(2, 6)}`;
const nav = async (page: Page, name: string) =>
  page
    .getByRole("navigation")
    .getByRole("link", { name: new RegExp(`^${name}( \\d+)?$`) })
    .click();
async function ready(page: Page) {
  await page.goto("/");
  await expect(
    page.getByRole("heading", { name: "Engage", exact: true }),
  ).toBeVisible();
  await expect(page.getByRole("status")).toContainText("Up to date");
}
async function capture(page: Page, text: string) {
  await page
    .getByRole("button", { name: /＋ Capture/ })
    .first()
    .click();
  await page.getByRole("textbox", { name: "What’s on your mind?" }).fill(text);
  await page.getByRole("button", { name: "Add to inbox", exact: true }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
}
async function syncNow(page: Page) {
  await expect(page.getByRole("button", { name: /Syncing/ })).toHaveCount(0);
  await page.getByRole("button", { name: /Sync now|Sync ·/ }).click();
  await expect(page.getByRole("status")).toContainText("Up to date");
}
const row = (page: Page, name: string) =>
  page.locator(".row-main").filter({ hasText: name }).first();
async function inspectInbox(page: Page, name: string) {
  await row(page, name).click();
  await page
    .locator(".inbox-row.expanded")
    .getByRole("button", { name: "More details…" })
    .click();
}

test("expired login offers GitHub sign-in while preserving local edits", async ({
  page,
}) => {
  await page.route("**/api/sync/**", (route) => route.fulfill({ status: 401 }));
  await page.goto("/");
  const login = page.getByRole("link", { name: "Sign in with GitHub" });
  await expect(login).toHaveAttribute("href", "/oauth2/start?rd=%2F");
  await capture(page, "Keep this while signed out");
  await page.reload();
  await nav(page, "Inbox");
  await expect(row(page, "Keep this while signed out")).toBeVisible();
  await expect(login).toBeVisible();
});

test("slow transient sync shows waking status without blocking local edits or alerting", async ({
  page,
}) => {
  let first = true;
  await page.route("**/api/sync/**", async (route) => {
    if (!first) return route.continue();
    first = false;
    await new Promise((resolve) => setTimeout(resolve, 1700));
    await route.fulfill({ status: 503, body: "Unavailable" });
  });
  await page.goto("/");
  await expect(page.getByRole("status")).toContainText("It may be waking up");
  await expect(page.getByRole("alert")).toHaveCount(0);
  const task = `Cold-start local edit ${suffix()}`;
  await capture(page, task);
  await nav(page, "Inbox");
  await expect(row(page, task)).toBeVisible();
  await expect(page.getByRole("status")).toContainText("Up to date", {
    timeout: 15000,
  });
  await expect(page.getByRole("alert")).toHaveCount(0);
});

test("plain text notes save, sync, reload and clear on actions, projects and areas", async ({
  page,
  browser,
}) => {
  const notes = "  Keep the line breaks.\n<b>This is plain text</b> 📝\n";
  await ready(page);
  const other = await browser.newContext({ baseURL: page.url() });
  const remote = await other.newPage();
  for (const kind of ["action", "project", "area"] as const) {
    const name = `Notes ${kind} ${suffix()}`;
    const open = async (p: Page) => {
      await nav(p, kind === "action" ? "Inbox" : "Planning");
      if (kind === "action") await inspectInbox(p, name);
      else await p.getByRole("button", { name, exact: true }).click();
    };
    if (kind === "action") {
      await capture(page, name);
      await open(page);
    } else {
      await nav(page, "Planning");
      await page.getByText("＋ New area or project", { exact: true }).click();
      await page
        .getByRole("combobox", { name: "New container" })
        .selectOption(kind);
      await page.getByRole("textbox", { name: "Name", exact: true }).fill(name);
      await page
        .getByRole("button", { name: "Create container", exact: true })
        .click();
    }
    await expect(
      page.getByRole("textbox", { name: "Notes", exact: true }),
    ).toHaveValue("");
    await page.getByRole("textbox", { name: "Notes", exact: true }).fill(notes);
    await expect(
      page.getByRole("button", { name: "Save changes" }),
    ).toHaveCount(0);
    await page.getByRole("button", { name: "Close details" }).click();
    await syncNow(page);
    await page.reload();
    await open(page);
    await expect(
      page.getByRole("textbox", { name: "Notes", exact: true }),
    ).toHaveValue(notes);
    await page.getByRole("button", { name: "Close details" }).click();
    await ready(remote);
    await open(remote);
    await expect(
      remote.getByRole("textbox", { name: "Notes", exact: true }),
    ).toHaveValue(notes);
    await remote.getByRole("textbox", { name: "Notes", exact: true }).fill("");
    await remote.getByRole("button", { name: "Close details" }).click();
    await syncNow(remote);
    await syncNow(page);
    await open(page);
    await expect(
      page.getByRole("textbox", { name: "Notes", exact: true }),
    ).toHaveValue("");
    await page.getByRole("button", { name: "Close details" }).click();
  }
  await other.close();
});

test("native workflow: capture, clarify, fields, tags, review, presets, complete", async ({
  page,
}) => {
  test.setTimeout(90_000);
  const errors: string[] = [];
  page.on("pageerror", (e) => errors.push(e.message));
  const id = suffix();
  const area = `Personal ${id}`;
  const task = `Plan a quiet weekend ${id}`;
  const tag = `Home ${id}`;
  await ready(page);
  await nav(page, "Planning");
  await page.getByText("＋ New area or project", { exact: true }).click();
  await page.getByRole("textbox", { name: "Name", exact: true }).fill(area);
  await page
    .getByRole("button", { name: "Create container", exact: true })
    .click();
  await expect(page.getByRole("complementary")).toBeVisible();
  await page.getByRole("button", { name: "Close details" }).click();
  await page
    .locator(".sidebar-areas")
    .getByRole("link", { name: area, exact: true })
    .click();
  await expect(
    page
      .getByRole("complementary")
      .getByRole("heading", { name: area, exact: true }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Close details" }).click();
  await capture(page, task);
  await nav(page, "Inbox");
  await inspectInbox(page, task);
  const inspector = page.getByRole("complementary");
  await inspector
    .getByRole("combobox", { name: "Container", exact: true })
    .selectOption({ label: `${area} · Active` });
  await inspector.getByRole("button", { name: "Clarify → Backlog" }).click();
  await expect(page.getByRole("complementary")).toHaveCount(0);
  await nav(page, "Planning");
  await expect(row(page, task)).toContainText("Backlog");
  await page
    .getByRole("combobox", { name: "Show", exact: true })
    .selectOption("available");
  await expect(row(page, task)).toHaveCount(0);
  await page
    .getByRole("combobox", { name: "Show", exact: true })
    .selectOption("all");
  await row(page, task).click();
  await inspector
    .getByRole("combobox", { name: "Status", exact: true })
    .selectOption("toDo");
  await inspector.getByRole("button", { name: "Close details" }).click();
  await page
    .getByRole("combobox", { name: "Show", exact: true })
    .selectOption("available");
  await expect(row(page, task)).toBeVisible();
  await expect(
    page.getByRole("button", { name: area, exact: true }),
  ).toBeVisible();
  await nav(page, "Engage");
  await page
    .getByRole("button", { name: "All available", exact: true })
    .click();
  await row(page, task).click();
  await inspector
    .getByRole("combobox", { name: "Priority", exact: true })
    .selectOption("high");
  await inspector.getByLabel("Effort (minutes)").fill("30");
  await inspector
    .getByRole("combobox", { name: "Energy", exact: true })
    .selectOption({ label: "High" });
  await inspector.getByRole("button", { name: "Close details" }).click();
  await row(page, task).click();
  await expect(
    inspector.getByRole("combobox", { name: "Priority", exact: true }),
  ).toHaveValue("high");
  await expect(inspector.getByLabel("Effort (minutes)")).toHaveValue("30");
  await inspector.getByLabel("New tag", { exact: true }).fill(tag);
  await inspector.getByRole("button", { name: "Add tag", exact: true }).click();
  await expect(
    inspector.getByRole("checkbox", { name: tag, exact: true }),
  ).toBeChecked();
  await inspector.getByText(/Why this urgency/).click();
  await expect(inspector.locator(".ledger>div")).toHaveCount(8);
  await page.getByRole("button", { name: "Close details" }).click();
  await nav(page, "Planning");
  await page.getByRole("button", { name: area, exact: true }).click();
  await inspector
    .getByRole("combobox", { name: "Review cadence" })
    .selectOption("monthly");
  await inspector.getByLabel("Next review").fill("2026-01-31T12:00");
  await inspector
    .getByLabel("Checklist · one item per line")
    .fill("Is the outcome still relevant?\nWhat is the next action?");
  await inspector.getByRole("button", { name: "Close details" }).click();
  await nav(page, "Review");
  await page.getByRole("button", { name: /Start review/ }).click();
  await expect(page.locator(".review-session")).toBeVisible();
  while (
    !(await page.locator(".review-session h2").textContent())?.includes(area)
  ) {
    await page.getByRole("button", { name: "Skip for now" }).click();
  }
  await page
    .getByRole("checkbox", { name: "Is the outcome still relevant?" })
    .check();
  await page.getByRole("button", { name: "Mark reviewed & next" }).click();
  await expect(
    page.locator(".review-row").filter({ hasText: area }),
  ).toHaveCount(0);
  await nav(page, "Engage");
  await page
    .getByText("Configure view · filters, sort & grouping", { exact: true })
    .click();
  await page.getByLabel("New preset name").fill(`Focus ${id}`);
  await page.getByRole("button", { name: "Save as new preset" }).click();
  await expect(
    page.getByRole("button", { name: `Focus ${id}`, exact: true }),
  ).toHaveAttribute("aria-pressed", "true");
  await syncNow(page);
  await page.reload();
  await expect(
    page.getByRole("button", { name: `Focus ${id}`, exact: true }),
  ).toHaveAttribute("aria-pressed", "true");
  await page
    .getByRole("button", { name: `Complete ${task}`, exact: true })
    .click();
  await expect(row(page, task)).toHaveCount(0);
  await nav(page, "Planning");
  await expect(row(page, task)).toContainText("Done");
  await page.getByRole("button", { name: area, exact: true }).click();
  await inspector
    .getByRole("button", { name: "Delete area", exact: true })
    .click();
  await expect(page.getByRole("dialog")).toContainText("1 descendants");
  await page
    .getByRole("dialog")
    .getByRole("button", { name: "Confirm delete" })
    .click();
  await expect(row(page, task)).toHaveCount(0);
  await expect(
    page.getByRole("button", { name: area, exact: true }),
  ).toHaveCount(0);
  expect(errors).toEqual([]);
});

test("installed shell reloads offline, keeps writes, and syncs to a second device", async ({
  page,
  context,
  browser,
}) => {
  await ready(page);
  test.skip(
    !(await page.evaluate(() => "serviceWorker" in navigator)),
    "Service workers unavailable",
  );
  await page.evaluate(async () => {
    await navigator.serviceWorker.ready;
  });
  await page.reload();
  await expect(
    page.getByRole("heading", { name: "Engage", exact: true }),
  ).toBeVisible();
  const before = await page.evaluate(async () => {
    const names = await caches.keys();
    return Promise.all(
      names.map(async (name) =>
        (await (await caches.open(name)).keys()).map((r) => r.url),
      ),
    );
  });
  expect(before.flat().some((url) => /\/assets\/.*\.js$/.test(url))).toBe(true);
  expect(before.flat().filter((url) => url.endsWith(".woff2"))).toHaveLength(2);
  expect(before.flat().some((url) => url.endsWith("/icons/logomark.svg"))).toBe(
    true,
  );
  expect(before.flat().some((url) => url.includes("/api/"))).toBe(false);
  await context.setOffline(true);
  await page.reload();
  await page.evaluate(() => document.fonts.ready);
  expect(
    await page.evaluate(
      () =>
        document.fonts.check('13px "Space Grotesk"') &&
        document.fonts.check('14px "Space Mono"'),
    ),
  ).toBe(true);
  await expect(
    page.getByRole("heading", { name: "Engage", exact: true }),
  ).toBeVisible();
  const task = `Offline reflection ${suffix()}`;
  await capture(page, task);
  await nav(page, "Inbox");
  await expect(row(page, task)).toBeVisible();
  await page.reload();
  await expect(row(page, task)).toBeVisible();
  await context.setOffline(false);
  await syncNow(page);
  const second = await browser.newContext({
    baseURL: new URL(page.url()).origin,
  });
  const other = await second.newPage();
  await ready(other);
  await nav(other, "Inbox");
  await expect(row(other, task)).toBeVisible();
  await second.close();
});

test("mobile navigation, capture accessibility, no overflow, and rejection recovery", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await ready(page);
  const task = `Mobile note ${suffix()}`;
  await page
    .getByRole("button", { name: /＋ Capture/ })
    .first()
    .click();
  await page.getByRole("textbox", { name: "What’s on your mind?" }).fill(task);
  await page.getByText("Add details", { exact: true }).click();
  const notes = "Call before Friday.\nAsk about parking.";
  await page.getByRole("textbox", { name: "Notes", exact: true }).fill(notes);
  await page
    .getByRole("textbox", { name: "Notes", exact: true })
    .press("Escape");
  await page
    .getByRole("button", { name: /＋ Capture/ })
    .first()
    .click();
  await page.getByText("Add details", { exact: true }).click();
  await expect(
    page.getByRole("textbox", { name: "Notes", exact: true }),
  ).toHaveValue(notes);
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  ).toBe(true);
  await page.getByLabel("Due date", { exact: true }).fill("2027-01-20T14:30");
  await page
    .getByLabel("Defer until", { exact: true })
    .fill("2027-01-19T09:00");
  await page.getByRole("button", { name: "Add to inbox", exact: true }).click();
  await nav(page, "Inbox");
  await row(page, task).click();
  const inline = page.locator(".inbox-row.expanded");
  await expect(page.getByRole("complementary")).toHaveCount(0);
  await expect(inline.getByLabel("Due date", { exact: true })).toHaveValue(
    "2027-01-20T14:30",
  );
  await expect(
    inline.getByLabel("Available from", { exact: true }),
  ).toHaveValue("2027-01-19T09:00");
  const edited = `${task} edited`;
  await inline.getByLabel("Title", { exact: true }).fill(edited);
  await page.keyboard.press("Escape");
  await expect(row(page, edited)).toBeVisible();
  await row(page, edited).click();
  await inline
    .getByRole("combobox", { name: "Priority", exact: true })
    .selectOption("medium");
  await inline.getByLabel("Title", { exact: true }).press("Enter");
  await expect(row(page, edited)).toBeVisible();
  await row(page, edited).click();
  const clickedAway = `${edited} away`;
  await inline.getByLabel("Title", { exact: true }).fill(clickedAway);
  await page.getByRole("heading", { name: "Inbox", exact: true }).click();
  await expect(row(page, clickedAway)).toBeVisible();
  await inspectInbox(page, clickedAway);
  const inspector = page.getByRole("dialog", { name: "Action details" });
  await expect(inspector).toBeVisible();
  await expect(
    inspector.getByRole("textbox", { name: "Notes", exact: true }),
  ).toHaveValue(notes);
  await inspector
    .getByRole("textbox", { name: "Notes", exact: true })
    .press("ControlOrMeta+End");
  await inspector
    .getByRole("textbox", { name: "Notes", exact: true })
    .pressSequentially(" Updated.");
  await inspector
    .getByRole("textbox", { name: "Notes", exact: true })
    .press("Escape");
  await inspectInbox(page, clickedAway);
  await expect(
    inspector.getByRole("textbox", { name: "Notes", exact: true }),
  ).toHaveValue(notes + " Updated.");
  await expect(inspector.getByLabel("Due date", { exact: true })).toHaveValue(
    "2027-01-20T14:30",
  );
  await expect(
    inspector.getByLabel("Available from", { exact: true }),
  ).toHaveValue("2027-01-19T09:00");
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  ).toBe(true);
  await inspector
    .getByRole("combobox", { name: "Status", exact: true })
    .selectOption("toDo");
  await expect(inspector.getByRole("alert")).toContainText(
    "Choose a project or area",
  );
  await page.getByRole("button", { name: "Close details" }).click();
  await syncNow(page);
  await page.route("**/api/sync/push", async (route) => {
    const body = route.request().postDataJSON();
    await route.fulfill({
      json: {
        accepted: [],
        rejected: body.mutations.map((m: { id: string }) => ({
          id: m.id,
          reason: { kindConflict: {} },
        })),
        cursor: {},
      },
    });
  });
  await capture(page, `Rejected ${suffix()}`);
  await expect(page.getByRole("status")).toContainText("rejected edits");
  await nav(page, "Settings");
  await expect(page.locator(".rejection")).toHaveCount(1);
  await page.locator(".rejection summary").click();
  await expect(page.locator(".rejection pre")).toContainText("createAction");
});

test("mobile inspector is modal and details history preserves its destination", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await ready(page);
  const task = `Modal details ${suffix()}`;
  await capture(page, task);
  await nav(page, "Inbox");
  await inspectInbox(page, task);

  const inspector = page.getByRole("dialog", { name: "Action details" });
  await expect(inspector).toBeVisible();
  await expect(inspector).toBeFocused();
  await expect(page.getByRole("navigation")).toHaveCount(0);
  expect(await inspector.evaluate((dialog) => dialog.matches(":modal"))).toBe(
    true,
  );
  for (let index = 0; index < 20; index++) {
    await page.keyboard.press("Tab");
    expect(
      await inspector.evaluate((dialog) =>
        dialog.contains(document.activeElement),
      ),
    ).toBe(true);
  }
  await page.keyboard.press("Shift+Tab");
  expect(
    await inspector.evaluate((dialog) =>
      dialog.contains(document.activeElement),
    ),
  ).toBe(true);

  const directURL = page.url();
  await page.goBack();
  await expect(inspector).toHaveCount(0);
  await expect(page).toHaveURL(/#inbox$/);
  await page.goForward();
  await expect(inspector).toBeVisible();
  await page.getByRole("button", { name: "Close details" }).click();
  await expect(inspector).toHaveCount(0);
  await expect(row(page, task)).toBeFocused();

  await page.goto(directURL);
  await expect(inspector).toBeVisible();
  await page.goBack();
  await expect(inspector).toHaveCount(0);
  await expect(page).toHaveURL(/#inbox$/);
  await expect(
    page.getByRole("heading", { name: "Inbox", exact: true }),
  ).toBeVisible();

  await page.goForward();
  await expect(inspector).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(inspector).toHaveCount(0);
  await expect(page).toHaveURL(/#inbox$/);

  await page.setViewportSize({ width: 1440, height: 1000 });
  await page.goForward();
  const desktopInspector = page.getByRole("complementary", {
    name: "Action details",
  });
  await expect(desktopInspector).toBeVisible();
  expect(
    await desktopInspector.evaluate((dialog) => dialog.matches(":modal")),
  ).toBe(false);
  const planning = page.getByRole("link", { name: "Planning", exact: true });
  await planning.focus();
  await expect(planning).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(desktopInspector).toHaveCount(0);
});

test("keyboard modal cancellation preserves inspector and conversion preserves tags", async ({
  page,
}) => {
  await ready(page);
  const task = `Conversion ${suffix()}`;
  await page
    .getByRole("button", { name: /＋ Capture/ })
    .first()
    .click();
  await page.getByRole("textbox", { name: "What’s on your mind?" }).fill(task);
  await page.keyboard.press("Meta+Enter");
  await expect(row(page, task)).toBeVisible();
  await inspectInbox(page, task);
  const inspector = page.getByRole("complementary");
  const tag = `Retained ${suffix()}`;
  await inspector.getByLabel("New tag", { exact: true }).fill(tag);
  await inspector.getByRole("button", { name: "Add tag", exact: true }).click();
  const convert = inspector.getByRole("button", { name: "Convert to project" });
  await convert.focus();
  await page.keyboard.press("Enter");
  await expect(page.getByRole("dialog")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(inspector).toBeVisible();
  await expect(convert).toBeFocused();
  await page.keyboard.press("Enter");
  await page
    .getByRole("dialog")
    .getByRole("button", { name: "Confirm" })
    .click();
  await nav(page, "Planning");
  await page.getByRole("button", { name: task, exact: true }).click();
  await inspector.getByRole("button", { name: "Convert to action" }).click();
  await page
    .getByRole("dialog")
    .getByRole("button", { name: "Confirm" })
    .click();
  await nav(page, "Inbox");
  await inspectInbox(page, task);
  await expect(
    inspector.getByRole("checkbox", { name: tag, exact: true }),
  ).toBeChecked();
  await inspector.getByRole("button", { name: "Delete action" }).click();
  await page
    .getByRole("dialog")
    .getByRole("button", { name: "Confirm" })
    .click();
  await expect(row(page, task)).toHaveCount(0);
});

test("same-device offline tabs retain concurrent captures and share target requires confirmation", async ({
  page,
  context,
}) => {
  await ready(page);
  await page.evaluate(async () => {
    await navigator.serviceWorker.ready;
  });
  const other = await context.newPage();
  await ready(other);
  await context.setOffline(true);
  const first = `Tab one ${suffix()}`;
  const second = `Tab two ${suffix()}`;
  await Promise.all([capture(page, first), capture(other, second)]);
  await Promise.all([nav(page, "Inbox"), nav(other, "Inbox")]);
  for (const tab of [page, other]) {
    await expect(row(tab, first)).toBeVisible();
    await expect(row(tab, second)).toBeVisible();
  }
  await context.setOffline(false);
  await syncNow(page);
  const shared = `Shared ${suffix()}`;
  await other.goto("/?text=Body%20without%20a%20title");
  await expect(
    other.getByRole("textbox", { name: "What’s on your mind?" }),
  ).toHaveValue("");
  await other.getByText("Add details", { exact: true }).click();
  await expect(
    other.getByRole("textbox", { name: "Notes", exact: true }),
  ).toHaveValue("Body without a title");
  await other.goto(
    `/?title=${encodeURIComponent(shared)}&text=${encodeURIComponent("Read <b>later</b> javascript:alert(1)")}&url=https%3A%2F%2Fexample.com`,
  );
  await expect(other.locator(".inline-capture")).toBeVisible();
  await expect(
    other.getByRole("textbox", { name: "What’s on your mind?" }),
  ).toHaveValue(shared);
  await other.getByText("Add details", { exact: true }).click();
  await expect(
    other.getByRole("textbox", { name: "Notes", exact: true }),
  ).toHaveValue("Read <b>later</b> javascript:alert(1)\nhttps://example.com");
  await other
    .getByRole("button", { name: "Add to inbox", exact: true })
    .click();
  await nav(other, "Inbox");
  await expect(row(other, shared)).toBeVisible();
  await expect(row(other, shared).locator("strong")).toHaveText(shared);
  await inspectInbox(other, shared);
  const preview = other.getByLabel("Notes preview");
  await expect(preview).toContainText(
    "Read <b>later</b> javascript:alert(1)\nhttps://example.com",
  );
  await expect(preview.locator("b")).toHaveCount(0);
  await expect(preview.getByRole("link")).toHaveAttribute(
    "href",
    "https://example.com",
  );
  await expect(preview.getByRole("link")).toHaveCount(1);
  await other.getByRole("button", { name: "Close details" }).click();
  await other.reload();
  await expect(other.locator(".inline-capture")).toHaveCount(0);
  await other.close();
});

test("backup import previews and explicitly replaces local data", async ({
  page,
}) => {
  await ready(page);
  await page.route("**/api/sync/**", (route) => route.fulfill({ status: 500 }));
  const retained = `Backup retained ${suffix()}`;
  const replaced = `Backup replaced ${suffix()}`;
  await capture(page, retained);
  const snapshot = await page.evaluate(
    () =>
      new Promise<unknown>((resolve, reject) => {
        const request = indexedDB.open("whatdo", 1);
        request.onsuccess = () => {
          const database = request.result;
          const tx = database.transaction("workspace", "readonly");
          const read = tx.objectStore("workspace").get("current");
          read.onsuccess = () => resolve(read.result);
          read.onerror = () => reject(read.error);
        };
        request.onerror = () => reject(request.error);
      }),
  );
  await capture(page, replaced);
  await nav(page, "Settings");
  const input = page.getByLabel("Import local backup");

  await input.setInputFiles({
    name: "broken.json",
    mimeType: "application/json",
    buffer: Buffer.from('{"formatVersion":'),
  });
  await expect(page.getByText("Could not read this backup.")).toContainText(
    "Local data is unchanged",
  );

  await input.setInputFiles({
    name: "backup.json",
    mimeType: "application/json",
    buffer: Buffer.from(
      JSON.stringify({
        exportedAt: "2026-09-15T12:00:00.000Z",
        snapshot,
      }),
    ),
  });
  const dialog = page.getByRole("dialog", { name: "Import local backup" });
  await expect(dialog).toContainText("format 1");
  await expect(dialog).toContainText("already contains data");
  await Promise.all([
    page.waitForEvent("load"),
    dialog.getByRole("button", { name: "Replace local workspace" }).click(),
  ]);

  await expect(
    page.getByRole("heading", { name: "Settings", exact: true }),
  ).toBeVisible();
  await nav(page, "Inbox");
  await expect(row(page, retained)).toBeVisible();
  await expect(row(page, replaced)).toHaveCount(0);
});

test("relationship editing rejects cycles and deletion cleans the peer", async ({
  page,
}) => {
  await ready(page);
  const first = `Blocker ${suffix()}`;
  const second = `Blocked ${suffix()}`;
  await capture(page, first);
  await capture(page, second);
  await nav(page, "Inbox");
  await inspectInbox(page, first);
  const inspector = page.getByRole("complementary");
  await inspector.getByText("Relationships", { exact: true }).click();
  await inspector
    .getByRole("combobox", { name: "Target", exact: true })
    .selectOption({ label: `Action · ${second}` });
  await inspector.getByRole("button", { name: "Add relationship" }).click();
  await expect(
    inspector.getByRole("button", { name: `Blocks ${second}`, exact: true }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Close details" }).click();
  await inspectInbox(page, second);
  await inspector.getByText("Relationships", { exact: true }).click();
  await inspector
    .getByRole("combobox", { name: "Target", exact: true })
    .selectOption({ label: `Action · ${first}` });
  await inspector.getByRole("button", { name: "Add relationship" }).click();
  await expect(inspector.getByRole("alert")).toContainText("dependency cycle");
  await page.getByRole("button", { name: "Close details" }).click();
  await inspectInbox(page, first);
  await inspector
    .getByRole("button", { name: "Delete action", exact: true })
    .click();
  await page
    .getByRole("dialog")
    .getByRole("button", { name: "Confirm delete" })
    .click();
  await inspectInbox(page, second);
  await inspector.getByText("Relationships", { exact: true }).click();
  await expect(
    inspector.getByRole("button", { name: "Remove relationship" }),
  ).toHaveCount(0);
});
