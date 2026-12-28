const assert = require('node:assert/strict');
const {chromium} = require('playwright-core');

(async () => {
  const browser = await chromium.launchPersistentContext('', {executablePath:process.env.CHROME_BIN});
  try {
    const page = await browser.newPage();
    const origin = 'http://127.0.0.1:8301';
    await page.route('**/flutter_bootstrap.js', route => route.fulfill({body:'',contentType:'text/javascript'}));
    await page.goto(origin + '/#hub=https%3A%2F%2Fother.example&token=fixture');
    assert.equal(page.url(), origin + '/');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()), null);
    await page.goto(origin + '/?pairing#hub=' + encodeURIComponent(origin) + '&token=fixture');
    assert.equal(page.url(), origin + '/');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()), 'fixture');
    await page.unroute('**/flutter_bootstrap.js');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()), null);
    const manifest = await page.evaluate(async () => {
      await navigator.serviceWorker.ready;
      return (await fetch(document.querySelector('link[rel=manifest]').href)).json();
    });
    assert.equal(manifest.display, 'standalone');
    assert.equal(manifest.share_target.action, '/share');
    await page.reload();
    await page.waitForFunction(() => navigator.serviceWorker.controller?.scriptURL.endsWith('/share-worker.js'));
    const cdp = await page.context().newCDPSession(page);
    const {installabilityErrors} = await cdp.send('Page.getInstallabilityErrors');
    assert.deepEqual(installabilityErrors, []);
    const msg = '智舰 + test # a&b';
    await page.evaluate(text => {
      const form = document.createElement('form');
      form.method = 'POST';
      form.enctype = 'multipart/form-data';
      form.action = '/share';
      const input = document.createElement('input');
      input.name = 'text';
      input.value = text;
      form.append(input);
      document.body.append(form);
      form.submit();
    }, msg);
    await page.waitForFunction(text => window.funfleetShare === text, msg);
    assert.equal(page.url(), origin + '/');
    const status = await page.evaluate(async () => {
      const form = new FormData();
      form.set('text','界'.repeat(6000));
      return (await fetch('/share',{method:'POST',body:form})).status;
    });
    assert.equal(status,413);
  } finally {
    await browser.close();
  }
})().catch(error => {console.error(error); process.exitCode=1;});
