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
window.funfleetEnableNotifications = async () => {
  try {
    return window.funfleetCanNotify && await Notification.requestPermission() === 'granted';
  } catch { return false; }
};
window.funfleetNotify = async (requests, finished, blockers = 0) => {
  if (!document.hidden || !window.funfleetCanNotify || Notification.permission !== 'granted') return;
  try {
    const registration = await navigator.serviceWorker.getRegistration('/');
    if (!registration || !document.hidden) return;
    const body = [requests && '待处理请求 ' + requests, finished && '已结束任务 ' + finished, blockers && '待确认提醒 ' + blockers]
      .filter(Boolean).join(' · ');
    if (body) await registration.showNotification('FunFleet', {body, tag:'funfleet-activity'});
  } catch { /* Browser or OS can revoke permission independently. */ }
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
