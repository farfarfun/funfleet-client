// Shared by WeChat, DingTalk and Telegram. No persisted credentials or transcript.
// The injected transport supplies only same-origin HTTP and the platform login grant.
const path = id => '/conversations/' + encodeURIComponent(id)
const policy = mode => ({ off: '关闭', notice: '仅提醒', full: '允许正文' })[mode] || '关闭'
function hasGuests(room) {
  if (typeof room.has_guests === 'boolean') return room.has_guests
  return (room.members || []).some(m => m.kind === 'user' && m.guest === true)
}
function describe(room) {
  const discussion = !room.allow_model ? '关闭'
    : room.can_discuss === false ? '当前账号无法发起'
    : hasGuests(room) ? '含访客，仅限对访客开放的助手' : '已允许'
  return Object.assign({}, room, { policy: policy(room.external), discussion })
}
function mentionable(room) {
  if (!room.allow_model || room.can_discuss !== true) return []
  const mixed = hasGuests(room)
  return room.members.filter(m => m.kind === 'agent' && (!mixed || m.guest_ready === true))
}
function guestAccess(room) {
  if (!hasGuests(room)) return null
  const agents = room.members.filter(m => m.kind === 'agent' && m.guest_ready === true)
  return JSON.stringify([room.version, agents.map(m => m.id).sort()])
}
const offer = (item, directed) => Object.assign(describe(item), {
  directed, deadline: new Date(item.expires * 1000).toLocaleString(),
})
const empty = () => ({
  rooms: [], room: null, messages: [], more: false, pending: [], selected: null,
  reply: null, mention: '', agents: [], invitations: [], invitation: null, share: '', notice: null,
  code: '', account: '', approval: null, signed: false, name: '', template: '',
  error: '', note: '', busy: false, canInvite: false, hasRetry: false, review: null, removal: null,
})

class Hub {
  constructor(app, transport, render, invitation, hasDraft) {
    this.app = app
    this.transport = transport
    this.render = render
    this.hasDraft = hasDraft
    // A shared link is untrusted. Never put arbitrary query text on the
    // clipboard when the user asks for a Hub invitation.
    this.invitation = typeof invitation === 'string' && /^[a-f0-9]{64}$/.test(invitation) ? invitation : ''
    this.ui = empty()
    this.visible = false
    this.epoch = 0
    this.session = null
    this.proof = ''
    this.challenge = null
    this.retry = null
    this.after = 0
    this.counter = 0
  }

  patch(values) {
    Object.assign(this.ui, values)
    this.ui.canCopyInvite = !!(this.visible && this.invitation && !this.session && !this.ui.approval)
    this.render(this.ui)
  }

  async request(method, route, body) {
    const epoch = this.epoch
    const headers = {}
    if (this.session) {
      headers.Authorization = 'Bearer ' + this.session.token
      headers['X-FunFleet-Space'] = this.session.space
    }
    const result = await this.transport(method, '/api/v2' + route, headers, body)
    if (epoch !== this.epoch) throw { status: 0 }
    return result
  }

  async run(work, quiet = false) {
    if (!this.visible || (this.running && (quiet || !this.polling))) return
    // A tap takes precedence over a background read. Ignore the stale reply.
    if (this.running) this.epoch++
    const epoch = this.epoch
    this.running = true
    this.polling = quiet
    if (!quiet) this.patch({ busy: true, error: '', note: '' })
    try {
      await work()
    } catch (err) {
      if (epoch !== this.epoch) return
      const code = err && err.status
      if (code === 401) this.reset()
      if (code === 403 || code === 404) {
        this.clearRoom()
        this.patch({ rooms: [], pending: [], invitation: null, invitations: [] })
      }
      if (code === 503 && this.session) this.conceal()
      const error = {
        400: '请检查输入后重试。',
        401: '登录已过期或未通过验证，请重新打开应用完成配对。',
        403: '当前账号未获授权，请核对账号和群成员资格。',
        404: '邀请或群聊已不可用，请重新核对。',
        409: '信息已变化或身份已绑定，请刷新并重新确认。',
        410: err && err.staleGrant
          ? '平台登录凭证已失效。请至少等待 6 秒，再重新打开应用获取配对码。'
          : this.session ? '操作已失效，请刷新后重试。' : '配对码已失效，请重新获取。',
        429: '操作过于频繁，请稍后重试。',
        503: '渠道已暂停或暂时不可用，请在网页查看。',
      }[code] || '连接中断，请检查网络后重试。'
      if (code === 410 && !this.session) {
        this.proof = ''
        this.challenge = null
        this.patch({ approval: null, code: '', account: '' })
      }
      this.patch({ error, hasRetry: !!this.retry })
    } finally {
      if (epoch === this.epoch) {
        this.running = false
        if (!quiet) this.patch({ busy: false })
      }
    }
  }

