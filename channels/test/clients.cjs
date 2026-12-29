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
    page.setData = data => Object.assign(page.data, structuredClone(data))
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
    stage = 'remove member during background'
    wx.onHide()
    const room = await web(TEST_ALICE, 'GET', '/conversations/' + ROOM_ID)
    const bob = await web(TEST_BOB, 'GET', '/me')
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
  console.log('Verified isolated Telegram and DingTalk pages and WeChat page logic, retry, revocation and logout')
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
