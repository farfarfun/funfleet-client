'use strict'
// Exercise the shipped clients against the Actions Hub. Platform SDKs stay offline.
const assert = require('node:assert/strict')
const { createInterface } = require('node:readline')
const { setTimeout: delay } = require('node:timers/promises')
const { chromium } = require('playwright-core')
const enterField = require(process.cwd() + '/test/browser-input.cjs')
const { TEAM_URL, TEST_ALICE, TEST_BOB, TEST_TG_GRANT, ROOM_ID, TWIN_ID } = process.env
const origin = new URL(TEAM_URL).origin
assert.equal(new URL(origin).hostname, '127.0.0.1')
assert.ok(TEST_ALICE && TEST_BOB && TEST_TG_GRANT && ROOM_ID && TWIN_ID && ROOM_ID !== TWIN_ID)
const transcript = ['积分 <b>按原样显示</b>', '钉钉引用回复', '微信确认，回执丢失后重试']
const summary = '核准退款规则，积分和现金分别原路退回。'
const privateDraft = '待确认的内部草稿'
const roomPath = '/conversations/' + ROOM_ID
const twinPath = '/conversations/' + TWIN_ID
const input = createInterface({ input: process.stdin })
const replies = input[Symbol.asyncIterator]()
let stage = 'start'

async function fixture(step) {
  stage = 'fixture ' + step
  process.stdout.write(step + '\n')
  const reply = await replies.next()
  assert.ok(!reply.done)
  return JSON.parse(reply.value)
}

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

async function invitations(owner, recipient, count) {
  const target = await web(recipient, 'GET', '/me')
  const rooms = []
  for (let i = 0; i < count; i++) {
    rooms.push(await web(owner, 'POST', '/conversations', {
      kind: 'group', name: '邀请 <b>同名群</b>', external: 'notice', invitees: [target.id],
    }))
  }
  return rooms
}

async function mini(browser, telegram) {
  const provider = telegram ? 'telegram' : 'dingtalk'
  const app = telegram ? 'tg' : 'ding'
  const owner = telegram ? TEST_BOB : TEST_ALICE
  const recipient = telegram ? TEST_ALICE : TEST_BOB
  const [join, reject] = await invitations(owner, recipient, 2)
  stage = 'open ' + provider
  const page = await browser.newPage({ viewport: { width: 375, height: 812 }, serviceWorkers: 'block' })
  let invite = ''
  if (telegram) {
    const room = await web(owner, 'POST', '/conversations', { kind: 'group', name: '邀请链接' })
    const ticket = await web(owner, 'POST', '/conversations/' + room.id + '/invites',
      { version: room.version })
    invite = ticket.token
    await page.addInitScript(() => {
      Object.defineProperty(navigator, 'clipboard', {
        value: { writeText: async value => { window.testCopied = value } },
      })
    })
  }
  page.setDefaultTimeout(14000)
  await page.route('**/*', route => {
    const url = route.request().url()
    if (new URL(url).origin === origin) return route.continue()
    if (telegram && url === 'https://telegram.org/js/telegram-web-app.js') {
      const body = 'window.Telegram={WebApp:{ready(){},expand(){},close(){window.testClosed=true},initData:' + JSON.stringify(TEST_TG_GRANT) + '}}'
      return route.fulfill({ contentType: 'application/javascript', body })
    }
    if (!telegram && url === 'https://g.alicdn.com/dingding/dingtalk-jsapi/3.0.12/dingtalk.open.js') {
      const body = "window.dd={ready(f){f()},requestAuthCode(o){if(o.corpId==='corp-a')o.success({authCode:'ding-browser'});else o.fail()}}"
      return route.fulfill({ contentType: 'application/javascript', body })
    }
    return route.abort()
  })
  const launch = origin + '/channels/' + provider + '/?app=' + app + (telegram ? '&invite=' + invite : '&corp_id=corp-a')
  await page.goto(launch)
  if (telegram) {
    stage = 'Telegram requires a fresh launch after a stale login grant'
    await page.route('**/api/v2/channels/pair/start', route => route.fulfill({ status: 410 }), { times: 1 })
    await page.locator('#start').click()
    await page.locator('#status').filter({ hasText: '至少等待 6 秒' }).waitFor()
    assert.equal(await page.locator('#challenge code').count(), 0)
    await page.getByRole('button', { name: '关闭小程序' }).click()
    assert.ok(await page.evaluate(() => window.testClosed))
    await page.goto(launch)
    stage = 'Telegram reopens with the original invitation'
    assert.ok(!page.url().includes(invite))
    assert.ok(await page.evaluate(() => !window.testCopied))
    await page.getByRole('button', { name: '复制群邀请码' }).click()
    assert.ok(await page.evaluate(expected => window.testCopied === expected, invite))
    assert.ok(!(await page.locator('body').textContent()).includes(invite))
  }
  await page.locator('#start').click()
  const code = await page.locator('#challenge code').textContent()
  if (telegram) {
    assert.ok(await page.locator('#start').isHidden())
    assert.ok((await page.locator('#challenge').textContent()).includes('只可获取一次'))
  }
  await approve(recipient, code, app)
  stage = 'confirm ' + provider
  await page.getByRole('button', { name: '确认是我' }).click()
  if (telegram) await page.getByRole('button', { name: '暂不加入' }).click()
  stage = provider + ' handles directed invitations by ID'
  const offers = page.locator('#invitation section')
  const discarded = offers.filter({ hasText: reject.id })
  await discarded.getByRole('button', { name: '拒绝邀请' }).click()
  await discarded.waitFor({ state: 'detached' })
  const accept = offers.filter({ hasText: join.id })
  assert.equal(await accept.locator('b').count(), 0)
  const preview = await accept.textContent()
  assert.ok(preview.includes('邀请人') && preview.includes('仅提醒') && preview.includes('当前起点'))
  await accept.getByRole('button', { name: '确认加入' }).click()
  await page.locator('#policy').filter({ hasText: join.id }).waitFor()
  await page.locator('#back').click()
  await page.locator('#rooms button').filter({ hasText: join.id }).waitFor()
  assert.equal(await page.locator('#rooms button').filter({ hasText: reject.id }).count(), 0)
  assert.equal(await offers.count(), 0)
  const rooms = page.locator('#rooms button').filter({ hasText: '四端联调' })
  await rooms.filter({ hasText: TWIN_ID }).waitFor()
  await rooms.filter({ hasText: ROOM_ID }).click()
  await page.locator('#text').waitFor()
  assert.ok((await page.locator('#policy').textContent()).includes(ROOM_ID))
  stage = 'send ' + provider
  if (!telegram) await page.getByRole('button', { name: '引用回复' }).click()
  const text = transcript[telegram ? 0 : 1]
  await page.locator('#text').fill(text)
  await page.locator('#send').click()
  await page.locator('#messages .body').filter({ hasText: text }).waitFor()
  return page
}

