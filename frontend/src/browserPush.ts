import { api, tokenStore } from "./api";

const KEY = "fs_browser_push";
const CHANGED = "food-street-browser-push-changed";
const PUSH_SCOPE = "/firebase-cloud-messaging-push-scope";
// Also read by the service worker when there are no app tabs open.
const CONSENT_CACHE = "food-street-push-consent-v1";
const CONSENT_PATH = "/__food-street-push-owner";
const firebaseKeys = ["apiKey", "appId", "messagingSenderId", "projectId"] as const;

function loadConfig() {
  try {
    const source = JSON.parse(import.meta.env.VITE_FIREBASE_CONFIG || "{}");
    if (!firebaseKeys.every((key) => typeof source?.[key] === "string" && source[key])) return null;
    return Object.fromEntries(firebaseKeys.map((key) => [key, source[key] as string]));
  } catch {
    return null;
  }
}

const config = loadConfig();
const vapidKey = import.meta.env.VITE_FIREBASE_VAPID_KEY?.trim();

export function browserPushAvailable() {
  return Boolean(config && vapidKey && window.isSecureContext &&
    "Notification" in window && "serviceWorker" in navigator && "PushManager" in window &&
    "caches" in window);
}

type Registration = { userId: string; token: string };

export function savedBrowserPush(): Registration | null {
  try {
    const value = JSON.parse(localStorage.getItem(KEY) || "null");
    return typeof value?.userId === "string" && typeof value?.token === "string" ? value : null;
  } catch {
    return null;
  }
}

export function onBrowserPushChanged(listener: () => void) {
  const onStorage = (event: StorageEvent) => {
    if (event.key === KEY || event.key === null) listener();
  };
  window.addEventListener(CHANGED, listener);
  window.addEventListener("storage", onStorage);
  return () => {
    window.removeEventListener(CHANGED, listener);
    window.removeEventListener("storage", onStorage);
  };
}

function waitForActivation(registration: ServiceWorkerRegistration) {
  if (registration.active?.state === "activated") return Promise.resolve();
  const worker = registration.active ?? registration.installing ?? registration.waiting;
  if (!worker) return Promise.reject(new Error("Không khởi động được thông báo Chrome."));

  return new Promise<void>((resolve, reject) => {
    const observed = worker;
    const timer = window.setTimeout(() => finish(new Error("Chrome chưa khởi động được thông báo.")), 10_000);

    function finish(error?: Error) {
      window.clearTimeout(timer);
      observed.removeEventListener("statechange", check);
      if (error) reject(error);
      else resolve();
    }
    function check() {
      if (observed.state === "activated") finish();
      if (observed.state === "redundant") finish(new Error("Chrome không tải được thông báo."));
    }
    worker.addEventListener("statechange", check);
    check();
  });
}

async function initialize() {
  if (!config || !vapidKey) throw new Error("Thông báo Chrome chưa được cấu hình.");

  const [app, sdk] = await Promise.all([import("firebase/app"), import("firebase/messaging")]);
  if (!(await sdk.isSupported())) throw new Error("Trình duyệt này không hỗ trợ thông báo.");

  const query = new URLSearchParams(config);
  const registration = await navigator.serviceWorker.register(
    `/firebase-messaging-sw.js?${query}`,
    { scope: PUSH_SCOPE },
  );
  await waitForActivation(registration);
  const messaging = sdk.getMessaging(app.getApps()[0] ?? app.initializeApp(config));
  return { messaging, registration, sdk };
}

let firebaseClient: ReturnType<typeof initialize> | undefined;
function client() {
  return (firebaseClient ??= initialize().catch((error: unknown) => {
    firebaseClient = undefined;
    throw error;
  }));
}

let pendingUpdate = Promise.resolve();
let accountRevision = 0;
function updateSubscription(update: () => Promise<void>) {
  const result = pendingUpdate.then(update);
  pendingUpdate = result.catch(() => {});
  return result;
}

function saveSubscription(subscription: Registration | null) {
  if (subscription) localStorage.setItem(KEY, JSON.stringify(subscription));
  else localStorage.removeItem(KEY);
  window.dispatchEvent(new Event(CHANGED));
}