  reset() {
    this.session = null
    this.resume = null
    this.proof = ''
    this.challenge = null
    this.retry = null
    this.after = 0
    this.ui = empty()
    this.patch({ busy: !!this.running && !this.polling })
  }

  clearRoom() {
    this.resume = null
    this.retry = null
    this.after = 0
    this.patch({
      room: null, messages: [], agents: [], more: false, share: '', notice: null,
      selected: null, mention: '', reply: null, canInvite: false, hasRetry: false, review: null, removal: null,
    })
  }

  back() {
    if (this.running && !this.polling) return
    if (this.running) this.epoch++
    this.running = false
    this.clearRoom()
  }

  show() {
    if (this.visible) return
    this.visible = true
    if (this.invitation && !this.session) this.patch({})
    this.tick()
    this.timer = setInterval(() => this.tick(), 4000)
  }

  hide() {
    this.visible = false
    this.epoch++
    clearInterval(this.timer)
    this.running = false
    this.conceal()
  }

  conceal() {
    if (this.ui.room) {
      const { id, generation, internal, visible_from } = this.ui.room
      this.resume = { id, generation, internal, visible_from }
    }
    // Show nothing from the previous screen until membership is checked again.
    this.patch(Object.assign(empty(), { signed: !!this.session }))
  }

  tick() {
    if (this.session) return this.run(() => this.sync(), true)
    if (this.proof && !this.ui.approval) return this.run(() => this.check(), true)
  }

  pair(grant) {
    return this.run(async () => {
      const epoch = this.epoch
      const code = await grant()
      if (epoch !== this.epoch) return
      const result = await this.request('POST', '/channels/pair/start', { app: this.app, code })
        .catch(error => {
          // Only a rejected platform grant needs the post-revocation delay.
          if (error && error.status === 410) throw { status: 410, staleGrant: true }
          throw error
        })
      this.proof = result.proof
      this.challenge = { code: result.code, account: result.account, approval: null }
      this.patch(this.challenge)
    })
  }

  async check() {
    const result = await this.request('POST', '/channels/pair/check', { proof: this.proof })
    if (result.state === 'ready') this.patch({ approval: result, code: '', error: '' })
    else if (this.challenge && !this.ui.code) this.patch(this.challenge)
  }

  finish(confirm) {
    return this.run(async () => {
      const result = await this.request('POST', '/channels/pair/finish', { proof: this.proof, confirm })
      const name = this.ui.approval.name
      this.reset()
      if (!confirm) return
      this.session = Object.assign({ name }, result)
      this.patch({ signed: true, name, template: result.template || '' })
      await this.sync()
    })
  }

  logout() {
    return this.run(async () => {
      const session = this.session
      try {
        await this.request('POST', '/auth/logout', {})
      } finally {
        if (this.session === session) {
          this.invitation = ''
          this.reset()
        }
      }
    })
  }

  checkRetry(room) {
    const pending = this.retry
    if (!pending) return true
    const agents = mentionable(room)
    if (pending.request.generation === room.generation && (!pending.internal || room.internal) &&
        room.visible_from <= pending.visibleFrom && pending.guests === guestAccess(room) &&
        pending.request.mentions.every(id => agents.some(agent => agent.id === id))) return true
    this.clearRoom()
    this.patch({ note: '群成员或权限已变化，已清除待重试的消息。请重新进群核对发送记录。' })
    return false
  }

