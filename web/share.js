if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('/share-worker.js').catch(() => {});
}
window.funfleetTakeShare = (() => {
  let text = null;
  if (location.hash.startsWith('#share=')) {
    const value = location.hash.slice(7);
    history.replaceState(null, '', location.pathname);
    try { text = decodeURIComponent(value); } catch { /* Ignore malformed shares. */ }
  }
  return () => {
    const result = text;
    text = null;
    return result;
  };
})();

window.funfleetTakePairingToken = (() => {
  const fragment = new URLSearchParams(location.hash.slice(1));
  const fields = fragment.has('token') ? fragment : new URLSearchParams(location.search);
  let token = null;
  if (fields.has('token')) {
    history.replaceState(null, '', location.pathname);
    try {
      const hub = new URL(fields.get('hub'));
      if (fields.getAll('token').length === 1 && fields.getAll('hub').length === 1 &&
          hub.origin === location.origin && hub.pathname === '/' &&
          !hub.username && !hub.password && !hub.search && !hub.hash) {
        token = fields.get('token');
      }
    } catch { /* Leave invalid links on the manual login screen. */ }
  }
  return () => {
    const value = token;
    token = null;
    return value;
  };
})();

window.funfleetCanNotify = 'Notification' in window && 'serviceWorker' in navigator &&
  typeof ServiceWorkerRegistration.prototype.showNotification === 'function';
let activityTag;
let pendingNotice = Promise.resolve();
window.funfleetEnableNotifications = async () => {
  try {
    if (!window.funfleetCanNotify || await Notification.requestPermission() !== 'granted') return false;
    const worker = (await navigator.serviceWorker.getRegistration('/'))?.active;
    if (!worker) return false;
    const channel = new MessageChannel();
    const id = await new Promise(resolve => {
      const timeout = setTimeout(() => resolve(null), 3000);
      channel.port1.onmessage = event => {
        clearTimeout(timeout);
        resolve(event.data);
      };
      worker.postMessage('funfleet-activity-client', [channel.port2]);
    });
    channel.port1.close();
    if (!id) return false;
    activityTag = 'funfleet-activity:' + id;
    return true;
  } catch { return false; }
};
window.funfleetNotify = (requests, finished, blockers = 0) => {
  const tag = activityTag;
  if (!tag || !document.hidden || Notification.permission !== 'granted') return;
  const body = [requests && '待处理请求 ' + requests, finished && '已结束任务 ' + finished, blockers && '待确认提醒 ' + blockers]
    .filter(Boolean).join(' · ');
  if (!body) return;
  return pendingNotice = pendingNotice.then(async () => {
    const registration = await navigator.serviceWorker.getRegistration('/');
    if (registration && document.hidden && tag === activityTag)
      await registration.showNotification('FunFleet', {body, tag});
  }).catch(() => {});
};
window.funfleetClearNotifications = () => {
  const tag = activityTag;
  activityTag = null;
  if (!tag) return;
  return pendingNotice = pendingNotice.then(async () => {
    const registration = await navigator.serviceWorker.getRegistration('/');
    if (registration)
      for (const notice of await registration.getNotifications({tag})) notice.close();
  }).catch(() => {});
};

window.funfleetTakeTelegram = (() => {
  const fields = new URLSearchParams(location.hash.slice(1));
  const launches = fields.getAll('tgWebAppData');
  const targets = new URLSearchParams(location.search).getAll('startapp');
  const match = launches.length === 1 && targets.length === 1 &&
    /^session_([a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12})$/i.exec(targets[0]);
  let thread = match ? match[1] : null;
  window.funfleetTelegramThread = () => {
    const value = thread;
    thread = null;
    return value;
  };
  if (launches.length) history.replaceState(null, '', location.pathname);
  let data = launches.length === 1 && launches[0].length <= 16384 ? launches[0] : null;
  return () => {
    const value = data;
    data = null;
    return value;
  };
})();

window.funfleetCanPush = window.funfleetCanNotify && 'PushManager' in window;
window.funfleetWebPush = async (action, value) => {
  if (action === 'subscribe' && await Notification.requestPermission() !== 'granted')
    throw Error('Notifications disabled');
  const registration = await navigator.serviceWorker.getRegistration('/');
  if (!registration?.active) throw Error('Service worker unavailable');
  const manager = registration.pushManager;
  const current = await manager.getSubscription();
  if (action === 'status') return current?.endpoint || '';
  if (action === 'unsubscribe') {
    if (!current) return '';
    if (current.endpoint !== value || !await current.unsubscribe()) throw Error('Subscription changed');
    return '';
  }
  if (action !== 'subscribe' || current) throw Error('Subscription changed');
  const bytes = atob(value.replace(/-/g, '+').replace(/_/g, '/'));
  const subscription = await manager.subscribe({
    userVisibleOnly: true,
    applicationServerKey: Uint8Array.from(bytes, ch => ch.charCodeAt(0)),
  });
  return JSON.stringify(subscription.toJSON());
};
