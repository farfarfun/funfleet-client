'use strict'
// Exercise the shipped clients against the Actions Hub. Platform SDKs stay offline.
const assert = require('node:assert/strict')
const { setTimeout: delay } = require('node:timers/promises')
const { chromium } = require('playwright-core')
const { TEAM_URL, TEST_ALICE, TEST_BOB, TEST_TG_GRANT, ROOM_ID } = process.env
const origin = new URL(TEAM_URL).origin
assert.equal(new URL(origin).hostname, '127.0.0.1')
assert.ok(TEST_ALICE && TEST_BOB && TEST_TG_GRANT && ROOM_ID)
const transcript = ['积分 <b>按原样显示</b>', '钉钉引用回复', '微信确认，回执丢失后重试']
let stage = 'start'

async function web(cookie, method, path, body) {
  const response = await fetch(origin + '/api/v2' + path, {
    method, redirect: 'error', headers: { Origin: origin, Cookie: cookie, 'Content-Type': 'application/json' },
    body: body && JSON.stringify(body),
  })
  assert.ok(response.ok)
  return response.json()
}

async function approve(cookie, code, app) {
  stage = 'approve ' + app
  const preview = await web(cookie, 'POST', '/channels/pair/preview', { code })
  assert.equal(preview.app, app)
  await web(cookie, 'POST', '/channels/pair/approve', { id: preview.id })
}

async function mini(browser, telegram) {
  const provider = telegram ? 'telegram' : 'dingtalk'
  const app = telegram ? 'tg' : 'ding'
  stage = 'open ' + provider
  const page = await browser.newPage({ viewport: { width: 375, height: 812 }, serviceWorkers: 'block' })
  page.setDefaultTimeout(14000)
  await page.route('**/*', route => {
    const url = route.request().url()
    if (new URL(url).origin === origin) return route.continue()
    if (telegram && url === 'https://telegram.org/js/telegram-web-app.js') {
      const body = 'window.Telegram={WebApp:{ready(){},expand(){},initData:' + JSON.stringify(TEST_TG_GRANT) + '}}'
      return route.fulfill({ contentType: 'application/javascript', body })
    }
    if (!telegram && url === 'https://g.alicdn.com/dingding/dingtalk-jsapi/3.0.12/dingtalk.open.js') {
      const body = "window.dd={ready(f){f()},requestAuthCode(o){if(o.corpId==='corp-a')o.success({authCode:'ding-browser'});else o.fail()}}"
      return route.fulfill({ contentType: 'application/javascript', body })
    }
    return route.abort()
  })
  await page.goto(origin + '/channels/' + provider + '/?app=' + app + (telegram ? '' : '&corp_id=corp-a'))
  await page.locator('#start').click()
  const code = await page.locator('#challenge code').textContent()
  await approve(telegram ? TEST_ALICE : TEST_BOB, code, app)
  stage = 'confirm ' + provider
  await page.getByRole('button', { name: '确认是我' }).click()
  await page.locator('#rooms button').filter({ hasText: '四端联调' }).click()
  await page.locator('#text').waitFor()
  stage = 'send ' + provider
  if (!telegram) await page.getByRole('button', { name: '引用回复' }).click()
  const text = transcript[telegram ? 0 : 1]
  await page.locator('#text').fill(text)
  await page.locator('#send').click()
  await page.locator('#messages .body').filter({ hasText: text }).waitFor()
  return page
}

function wechat(invite) {
  let page
  const app = { globalData: { origin: 'https://fleet.example.com', app: 'wx' } }
  global.getApp = () => app
  global.Page = value => {
    page = value
    page.setData = data => {
      assert.ok(Buffer.byteLength(JSON.stringify(data)) < 1024 * 1024)
      Object.assign(page.data, structuredClone(data))
    }
  }
  let lost = false
  global.wx = {
    hideShareMenu() {},
    login: options => options.success({ code: 'wx-browser' }),
    requestSubscribeMessage: options => options.success({ [options.tmplIds[0]]: 'reject' }),
    async request(options) {
      const url = new URL(options.url)
      assert.equal(url.origin, app.globalData.origin)
      assert.ok(url.pathname.startsWith('/api/v2/'))
      const response = await fetch(origin + url.pathname + url.search, {
        method: options.method, redirect: 'error', headers: options.header,
        body: options.data && JSON.stringify(options.data),
      })
      const data = response.ok ? await response.json() : {}
      if (!lost && response.ok && options.method === 'POST' && url.pathname.endsWith('/messages')) {
        lost = true
        return options.fail()
      }
      options.success({ statusCode: response.status, data })
    },
  }
  require('../wechat/pages/index/index.js')
  page.onLoad({ invite })
  return page
}