  async sync() {
    const result = await this.request('GET', '/conversations')
    if (this.ui.share && Date.now() >= this.shareExpires) this.patch({ share: '' })
    const rooms = result.conversations.map(describe)
    const invitations = (result.invitations || []).map(item => offer(item, true))
    const selected = this.ui.room || this.resume
    this.resume = null
    const room = selected && rooms.find(r => r.id === selected.id && r.generation === selected.generation)
    const narrower = room && ((selected.internal && !room.internal) || room.visible_from > selected.visible_from)
    if (narrower || (selected && !room)) {
      this.clearRoom()
      this.patch({ note: narrower ? '群消息可见范围已变化，请重新进入。' : '群成员资格已变化，已清除历史。' })
    }
    this.patch({ rooms, invitations, name: this.session.name, template: this.session.template || '' })
    if (room && !narrower && this.checkRetry(room)) {
      // Agent permissions can change without a message or room version change.
      const agents = mentionable(room)
      if (this.ui.mention && !agents.some(agent => agent.id === this.ui.mention)) {
        this.patch({ mention: '', note: '所选助手已不可用，已取消提及。' })
      }
      const previous = this.ui.room
      if (!previous || room.version !== previous.version || room.internal !== previous.internal ||
          guestAccess(room) !== guestAccess(previous)) {
        // Reload past mentions under the new visibility rules.
        await this.load(room)
      } else {
        this.patch({ room, agents })
        if (this.after !== room.seq) await this.delta(room)
      }
    }
    const data = await this.request('GET', '/channels/pending')
    this.patch({
      pending: data.pending, hasRetry: !!this.retry, error: this.retry ? this.ui.error : '',
      selected: this.ui.selected && data.pending.some(d => d.id === this.ui.selected.draft) ? this.ui.selected : null,
    })
    if (this.invitation && !this.ui.invitation) await this.invitePreview()
  }

  open(id) {
    return this.run(async () => {
      this.clearRoom()
      const room = await this.request('GET', path(id))
      await this.load(describe(room))
    })
  }

  async load(room) {
    const page = await this.request('GET', path(room.id) + '/messages?limit=40')
    if (page.generation !== room.generation) { this.clearRoom(); return }
    const old = this.ui.room
    const changed = old && (old.version !== room.version || guestAccess(old) !== guestAccess(room))
    this.after = page.seq
    this.patch({
      room, messages: page.messages, more: page.more, agents: mentionable(room),
      review: changed && !this.retry && this.hasDraft() ? this.audience(room) : this.ui.review,
      canInvite: room.kind === 'group' && room.owner_id === this.session.user_id,
      reply: null, mention: '', share: '', notice: null, removal: null,
    })
    await this.receipt(room)
  }

  older() {
    return this.run(async () => {
      const room = this.ui.room
      const before = this.ui.messages[0].seq
      const page = await this.request('GET', path(room.id) + '/messages?limit=40&before=' + before)
      if (page.generation !== room.generation) { this.clearRoom(); return }
      this.patch({ messages: page.messages.concat(this.ui.messages), more: page.more })
    })
  }

  async delta(room) {
    const messages = new Map(this.ui.messages.map(m => [m.id, m]))
    let cursor = this.after
    let page
    do {
      page = await this.request('GET', path(room.id) + '/events?after=' + cursor + '&generation=' + room.generation)
      if (page.generation !== room.generation) { this.clearRoom(); return }
      if (page.reset) return this.load(room)
      for (const event of page.events) {
        if (event.message) messages.set(event.message.id, event.message)
      }
      cursor = page.next
    } while (page.more)
    this.after = cursor
    const reply = this.ui.reply && messages.get(this.ui.reply.id)
    const removal = this.ui.removal
    const target = removal && removal.message && messages.get(removal.message)
    this.patch({
      room, messages: Array.from(messages.values()).sort((a, b) => a.seq - b.seq),
      reply: reply && !reply.withdrawn ? reply : null,
      removal: removal && removal.message && (!target || target.version !== removal.version) ? null : removal,
    })
    await this.receipt(room)
  }

  async receipt(room) {
    if (this.visible && !this.readingOlder && this.after > room.last_read_seq) {
      await this.request('PUT', path(room.id) + '/receipt', { generation: room.generation, seq: this.after })
    }
  }

  reply(id) {
    this.patch({ reply: this.ui.messages.find(m => m.id === id && !m.withdrawn) || null })
  }

  ownMessage(m) {
    return this.session && m.author_kind === 'user' && m.author_id === this.session.user_id &&
      !m.withdrawn && !m.task_id
  }

