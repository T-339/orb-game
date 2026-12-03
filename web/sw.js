// Orb service worker: shows "you lost the game" notifications.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

// Keeps a copy of the game's own files so coming back to the app never lands on a blank page: always try the
// network first (so updates arrive), but if it's slow or down, use the copy from last time.
const CACHE = 'spamly-v1';
self.addEventListener('fetch', e => {
  const r = e.request, u = new URL(r.url);
  if (r.method !== 'GET' || u.origin !== location.origin) return;
  e.respondWith((async () => {
    const c = await caches.open(CACHE);
    const key = r.mode === 'navigate' ? new Request(new URL('./', location.href).href) : new Request(u.origin + u.pathname);
    try {
      const net = await Promise.race([fetch(r), new Promise((_, no) => setTimeout(() => no(new Error('slow')), r.mode === 'navigate' ? 7000 : 10000))]);
      if (net && net.ok) c.put(key, net.clone()).catch(() => {});
      return net;
    } catch (err) {
      const hit = await c.match(key);
      if (hit) return hit;
      throw err;
    }
  })());
});
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data.json(); } catch (_) { d = { title: 'Spamly Wars', body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.title || 'Spamly Wars', {
    body: d.body || '', tag: 'orb-' + (d.tag || 'news'), renotify: true, icon: 'icon-192.png', badge: 'icon-192.png'
  }));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  e.waitUntil(clients.matchAll({ type: 'window', includeUncontrolled: true }).then(ws => {
    for (const w of ws) if ('focus' in w) return w.focus();
    return clients.openWindow('./');
  }));
});
