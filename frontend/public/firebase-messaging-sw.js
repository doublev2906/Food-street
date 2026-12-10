/* global firebase, importScripts */

const uuid = "[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}";
const notificationId = new RegExp(`^${uuid}$`, "i");
const groupDestination = new RegExp(`^/app\\?group=${uuid}$`, "i");
const adminGroupDestination = new RegExp(`^/admin\\?tab=groups&group=${uuid}$`, "i");
// This browser-local approval is shared with the app, including while offline.
const consentCache = "food-street-push-consent-v1";
const consentPath = "/__food-street-push-owner";
const pending = new Set();

function destinationUrl(path) {
  if (typeof path !== "string") return null;
  if (path === "/app" || path === "/app?tab=fund" || groupDestination.test(path) ||
      path === "/admin?tab=groups" || adminGroupDestination.test(path)) {
    return new URL(path, self.location.origin).href;
  }
  return null;
}

async function isApprovedRecipient(id) {
  if (typeof id !== "string" || !notificationId.test(id)) return false;
  try {
    const approval = await self.caches.match(consentPath, { cacheName: consentCache });
    return (await approval?.text()) === id;
  } catch {
    return false;
  }
}

async function showFoodStreetNotification(data) {
  const id = data?.notification_id;
  if (typeof id !== "string" || !notificationId.test(id) || !destinationUrl(data.destination)) return;

  const tag = `food-street-${id}`;
  if (pending.has(tag)) return;
  pending.add(tag);
  try {
    if ((await self.registration.getNotifications({ tag })).length) return;
    if (!(await isApprovedRecipient(data.recipient_id))) return;
    await self.registration.showNotification(data.title || "Food Street", {
      body: data.body,
      tag,
      data: { foodStreetDestination: data.destination, recipientId: data.recipient_id },
    });
    if (!(await isApprovedRecipient(data.recipient_id))) {
      (await self.registration.getNotifications({ tag })).forEach((notification) => notification.close());
    }
  } finally {
    pending.delete(tag);
  }
}

// Handle clicks ourselves so an existing Food Street tab doesn't swallow the deep link.
self.addEventListener("notificationclick", (event) => {
  const { foodStreetDestination, recipientId } = event.notification.data ?? {};
  const url = destinationUrl(foodStreetDestination);
  if (!url) return;

  event.stopImmediatePropagation();
  event.notification.close();
  event.waitUntil(isApprovedRecipient(recipientId).then((approved) => {
    if (approved) return self.clients.openWindow(url);
  }));
});

// Firebase forwards pushes to window clients when any Food Street tab is visible.
self.addEventListener("message", (event) => {
  if (event.data?.type === "food-street-browser-push") {
    event.waitUntil(showFoodStreetNotification(event.data.payload));
  }
});

const options = new URLSearchParams(self.location.search);
const config = Object.fromEntries(
  ["apiKey", "appId", "messagingSenderId", "projectId"].map((name) => [name, options.get(name)]),
);

if (Object.values(config).every(Boolean)) {
  importScripts(
    "https://www.gstatic.com/firebasejs/13.5.0/firebase-app-compat.js",
    "https://www.gstatic.com/firebasejs/13.5.0/firebase-messaging-compat.js",
  );
  firebase.initializeApp(config);
  firebase.messaging().onBackgroundMessage(({ data }) => showFoodStreetNotification(data));
}
