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
  const fields = new URLSearchParams(location.hash.slice(1));
  let token = null;
  if (fields.has('token')) {
    history.replaceState(null, '', location.pathname);
    try {
      const hub = new URL(fields.get('hub'));
      if (hub.origin === location.origin && hub.pathname === '/' &&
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
