(async function () {
  const fragment = location.hash.slice(1);
  history.replaceState(null, '', location.pathname);
  if (!window.opener || window.opener.location.origin !== location.origin || window !== top) {
    throw Error('Missing opener');
  }
  if (location.pathname === '/passkey/callback') {
    const params = new URLSearchParams(fragment);
    window.opener.postMessage({
      type: 'hapi-passkey-callback', state: params.get('state'),
      code: params.get('code'), error: params.get('error'),
    }, location.origin);
    return;
  }
  const request = JSON.parse(decodeURIComponent(fragment));
  if (request.hub !== location.origin || !['login', 'register'].includes(request.operation)) {
    throw Error('Invalid request');
  }
  const form = document.createElement('form');
  form.method = 'POST';
  form.action = '/api/passkey/browser/complete';
  function add(name, value) {
    const field = document.createElement('input');
    field.type = 'hidden';
    field.name = name;
    field.value = value;
    form.append(field);
  }
  add('challenge', request.options.challenge);
  try {
    const result = await window.funfleetCredential(request.operation === 'register',
      JSON.stringify({publicKey: request.options}));
    add('response', result);
  } catch (_) {
    add('error', 'cancelled');
  }
  document.body.append(form);
  form.submit();
})().catch(() => { document.body.textContent = '无法验证，请关闭此窗口并从 Hub 重新开始。'; });
