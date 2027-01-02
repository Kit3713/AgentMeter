import streamDeck, {SingletonAction} from '@elgato/streamdeck'
import {readFileSync} from 'node:fs'
import {image} from './key-image.mjs'
import {installedReader} from './reader.mjs'
import {Sessions} from './sessions.mjs'

streamDeck.logger.setLevel('error')
const atlas = readFileSync('bin/marks.bin')
const windows = JSON.parse(readFileSync('bin/windows.json','utf8'))
const sessions = new Sessions(installedReader(windows))

function inspector(id) {
  if (streamDeck.ui.action?.id !== id) return
  const view = sessions.keys.get(id)?.view
  if (view) void streamDeck.ui.sendToPropertyInspector({status:view.accessible}).catch(() => {})
}

function paint(action,view) {
  const request = (promise) => { void promise.catch(() => {}) }
  try {
    const png = image(view,atlas)
    request(action.setImage('data:image/png;base64,'+png.toString('base64')))
    request(action.setTitle(view.title))
    inspector(action.id)
  } catch {
    request(action.setImage())
    request(action.setTitle('No data'))
  }
}

class MeterKey extends SingletonAction {
  manifestId = 'io.github.kit3713.agentmeter.reading'
  onWillAppear({action,payload}) {
    if (action.isKey()) sessions.bind(action.id,payload.settings,view => paint(action,view))
  }
  onWillDisappear({action}) { sessions.hide(action.id) }
  onDidReceiveSettings({action,payload}) {
    if (sessions.keys.has(action.id)) this.onWillAppear({action,payload})
  }
  onPropertyInspectorDidAppear({action}) { inspector(action.id) }
  onSendToPlugin({action,payload}) {
    if (payload?.kind === 'ready') inspector(action.id)
  }
  async onKeyDown({action}) {
    const settings = sessions.press(action.id)
    if (!settings) return
    try {
      await action.setSettings(settings)
      if (sessions.keys.has(action.id)) sessions.bind(action.id,settings,view => paint(action,view))
    } catch { /* Keep the previous setting when the host refuses the save. */ }
  }
}

process.once('exit', () => {
  for (const id of sessions.keys.keys()) sessions.hide(id)
})
streamDeck.actions.registerAction(new MeterKey())
void streamDeck.connect().catch(() => { process.exitCode = 1 })