  withdraw(id) {
    const message = this.ui.messages.find(m => m.id === id)
    if (!message || !this.ownMessage(message)) return
    this.patch({ removal: {
      id: ++this.counter, message: id, version: message.version, label: '撤回',
      text: '撤回自己的消息 #' + message.seq + '？附件将删除，已发到外部的副本可能仍可见。',
    } })
  }

  leave() {
    const room = this.ui.room
    if (!room || room.kind !== 'group' || room.owner_id === this.session.user_id) return
    this.patch({ removal: {
      id: ++this.counter, version: room.version, label: '退出群聊',
      text: '退出后清除本机草稿和群记录。再次加入只能看新消息。已发送的内容不会撤回。',
    } })
  }

  confirmRemoval(id) {
    const { room, removal } = this.ui
    if (!room || !removal || removal.id !== id) return
    return this.run(async () => {
      this.patch({ removal: null })
      const target = removal.message ? '/messages/' + encodeURIComponent(removal.message)
        : '/members/user/' + encodeURIComponent(this.session.user_id)
      await this.request('DELETE', path(room.id) + target + '?version=' + removal.version)
      if (!removal.message) {
        this.clearRoom()
        this.patch({ rooms: this.ui.rooms.filter(r => r.id !== room.id), pending: [], note: '已退出群聊。' })
      }
      await this.sync()
    })
  }

  audience(room) {
    const members = room.members.map(m => (m.kind === 'agent' ? 'AI' : m.guest ? '访客' : '成员') +
      ' · ' + m.name + ' · ' + m.id)
    return { id: ++this.counter, text: '群资料已变更，请核对草稿接收人。\n' + room.name + ' · ' + room.id +
      '\n外发' + room.policy + ' · AI 讨论' + room.discussion + '\n当前可见成员\n' + members.join('\n') }
  }

  acknowledge(id) {
    // A tap on a previous roster must not approve a later membership change.
    if (this.ui.review && this.ui.review.id === id && !this.ui.busy) this.patch({ review: null })
  }

  send(text, topic, onAccepted) {
    const room = this.ui.room
    if (!room || this.ui.review || this.ui.removal || (!this.retry && !text.trim())) return
    if (this.retry && !text.trim()) {
      const previous = this.retry.request
      this.patch({ reply: this.ui.messages.find(m => m.id === previous.reply_to) || null,
        mention: previous.mentions[0] || '' })
      text = previous.text
      topic = previous.topic
    }
    const request = {
      generation: room.generation, text, topic: topic || (this.ui.reply && this.ui.reply.topic) || '',
      mentions: this.ui.mention ? [this.ui.mention] : [], reply_to: this.ui.reply ? this.ui.reply.id : null,
    }
    const key = JSON.stringify([room.id, request])
    if (this.retry && this.retry.key !== key) {
      this.patch({ error: '上一条消息的回执未确认，请先重试或在历史中核对。' })
      return
    }
    return this.run(async () => {
      if (!this.retry) {
        // Freeze the audience with the idempotency key. A refreshed room
        // must not change an earlier request whose receipt was lost.
        request.room_version = room.version
        request.client_msg_id = [this.session.connection_id, Date.now(), ++this.counter].join('-')
        this.retry = { key, request, internal: room.internal, visibleFrom: room.visible_from, guests: guestAccess(room) }
      } else {
        // A manual retry can precede the next foreground poll.
        const current = await this.request('GET', path(room.id))
        if (!this.checkRetry(current)) return
      }
      const pending = this.retry
      const epoch = this.epoch
      try {
        await this.request('POST', path(room.id) + '/messages', pending.request)
      } catch (err) {
        if (epoch !== this.epoch) return
        if (pending === this.retry && err && err.status === 409) {
          this.retry = null
          this.patch({ hasRetry: false, review: this.audience(room),
            note: '群聊或消息状态已变化。请核对群成员和发送记录，再决定是否重新发送。' })
          await this.sync()
          return
        }
        if (pending === this.retry && err && err.status >= 400 && err.status < 500 && err.status !== 429) this.retry = null
        throw err
      }
      this.retry = null
      this.patch({ reply: null, mention: '', hasRetry: false })
      onAccepted()
      await this.sync()
    })
  }

  choose(draft, room_id) {
    return this.run(async () => {
      const preview = await this.request('POST', '/channels/pending/preview', { id: draft, room_id })
      this.patch({ selected: Object.assign({ draft }, preview) })
    })
  }