async function wait(page, ready) {
  const deadline = Date.now() + 12000
  while (page.hub.running || !ready(page.data.hud)) {
    if (Date.now() > deadline) throw new Error('timeout')
    await delay(30)
  }
}

async function verifyFlutter(browser, ids) {
  stage = 'restore Flutter Web session'
  const page = await browser.newPage({ viewport: { width: 1320, height: 1320 }, serviceWorkers: 'block' })
  page.setDefaultTimeout(22000)
  const [name, value] = TEST_ALICE.split('=')
  await page.context().addCookies([{ name, value, url: origin + '/', httpOnly: true, sameSite: 'Lax' }])
  await page.route('**/*', route =>
    new URL(route.request().url()).origin === origin ? route.continue() : route.abort())
  await page.goto(origin + '/?team=1')
  await page.locator('flt-semantics-placeholder').evaluate(el => el.click())
  const label = text => page.getByText(text).or(page.locator('[aria-label*="' + text + '"]')).first()
  stage = 'Flutter Web opens the shared room'
  const [response] = await Promise.all([
    page.waitForResponse(res => new URL(res.url()).pathname === '/api/v2/conversations/' + ROOM_ID + '/messages'
      && res.request().method() === 'GET'),
    label('四端联调').click(),
  ])
  assert.ok(response.ok())
  const { messages } = await response.json()
  assert.deepEqual(messages.map(m => m.id), ids)
  assert.deepEqual(messages.map(m => m.text), transcript)
  assert.deepEqual(messages.map(m => m.author_name), ['alice', 'bob', 'bob'])
  assert.equal(messages[1].reply_to, messages[0].id)
  for (const message of messages) {
    stage = 'Flutter Web message actions #' + message.seq
    await page.getByRole('button', { name: new RegExp('^消息操作 ' + message.seq) }).first().waitFor()
    // Playwright locators include Flutter's open shadow tree. SelectableText
    // can be a read-only field in that tree, with the text in its value.
    stage = 'Flutter Web visible text #' + message.seq
    const fields = page.locator('flt-semantics,flt-semantics-value,input,textarea')
    const deadline = Date.now() + 12000
    while (!await fields.evaluateAll((elements, text) => elements.some(el =>
      el.getClientRects().length && [el.textContent, el.value, el.getAttribute('aria-label'),
        el.getAttribute('aria-valuetext')].some(value => value && value.includes(text))), message.text)) {
      if (Date.now() > deadline) throw new Error('message not displayed')
      await delay(100)
    }
  }
  await page.close()
}

