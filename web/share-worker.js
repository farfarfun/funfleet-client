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

self.addEventListener('message', event => {
  if (event.data === 'funfleet-activity-client' && event.source?.type === 'window')
    event.ports[0]?.postMessage(event.source.id);
});

self.addEventListener('notificationclick', event => {
  const tag = event.notification.tag;
  if (tag !== 'funfleet-activity' && !tag.startsWith('funfleet-activity:')) return;
  event.notification.close();
  event.waitUntil((async () => {
    const id = tag.slice('funfleet-activity:'.length);
    const page = id && await self.clients.get(id);
    if (page && page.type === 'window') await page.focus();
    else await self.clients.openWindow('/');
  })());
});

// Empty Web Push events intentionally contain no account or session information.
self.addEventListener('push', event => {
  event.waitUntil(self.registration.showNotification('FunFleet', {
    body: '有新的任务动态，请打开控制台查看。',
    tag: 'funfleet-activity:push',
  }));
});
