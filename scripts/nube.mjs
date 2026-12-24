// Un Nextcloud de mentira para las pruebas. Tiene solo las direcciones que usa Tanatl y responde como Nextcloud 32.
// También hace de otro dispositivo: cambia la bóveda compartida sin usar código de Tanatl.
import { createCipheriv, createDecipheriv, pbkdf2Sync, randomBytes, randomUUID } from 'node:crypto'
import { appendFileSync, existsSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:https'

const [lab, port] = process.argv.slice(2)
const out = `${lab}/salida`, base = `https://localhost:${port}`
const user = { login: 'ana@ejemplo.org', id: 'ana' }
const flows = new Map(), passwords = new Set()
let folder = false, file = null, tag = ''

const note = text => appendFileSync(`${out}/nube.txt`, text + '\n')
function store(bytes) {
  file = bytes
  tag = `"${randomBytes(8).toString('hex')}"`
  if (file) writeFileSync(`${out}/boveda.tanatlsync`, file)
}

/** Lo que otro dispositivo cambió mientras tanto. La prueba lo pide en orden.json. */
function other() {
  const place = `${out}/orden.json`
  if (!file || !existsSync(place)) return
  const order = JSON.parse(readFileSync(place)), head = file.subarray(0, 24)
  unlinkSync(place)
  const key = pbkdf2Sync(order.clave, head.subarray(8), 600000, 32, 'sha256')
  const open = createDecipheriv('aes-256-gcm', key, file.subarray(24, 36)).setAAD(head).setAuthTag(file.subarray(-16))
  const vault = JSON.parse(Buffer.concat([open.update(file.subarray(36, -16)), open.final()]))
  if (order.agrega) {
    vault.accounts.push({ id: randomUUID(), label: order.agrega, provider: 'SFTP', url: 'sftp://192.0.2.7', user: 'luis', pwd: 'x', uid: '', key: '', mount: [], ssh: '' })
  }
  if (order.borra) vault.accounts = vault.accounts.filter(account => account.label !== order.borra)
  vault.seen.push(vault.rev)
  vault.rev = randomBytes(9).toString('base64url')
  const nonce = randomBytes(12), seal = createCipheriv('aes-256-gcm', key, nonce).setAAD(head)
  store(Buffer.concat([head, nonce, seal.update(JSON.stringify(vault)), seal.final(), seal.getAuthTag()]))
  note(`otro ${JSON.stringify(vault.accounts.map(account => account.label))}`)
}

function answer(method, path, headers, body) {
  if (method === 'POST' && path === '/index.php/login/v2') {
    const token = randomBytes(64).toString('hex'), flow = randomBytes(64).toString('hex')
    flows.set(flow, { token, granted: false })
    return [200, { poll: { token, endpoint: `${base}/login/v2/poll` }, login: `${base}/login/v2/flow/${flow}` }]
  }
  if (path.startsWith('/login/v2/flow/')) {
    const flow = flows.get(path.split('/').pop())
    if (!flow) return [404, '']
    if (method === 'POST') flow.granted = true
    const inside = flow.granted ? '<h1>Cuenta conectada</h1><p>Ya puedes cerrar esta ventana.</p>'
      : '<h1>Nube de prueba</h1><p>Tanatl iPhone quiere entrar a tu cuenta.</p><form method="post"><button>Autorizar</button></form>'
    return [200, `<!doctype html><html lang="es"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Nube de prueba</title>
<style>body{font:20px system-ui;padding:40px 24px}button{font:inherit;padding:16px 32px}</style>${inside}</html>`]
  }
  if (method === 'POST' && path === '/login/v2/poll') {
    const token = new URLSearchParams(body.toString()).get('token')
    const found = [...flows].find(([, flow]) => flow.granted && flow.token === token)
    if (!found) return [404, []]
    flows.delete(found[0])
    const password = randomBytes(36).toString('hex')
    passwords.add(password)
    return [200, { server: base, loginName: user.login, appPassword: password }]
  }
  const [name, password] = Buffer.from((headers.authorization ?? '').replace(/^Basic /, ''), 'base64').toString().split(':')
  if (name !== user.login || !passwords.has(password)) return [401, '']
  if (path.startsWith('/ocs/')) {
    if (headers['ocs-apirequest'] !== 'true') return [412, '']
    if (method === 'GET' && path === '/ocs/v2.php/cloud/user') return [200, { ocs: { meta: { statuscode: 200 }, data: { id: user.id, email: user.login } } }]
    if (method === 'DELETE' && path === '/ocs/v2.php/core/apppassword') return [passwords.delete(password) ? 200 : 403, { ocs: { data: [] } }]
  }
  const dav = `/remote.php/dav/files/${user.id}/Tanatl`
  if (path === dav && method === 'MKCOL') {
    if (folder) return [405, '']
    folder = true
    return [201, '']
  }
  if (path === `${dav}/boveda.tanatlsync`) {
    if (method === 'GET') {
      other()
      return file ? [200, file, { ETag: tag, 'Content-Type': 'application/octet-stream' }] : [404, '']
    }
    if (method === 'PUT') {
      if (headers['if-none-match'] === '*' ? file : headers['if-match'] !== tag || !file) return [412, '']
      if (!folder) return [404, '']
      const status = file ? 204 : 201
      store(body)
      return [status, '', { ETag: tag }]
    }
    if (method === 'DELETE') {
      if (!file) return [404, '']
      store(null)
      return [204, '']
    }
  }
  return [404, '']
}

createServer({ key: readFileSync(`${lab}/nube.key`), cert: readFileSync(`${lab}/nube.crt`) }, (request, response) => {
  const parts = []
  request.on('data', part => parts.push(part)).on('end', () => {
    // Como cuando se va la red.
    if (existsSync(`${out}/sin-red`)) return request.socket.destroy()
    const path = request.url.split('?')[0]
    let result
    try { result = answer(request.method, path, request.headers, Buffer.concat(parts)) } catch (error) { result = [500, String(error)] }
    const [status, content, headers = {}] = result
    note(`${request.method} ${path.replace(/[0-9a-f]{64,}/, '…')} ${status}`)
    const bytes = Buffer.isBuffer(content) ? content : Buffer.from(typeof content === 'string' ? content : JSON.stringify(content))
    if (!headers['Content-Type']) headers['Content-Type'] = typeof content === 'string' ? 'text/html; charset=utf-8' : 'application/json'
    response.writeHead(status, status === 204 ? { ETag: tag } : { ...headers, 'Content-Length': bytes.length }).end(status === 204 ? undefined : bytes)
  })
}).listen(Number(port), '127.0.0.1', () => {
  // laboratorio.sh espera este archivo. Se escribe completo de una vez.
  writeFileSync(`${lab}/nube.tmp`, 'listo\n')
  renameSync(`${lab}/nube.tmp`, `${lab}/nube.listo`)
})
