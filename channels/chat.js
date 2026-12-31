'use strict'
const byId = id => document.getElementById(id)
const params = new URLSearchParams(location.search)
const telegram = document.body.dataset.provider === 'telegram'
const mini = window.Telegram && window.Telegram.WebApp
let telegramAttempted = false
if (mini) {
  mini.ready()
  mini.expand()
}

function grant() {
  if (telegram) {
    if (mini && mini.initData && !telegramAttempted) {
      telegramAttempted = true
      return Promise.resolve(mini.initData)
    }
    return Promise.reject({ status: 401 })
  }
  return new Promise((resolve, reject) => {
    const dd = window.dd
    const corpId = params.get('corp_id')
    const fail = () => reject({ status: 401 })
    if (!dd || !corpId) return fail()
    const deadline = setTimeout(fail, 12000)
    dd.ready(() => {
      const ok = result => {
        clearTimeout(deadline)
        const code = result.authCode || result.code
        if (code) resolve(code)
        else fail()
      }
      if (typeof dd.requestAuthCode === 'function') {
        dd.requestAuthCode({ corpId, success: ok, fail })
      } else if (dd.runtime && dd.runtime.permission) {
        dd.runtime.permission.requestAuthCode({ corpId, onSuccess: ok, onFail: fail })
      } else fail()
    })
  })
}

async function transport(method, route, headers, body) {
  const signal = new AbortController()
  const timeout = setTimeout(() => signal.abort(), 15000)
  try {
    const request = await fetch(route, {
      method, credentials: 'omit', referrerPolicy: 'no-referrer', redirect: 'error',
      cache: 'no-store', headers: Object.assign({ 'Content-Type': 'application/json' }, headers),
      body: body ? JSON.stringify(body) : undefined, signal: signal.signal,
    })
    if (!request.ok) throw { status: request.status }
    return await request.json()
  } finally {
    clearTimeout(timeout)
  }
}

// Use text nodes for every name, message and confirmation received from the Hub.
function node(tag, value, style) {
  const el = document.createElement(tag)
  if (style) el.className = style
  if (value != null) el.textContent = value
  return el
}
function action(name, fn, style) {
  const button = node('button', name, style)
  button.type = 'button'
  button.onclick = fn
  return button
}
function card() { return node('section', null, 'card') }
function roomIdentity(room) {
  const label = node('span', room.name)
  label.append(node('small', '会话 ID · ' + room.id, 'room-id'))
  return label
}
const chat = new window.FunFleetHub(params.get('app') || '', transport, render, params.get('invite'),
  () => byId('text').value || byId('topic').value)
const roomAction = node('div')
byId('policy').after(roomAction)
const copyCode = () => chat.copyInvitation(token => navigator.clipboard.writeText(token))
const review = node('section')
review.setAttribute('aria-live', 'polite')
byId('send').before(review)
if (params.has('invite')) {
  params.delete('invite')
  const url = new URL(location.href)
  url.search = params.toString()
  history.replaceState(history.state, '', url)
}
const previous = {}
function changed(name, value) {
  const next = JSON.stringify(value)
  if (previous[name] === next) return false
  previous[name] = next
  return true
}

function identity(ui) {
  const box = byId('challenge')
  box.replaceChildren()
  byId('start').hidden = !!ui.approval || (telegram && !!ui.code)
  byId('start').textContent = telegramAttempted ? '关闭小程序' : ui.code ? '重新获取配对码' : '获取配对码'
  if (ui.canCopyInvite) {
    box.append(node('p', '首次登录请复制群邀请码，在浏览器打开 ' + location.origin +
      '，粘贴到「邀请码」栏后完成统一登录。已有账号可直接登录。'),
    action('复制群邀请码', copyCode),
    node('p', '群邀请码仅用于登录和入群。配对码用于关联本设备，两个码都请勿转发。'))
  }
  if (ui.approval) {
    box.append(node('h2', '请确认是你的账号'), node('p', ui.approval.account + ' → ' + ui.approval.name),
      node('small', ui.approval.user_id), node('br'),
      action('确认是我', () => chat.finish(true), 'primary'),
      action('账号不符，取消', () => chat.finish(false)))
  } else if (ui.code) {
    box.append(node('p', '账号 ' + ui.account),
      node('p', '在 ' + location.origin + ' 的渠道设置里输入此码。五分钟内有效，请勿转发。'),
      node('code', ui.code), action('我已在网页确认', () => chat.tick()))
  }
  if (telegramAttempted && !ui.approval && !ui.signed) {
    box.append(node('p', '每次打开 Telegram 小程序只可获取一次配对码。需要新码时请关闭小程序，从 Bot 重新打开。'))
  }
}

