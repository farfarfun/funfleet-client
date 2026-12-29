const Hub = require('../../lib/hub')

// Leave room below the WeChat setData limit for JSON escaping and UTF-8.
// Keep pagination anchors in the logic layer, never in shared cards.
function messageWindow(messages, anchors) {
  let end = messages.length
  if (anchors.length) {
    const boundary = messages.findIndex(m => m.id === anchors[anchors.length - 1])
    if (boundary > 0) end = boundary
    else anchors.length = 0
  }
  let start = end
  let remaining = 128 * 1024
  while (start && end - start < 40) {
    remaining -= JSON.stringify(messages[start - 1]).length
    if (remaining < 0 && start < end) break
    start--
  }
  return { items: messages.slice(start, end), older: start > 0 }
}

function login() {
  return new Promise((resolve, reject) => wx.login({
    success: result => result.code ? resolve(result.code) : reject({ status: 401 }),
    fail: () => reject({ status: 401 }),
  }))
}

function transport(method, route, headers, body) {
  const { origin } = getApp().globalData
  if (!/^https:\/\/[a-zA-Z0-9.-]+(:[0-9]+)?$/.test(origin)) return Promise.reject({ status: 503 })
  return new Promise((resolve, reject) => wx.request({
    url: origin + route, method, data: body, timeout: 12000,
    header: Object.assign({ 'Content-Type': 'application/json' }, headers),
    success: result => result.statusCode >= 200 && result.statusCode < 300 ?
      resolve(result.data) : reject({ status: result.statusCode }),
    fail: () => reject({ status: 0 }),
  }))
}

Page({
  data: { text: '', topic: '', agent: '不提及', hud: {}, origin: '' },
  onLoad(query) {
    wx.hideShareMenu()
    this.anchors = []
    this.roomPage = 0
    this.offerPage = 0
    const { app, origin } = getApp().globalData
    this.setData({ origin })
    this.hub = new Hub(app, transport, hud => {
      const old = this.data.hud.room
      if (old && (!hud.room || hud.room.id !== old.id || hud.room.generation !== old.generation)) {
        this.setData({ text: '', topic: '', agent: '不提及' })
      }
      if (!hud.room) this.anchors.length = 0
      const messages = messageWindow(hud.messages, this.anchors)
      this.hub.readingOlder = this.anchors.length > 0
      const agents = [{ id: '', name: '不提及' }, ...hud.agents.map(({ id, name }) => ({ id, name }))]
      this.roomPage = Math.min(this.roomPage, Math.max(0, Math.ceil(hud.rooms.length / 60) - 1))
      const start = this.roomPage * 60
      const rooms = hud.room ? [] : hud.rooms.slice(start, start + 60)
        .map(({ id, name, unread }) => ({ id, name, unread }))
      const offers = this.hub.offers()
      this.offerPage = Math.min(this.offerPage, Math.max(0, Math.ceil(offers.length / 5) - 1))
      const first = this.offerPage * 5
      const view = Object.assign({}, hud, {
        rooms, room: hud.room && Object.assign({}, hud.room, { members: [] }),
        userId: hud.room ? this.hub.session.user_id : '',
        messages: messages.items, more: messages.older || hud.more, newer: this.anchors.length,
        previousRooms: start > 0, nextRooms: start + 60 < hud.rooms.length,
        invitations: offers.slice(first, first + 5), invitationCount: offers.length,
        previousOffers: first > 0, nextOffers: first + 5 < offers.length,
        pending: [], share: !!hud.share, agents: agents.slice(1),
      })
      this.setData({ hud: view, agents,
        agent: (agents.find(a => a.id === hud.mention) || agents[0]).name })
    }, query.invite, () => this.data.text || this.data.topic)
    this.hub.patch({})
  },
  onShow() { if (this.hub) this.hub.show() },
  onHide() { this.hub.hide() },
  onUnload() { this.hub.hide(); this.hub.reset() },
  pair() { this.hub.pair(login) },
  refresh() { this.hub.tick() },
  finish(event) { this.hub.finish(event.currentTarget.dataset.action === 'confirm') },
  logout() { this.hub.logout() },
  open(event) { this.hub.open(event.currentTarget.dataset.id) },
  back() { this.hub.back() },
  rooms(event) {
    this.roomPage = Math.max(0, this.roomPage + Number(event.currentTarget.dataset.step))
    this.hub.patch({})
  },
  offers(event) {
    this.offerPage = Math.max(0, this.offerPage + Number(event.currentTarget.dataset.step))
    this.hub.patch({})
  },
  async older() {
    const first = this.data.hud.messages[0]
    if (!first || this.data.hud.busy) return
    if (this.hub.ui.messages[0].id === first.id && this.hub.ui.more) await this.hub.older()
    if (this.hub.ui.messages.findIndex(m => m.id === first.id) > 0) {
      this.anchors.push(first.id)
      this.hub.patch({})
    }
  },
  newer() {
    this.anchors.pop()
    this.hub.patch({})
    if (!this.anchors.length && this.hub.ui.room) this.hub.run(() => this.hub.receipt(this.hub.ui.room))
  },
  latest() {
    this.anchors.length = 0
    this.newer()
  },
  input(event) { this.setData({ [event.currentTarget.dataset.field]: event.detail.value }) },
  reply(event) { this.hub.reply(event.currentTarget.dataset.id) },
  mention(event) { this.hub.patch({ mention: this.data.agents[event.detail.value].id }) },
  acknowledge(event) { this.hub.acknowledge(Number(event.currentTarget.dataset.review)) },
  leave() { this.hub.leave() },
  withdraw(event) { this.hub.withdraw(event.currentTarget.dataset.id) },
  cancelRemoval() { this.hub.patch({ removal: null }) },
  confirmRemoval(event) { this.hub.confirmRemoval(Number(event.currentTarget.dataset.removal)) },
  send() {
    this.hub.send(this.data.text, this.data.topic, () => {
      this.anchors.length = 0
      this.setData({ text: '', topic: '' })
    })
  },
  accept() { this.hub.accept() },
  dismiss() { this.hub.dismiss() },
  respond(event) {
    const { id, action } = event.currentTarget.dataset
    this.hub.respond(id, action === 'accept')
  },
  create() { this.hub.createInvitation() },
  onShareAppMessage() {
    const token = this.hub.ui.share
    return {
      title: '加入 FunFleet 群聊',
      path: '/pages/index/index' + (token ? '?invite=' + encodeURIComponent(token) : ''),
    }
  },
  notice() { this.hub.prepareNotice() },
  permit() {
    this.hub.permit(template => new Promise(resolve => {
      if (typeof wx.requestSubscribeMessage !== 'function') return resolve(false)
      wx.requestSubscribeMessage({
        tmplIds: [template],
        success: response => resolve(response[template] === 'accept'),
        fail: () => resolve(false),
      })
    }))
  },
  dismissNotice() { this.hub.patch({ notice: null }) },
  copyInvitation() {
    return this.hub.copyInvitation(data => new Promise((resolve, reject) =>
      wx.setClipboardData({ data, success: resolve, fail: reject })))
  },
  copy() { wx.setClipboardData({ data: this.hub.ui.code }) },
})
