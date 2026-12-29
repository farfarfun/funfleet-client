const assert = require('node:assert/strict');
const {chromium} = require('playwright-core');

(async () => {
  const browser = await chromium.launchPersistentContext('', {executablePath:process.env.CHROME_BIN,args:['--use-fake-device-for-media-stream']});
  try {
    const page = await browser.newPage();
    const origin = 'http://127.0.0.1:8301';
    await page.route('**/flutter_bootstrap.js', route => route.fulfill({body:'',contentType:'text/javascript'}));
    await page.goto(origin + '/#hub=https%3A%2F%2Fother.example&token=fixture');
    assert.equal(page.url(), origin + '/');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()), null);
    const msg = '智舰 + test # a&b';
    await page.goto(origin + '/?share#share=' + encodeURIComponent(msg));
    assert.equal(page.url(), origin + '/');
    assert.deepEqual(await page.evaluate(() => [window.funfleetTakeShare(), window.funfleetTakeShare()]), [msg, null]);
    await page.goto(origin + '/?pairing#hub=' + encodeURIComponent(origin) + '&token=fixture');
    assert.equal(page.url(), origin + '/');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()), 'fixture');
    await page.goto(origin + '/?hub=' + encodeURIComponent(origin) + '&token=legacy%3Ateam');
    assert.equal(page.url(),origin+'/');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()),'legacy:team');
    await page.goto(origin + '/?token=old#hub=' + encodeURIComponent(origin) + '&token=new');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()),'new');
    await page.goto(origin + '/?pairing#hub=' + encodeURIComponent(origin) + '&token=a&token=b');
    assert.equal(await page.evaluate(() => window.funfleetTakePairingToken()),null);
    const launch = 'auth_date=123&user=%7B%22id%22%3A42%7D&hash=fixture';
    await page.goto(origin + '/?telegram#tgWebAppData=' + encodeURIComponent(launch));
    assert.equal(page.url(),origin+'/');
    assert.equal(await page.evaluate(() => window.funfleetTakeTelegram()),launch);
    assert.equal(await page.evaluate(() => window.funfleetTakeTelegram()),null);
    const thread='00000000-1111-4222-8333-444444444444';
    for (const value of ['session_'+thread,'session_bad','session_'+thread+'&startapp=session_'+thread]){
      await page.goto(origin+'/?startapp='+value+'#tgWebAppData='+encodeURIComponent(launch));
      assert.equal(page.url(),origin+'/');
      assert.equal(await page.evaluate(()=>window.funfleetTelegramThread()),value==='session_'+thread?thread:null);
      assert.equal(await page.evaluate(()=>window.funfleetTelegramThread()),null);
    }
    const notices = await page.evaluate(async () => {
      const calls = [];
      await navigator.serviceWorker.ready;
      window.Notification = {permission:'denied',requestPermission:async () => Notification.permission};
      ServiceWorkerRegistration.prototype.showNotification = async (...args) => calls.push(args);
      if (await window.funfleetEnableNotifications()) throw Error('permission denied');
      Notification.permission='granted';
      if (!await window.funfleetEnableNotifications()) throw Error('permission granted');
      Object.defineProperty(document,'hidden',{value:false,configurable:true});
      await window.funfleetNotify(2,1,3);
      Object.defineProperty(document,'hidden',{value:true,configurable:true});
      await window.funfleetNotify(0,0);
      await window.funfleetNotify(2,1,3);
      delete document.hidden;
      return calls;
    });
    assert.match(notices[0][1].tag,/^funfleet-activity:.+$/);
    assert.deepEqual(notices,[['FunFleet',{body:'待处理请求 2 · 已结束任务 1 · 待确认提醒 3',tag:notices[0][1].tag}]]);
    await browser.grantPermissions(['microphone'],{origin});
    const recording = await page.evaluate(async () => {
      const devices = navigator.mediaDevices;
      const capture = devices.getUserMedia.bind(devices);
      let stream;
      devices.getUserMedia = async options => stream = await capture(options);
      const bytes = await window.funfleetRecord(() => setTimeout(() => window.funfleetStopRecording(false),500));
      if (stream.active) throw Error('microphone still on after stop');
      const discarded = await window.funfleetRecord(() => window.funfleetStopRecording(true));
      if (stream.active || discarded !== null) throw Error('microphone still on after cancellation');
      const hidden = await window.funfleetRecord(() => {
        Object.defineProperty(document,'hidden',{value:true,configurable:true});
        document.dispatchEvent(new Event('visibilitychange'));
        delete document.hidden;
      });
      if (stream.active || hidden !== null) throw Error('background recording');
      return Array.from(bytes.slice(0,4));
    });
    assert.deepEqual(recording,[0x1a,0x45,0xdf,0xa3]);
    const speech = await page.evaluate(async () => {
      const calls = [];
      const events = [];
      const callback = (...args) => events.push(args);
      Object.defineProperty(navigator, 'userAgentData', {value: {mobile:false, platform:'Linux'}});
      let available = 'unavailable';
      window.SpeechRecognition = class {
        static async available(options) {
          if (!options.processLocally) throw Error('network fallback');
          return available;
        }
        get processLocally() { return this.local; }
        set processLocally(value) { this.local = value; }
        start() {
          calls.push(this.local);
          this.onresult({results:[{0:{transcript:'临时'},isFinal:false}]});
        }
        stop() {
          this.onresult({results:[{0:{transcript:'保留草稿'},isFinal:true}]});
          this.onend();
        }
        abort() { this.onend(); }
      };
      const script=document.createElement('script');
      script.src='/dictation.js';
      await new Promise(resolve=>{script.onload=resolve;document.head.append(script);});
      await window.funfleetStartDictation(callback);
      available='available';
      await window.funfleetStartDictation(callback);
      window.funfleetStopDictation();
      await window.funfleetStartDictation(callback);
      window.funfleetCancelDictation();
      return {calls,events};
    });
    assert.deepEqual(speech.calls,[true,true]);
    assert.equal(speech.events.length,5);
    assert.ok(speech.events[0][1].includes('语言包'));
    assert.deepEqual(speech.events[3],['保留草稿','',true]);
    assert.deepEqual(speech.events[4],['临时','',false]);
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
    await browser.grantPermissions(['notifications'], {origin});
    const other = await browser.newPage();
    await other.route('**/flutter_bootstrap.js', route => route.fulfill({body:'',contentType:'text/javascript'}));
    await other.goto(origin);
    for (const tab of [page, other]) {
      assert.equal(await tab.evaluate(() => window.funfleetEnableNotifications()),true);
      await tab.evaluate(async () => {
        Object.defineProperty(document,'hidden',{value:true,configurable:true});
        await window.funfleetNotify(1,0);
        await window.funfleetNotify(0,2);
      });
    }
    const visibleNotices = () => page.evaluate(async () => {
      const registration = await navigator.serviceWorker.ready;
      return (await registration.getNotifications()).map(n => [n.tag,n.body]);
    });
    const active = await visibleNotices();
    assert.equal(active.length,2);
    assert.notEqual(active[0][0],active[1][0]);
    assert.ok(active.every(([,body]) => body==='已结束任务 2'));
    await other.evaluate(() => window.funfleetClearNotifications());
    assert.equal((await visibleNotices()).length,1);
    await page.evaluate(async () => {
      window.funfleetNotify(3,0);
      await window.funfleetClearNotifications();
      await window.funfleetNotify(1,1);
      delete document.hidden;
    });
    assert.deepEqual(await visibleNotices(),[]);
    await page.bringToFront();
    const cdp = await page.context().newCDPSession(page);
    const versions = new Map(), errors = [];
    let registrationId;
    cdp.on('ServiceWorker.workerRegistrationUpdated', ({registrations}) => {
      for (const registration of registrations) {
        if (registration.scopeURL !== origin + '/') continue;
        if (!registration.isDeleted) registrationId = registration.registrationId;
        else if (registration.registrationId === registrationId) registrationId = undefined;
      }
    });
    cdp.on('ServiceWorker.workerVersionUpdated', event => {
      for (const version of event.versions) versions.set(version.versionId, version);
    });
    cdp.on('ServiceWorker.workerErrorReported', event => errors.push(event.errorMessage));
    const running = () => [...versions.values()].some(v =>
      v.registrationId === registrationId && v.scriptURL === origin + '/share-worker.js' &&
      v.status === 'activated' && v.runningStatus === 'running');
    const diagnostic = () => JSON.stringify({registrationId, versions: [...versions.values()], errors});
    await cdp.send('ServiceWorker.enable');
    await cdp.send('ServiceWorker.startWorker', {scopeURL: origin + '/'});
    for (let i = 0; i < 100 && !running(); i++) await page.waitForTimeout(50);
    assert.ok(running(), diagnostic());
    // Capture the first real notification snapshot before Chromium can dismiss it.
    await page.evaluate(async () => {
      const registration = await navigator.serviceWorker.ready;
      const controller = navigator.serviceWorker.controller;
      if (Notification.permission !== 'granted' || registration.active !== controller ||
          registration.active?.state !== 'activated') {
        throw Error(JSON.stringify({permission: Notification.permission, controller: controller?.scriptURL,
          active: registration.active?.scriptURL, state: registration.active?.state}));
      }
      window.pushSnapshot = (async () => {
        const deadline = performance.now() + 10000;
        do {
          const notices = await registration.getNotifications();
          if (notices.length) return notices.map(n => [n.tag, n.body]);
          await new Promise(resolve => setTimeout(resolve, 5));
        } while (performance.now() < deadline);
        return [];
      })();
    });
    await cdp.send('ServiceWorker.deliverPushMessage', {origin, registrationId, data: 'private text must be ignored'});
    const pushed = await page.evaluate(() => window.pushSnapshot);
    assert.deepEqual(pushed, [['funfleet-activity:push', '有新的任务动态，请打开控制台查看。']], diagnostic());
    await other.close();
    await page.evaluate(async () => {
      const call=window.funfleetWebPush;
      let current=null;
      PushManager.prototype.getSubscription=async()=>current;
      PushManager.prototype.subscribe=async({userVisibleOnly,applicationServerKey})=>{
        if(!userVisibleOnly || applicationServerKey.length!==65)throw Error('Missing Web Push options');
        current={endpoint:'https://example.invalid/sub',unsubscribe:async()=>{current=null;return true;},
          toJSON(){return {endpoint:this.endpoint,keys:{auth:'fixture',p256dh:'fixture'}};}};
        return current;
      };
      if(await call('status'))throw Error('unexpected initial subscription');
      const data=JSON.parse(await call('subscribe',btoa('x'.repeat(65)).replace(/=+$/,'')));
      if(data.endpoint!==await call('status') || !data.keys.auth)throw Error('missing subscription');
      await call('unsubscribe','wrong').then(()=>{throw Error('stale unsubscribe');},()=>{});
      if(!current)throw Error('wrong subscription removed');
      await call('unsubscribe',data.endpoint);
      if(await call('status'))throw Error('not cleared');
    });
    const {installabilityErrors} = await cdp.send('Page.getInstallabilityErrors');
    assert.deepEqual(installabilityErrors, []);
    const loaded = page.waitForEvent('load');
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
    await loaded;
    await page.locator('flt-semantics-placeholder').evaluate(el => el.click());
    const incoming = page.getByRole('button', {name: /已收到分享/});
    await incoming.waitFor();
    assert.equal(await page.evaluate(() => window.funfleetTakeShare()), null);
    assert.equal(await page.evaluate(() => 'funfleetShare' in window), false);
    assert.equal(page.url(), origin + '/');
    await page.route('**/api/**', route => {
      const path = new URL(route.request().url()).pathname;
      if (path === '/api/auth') return route.fulfill({json: {token: 'fixture'}});
      if (path === '/api/v1/fleet') return route.fulfill({json: {sessions: [], messages: [], machines: []}});
      return route.fulfill({status: 503});
    });
    const login = page.getByRole('button', {name: '连接 Hub'});
    await login.click();
    await page.getByRole('button', {name: msg}).waitFor();
    await page.getByRole('button', {name: '退出'}).click();
    await login.waitFor();
    assert.equal(await incoming.count(), 0);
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