async function clearBrowserConsent(onlyFor?: string) {
  if (!("caches" in window)) return;
  if (onlyFor) {
    const cache = await caches.open(CONSENT_CACHE);
    const approval = await cache.match(CONSENT_PATH);
    if ((await approval?.text()) === onlyFor) await cache.delete(CONSENT_PATH);
  } else {
    await caches.delete(CONSENT_CACHE);
  }

  const registration = await navigator.serviceWorker.getRegistration(PUSH_SCOPE);
  const notifications = await registration?.getNotifications();
  notifications?.filter((notification) =>
    notification.tag.startsWith("food-street-") &&
    (!onlyFor || notification.data?.recipientId === onlyFor),
  ).forEach((notification) => notification.close());
}

export async function syncBrowserPushAccount(nextUserId: string | null) {
  const previous = savedBrowserPush();
  if (nextUserId && previous?.userId === nextUserId) return;

  accountRevision++;
  if (previous) saveSubscription(null);
  const session = tokenStore.get();
  if (previous && session) {
    void updateSubscription(() => api.unsubscribeBrowserPush(previous.token, session)).catch(() => {});
  }
  // Do not wait for the network. Revocation must work even on an offline logout.
  await clearBrowserConsent().catch(() => {});
}

async function allowBrowserPush(userId: string, token: string, session: string, revision: number) {
  const current = () => accountRevision === revision && tokenStore.get() === session;
  const sessionChanged = () => new Error("Phiên đăng nhập đã đổi. Hãy thử lại.");
  if (!current()) throw sessionChanged();

  await api.subscribeBrowserPush(token, session);
  try {
    if (current()) {
      const cache = await caches.open(CONSENT_CACHE);
      if (current()) await cache.put(CONSENT_PATH, new Response(userId));
    }
    if (!current()) throw sessionChanged();
    saveSubscription({ userId, token });
  } catch (error) {
    await clearBrowserConsent(userId).catch(() => {});
    await api.unsubscribeBrowserPush(token, session).catch(() => {});
    throw error;
  }
}

export async function subscribeBrowserPush(userId: string) {
  const session = tokenStore.get();
  const revision = accountRevision;
  const permission = await Notification.requestPermission();
  if (permission !== "granted") throw new Error("Bạn chưa cho phép Chrome hiện thông báo.");

  return updateSubscription(async () => {
    const { messaging, registration, sdk } = await client();
    const token = await sdk.getToken(messaging, { vapidKey, serviceWorkerRegistration: registration });
    if (!token) throw new Error("Không lấy được mã thông báo từ Firebase.");
    if (!session) throw new Error("Bạn cần đăng nhập để bật thông báo.");
    await allowBrowserPush(userId, token, session, revision);
  });
}

export function refreshBrowserPush(userId: string) {
  const session = tokenStore.get();
  const revision = accountRevision;
  return updateSubscription(async () => {
    const previous = savedBrowserPush();
    if (previous?.userId !== userId || Notification.permission !== "granted") return;
    const { messaging, registration, sdk } = await client();
    const token = await sdk.getToken(messaging, { vapidKey, serviceWorkerRegistration: registration });
    if (!token || !session || session !== tokenStore.get() || revision !== accountRevision) return;
    if (token !== previous.token) {
      await allowBrowserPush(userId, token, session, revision);
      await api.unsubscribeBrowserPush(previous.token, session).catch(() => {});
    } else {
      const approval = await caches.match(CONSENT_PATH, { cacheName: CONSENT_CACHE });
      if ((await approval?.text()) !== userId) {
        await allowBrowserPush(userId, token, session, revision);
      }
    }
  });
}

export async function unsubscribeBrowserPush(userId: string) {
  if (savedBrowserPush()?.userId === userId) await syncBrowserPushAccount(null);
}

export function watchBrowserPush() {
  let stop: (() => void) | undefined;
  let generation = 0;

  function sync() {
    const current = ++generation;
    stop?.();
    stop = undefined;
    if (!savedBrowserPush() || Notification.permission !== "granted") return;
    void client().then(({ messaging, registration, sdk }) => {
      if (generation !== current) return;
      stop = sdk.onMessage(messaging, ({ data }) => {
        if (data?.recipient_id && data.recipient_id === savedBrowserPush()?.userId) {
          registration.active?.postMessage({ type: "food-street-browser-push", payload: data });
        }
      });
    }).catch(() => {});
  }

  const unwatch = onBrowserPushChanged(sync);
  sync();
  return () => {
    generation++;
    stop?.();
    unwatch();
  };
}