function invitations(offers) {
  const section = byId('invitation')
  section.replaceChildren()
  if (!offers.length) return
  section.append(node('h2', '待处理邀请 · ' + offers.length))
  for (const item of offers) {
    const panel = card()
    panel.append(node('h2', '邀请加入「' + item.name + '」'),
      node('small', '会话 ID · ' + item.id, 'room-id'),
      node('p', '邀请人 · ' + item.inviter.name),
      node('small', '用户 ID · ' + item.inviter.id, 'room-id'))
    if (item.project_bound) panel.append(node('p', '加入此群不会授予新的项目权限。'))
    panel.append(node('p', '加入后可见新消息，当前起点 #' + item.visible_from +
      ' · AI 讨论' + (item.allow_model ? '已允许' : '关闭') + ' · 外发' + item.policy),
    node('small', '有效期至 ' + item.deadline), node('br'),
    action('确认加入', () => item.directed ? chat.respond(item.invitation_id, true) : chat.accept(), 'primary'),
    item.directed ? action('拒绝邀请', () => chat.respond(item.invitation_id, false)) : action('暂不加入', () => chat.dismiss()))
    section.append(panel)
  }
}

function choices(ui) {
  const box = byId('pending')
  box.replaceChildren()
  for (const draft of ui.pending) {
    const panel = card()
    const selected = ui.selected && ui.selected.draft === draft.id ? ui.selected : null
    if (selected) {
      panel.append(node('h2', '发送到「' + selected.room_name + '」？'),
        node('small', '会话 ID · ' + selected.room_id, 'room-id'), node('div', selected.text, 'body'),
        action('确认发送', () => chat.confirm(), 'primary'),
        action('重新选群', () => chat.patch({ selected: null })))
    } else {
      panel.append(node('h2', '来自 ' + draft.app + ' · 尚未发送'), node('div', draft.text, 'body'),
        node('small', '请选择目标群并核对内容'), node('br'))
      for (const room of draft.rooms) {
        const choice = action(null, () => chat.choose(draft.id, room.id), 'choose-room')
        choice.append(roomIdentity(room))
        panel.append(choice)
      }
    }
    box.append(panel)
  }
}

function transcript(ui) {
  const target = byId('messages')
  const previousHeight = document.documentElement.scrollHeight
  const first = target.firstElementChild
  const prepend = first && ui.messages[0] && first.dataset.id !== ui.messages[0].id
  const nearEnd = window.scrollY + window.innerHeight + 100 > previousHeight
  target.replaceChildren()
  if (!ui.messages.length) target.append(node('p', '还没有消息。'))
  for (const m of ui.messages) {
    const item = card()
    if (chat.session && m.author_kind === 'user' && m.author_id === chat.session.user_id) item.classList.add('mine')
    item.dataset.id = m.id
    const heading = node('div', null, 'row')
    const kind = m.author_kind === 'agent' ? ' · AI' : m.kind === 'summary' ? ' · 已审阅摘要' : ''
    heading.append(node('strong', m.author_name + kind), node('small', '#' + m.seq))
    item.append(heading)
    if (m.topic) item.append(node('small', '话题 · ' + m.topic))
    if (m.reply_to) {
      const cited = ui.messages.find(v => v.id === m.reply_to)
      item.append(node('p', cited && !cited.withdrawn ? '回复 #' + cited.seq + ' · ' + cited.author_name : '引用不可用或在更早的记录中'))
    }
    item.append(node('div', m.withdrawn ? '消息已撤回' : m.text, 'body'))
    if (!m.withdrawn && m.attachments.length) item.append(node('small', '请在网页查看私有附件。'))
    if (!m.withdrawn && !m.task_id) item.append(action('引用回复', () => chat.reply(m.id), 'quiet'))
    if (chat.ownMessage(m)) item.append(action('撤回', () => chat.withdraw(m.id), 'quiet'))
    target.append(item)
  }
  if (prepend) window.scrollBy(0, document.documentElement.scrollHeight - previousHeight)
  else if (ui.room && (!first || nearEnd)) window.scrollTo(0, document.documentElement.scrollHeight)
}

