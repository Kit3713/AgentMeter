import {cycle, options} from '../ui/options.mjs'
import {display, streamKey} from './reading.mjs'

// One cancellable child per active scope + preset. A Windows, macOS or
// headless report always comes through the same cached CLI surface.
export class Sessions {
  groups = new Map()
  keys = new Map()

  constructor(read, clock = Date.now) {
    this.read = read
    this.clock = clock
  }

  present(key, frame) {
    const view = display(frame,key.settings,Math.floor(this.clock()/1000))
    key.view = view
    key.show(view)
  }

  bind(id, raw, show) {
    const s = options(raw)
    const selector = s && streamKey(s)
    const old = this.keys.get(id)
    if (s && old?.group?.selector === selector) {
      old.settings = s
      old.show = show
      this.present(old, old.group.frame)
      return
    }
    this.hide(id)
    const key = {settings:s, show}
    this.keys.set(id,key)
    if (!s) { this.present(key,{state:'invalid'}); return }
    let group = this.groups.get(selector)
    if (!group) {
      if (this.groups.size >= 8) { this.present(key,{state:'unavailable'}); return }
      group = {selector, keys:new Set(), frame:{state:'loading'}, pending:Promise.resolve()}
      this.groups.set(selector,group)
    }
    key.group = group
    group.keys.add(key)
    this.present(key,group.frame)
    if (!group.controller) this.restart(group)
  }

  hide(id) {
    const key = this.keys.get(id)
    if (!key) return
    this.keys.delete(id)
    const group = key.group
    if (!group) return
    group.keys.delete(key)
    if (group.keys.size) return
    this.cancel(group)
    group.frame = {state:'loading'}
    // Keep the terminating worker discoverable until its child has exited.
    group.pending.finally(() => {
      if (!group.keys.size && this.groups.get(group.selector) === group) this.groups.delete(group.selector)
    })
  }

  cancel(group) {
    clearTimeout(group.expiry)
    clearTimeout(group.retry)
    group.controller?.abort()
    group.controller = null
  }

  press(id) {
    const key = this.keys.get(id)
    if (!key?.settings || !key.group) return
    if (key.settings.press === 'cycle') return cycle(key.settings)
    if (key.settings.press === 'refresh') {
      const elapsed = this.clock() - (key.group.lastPress ?? -Infinity)
      if (elapsed >= 1000 || elapsed < 0) {
        key.group.lastPress = this.clock()
        this.restart(key.group)
      }
    }
  }

  restart(group) {
    this.cancel(group)
    const controller = new AbortController()
    group.controller = controller
    const {signal} = controller
    const send = frame => {
      if (signal.aborted) return
      clearTimeout(group.expiry)
      group.frame = frame
      if (frame.until) {
        const deadline = () => {
          if (signal.aborted || frame !== group.frame) return
          const left = frame.until*1000 - this.clock()
          if (left <= 0) send({state:'stale',at:frame.at})
          else group.expiry = setTimeout(deadline, Math.min(15000,left))
        }
        deadline()
        if (frame !== group.frame) return
      }
      for (const key of group.keys) this.present(key,frame)
    }
    send({state:'loading'})
    group.pending = group.pending.then(async () => {
      if (signal.aborted) return
      try {
        await this.read(group.keys.values().next().value.settings, signal, send)
      } catch { /* Drop incomplete or invalid input. */ }
      if (signal.aborted) return
      if (group.frame.state !== 'install') send({state:'unavailable'})
      group.retry = setTimeout(() => this.restart(group),60000)
    })
  }
}
