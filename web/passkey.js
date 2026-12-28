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
