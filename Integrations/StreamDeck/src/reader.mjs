import {execFile, spawn} from 'node:child_process'
import {createHash} from 'node:crypto'
import {createReadStream} from 'node:fs'
import {lstat, readdir, realpath} from 'node:fs/promises'
import {userInfo} from 'node:os'
import path from 'node:path'
import {promisify} from 'node:util'
import {argsFor, MAX_LINE, PERIOD, reading} from './reading.mjs'

const execute = promisify(execFile)
const appleTeam = 'anchor apple generic and certificate leaf[subject.OU] = "GLJ8P67KD7" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
const safeName = /^(?:agentmeter\.exe|qt\.conf|[a-zA-Z0-9_][a-zA-Z0-9_.+-]*\.dll)$/i
const validHex = /^[0-9a-f]{64}$/
const fail = () => { throw Error('No verified AgentMeter installation') }

export function locations(platform, home) {
  if (platform === 'darwin' && home.startsWith('/')) return [
    path.posix.join(home,'Applications','AgentMeter.app'), '/Applications/AgentMeter.app'
  ]
  if (platform !== 'win32' || !/^[A-Za-z]:\\/.test(home)) return []
  return [path.win32.join(home,'AppData','Local','Programs','AgentMeter'),
          path.win32.join(home,'scoop','apps','agentmeter','current'),
          path.win32.join(home,'scoop','apps','kit3713-agentmeter','current')]
}

export function isScoopTarget(link, target) {
  const paths = path.win32
  return paths.basename(link) === 'current' && /^[A-Za-z]:\\/.test(target) &&
         paths.dirname(link).toLowerCase() === paths.dirname(target).toLowerCase() &&
         /^\d{1,4}\.\d{1,4}\.\d{1,4}(?:-[A-Za-z0-9.-]+)?$/.test(paths.basename(target))
}

async function directory(dir) {
  // Reject symlinks, junctions and other redirected ancestors.
  const resolved = await realpath(dir)
  if (!path.isAbsolute(dir) || path.relative(dir,resolved) || !(await lstat(dir)).isDirectory()) fail()
}
async function regular(file) {
  const entry = await lstat(file)
  if (!entry.isFile() || entry.isSymbolicLink() || entry.size <= 0 || entry.size > 256*1024*1024) fail()
  return [entry.ino, entry.size, entry.ctimeMs, entry.mtimeMs].join('/')
}

export async function checkWindows(dir, manifest) {
  const entries = Object.entries(manifest)
  if (entries.length > 80 || !['agentmeter.exe','AgentMeterEngine.dll','Qt6Core.dll','Qt6Network.dll','swiftCore.dll']
      .every(name => Object.hasOwn(manifest,name))) fail()
  await directory(dir)
  const allowed = new Set(entries.map(([name]) => name.toLowerCase()))
  if (allowed.size !== entries.length) fail()
  for (const name of await readdir(dir)) {
    if (/^(?:.*\.dll|qt\.conf)$/i.test(name) && !allowed.has(name.toLowerCase())) fail()
    if (/^agentmeter\.exe\.(?:local|manifest)$/i.test(name)) fail()
  }
  for (const [name, hash] of entries) {
    if (!safeName.test(name) || !validHex.test(hash)) fail()
    const file = path.join(dir,name)
    const before = await regular(file)
    const digest = createHash('sha256')
    for await (const part of createReadStream(file)) digest.update(part)
    if (digest.digest('hex') !== hash || before !== await regular(file)) fail()
  }
  return path.join(dir,'agentmeter.exe')
}

async function checkMac(app) {
  const dir = path.join(app,'Contents','Helpers')
  const binary = path.join(dir,'agentmeter')
  await directory(app)
  await directory(dir)
  const before = await regular(binary)
  const run = args => execute('/usr/bin/codesign', args,
    {timeout:10000,maxBuffer:4096,env:{PATH:'/usr/bin:/bin'},windowsHide:true})
  await run(['--verify','--deep','--strict','-R','='+appleTeam+' and identifier "io.github.kit3713.AgentMeter"',app])
  await run(['--verify','--strict','-R','='+appleTeam,binary])
  if (before !== await regular(binary)) fail()
  return binary
}

async function resolveReader(manifest) {
  const platform = process.platform
  const home = userInfo().homedir
  for (const candidate of locations(platform, home)) {
    try {
      if (platform === 'darwin') return await checkMac(candidate)
      let dir = candidate
      if (path.basename(candidate) === 'current') {
        dir = await realpath(candidate)
        if (!isScoopTarget(candidate,dir)) continue
      }
      return await checkWindows(dir,manifest)
    } catch { /* Try the next fixed installation. Never run an unverified file. */ }
  }
  fail()
}

function environment() {
  const home = userInfo().homedir
  if (process.platform === 'darwin') return { HOME:home, PATH:'/usr/bin:/bin', LANG:'en_US.UTF-8' }
  const windows = process.env.SystemRoot
  if (!windows || !/^[A-Za-z]:\\Windows$/i.test(windows)) fail()
  const local = path.join(home,'AppData','Local')
  return {SystemRoot:windows,WINDIR:windows,PATH:path.join(windows,'System32'),USERPROFILE:home,
    LOCALAPPDATA:local,APPDATA:path.join(home,'AppData','Roaming'),TEMP:path.join(local,'Temp'),TMP:path.join(local,'Temp')}
}

// Read bounded complete records only. Never log output, settings, command
// arguments, process errors, file names or the contents of the CLI pipes.
export async function* lines(output) {
  const carry = Buffer.alloc(MAX_LINE+1)
  let length = 0
  for await (const chunk of output) {
    let start = 0
    while (start < chunk.length) {
      const lf = chunk.indexOf(10,start)
      const end = lf < 0 ? chunk.length : lf
      if (length+end-start > carry.length) throw Error('Oversized record')
      length += chunk.copy(carry,length,start,end)
      if (lf === -1) break
      if (length > 0 && carry[length-1] === 13) length--
      if (length > MAX_LINE || length === 0) throw Error('Invalid record')
      yield new TextDecoder('utf-8',{fatal:true}).decode(carry.subarray(0,length))
      length = 0
      start = lf+1
    }
  }
  if (length) throw Error('Incomplete record')
}

export function installedReader(manifest) {
  // Share only concurrent verification, not a long-lived trust cache.
  let verification
  return async function watch(options, signal, accept) {
    const args = argsFor(options)
    verification ??= resolveReader(manifest).finally(() => { verification = undefined })
    let binary
    try { binary = await verification } catch { accept({state:'install'}); return }
    if (signal.aborted) return
    const child = spawn(binary,args,{cwd:path.dirname(binary),env:environment(),shell:false,
      stdio:['ignore','pipe','ignore'],windowsHide:true})
    const end = new Promise(resolve => {
      child.once('error', () => resolve())
      child.once('close', () => resolve())
    })
    const stop = () => { if (child.exitCode === null && !child.killed) child.kill() }
    signal.addEventListener('abort',stop,{once:true})
    let heartbeat
    const reset = () => {
      clearTimeout(heartbeat)
      heartbeat = setTimeout(stop,(PERIOD+10)*1000)
    }
    reset()
    try {
      for await (const line of lines(child.stdout)) {
        if (signal.aborted) break
        const frame = reading(line,options,Math.floor(Date.now()/1000))
        accept(frame)
        reset()
      }
    } finally {
      clearTimeout(heartbeat)
      signal.removeEventListener('abort',stop)
      stop()
      await end
    }
  }
}