async function choose(page, text, provider) {
  stage = provider + ' previews a same-name room without posting'
  const panel = page.locator('#pending section').filter({ hasText: text })
  const rooms = panel.getByRole('button').filter({ hasText: '四端联调' })
  await rooms.filter({ hasText: TWIN_ID }).click()
  await panel.locator('.room-id').filter({ hasText: TWIN_ID }).waitFor()
  await panel.getByRole('button', { name: '重新选群' }).click()
  const other = await web(TEST_ALICE, 'GET', twinPath + '/messages')
  assert.deepEqual(other.messages, [])
  stage = provider + ' confirms the intended room and original text'
  await rooms.filter({ hasText: ROOM_ID }).click()
  await panel.getByRole('button', { name: '确认发送' }).waitFor()
  assert.ok((await panel.locator('.room-id').textContent()).includes(ROOM_ID))
  assert.equal(await panel.locator('.body').textContent(), text)
  assert.ok(!(await web(TEST_ALICE, 'GET', roomPath + '/messages')).messages.some(m => m.text === text))
  await panel.getByRole('button', { name: '确认发送' }).click()
  await panel.waitFor({ state: 'detached' })
  await page.locator('#messages .body').filter({ hasText: text }).waitFor()
}

function wechat(invite) {
  let page
  const app = { globalData: { origin: 'https://fleet.example.com', app: 'wx' } }
  global.getApp = () => app
  global.Page = value => {
    page = value
    page.messageAttempts = []
    page.setData = data => {
      assert.ok(Buffer.byteLength(JSON.stringify(data)) < 1024 * 1024)
      Object.assign(page.data, structuredClone(data))
    }
  }
  let lost = false, grants = 0
  const decisions = ['reject', 'accept']
  global.wx = {
    hideShareMenu() {},
    login: options => options.success({ code: 'wx-browser-' + ++grants }),
    setClipboardData(options) {
      assert.ok(options.data === invite)
      page.copiedInvite = true
      options.success()
    },
    requestSubscribeMessage(options) {
      assert.deepEqual(options.tmplIds, ['notice-safe'])
      assert.ok(decisions.length)
      options.success({ [options.tmplIds[0]]: decisions.shift() })
    },
    async request(options) {
      const url = new URL(options.url)
      assert.equal(url.origin, app.globalData.origin)
      assert.ok(url.pathname.startsWith('/api/v2/'))
      if (url.pathname === page.expireOnce) {
        page.expireOnce = null
        return options.success({ statusCode: 410 })
      }
      if (options.method === 'POST' && url.pathname.endsWith('/messages')) {
        page.messageAttempts.push(structuredClone(options.data))
        if (page.beforeSend) {
          const change = page.beforeSend
          page.beforeSend = null
          await change()
        }
      }
      if (options.data && options.data.text === privateDraft) return options.fail()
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

async function verifyWeChatOffers(wx) {
  stage = 'WeChat paginates pending directed invitations'
  const rooms = await invitations(TEST_ALICE, TEST_BOB, 6)
  wx.refresh()
  await wait(wx, hud => hud.invitationCount === rooms.length)
  assert.equal(wx.data.hud.invitations.length, 5)
  assert.ok(wx.data.hud.nextOffers)
  wx.offers({ currentTarget: { dataset: { step: 1 } } })
  assert.ok(wx.data.hud.previousOffers)
  const last = wx.data.hud.invitations[0]
  assert.equal(last.id, rooms[0].id)
  assert.equal(last.inviter.name, 'alice')
  assert.equal(last.policy, '仅提醒')
  wx.respond({ currentTarget: { dataset: { action: 'decline', id: last.invitation_id } } })
  await wait(wx, hud => hud.invitationCount === 5 && !hud.previousOffers)
  const join = wx.data.hud.invitations[0]
  assert.equal(join.id, rooms.at(-1).id)
  wx.respond({ currentTarget: { dataset: { action: 'accept', id: join.invitation_id } } })
  await wait(wx, hud => hud.room && hud.room.id === join.id)
  assert.equal(wx.data.hud.invitations.length, 0)
  wx.back()
  assert.equal(wx.data.hud.invitationCount, 4)
  assert.ok(wx.data.hud.rooms.some(room => room.id === join.id))
  assert.ok(!wx.data.hud.rooms.some(room => room.id === last.id))
}

async function verifyNotice(wx, tg, ding) {
  stage = 'WeChat accepts a one-shot reminder'
  wx.notice()
  await wait(wx, hud => hud.notice)
  assert.equal(wx.data.hud.notice.room_name, '四端联调')
  wx.permit()
  await wait(wx, hud => !hud.notice && hud.note.includes('已申请一次提醒'))
  const device = await wx.hub.request('GET', '/me')
  wx.onHide()
  const texts = await fixture('webhooks')
  await choose(tg, texts[0], 'Telegram')
  await choose(ding, texts[1], 'DingTalk')
  transcript.push(...texts)
  const notice = await fixture('notice')
  assert.equal(notice.page, 'pages/index/index')
  stage = 'opening the reminder revalidates an expired WeChat login'
  await web(TEST_BOB, 'POST', '/auth/logout', { session: device.session })
  wx.onShow()
  await wait(wx, hud => !hud.signed && hud.error.includes('登录已过期'))
  assert.equal(wx.hub.session, null)
  assert.equal(wx.data.hud.messages.length, 0)
  assert.equal(wx.data.hud.rooms.length, 0)
  wx.pair()
  await wait(wx, hud => hud.code)
  await approve(TEST_BOB, wx.data.hud.code, 'wx')
  wx.refresh()
  await wait(wx, hud => hud.approval)
  assert.equal(wx.data.hud.approval.user_id, device.id)
  wx.finish({ currentTarget: { dataset: { action: 'confirm' } } })
  stage = 'return to the original room only after fresh pairing'
  await wait(wx, hud => hud.signed && hud.rooms.some(room => room.id === ROOM_ID))
  assert.equal(wx.data.hud.room, null)
  assert.ok(wx.data.hud.rooms.some(room => room.id === TWIN_ID))
  wx.open({ currentTarget: { dataset: { id: ROOM_ID } } })
  await wait(wx, hud => hud.room && hud.room.id === ROOM_ID && hud.messages.length === transcript.length)
  assert.deepEqual(wx.data.hud.messages.map(m => m.text), transcript)
}

async function flutterText(page, text) {
  // Read Flutter's accessible shadow tree including read-only SelectableText fields.
  const fields = page.locator('flt-semantics,flt-semantics-value,input,textarea')
  const deadline = Date.now() + 16000
  while (!await fields.evaluateAll((elements, expected) => elements.some(el =>
    el.getClientRects().length && [el.textContent, el.value, el.getAttribute('aria-label'),
      el.getAttribute('aria-valuetext')].some(value => value && value.includes(expected))), text)) {
    if (Date.now() > deadline) throw new Error('message not displayed')
    await delay(100)
  }
}

async function verifyFlutter(browser, task, reference) {
  stage = 'restore Flutter Web session'
  const page = await browser.newPage({ viewport: { width: 1320, height: 2300 }, serviceWorkers: 'block' })
  page.setDefaultTimeout(22000)
  const [name, value] = TEST_ALICE.split('=')
  await page.context().addCookies([{ name, value, url: origin + '/', httpOnly: true, sameSite: 'Lax' }])
  await page.route('**/*', route =>
    new URL(route.request().url()).origin === origin ? route.continue() : route.abort())
  await page.goto(origin + '/?team=1')
  await page.locator('flt-semantics-placeholder').evaluate(el => el.click())
  const label = text => page.getByText(text).or(page.locator('[aria-label*="' + text + '"]')).first()
  const button = name => page.getByRole('button', { name, exact: true, disabled: false }).first()
  const submit = async (name, route) => {
    stage = 'Flutter Web ' + name
    const [response] = await Promise.all([
      page.waitForResponse(res => new URL(res.url()).pathname === task + route && res.request().method() === 'POST'),
      button(name).click(),
    ])
    assert.ok(response.ok())
    return response.json()
  }
  stage = 'Flutter Web reviews the private task result'
  await button('任务').click()
  await label('Review the approved scope').click()
  await flutterText(page, 'internal output /srv/private')
  stage = 'Flutter Web selects the intended same-name destination'
  await button('审阅并发布摘要').click()
  await label('接收群').click()
  await label('四端联调 · ' + ROOM_ID.slice(0, 8)).click()
  await enterField(page, page.getByLabel('审阅后的摘要').last(), summary)
  const preview = await submit('预览发布', '/preview')
  assert.equal(preview.room, ROOM_ID)
  assert.equal(preview.summary, summary)
  await flutterText(page, ROOM_ID)
  assert.equal((await web(TEST_ALICE, 'GET', roomPath + '/messages')).messages.length, transcript.length)
  const published = await submit('确认发布', '/publish')
  assert.equal(published.task_id, null)
  assert.equal(published.author_kind, 'system')
  assert.equal(published.text, summary)
  assert.deepEqual(await web(TEST_ALICE, 'POST', task.slice('/api/v2'.length) + '/publish',
    { id: preview.id, version: preview.version }), published)
  transcript.push(summary)
  await page.reload()
  await page.locator('flt-semantics-placeholder').evaluate(el => el.click())
  stage = 'Flutter Web opens the shared room by ID'
  await label(TWIN_ID.slice(0, 8)).waitFor()
  const [response] = await Promise.all([
    page.waitForResponse(res => new URL(res.url()).pathname === '/api/v2/conversations/' + ROOM_ID + '/messages'
      && res.request().method() === 'GET'),
    label(ROOM_ID.slice(0, 8)).click(),
  ])
  assert.ok(response.ok())
  const { messages } = await response.json()
  assert.deepEqual(messages.map(m => m.id), [...reference.map(m => m.id), published.id])
  assert.deepEqual(messages.map(m => m.text), transcript)
  assert.deepEqual(messages.map(m => m.author_name), ['alice', 'bob', 'bob', 'alice', 'bob', 'alice', '老王', 'alice'])
  assert.equal(messages[1].reply_to, messages[0].id)
  assert.ok(!JSON.stringify(messages).includes('/srv/private'))
  for (const message of messages) {
    stage = 'Flutter Web message actions #' + message.seq
    await page.getByRole('button', { name: new RegExp('^消息操作 ' + message.seq) }).first().waitFor()
    stage = 'Flutter Web visible text #' + message.seq
    await flutterText(page, message.text)
  }
  await page.close()
  return messages
}

async function verifyPublication(browser, wx, tg, ding) {
  stage = 'Telegram asks the selected group assistant for a summary'
  const prompt = '老王，请总结已经确认的退款规则'
  await tg.locator('#agents').selectOption({ label: '@ 老王' })
  await tg.locator('#text').fill(prompt)
  await tg.locator('#send').click()
  await tg.locator('#messages .body').filter({ hasText: prompt }).waitFor()
  const task = await fixture('task')
  transcript.push(prompt, 'Reply once @codex')
  wx.refresh()
  await wait(wx, hud => hud.messages.length === transcript.length)
  const messages = await verifyFlutter(browser, task, wx.data.hud.messages)
  stage = 'compare the approved publication across all four clients'
  wx.refresh()
  await wait(wx, hud => hud.messages.length === messages.length)
  assert.deepEqual(wx.data.hud.messages, messages)
  assert.equal(wx.data.hud.room.id, ROOM_ID)
  for (const page of [tg, ding]) {
    await page.locator('#messages .body').filter({ hasText: summary }).waitFor()
    assert.deepEqual(await page.locator('#messages .body').allTextContents(), transcript)
    assert.deepEqual(await page.locator('#messages section').evaluateAll(items => items.map(i => i.dataset.id)),
      messages.map(m => m.id))
    assert.deepEqual(await page.locator('#messages .row small').allTextContents(), messages.map(m => '#' + m.seq))
    assert.deepEqual(await page.locator('#messages strong').allTextContents(),
      ['alice', 'bob', 'bob', 'alice', 'bob', 'alice', '老王 · AI', 'alice · 已审阅摘要'])
  }
}

async function verifyGuestMentions(wx, tg, ding) {
  stage = 'internal rooms still offer an Agent without a guest profile'
  const project = await web(TEST_ALICE, 'POST', '/projects', { name: '访客讨论隔离' })
  let agent = await web(TEST_ALICE, 'POST', '/agents', {
    name: '接待助手', scope: 'space', persona: '内部接待说明',
  })
  const room = await web(TEST_ALICE, 'POST', '/conversations', {
    name: '访客讨论', kind: 'group', project_id: project.id, allow_model: true,
    members: [{ kind: 'agent', id: agent.id }],
  })
  const path = '/conversations/' + room.id
  const open = async page => {
    await page.locator('#refresh').click()
    await page.locator('#rooms button').filter({ hasText: room.id }).click()
    await page.locator('#policy').filter({ hasText: room.id }).waitFor()
  }
  await tg.locator('#back').click()
  await open(tg)
  await tg.locator('#agents').selectOption({ value: agent.id })
  await tg.locator('#text').fill(privateDraft)
  stage = 'adding a guest removes a private selection from the owner’s Telegram session'
  const invitation = await web(TEST_ALICE, 'POST', path + '/invites', { version: room.version })
  const joined = await web(TEST_BOB, 'POST', '/conversations/invites/accept', { token: invitation.token })
  assert.equal(joined.internal, false)
  await tg.locator('#policy').filter({ hasText: '含访客' }).waitFor()
  assert.ok(await tg.locator('#agents').isHidden())
  assert.equal(await tg.locator('#agents').inputValue(), '')
  stage = 'Telegram keeps the unsent draft private on automatic guest admission'
  const guest = joined.members.find(m => m.guest)
  assert.ok((await tg.locator('.roster').textContent()).includes('访客 · bob · ' + guest.id))
  assert.ok(await tg.locator('#send').isDisabled())
  await tg.locator('#composer').evaluate(form => form.requestSubmit())
  assert.equal(await tg.locator('#text').inputValue(), privateDraft)
  await tg.getByRole('button', { name: '已核对，继续编辑' }).click()
  assert.ok(await tg.locator('#send').isEnabled())
  await tg.locator('#text').fill('')
  await open(ding)
  assert.ok(await ding.locator('#agents').isHidden())
  wx.open({ currentTarget: { dataset: { id: room.id } } })
  await wait(wx, hud => hud.room && hud.room.id === room.id)
  assert.equal(wx.data.hud.agents.length, 0)
  stage = 'all three channel clients refresh guest eligibility without a new message'
  const setProfile = async guest_persona => {
    agent = await web(TEST_ALICE, 'PATCH', '/agents/' + agent.id, { version: agent.version, guest_persona })
  }
  await setProfile('公开接待说明')
  await Promise.all([tg, ding].map(page => page.locator('#agents').selectOption({ value: agent.id })))
  wx.refresh()
  await wait(wx, hud => hud.agents.length === 1)
  assert.equal(wx.data.hud.agents[0].id, agent.id)
  wx.mention({ detail: { value: 1 } })
  wx.input({ currentTarget: { dataset: { field: 'text' } }, detail: { value: privateDraft } })
  wx.send()
  await wait(wx, hud => hud.hasRetry)
  stage = 'revoking a guest profile clears stale selections and the unacknowledged WeChat mention'
  wx.onHide()
  await setProfile('')
  wx.onShow()
  await wait(wx, hud => !hud.room && hud.note.includes('待重试'))
  assert.equal(wx.hub.retry, null)
  assert.equal(wx.data.text, '')
  await Promise.all([tg, ding].map(page => page.locator('#agents').waitFor({ state: 'hidden' })))
  assert.deepEqual((await web(TEST_ALICE, 'GET', path + '/messages')).messages, [])
  stage = 'a project can still restrict discussion to internal users'
  await setProfile('公开接待说明')
  wx.open({ currentTarget: { dataset: { id: room.id } } })
  await wait(wx, hud => hud.room && hud.agents.length === 1)
  wx.input({ currentTarget: { dataset: { field: 'text' } }, detail: { value: privateDraft } })
  wx.send()
  await wait(wx, hud => hud.hasRetry)
  assert.deepEqual(wx.hub.retry.request.mentions, [])
  const policy = '/projects/' + project.id + '/model-policy'
  const current = await web(TEST_ALICE, 'GET', policy)
  await ding.locator('#text').fill(privateDraft)
  await web(TEST_ALICE, 'POST', policy, {
    version: current.version, models: current.models, discussion_origin: current.gateway,
    runner_origins: [], allow_guests: false,
  })
  // An immediate retry must recheck the audience even before the next poll.
  wx.send()
  await wait(wx, hud => !hud.room && hud.note.includes('待重试'))
  assert.equal(wx.hub.retry, null)
  assert.equal(wx.data.text, '')
  await tg.locator('#agents').waitFor()
  await ding.locator('#policy').filter({ hasText: '当前账号无法发起' }).waitFor()
  assert.ok(await ding.locator('#agents').isHidden())
  assert.ok(await ding.locator('#send').isDisabled())
  assert.ok((await ding.locator('.roster').textContent()).includes('当前账号无法发起'))
  assert.equal(await ding.locator('#text').inputValue(), privateDraft)
  wx.open({ currentTarget: { dataset: { id: room.id } } })
  await wait(wx, hud => hud.room && hud.room.can_discuss === false)
  assert.equal(wx.data.hud.agents.length, 0)
  stage = 'a room change just before Hub admission blocks an uncommitted message'
  const version = wx.data.hud.room.version
  const attempts = wx.messageAttempts.length
  wx.beforeSend = () => web(TEST_ALICE, 'PATCH', path, { version, name: '重新核对受众' })
  wx.input({ currentTarget: { dataset: { field: 'text' } }, detail: { value: '核对后再发' } })
  wx.send()
  await wait(wx, hud => hud.note.includes('核对群成员和发送记录'))
  assert.equal(wx.data.text, '核对后再发')
  assert.equal(wx.hub.retry, null)
  wx.refresh()
  await wait(wx, hud => hud.room && hud.room.version > version)
  assert.equal(wx.messageAttempts.length, attempts + 1)
  assert.equal(wx.messageAttempts.at(-1).room_version, version)
  assert.deepEqual((await web(TEST_ALICE, 'GET', path + '/messages')).messages, [])
  stage = 'WeChat requires the latest roster before sending an edited draft'
  const acknowledge = id => wx.acknowledge({ currentTarget: { dataset: { review: id } } })
  const oldReview = wx.data.hud.review.id
  const update = await web(TEST_ALICE, 'PATCH', path, { version: wx.data.hud.room.version, external: 'notice' })
  wx.refresh()
  await wait(wx, hud => hud.review && hud.review.text.includes('外发仅提醒'))
  acknowledge(oldReview)
  wx.send()
  assert.equal(wx.messageAttempts.length, attempts + 1)
  assert.ok(wx.data.hud.review.text.includes(guest.id))
  acknowledge(wx.data.hud.review.id)
  assert.equal(wx.data.text, '核对后再发')
  assert.deepEqual((await web(TEST_ALICE, 'GET', path + '/messages')).messages, [])
  wx.send()
  await wait(wx, hud => hud.messages.length === 1)
  assert.equal(wx.messageAttempts.at(-1).room_version, update.version)
  assert.equal(wx.data.hud.messages[0].text, '核对后再发')
  assert.equal(wx.data.text, '')
}

async function verifyChannelMembership(wx, tg, ding) {
  const room = wx.data.hud.room
  const path = '/conversations/' + room.id
  const message = wx.data.hud.messages[0]
  const button = (page, name) => page.getByRole('button', { name, exact: true })
  stage = 'only the author can withdraw on paired devices, including the room owner'
  await tg.locator('#messages .body').filter({ hasText: message.text }).waitFor()
  assert.equal(await button(tg, '撤回').count(), 0)
  assert.equal(await button(tg, '退出群聊').count(), 0)
  await button(ding, '撤回').click()
  assert.ok((await ding.locator('#composer .room-id').textContent()).includes(room.id))
  await button(ding, '取消').click()
  await button(ding, '撤回').click()
  stage = 'an edit on Web invalidates withdrawal in DingTalk and WeChat'
  wx.withdraw({ currentTarget: { dataset: { id: message.id } } })
  const stale = wx.data.hud.removal.id
  await web(TEST_BOB, 'PATCH', path + '/messages/' + message.id, { version: message.version, text: '修正后的需求' })
  wx.refresh()
  await wait(wx, hud => !hud.removal && hud.messages[0].text === '修正后的需求')
  const confirm = id => wx.confirmRemoval({ currentTarget: { dataset: { removal: id } } })
  confirm(stale)
  await ding.locator('#messages .body').filter({ hasText: '修正后的需求' }).waitFor()
  assert.equal(await button(ding, '确认撤回').count(), 0)
  await button(ding, '撤回').click()
  await button(ding, '确认撤回').click()
  await tg.locator('#messages .body').filter({ hasText: '消息已撤回' }).waitFor()
  wx.refresh()
  await wait(wx, hud => hud.messages[0].withdrawn)
  stage = 'WeChat leaves voluntarily and the second device clears its draft and history'
  wx.leave()
  wx.cancelRemoval()
  assert.equal(wx.data.hud.room.id, room.id)
  wx.leave()
  confirm(wx.data.hud.removal.id)
  await wait(wx, hud => !hud.room && !hud.rooms.some(r => r.id === room.id))
  assert.deepEqual(wx.data.hud.messages, [])
  await ding.locator('#chat').waitFor({ state: 'hidden' })
  assert.equal(await ding.locator('#text').inputValue(), '')
  assert.equal(await ding.locator('#messages .body').count(), 0)
  stage = 'owner shares a short invitation from Telegram, re-entry starts with no history'
  await tg.locator('#policy').filter({ hasText: 'AI 讨论已允许' }).waitFor()
  await tg.evaluate(() => { window.testCopied = '' })
  await button(tg, '生成十分钟邀请').click()
  await button(tg, '复制群邀请码').click()
  await tg.locator('#status').filter({ hasText: '已复制群邀请码' }).waitFor()
  const token = await tg.evaluate(() => window.testCopied)
  assert.ok(/^[0-9a-f]{64}$/.test(token) && !(await tg.locator('body').textContent()).includes(token))
  const preview = await web(TEST_BOB, 'POST', '/conversations/invites/preview', { token })
  assert.equal(preview.id, room.id)
  assert.ok(preview.expires * 1000 - Date.now() <= 600000)
  const joined = await web(TEST_BOB, 'POST', '/conversations/invites/accept', { token })
  assert.ok(joined.generation > room.generation)
  assert.deepEqual((await web(TEST_BOB, 'GET', path + '/messages')).messages, [])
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
    assert.ok(wx.data.hud.canCopyInvite && !wx.copiedInvite)
    assert.ok(!JSON.stringify(wx.data).includes(ticket.token))
    await wx.copyInvitation()
    assert.ok(wx.copiedInvite && wx.data.hud.note.includes('已复制群邀请码'))
    stage = 'WeChat clears an expired pairing without a login grant warning'
    wx.pair()
    await wait(wx, hud => hud.code)
    wx.expireOnce = '/api/v2/channels/pair/check'
    wx.refresh()
    await wait(wx, hud => hud.error.includes('配对码已失效'))
    assert.ok(!wx.data.hud.error.includes('6 秒') && !wx.data.hud.code && !wx.hub.proof)
    assert.ok(wx.data.hud.canCopyInvite)
    wx.pair()
    await wait(wx, hud => hud.code)
    const code = wx.data.hud.code
    wx.onHide()
    assert.ok(!wx.data.hud.code)
    assert.ok(!wx.data.hud.canCopyInvite)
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
    await verifyWeChatOffers(wx)
    stage = 'decline WeChat subscription'
    wx.open({ currentTarget: { dataset: { id: ROOM_ID } } })
    await wait(wx, hud => hud.messages.length === 2)
    wx.expireOnce = '/api/v2/channels/preview'
    wx.notice()
    await wait(wx, hud => hud.error.includes('操作已失效'))
    assert.ok(wx.data.hud.signed && !wx.data.hud.error.includes('配对'))
    assert.equal(wx.data.hud.room.id, ROOM_ID)
    wx.notice()
    await wait(wx, hud => hud.notice)
    wx.permit()
    await wait(wx, hud => !hud.notice && hud.note.includes('未授权'))
    stage = 'WeChat lost receipt'
    const originalVersion = wx.data.hud.room.version
    wx.input({ currentTarget: { dataset: { field: 'text' } }, detail: { value: transcript[2] } })
    wx.refresh() // A background poll must not swallow the user's immediate tap.
    wx.send()
    await wait(wx, hud => hud.hasRetry)
    assert.equal(wx.messageAttempts.length, 1)
    assert.equal(wx.messageAttempts[0].room_version, originalVersion)
    wx.onHide()
    const revised = await web(TEST_ALICE, 'PATCH', roomPath, { version: originalVersion, name: '四端联调' })
    assert.ok(revised.version > originalVersion)
    wx.onShow()
    await wait(wx, hud => hud.room && hud.hasRetry)
    assert.equal(wx.data.hud.room.version, revised.version)
    wx.send()
    await wait(wx, hud => !hud.hasRetry && hud.messages.length === 3)
    assert.equal(wx.messageAttempts.length, 2)
    assert.deepEqual(wx.messageAttempts[1], wx.messageAttempts[0])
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
    await verifyNotice(wx, tg, ding)
    await verifyPublication(browser, wx, tg, ding)
    stage = 'conceal a paused channel and recheck before resume'
    await web(TEST_ALICE, 'POST', '/channels/admin', { app: 'ding', paused: true })
    await ding.locator('#chat').waitFor({ state: 'hidden' })
    assert.equal(await ding.locator('#messages .body').count(), 0)
    assert.ok(await ding.locator('#logout').isVisible())
    assert.equal(await tg.locator('#messages .body').count(), transcript.length)
    await web(TEST_ALICE, 'POST', '/channels/admin', { app: 'ding', paused: false })
    await ding.locator('#messages .body').filter({ hasText: summary }).waitFor()
    assert.deepEqual(await ding.locator('#messages .body').allTextContents(), transcript)
    stage = 'discard privileged history and pending retry on background role change'
    const room = await web(TEST_ALICE, 'GET', '/conversations/' + ROOM_ID)
    const bob = await web(TEST_BOB, 'GET', '/me')
    assert.equal(wx.data.hud.room.internal, true)
    wx.input({ currentTarget: { dataset: { field: 'text' } }, detail: { value: privateDraft } })
    wx.send()
    await wait(wx, hud => hud.hasRetry)
    wx.onHide()
    await web(TEST_ALICE, 'POST', '/projects/' + room.project_id + '/members', { user: bob.id, role: 'viewer' })
    wx.onShow()
    await wait(wx, hud => hud.note.includes('可见范围已变化'))
    assert.equal(wx.data.hud.messages.length, 0)
    assert.equal(wx.data.hud.hasRetry, false)
    assert.equal(wx.hub.retry, null)
    assert.equal(wx.data.text, '')
    await ding.locator('#chat').waitFor({ state: 'hidden' })
    assert.equal(await ding.locator('#messages .body').count(), 0)
    const visible = (await web(TEST_BOB, 'GET', roomPath + '/messages')).messages
    assert.equal(visible.at(-1).text, summary)
    wx.open({ currentTarget: { dataset: { id: ROOM_ID } } })
    await wait(wx, hud => hud.room && !hud.room.internal && hud.messages.length === visible.length)
    assert.deepEqual(wx.data.hud.messages, visible)
    await ding.locator('#rooms button').filter({ hasText: ROOM_ID }).click()
    await ding.locator('#messages .body').filter({ hasText: summary }).waitFor()
    assert.deepEqual(await ding.locator('#messages .body').allTextContents(), visible.map(m => m.text))
    stage = 'remove member during background'
    wx.onHide()
    await web(TEST_ALICE, 'DELETE', '/conversations/' + ROOM_ID + '/members/user/' + bob.id + '?version=' + room.version)
    wx.onShow()
    await wait(wx, hud => hud.note.includes('成员资格已变化'))
    assert.equal(wx.data.hud.messages.length, 0)
    await ding.locator('#chat').waitFor({ state: 'hidden' })
    await verifyGuestMentions(wx, tg, ding)
    await verifyChannelMembership(wx, tg, ding)
    stage = 'logout'
    for (const page of [tg, ding]) {
      await page.locator('#logout').click()
      await page.locator('#start').waitFor()
      assert.equal(await page.locator('#messages .body').count(), 0)
    }
    assert.equal(await tg.locator('#start').textContent(), '关闭小程序')
    await tg.locator('#start').click()
    assert.ok(await tg.evaluate(() => window.testClosed))
    wx.logout()
    await wait(wx, hud => !hud.signed)
    assert.equal(wx.hub.session, null)
  } finally {
    wx.onUnload()
  }
}

;(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_BIN })
  try { await verify(browser) }
  finally { await browser.close() }
})().catch(error => {
  // Never put platform grants or session information in Actions logs.
  console.error('Isolated channel client check failed at', stage, error.name)
  process.exitCode = 1
}).finally(() => input.close())
