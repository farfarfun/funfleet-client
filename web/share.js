if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('/share-worker.js').catch(() => {});
}
if (location.hash.startsWith('#share=')) {
  const value = location.hash.slice(7);
  history.replaceState(null, '', location.pathname);
  try {
    window.funfleetShare = decodeURIComponent(value);
  } catch {
    window.funfleetShare = null;
  }
}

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
  if (launches.length) history.replaceState(null, '', location.pathname);
  let data = launches.length === 1 && launches[0].length <= 16384 ? launches[0] : null;
  return () => {
    const value = data;
    data = null;
    return value;
  };
})();
