import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { runInNewContext } from "node:vm";

const origin = "https://food-street.example.com";
const uuid = "4f5d1ba2-a7e9-4e71-9a37-325db17dcdcf";
const nextOwner = "91460994-b6c5-4616-bbaa-b31f82020095";
const code = readFileSync(new URL("../public/firebase-messaging-sw.js", import.meta.url), "utf8");

function loadWorker() {
  const handlers = new Map();
  const shown = [];
  const opened = [];
  let receiveInBackground;
  let owner = uuid;
  const self = {
    location: { origin, search: "?apiKey=test&appId=test&messagingSenderId=test&projectId=test" },
    addEventListener: (name, handler) => handlers.set(name, handler),
    caches: {
      match: async (path, { cacheName }) => {
        assert.equal(path, "/__food-street-push-owner");
        assert.equal(cacheName, "food-street-push-consent-v1");
        const current = owner;
        return current ? { text: async () => current } : undefined;
      },
    },
    registration: {
      getNotifications: async ({ tag }) => shown.filter((entry) => entry.tag === tag),
      showNotification: async (title, options) => shown.push({ title, ...options }),
    },
    clients: { openWindow: async (link) => opened.push(link) },
  };
  const firebase = {
    initializeApp() {},
    messaging: () => ({ onBackgroundMessage: (handler) => { receiveInBackground = handler; } }),
  };
  runInNewContext(code, { self, firebase, importScripts() {}, URL, URLSearchParams });

  function fire(name, event) {
    let pending;
    handlers.get(name)({ ...event, waitUntil: (promise) => { pending = promise; } });
    return pending;
  }

  const foreground = (payload) =>
    fire("message", { data: { type: "food-street-browser-push", payload } });
  const background = (data) => receiveInBackground({ data });
  const click = (data) =>
    fire("notificationclick", { notification: { data, close() {} }, stopImmediatePropagation() {} });

  return { shown, opened, foreground, background, click, setOwner: (id) => { owner = id; } };
}

test("deduplicates the same event from foreground and background and opens the specific round", async () => {
  const { foreground, background, click, shown, opened } = loadWorker();
  const destination = "/app?group=" + uuid;
  const payload = { notification_id: uuid, recipient_id: uuid, title: "Đợt đặt món đã chốt", destination };
  await Promise.all([foreground(payload), background(payload)]);
  assert.equal(shown.length, 1);
  assert.equal(shown[0].title, payload.title);
  await click(shown[0].data);
  assert.deepEqual(opened, [origin + destination]);
});

test("opens only approved destinations and ignores arbitrary links", async () => {
  for (const destination of ["/app", "/app?tab=fund", "/admin?tab=groups", "/admin?tab=groups&group=" + uuid]) {
    const { background, click, shown, opened } = loadWorker();
    await background({ notification_id: uuid, recipient_id: uuid, destination });
    assert.equal(shown.length, 1);
    await click(shown[0].data);
    assert.deepEqual(opened, [new URL(destination, origin).href]);
  }

  const { background, click, shown, opened } = loadWorker();
  for (const destination of ["//example.org", "https://pancakework.vn/", "/app?group=invalid", "/admin?tab=settings"]) {
    await background({ notification_id: uuid, recipient_id: uuid, destination });
    await click({ foodStreetDestination: destination, recipientId: uuid });
  }
  assert.equal(shown.length, 0);
  assert.equal(opened.length, 0);
});

test("logout and account switch block an old user's foreground, background and click", async () => {
  const { foreground, background, click, shown, opened, setOwner } = loadWorker();
  const payload = { notification_id: uuid, recipient_id: uuid, destination: "/admin?tab=groups" };
  await background(payload);
  assert.equal(shown.length, 1);

  setOwner(null);
  await background({ ...payload, notification_id: nextOwner });
  await click(shown[0].data);

  setOwner(nextOwner);
  await foreground({ ...payload, notification_id: nextOwner });
  await background({ ...payload, notification_id: nextOwner });
  await click(shown[0].data);
  assert.equal(shown.length, 1);
  assert.deepEqual(opened, []);

  await background({ notification_id: nextOwner, recipient_id: nextOwner, destination: "/app" });
  assert.equal(shown.length, 2);
  await click(shown[1].data);
  assert.deepEqual(opened, [origin + "/app"]);
});
