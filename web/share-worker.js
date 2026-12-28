self.addEventListener("activate", event => event.waitUntil(self.clients.claim()));
// Share only to the local composer. Never cache authenticated API responses.
self.addEventListener('fetch', event => {
  const url = new URL(event.request.url);
  if (url.origin !== self.location.origin || url.pathname !== '/share' ||
      event.request.method !== 'POST') return;
  event.respondWith((async () => {
    const form = await event.request.formData();
    const parts = ['title', 'text', 'url'].map(key => form.get(key))
      .filter(value => typeof value === 'string' && value.trim());
    const text = [...new Set(parts)].join('\n');
    if (new TextEncoder().encode(text).length > 16384) {
      return new Response('分享内容超过 16 KiB', {status: 413, headers: {'content-type':'text/plain;charset=utf-8'}});
    }
    const target = new URL('/', self.location.origin);
    target.hash = 'share=' + encodeURIComponent(text);
    return Response.redirect(target, 303);
  })());
});

self.addEventListener('notificationclick', event => {
  if (event.notification.tag !== 'funfleet-activity') return;
  event.notification.close();
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({type:'window'});
    const page = windows.find(client => new URL(client.url).pathname === '/');
    if (page) await page.focus();
    else await self.clients.openWindow('/');
  })());
});
