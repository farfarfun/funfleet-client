const Hub = require('../../lib/hub')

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
    const { app, origin } = getApp().globalData
    this.setData({ origin })
    this.hub = new Hub(app, transport, hud => {
      const old = this.data.hud.room
      if (old && (!hud.room || hud.room.id !== old.id || hud.room.generation !== old.generation)) {
        this.setData({ text: '', topic: '', agent: '不提及' })
      }
      const agents = [{ id: '', name: '不提及' }, ...hud.agents]
      this.setData({ hud: Object.assign({}, hud), agents,
        agent: (agents.find(a => a.id === hud.mention) || agents[0]).name })
    }, query.invite)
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
  older() { this.hub.older() },
  input(event) { this.setData({ [event.currentTarget.dataset.field]: event.detail.value }) },
  reply(event) { this.hub.reply(event.currentTarget.dataset.id) },
  mention(event) { this.hub.patch({ mention: this.data.agents[event.detail.value].id }) },
  send() {
    this.hub.send(this.data.text, this.data.topic, () => this.setData({ text: '', topic: '' }))
  },
  accept() { this.hub.accept() },
  dismiss() { this.hub.invitation = ''; this.hub.patch({ invitation: null }) },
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
  copy() { wx.setClipboardData({ data: this.hub.ui.code }) },
})
