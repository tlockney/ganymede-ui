// device.calendar over a fake transport: what crosses the wire, and how
// replies are read.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createDevice, DeviceError, type DeviceTransport, SUPPORT } from "../src/mod.ts";
import { REMOTE_METHODS } from "../src/comm.ts";

const METHODS = [
  "calendar.authorizationStatus",
  "calendar.requestAuthorization",
  "calendar.calendars",
  "calendar.events",
  "calendar.add",
  "calendar.update",
  "calendar.delete",
];

function host(answers: Record<string, (params: Record<string, unknown>) => unknown>) {
  const sent: { method: string; params: Record<string, unknown> }[] = [];
  const transport: DeviceTransport = {
    async call(method, params) {
      sent.push({ method, params });
      const answer = answers[method];
      if (!answer) throw new DeviceError("unavailable", `no ${method}`);
      return answer(params);
    },
  };
  return { device: createDevice(transport, { platform: "macos", appVersion: "", capabilities: METHODS }), sent };
}

const isCode = (code: string) => (err: unknown) => err instanceof DeviceError && err.code === code;
const STANDUP = {
  id: "e1",
  title: "Standup",
  start: "2026-12-01T17:00:00.000Z",
  end: "2026-12-01T17:30:00.000Z",
  allDay: false,
  calendar: "work",
  location: "Room 4",
  notes: "Daily check-in",
  url: "https://example.com/standup",
};

test("authorization trio uses the calendar namespace", async () => {
  let status = "notDetermined";
  const { device, sent } = host({
    "calendar.authorizationStatus": () => status,
    "calendar.requestAuthorization": () => (status = "authorized"),
  });
  assert.equal(await device.calendar.authorizationStatus(), "notDetermined");
  assert.equal(await device.calendar.isAuthorized(), false);
  assert.equal(await device.calendar.requestAuthorization(), "authorized");
  assert.equal(await device.calendar.isAuthorized(), true);
  assert.deepEqual(
    sent.map((m) => m.method),
    ["calendar.authorizationStatus", "calendar.authorizationStatus", "calendar.requestAuthorization", "calendar.authorizationStatus"],
  );
});

test("calendars reads event calendars, keeping known fields of the right types", async () => {
  const { device } = host({
    "calendar.calendars": () => [
      { id: "work", title: "Work", color: "#1E88E5", readOnly: false, source: "iCloud", isDefault: true, extra: 1 },
      { id: "hols", title: "Holidays", color: "", readOnly: true, source: 3 },
    ],
  });
  assert.deepEqual(await device.calendar.calendars(), [
    { id: "work", title: "Work", color: "#1E88E5", readOnly: false, source: "iCloud", isDefault: true },
    { id: "hols", title: "Holidays", readOnly: true, isDefault: false },
  ]);
});

test("events sends ISO range, Date range, calendar filter and limit, and tidies replies", async () => {
  const { device, sent } = host({
    "calendar.events": () => [{ ...STANDUP, extra: "drop", notes: 42, location: "" }],
  });
  const start = new Date(Date.UTC(2026, 11, 1, 0, 0));
  const end = new Date(Date.UTC(2026, 11, 2, 0, 0));
  assert.deepEqual(await device.calendar.events({ start, end, calendar: "work", limit: 50 }), [
    {
      id: "e1",
      title: "Standup",
      start: "2026-12-01T17:00:00.000Z",
      end: "2026-12-01T17:30:00.000Z",
      allDay: false,
      calendar: "work",
      url: "https://example.com/standup",
    },
  ]);
  // Equal start and end is allowed (point-in-time range)
  await device.calendar.events({ start: "2026-12-01T09:00:00-08:00", end: "2026-12-01T09:00:00-08:00" });
  assert.deepEqual(
    sent.map((m) => m.params),
    [
      { start: "2026-12-01T00:00:00.000Z", end: "2026-12-02T00:00:00.000Z", calendar: "work", limit: 50 },
      { start: "2026-12-01T09:00:00-08:00", end: "2026-12-01T09:00:00-08:00" },
    ],
  );
});

test("add sends the event (Date values as ISO 8601) and returns the saved event", async () => {
  const { device, sent } = host({ "calendar.add": () => STANDUP });
  const created = await device.calendar.add({
    title: "Standup",
    start: new Date(Date.UTC(2026, 11, 1, 17, 0)),
    end: new Date(Date.UTC(2026, 11, 1, 17, 30)),
    allDay: false,
    calendar: "work",
    location: "Room 4",
    notes: "Daily check-in",
    url: "https://example.com/standup",
  });
  assert.deepEqual(created, STANDUP);
  assert.deepEqual(sent[0]!.params, {
    event: {
      title: "Standup",
      start: "2026-12-01T17:00:00.000Z",
      end: "2026-12-01T17:30:00.000Z",
      allDay: false,
      calendar: "work",
      location: "Room 4",
      notes: "Daily check-in",
      url: "https://example.com/standup",
    },
  });
});