  confirm() {
    return this.run(async () => {
      const value = await this.request('POST', '/channels/pending/confirm', { id: this.ui.selected.id })
      this.patch({ selected: null, note: '已发送 · 群内序号 ' + value.seq })
      await this.sync()
    })
  }

  async invitePreview() {
    const token = this.invitation
    try {
      const info = await this.request('POST', '/conversations/invites/preview', { token })
      if (this.invitation === token) this.patch({ invitation: offer(info, false) })
    } catch (err) {
      if (this.invitation === token && [400, 403, 404, 409, 410].includes(err && err.status)) {
        this.dismiss()
        this.patch({ note: '邀请已处理或不可用，请在下方核对已加入的群聊。' })
        return
      }
      throw err
    }
  }

  async copyInvitation(write) {
    const token = this.ui.canCopyInvite ? this.invitation : this.ui.canInvite ? this.ui.share : ''
    if (!token || !this.visible) return
    if (this.ui.canInvite && Date.now() >= this.shareExpires) {
      this.patch({ share: '', note: '群邀请码已过期，请重新生成。' })
      return
    }
    const epoch = this.epoch
    try {
      await write(token)
      if (epoch === this.epoch && (this.ui.canCopyInvite || token === this.ui.share)) {
        this.patch({ note: this.ui.canInvite ? '已复制群邀请码。请私下交给受邀人，生成后十分钟内有效。'
          : '已复制群邀请码，请仅粘贴到本人 FunFleet 登录页的「邀请码」栏。' })
      }
    } catch {
      if (epoch === this.epoch && (this.ui.canCopyInvite || token === this.ui.share)) {
        this.patch({ error: '复制失败，请检查剪贴板权限，或在网页使用群邀请。' })
      }
    }
  }

  offers() {
    const { room, invitation, invitations } = this.ui
    if (room) return []
    if (!invitation || invitations.some(i => i.invitation_id === invitation.invitation_id)) return invitations
    return [invitation, ...invitations]
  }

  dismiss() {
    this.invitation = ''
    this.patch({ invitation: null })
  }

  respond(invitation_id, accept) {
    const item = this.ui.invitations.find(i => i.invitation_id === invitation_id)
    if (!item) return
    return this.run(async () => {
      const result = await this.request('POST', '/conversations/invites/respond', { invitation_id, accept })
      const link = this.ui.invitation
      if (link && (link.invitation_id === invitation_id || (accept && link.id === item.id))) this.dismiss()
      this.patch({ invitations: this.ui.invitations.filter(i => i.invitation_id !== invitation_id) })
      if (accept) await this.load(describe(result))
      else this.patch({ note: '已拒绝「' + item.name + '」的邀请。' })
      await this.sync()
    })
  }

  accept() {
    return this.run(async () => {
      const room = await this.request('POST', '/conversations/invites/accept', { token: this.invitation })
      this.dismiss()
      await this.load(describe(room))
      await this.sync()
    })
  }

  createInvitation() {
    return this.run(async () => {
      const room = this.ui.room
      const ticket = await this.request('POST', path(room.id) + '/invites', { version: room.version, ttl: 600 })
      this.shareExpires = ticket.expires * 1000
      this.patch({ share: ticket.token })
    })
  }

  prepareNotice() {
    return this.run(async () => {
      const notice = await this.request('POST', '/channels/preview', {
        connection_id: this.session.connection_id, room_id: this.ui.room.id, mode: 'notice',
      })
      this.patch({ notice })
    })
  }

  permit(grant) {
    return this.run(async () => {
      const epoch = this.epoch
      const accepted = await grant(this.ui.template)
      if (epoch !== this.epoch || !this.ui.notice || !this.ui.room) return
      const preview_id = this.ui.notice.id
      this.patch({ notice: null })
      await this.request('POST', '/channels/consent', {
        connection_id: this.session.connection_id, room_id: this.ui.room.id, template: this.ui.template, accepted, preview_id,
      })
      this.patch({ note: accepted ? '已申请一次提醒，送达以微信为准。' : '订阅未授权，仍可正常聊天。' })
    })
  }
}

if (typeof module === 'object' && module.exports) module.exports = Hub
else window.FunFleetHub = Hub
