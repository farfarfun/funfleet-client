window.funfleetPasskeys = location.protocol === 'https:' &&
  typeof window.PublicKeyCredential?.parseCreationOptionsFromJSON === 'function' &&
  typeof window.PublicKeyCredential?.parseRequestOptionsFromJSON === 'function' &&
  typeof window.PublicKeyCredential?.prototype.toJSON === 'function';

window.funfleetCredential = async (register, raw) => {
  if (!window.funfleetPasskeys || window.self !== window.top) throw Error('Unavailable');
  const options = JSON.parse(raw).publicKey;
  if (register) {
    if (options.rp.id !== location.hostname) throw Error('Unexpected registration domain');
    const publicKey = PublicKeyCredential.parseCreationOptionsFromJSON(options);
    return JSON.stringify((await navigator.credentials.create({publicKey})).toJSON());
  }
  if (options.rpId !== location.hostname) throw Error('Unexpected login domain');
  const publicKey = PublicKeyCredential.parseRequestOptionsFromJSON(options);
  return JSON.stringify((await navigator.credentials.get({publicKey})).toJSON());
};

window.funfleetBrowserPasskey = async (authorization, name) => {
  if (!window.funfleetPasskeys || self !== top) throw Error('Unavailable');
  const popup = window.open('about:blank', '_blank', 'popup,width=460,height=540');
  if (!popup) throw Error('Popup blocked');
  const encode = bytes => btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
  const random = () => encode(crypto.getRandomValues(new Uint8Array(32)));
  const operation = authorization ? 'register' : 'login';
  const state = random(), verifier = random();
  let listener, timer;
  async function post(path, body, auth) {
    const headers = {'Content-Type': 'application/json'};
    if (auth) headers.Authorization = auth;
    const response = await fetch('/api/passkey/browser/' + path, {
      method: 'POST', headers, body: JSON.stringify(body), redirect: 'error',
      mode: 'same-origin', cache: 'no-store', signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) throw Error('Passkey request failed');
    return response.json();
  }
  try {
    const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
    const {url} = await post(operation + '/start', {
      state, callbackOrigin: location.origin, codeChallenge: encode(new Uint8Array(hash)),
      ...(authorization ? {name} : {}),
    }, authorization);
    const target = new URL(url);
    if (target.origin !== location.origin || target.pathname !== '/passkey/prompt' ||
        target.username || target.password || target.search || !target.hash) throw Error('Invalid popup');
    const code = await new Promise((resolve, reject) => {
      const deadline = Date.now() + 300000;
      listener = event => {
        if (event.origin !== location.origin || event.source !== popup ||
            event.data?.type !== 'hapi-passkey-callback' || event.data.state !== state) return;
        if (event.data.error || !event.data.code) reject(Error('Cancelled'));
        else resolve(event.data.code);
      };
      window.addEventListener('message', listener);
      timer = setInterval(() => {
        if (popup.closed || Date.now() >= deadline) reject(Error('Cancelled'));
      }, 400);
      popup.location.replace(target.href);
    });
    const result = await post('exchange', {code, verifier});
    if (result.operation !== operation) throw Error('Unexpected result');
    return JSON.stringify(result);
  } finally {
    clearInterval(timer);
    window.removeEventListener('message', listener);
    popup.close();
  }
};