test("update sends only specified fields, preserving nulls to clear optional fields", async () => {
  const updatedReply = { ...STANDUP, title: "Weekly sync" };
  delete (updatedReply as Partial<typeof STANDUP>).location;
  delete (updatedReply as Partial<typeof STANDUP>).url;
  const { device, sent } = host({ "calendar.update": () => updatedReply });
  const result = await device.calendar.update("e1", {
    title: "Weekly sync",
    start: new Date(Date.UTC(2026, 11, 1, 18, 0)),
    end: "2026-12-01T18:30:00Z",
    location: null,
    notes: null,
    url: null,
  });
  assert.deepEqual(result, updatedReply);
  assert.deepEqual(sent[0]!.params, {
    id: "e1",
    patch: {
      title: "Weekly sync",
      start: "2026-12-01T18:00:00.000Z",
      end: "2026-12-01T18:30:00Z",
      location: null,
      notes: null,
      url: null,
    },
  });
});

test("delete sends the id and answers whether there was an event", async () => {
  const { device, sent } = host({ "calendar.delete": ({ id }) => id === "e1" });
  assert.equal(await device.calendar.delete("e1"), true);
  assert.equal(await device.calendar.delete("missing"), false);
  assert.deepEqual(
    sent.map((m) => m.params),
    [{ id: "e1" }, { id: "missing" }],
  );
});

test("bad arguments fail before asking the host", async () => {
  const { device, sent } = host({});
  // events()
  await assert.rejects(device.calendar.events(null as unknown as { start: string; end: string }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "tomorrow", end: "2026-12-02T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01", end: "2026-12-02T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-02-30T00:00:00Z", end: "2026-03-05T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01T25:00:00Z", end: "2026-12-02T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01T09:00:00+25:00", end: "2026-12-02T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01T09:00:00Z extra", end: "2026-12-02T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: new Date("x"), end: "2026-12-02T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-02T00:00:00Z", end: "2026-12-01T00:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01T00:00:00Z", end: "2026-12-02T00:00:00Z", calendar: "" }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01T00:00:00Z", end: "2026-12-02T00:00:00Z", limit: 0 }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01T00:00:00Z", end: "2026-12-02T00:00:00Z", limit: 1.5 }), isCode("failed"));
  await assert.rejects(device.calendar.events({ start: "2026-12-01T00:00:00Z", end: "2026-12-02T00:00:00Z", limit: 1001 }), isCode("failed"));
  // add()
  await assert.rejects(device.calendar.add(null as unknown as { title: string; start: string; end: string }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "  ", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "a", start: "2026-12-01T10:00:00Z", end: "2026-12-01T09:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "a", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z", allDay: "yes" as unknown as boolean }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "a", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z", calendar: "" }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "a", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z", url: "" }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "a", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z", url: "javascript:alert(1)" }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "a", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z", url: "file:///etc/passwd" }), isCode("failed"));
  await assert.rejects(device.calendar.add({ title: "a", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z", url: "https://example.com/a b" }), isCode("failed"));
  // update()
  await assert.rejects(device.calendar.update("", { title: "a" }), isCode("failed"));
  await assert.rejects(device.calendar.update("e1", null as unknown as { title: string }), isCode("failed"));
  await assert.rejects(device.calendar.update("e1", { title: " " }), isCode("failed"));
  await assert.rejects(device.calendar.update("e1", { title: null as unknown as string }), isCode("failed"));
  await assert.rejects(device.calendar.update("e1", { start: "2026-12-01T11:00:00Z", end: "2026-12-01T10:00:00Z" }), isCode("failed"));
  await assert.rejects(device.calendar.update("e1", { url: "ftp://example.com" }), isCode("failed"));
  await assert.rejects(device.calendar.update("e1", { url: "" }), isCode("failed"));
  await assert.rejects(device.calendar.update("e1", { calendar: "" }), isCode("failed"));
  // delete()
  await assert.rejects(device.calendar.delete(""), isCode("failed"));
  await assert.rejects(device.calendar.delete(1 as unknown as string), isCode("failed"));
  assert.equal(sent.length, 0);
});

test("malformed replies fail", async () => {
  await assert.rejects(host({ "calendar.calendars": () => [{ id: "w", title: "Work" }] }).device.calendar.calendars(), isCode("failed"));
  await assert.rejects(
    host({ "calendar.events": () => [{ id: "e1", title: "a", start: "2026-12-01T00:00:00Z" }] }).device.calendar.events({
      start: "2026-12-01T00:00:00Z",
      end: "2026-12-02T00:00:00Z",
    }),
    isCode("failed"),
  );
  await assert.rejects(
    host({ "calendar.add": () => "e1" }).device.calendar.add({ title: "a", start: "2026-12-01T09:00:00Z", end: "2026-12-01T10:00:00Z" }),
    isCode("failed"),
  );
  await assert.rejects(host({ "calendar.update": () => null }).device.calendar.update("e1", { title: "b" }), isCode("failed"));
  await assert.rejects(host({ "calendar.delete": () => "yes" }).device.calendar.delete("e1"), isCode("failed"));
});

test("calendar methods are on-device only and never in REMOTE_METHODS", () => {
  for (const method of ["calendar.calendars", "calendar.events", "calendar.add", "calendar.update", "calendar.delete"] as const) {
    assert.equal(SUPPORT[method].onDevice, "yes");
    assert.equal(SUPPORT[method].remote, "no");
    assert.equal(SUPPORT[method].browser, "no");
    assert.equal(SUPPORT[method].permission, "calendar");
    assert.equal(REMOTE_METHODS.has(method), false);
  }
});