async function verify(browser) {
  const tg = await mini(browser, true)
  const ding = await mini(browser, false)
  stage = 'pair WeChat'
  const inviteRoom = await web(TEST_ALICE, 'POST', '/conversations', { kind: 'group', name: '邀请验收' })
  const ticket = await web(TEST_ALICE, 'POST', '/conversations/' + inviteRoom.id + '/invites',
    { version: inviteRoom.version, ttl: 600 })
  const wx = wechat(ticket.token)
  try {
    wx.onShow()
    wx.pair()
    await wait(wx, hud => hud.code)
    const code = wx.data.hud.code
    wx.onHide()
    assert.ok(!wx.data.hud.code)
    await approve(TEST_BOB, code, 'wx')
    wx.onShow()
    await wait(wx, hud => hud.approval)
    assert.equal(wx.data.hud.approval.name, 'bob')
    wx.finish({ currentTarget: { dataset: { action: 'confirm' } } })
    stage = 'resume pending WeChat invitation'
    await wait(wx, hud => hud.invitation && hud.invitation.id === inviteRoom.id)
    wx.onHide()
    assert.equal(wx.data.hud.invitation, null)
    wx.onShow()
    await wait(wx, hud => hud.invitation && hud.invitation.id === inviteRoom.id)
    wx.accept()
    await wait(wx, hud => hud.room && hud.room.id === inviteRoom.id)
    stage = 'WeChat paginates a transcript larger than a single setData call'
    wx.onHide()
    const bulk = '字'.repeat(5300)
    for (let i = 0; i < 66; i++) {
      await web(TEST_ALICE, 'POST', '/conversations/' + inviteRoom.id + '/messages',
        { client_msg_id: 'history-' + i, text: i + '-' + bulk })
    }
    wx.onShow()
    await wait(wx, hud => hud.more && hud.messages.at(-1).text.startsWith('65-'))
    for (let page = 0; page < 10 && wx.data.hud.more; page++) await wx.older()
    assert.ok(wx.data.hud.messages[0].text.startsWith('0-'))
    wx.latest()
    await wait(wx, hud => !hud.newer && hud.messages.at(-1).text.startsWith('65-'))
    wx.back()
    assert.ok(wx.data.hud.rooms.some(room => room.id === ROOM_ID))
    stage = 'decline WeChat subscription'
    wx.open({ currentTarget: { dataset: { id: ROOM_ID } } })
    await wait(wx, hud => hud.messages.length === 2)
    wx.notice()
    await wait(wx, hud => hud.notice)
    wx.permit()
    await wait(wx, hud => !hud.notice && hud.note.includes('未授权'))
    stage = 'WeChat lost receipt'
    wx.input({ currentTarget: { dataset: { field: 'text' } }, detail: { value: transcript[2] } })
    wx.refresh() // A background poll must not swallow the user's immediate tap.
    wx.send()
    await wait(wx, hud => hud.hasRetry)
    wx.onHide()
    wx.onShow()
    await wait(wx, hud => hud.room && hud.hasRetry)
    wx.send()
    await wait(wx, hud => !hud.hasRetry && hud.messages.length === 3)
    assert.deepEqual(wx.data.hud.messages.map(m => m.text), transcript)
    const ids = wx.data.hud.messages.map(m => m.id)
    wx.onHide()
    assert.equal(wx.data.hud.messages.length, 0)
    wx.onShow()
    await wait(wx, hud => hud.messages.length === 3)
    stage = 'consistent transcripts'
    for (const page of [tg, ding]) {
      await page.locator('#messages .body').nth(2).waitFor()
      assert.deepEqual(await page.locator('#messages .body').allTextContents(), transcript)
      assert.equal(await page.locator('#messages b').count(), 0)
      assert.deepEqual(await page.locator('#messages section').evaluateAll(items => items.map(i => i.dataset.id)), ids)
      assert.deepEqual(await page.locator('#messages strong').allTextContents(), ['alice', 'bob', 'bob'])
      assert.ok(await page.evaluate(() => !localStorage.length && !sessionStorage.length))
    }
    await verifyFlutter(browser, ids)
    stage = 'conceal a paused channel and recheck before resume'
    await web(TEST_ALICE, 'POST', '/channels/admin', { app: 'ding', paused: true })
    await ding.locator('#chat').waitFor({ state: 'hidden' })
    assert.equal(await ding.locator('#messages .body').count(), 0)
    assert.ok(await ding.locator('#logout').isVisible())
    assert.equal(await tg.locator('#messages .body').count(), 3)
    await web(TEST_ALICE, 'POST', '/channels/admin', { app: 'ding', paused: false })
    await ding.locator('#messages .body').nth(2).waitFor()
    assert.deepEqual(await ding.locator('#messages .body').allTextContents(), transcript)
    stage = 'discard privileged history on project role change'
    const room = await web(TEST_ALICE, 'GET', '/conversations/' + ROOM_ID)
    const bob = await web(TEST_BOB, 'GET', '/me')
    assert.equal(wx.data.hud.room.internal, true)
    await web(TEST_ALICE, 'POST', '/projects/' + room.project_id + '/members', { user: bob.id, role: 'viewer' })
    wx.refresh()
    await wait(wx, hud => hud.note.includes('可见范围已变化'))
    assert.equal(wx.data.hud.messages.length, 0)
    await ding.locator('#chat').waitFor({ state: 'hidden' })
    assert.equal(await ding.locator('#messages .body').count(), 0)
    wx.open({ currentTarget: { dataset: { id: ROOM_ID } } })
    await wait(wx, hud => hud.room && !hud.room.internal && hud.messages.length === 3)
    await ding.locator('#rooms button').filter({ hasText: '四端联调' }).click()
    await ding.locator('#messages .body').nth(2).waitFor()
    stage = 'remove member during background'
    wx.onHide()
    await web(TEST_ALICE, 'DELETE', '/conversations/' + ROOM_ID + '/members/user/' + bob.id + '?version=' + room.version)
    wx.onShow()
    await wait(wx, hud => hud.note.includes('成员资格已变化'))
    assert.equal(wx.data.hud.messages.length, 0)
    await ding.locator('#chat').waitFor({ state: 'hidden' })
    stage = 'logout'
    for (const page of [tg, ding]) {
      await page.locator('#logout').click()
      await page.locator('#start').waitFor()
      assert.equal(await page.locator('#messages .body').count(), 0)
    }
    wx.logout()
    await wait(wx, hud => !hud.signed)
    assert.equal(wx.hub.session, null)
  } finally {
    wx.onUnload()
  }
  console.log('Verified one room across Flutter Web, Telegram, DingTalk and WeChat page logic, retry, revocation and logout')
}

;(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_BIN })
  try { await verify(browser) }
  finally { await browser.close() }
})().catch(error => {
  // Never put platform grants or session information in Actions logs.
  console.error('Isolated channel client check failed at', stage, error.name)
  process.exitCode = 1
})
