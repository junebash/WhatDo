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

test("native workflow: capture, clarify, fields, tags, review, presets, complete", async ({
  page,
}) => {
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
  await capture(page, task);
  await nav(page, "Inbox");
  await row(page, task).click();
  const inspector = page.getByRole("complementary");
  await inspector
    .getByRole("combobox", { name: "Container", exact: true })
    .selectOption({ label: `${area} · Active` });
  await inspector.getByRole("button", { name: "Clarify → To do" }).click();
  await expect(page.getByRole("complementary")).toHaveCount(0);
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
  await inspector.getByRole("button", { name: "Save changes" }).click();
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
  await inspector.getByRole("button", { name: "Save changes" }).click();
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
  expect(before.flat().some((url) => url.includes("/api/"))).toBe(false);
  await context.setOffline(true);
  await page.reload();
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
  await capture(page, task);
  await nav(page, "Inbox");
  await row(page, task).click();
  const inspector = page.getByRole("complementary");
  await expect(inspector).toBeVisible();
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  ).toBe(true);
  await inspector
    .getByRole("combobox", { name: "Status", exact: true })
    .selectOption("toDo");
  await inspector.getByRole("button", { name: "Save changes" }).click();
  await expect(inspector.getByRole("alert")).toContainText(
    "Choose a project or area",
  );
  await page.getByRole("button", { name: "Close details" }).click();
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
