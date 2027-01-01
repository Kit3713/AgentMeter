import {createServer} from 'node:http'
import {readFileSync, readdirSync} from 'node:fs'
import {extname, resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
import {createHash} from 'node:crypto'
import {gzipSync} from 'node:zlib'
import {headers} from './headers.mjs'

const root = fileURLToPath(new URL('./dist/', import.meta.url))
const types = {
  '.html':'text/html; charset=utf-8', '.css':'text/css; charset=utf-8',
  '.js':'text/javascript; charset=utf-8', '.svg':'image/svg+xml',
  '.xml':'application/xml; charset=utf-8', '.webp':'image/webp',
  '.txt':'text/plain; charset=utf-8', '.png':'image/png', '.woff2':'font/woff2'
}

// Read once at startup. A request only selects an existing public route.
function loadFiles(dir = '') {
  const routes = new Map()
  for (const entry of readdirSync(root+dir, {withFileTypes:true})) {
    if (/^[._]/.test(entry.name)) continue
    const name = dir+entry.name
    if (entry.isDirectory()) {
      for (const [k,v] of loadFiles(name+'/')) routes.set(k,v)
      continue
    }
    const type = name==='ai-catalog.json' ? 'application/ai-catalog+json; charset=utf-8'
      : name==='server.json' ? 'application/json; charset=utf-8' : types[extname(name)]
    if (!entry.isFile() || !type) continue
    const data = readFileSync(root+name)
    const gzip = /^(text|image\/svg)/.test(type) ? gzipSync(data) : null
    const etag = 'W/"'+createHash('sha256').update(data).digest('hex')+'"'
    routes.set('/'+name.replace(/index\.html$/, ''), {data, gzip, etag, type})
  }
  return routes
}

export function origin() {
  const routes=loadFiles()
  if (!routes.has('/') || !routes.has('/404.html')) throw Error('Build the website first')
  return createServer((req,res)=>{
    for (const [name,value] of Object.entries(headers)) res.setHeader(name,value)
    if (!['GET','HEAD'].includes(req.method)) return res.writeHead(405,{Allow:'GET, HEAD'}).end()
    const path=req.url.split('?')[0]
    if (routes.has(path+'/')) return res.writeHead(308,{Location:path+'/'}).end()
    const found=routes.get(path)
    const {data,gzip,etag,type}=found || routes.get('/404.html')
    res.setHeader('Content-Type',type)
    res.setHeader('Vary','Accept-Encoding')
    res.setHeader('ETag',etag)
    if (found && req.headers['if-none-match']===etag) return res.writeHead(304).end()
    const compressed=gzip && /(^|,)\s*gzip\s*(,|$)/i.test(req.headers['accept-encoding'] || '')
    if (compressed) res.setHeader('Content-Encoding','gzip')
    const body=compressed?gzip:data
    res.writeHead(found ? 200 : 404, {'Content-Length':body.length})
    res.end(req.method==='HEAD'?undefined:body)
  })
}
if (process.argv[1] && resolve(process.argv[1])===fileURLToPath(import.meta.url)) {
  const host=process.env.HOST || '127.0.0.1'
  const port=Number(process.env.PORT || 8787)
  origin().listen(port,host,()=>console.log('AgentMeter website serving on http://'+host+':'+port))
}
