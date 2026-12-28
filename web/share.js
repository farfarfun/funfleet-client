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