function render(ui) {
  const status = byId('status')
  status.className = ui.error ? 'error' : ''
  status.textContent = ui.busy ? '正在同步…' : (ui.error || ui.note)
  byId('logout').hidden = !ui.signed
  byId('pair').hidden = ui.signed
  byId('workspace').hidden = !ui.signed
  byId('chat').hidden = !ui.room
  byId('inbox').hidden = !!ui.room
  if (changed('pair', [ui.approval, ui.code, ui.canCopyInvite, ui.signed, telegramAttempted])) identity(ui)
  const offers = chat.offers()
  if (changed('invite', offers)) invitations(offers)
  if (changed('pending', [ui.pending, ui.selected])) choices(ui)
  byId('welcome').textContent = ui.name + ' 的群聊'
  if (changed('rooms', ui.rooms)) {
    const rooms = byId('rooms')
    rooms.replaceChildren()
    if (!ui.rooms.length) rooms.append(node('p', '暂无已加入的群聊。'))
    for (const room of ui.rooms) {
      const button = action(null, () => chat.open(room.id), 'card')
      button.append(roomIdentity(room))
      button.append(node('small', room.unread ? room.unread + ' 条未读' : '已读', 'tag'))
      rooms.append(button)
    }
  }
  if (changed('room', ui.room && ui.room.id)) byId('composer').reset()
  byId('title').textContent = ui.room ? ui.room.name : ''
  byId('policy').textContent = ui.room ? '外发' + ui.room.policy + ' · AI 讨论' + ui.room.discussion : ''
  if (ui.room) byId('policy').append(node('small', '会话 ID · ' + ui.room.id, 'room-id'))
  if (changed('roomAction', [ui.room && ui.room.kind, ui.canInvite, !!ui.share])) {
    roomAction.replaceChildren()
    if (ui.canInvite) {
      roomAction.append(ui.share ? action('复制群邀请码', copyCode)
        : action('生成十分钟邀请', () => chat.createInvitation()))
    } else if (ui.room && ui.room.kind === 'group') {
      roomAction.append(action('退出群聊', () => chat.leave(), 'quiet'))
    }
  }
  byId('older').hidden = !ui.more
  if (changed('agents', ui.agents)) {
    const select = byId('agents')
    select.replaceChildren(new Option('不提及', ''))
    for (const agent of ui.agents) select.add(new Option('@ ' + agent.name, agent.id))
    select.hidden = !ui.agents.length
  }
  byId('agents').value = ui.mention
  byId('reply').hidden = !ui.reply
  byId('reply').textContent = ui.reply ? '回复 #' + ui.reply.seq + ' · 取消' : ''
  if (changed('review', [ui.review, ui.removal])) {
    review.replaceChildren()
    if (ui.removal) {
      const { id, text, label } = ui.removal
      review.append(roomIdentity(ui.room), node('p', text),
        action('取消', () => chat.patch({ removal: null })),
        action('确认' + label, () => chat.confirmRemoval(id)))
    } else if (ui.review) {
      const { id, text } = ui.review
      const roster = node('p', text, 'roster')
      roster.tabIndex = 0
      review.append(roster, action('已核对，继续编辑', () => chat.acknowledge(id)))
    }
  }
  byId('send').textContent = ui.hasRetry ? '原样重试' : '发送'
  byId('text').required = !ui.hasRetry
  if (changed('messages', ui.messages)) transcript(ui)
  for (const button of document.querySelectorAll('button')) button.disabled = ui.busy
  byId('send').disabled = ui.busy || !!ui.review || !!ui.removal
}
byId('start').onclick = () => {
  if (!telegramAttempted) return chat.pair(grant)
  if (mini && typeof mini.close === 'function') mini.close()
  else chat.patch({ note: '请关闭当前页面，从 Telegram Bot 重新打开小程序。' })
}
byId('refresh').onclick = () => chat.tick()
byId('logout').onclick = () => chat.logout()
byId('older').onclick = () => chat.older()
byId('back').onclick = () => chat.back()
byId('reply').onclick = () => chat.reply(null)
byId('agents').onchange = event => chat.patch({ mention: event.target.value })
byId('composer').onsubmit = event => {
  event.preventDefault()
  chat.send(byId('text').value, byId('topic').value.trim(), () => byId('composer').reset())
}
function foreground() { document.hidden ? chat.hide() : chat.show() }
document.addEventListener('visibilitychange', foreground)
window.addEventListener('pagehide', () => chat.hide())
window.addEventListener('pageshow', foreground)
render(chat.ui)
foreground()
