'use strict';
// Plugin local do Ulanzi Studio: atalhos do SixF Remote (TV LG e Chromecast).
// Sem internet e sem dependencias: fala com o Ulanzi Studio e com o SixF, os dois em 127.0.0.1.
const net = require('net');
const http = require('http');
const crypto = require('crypto');
const path = require('path');
const fs = require('fs');

const PLUGIN_UUID = 'com.ulanzi.ulanzideck.sixflocal';
const BRIDGE_FILE = process.env.SIXF_BRIDGE_FILE ||
  path.join(process.env.APPDATA || '', 'SixF', 'SixF Remote', 'deck_bridge.json');
const RETRY_MS = 2000;
const NOTICE_MS = 2200;

// Tecla -> comando com a TV ativa e com o Chromecast ativo. Dois comandos = dois icones.
const KEYS = {
  power: ['power'], up: ['up'], down: ['down'], left: ['left'], right: ['right'],
  ok: ['ok'], back: ['back'], home: ['home'], youtube: ['menu', 'youtube'],
  device: ['toggle_device', 'toggle_device'],
  source1: ['tv_digital', 'play_pause'],
  source2: ['hdmi1', 'netflix']
};
const DIALS = {
  volume: { left: ['volume_down'], right: ['volume_up'], press: ['mute'] },
  channel: { left: ['channel_down', 'rewind'], right: ['channel_up', 'forward'], press: ['inputs', 'play_pause'] }
};
const NOTICES = {
  fechado: 'Abra o\nSixF', conectando: 'Conectando', sem_conexao: 'Sem\nconexão',
  sem_aparelho: 'Cadastre\nno SixF', sem_mac: 'Falta o\nMAC da TV'
};

const host = process.argv[2] || '127.0.0.1';
const port = Number(process.argv[3] || 3906);

const LOG = path.join(__dirname, '..', 'plugin.log');
try { fs.writeFileSync(LOG, ''); } catch (e) {}
let logLines = 0;
function log(text) {
  if (logLines++ > 2000) { logLines = 0; try { fs.writeFileSync(LOG, ''); } catch (e) {} }
  try { fs.appendFileSync(LOG, new Date().toISOString() + ' ' + text + '\n'); } catch (e) {}
}

// ---- teclas visiveis ----
const instances = new Map(); // id -> { uuid, actionid, key, name, notice, timer }
let state = null; // ultimo estado enviado pelo SixF; null = SixF fechado

const instanceId = msg => `${msg.actionid || ''}|${msg.key || ''}`;
const actionName = msg => String(msg.uuid || '').slice(PLUGIN_UUID.length + 1);
const mode = () => (state && state.chromecast ? 1 : 0);
const pick = list => list[Math.min(mode(), list.length - 1)];

function view(inst) {
  if (inst.name === 'volume') {
    const muted = !!(state && state.muted);
    // Mostra de quem e o volume, que pode nao ser o aparelho ativo: com o Chromecast,
    // o som costuma ser ajustado na TV. Icone, nome e numero saem do mesmo estado.
    const cast = !!(state && state.volumeChromecast);
    const value = !state || state.volume === null ? '--' : (muted ? 'Mudo' : state.volume + (cast ? '%' : ''));
    return { state: (cast ? 2 : 0) + (muted ? 1 : 0), text: (cast ? 'Chromecast\n' : 'TV LG\n') + value };
  }
  if (inst.name === 'channel') return { state: mode(), text: mode() ? 'Vídeo\n« / »' : 'Canal\n+ / −' };
  return { state: KEYS[inst.name].length > 1 ? mode() : 0, text: '' };
}

// O Studio envia a pagina inteira ao deck e so depois avisa o plugin. Redesenhar teclas
// nesse momento atropela a troca de pagina e deixa icones da pagina anterior na tela.
// Por isso o plugin espera a pagina assentar e envia apenas o que difere dela.
const SETTLE_MS = 600;
const INITIAL = '0|';
const sent = new Map(); // actionid -> ultima aparencia enviada; sobrevive a troca de pagina
let settling = null;

function settle() {
  clearTimeout(settling);
  settling = setTimeout(() => { settling = null; draw(instances.values()); }, SETTLE_MS);
}

function draw(list) {
  if (settling) return; // o fim da espera desenha tudo o que estiver pendente
  const statelist = [];
  for (const inst of list) {
    const v = view(inst);
    // A tecla de troca de aparelho nunca leva texto: o nome ja esta no icone.
    const text = inst.name === 'device' ? '' : inst.notice || v.text;
    const look = v.state + '|' + text;
    // Pagina recem-aberta: o Studio pode ter usado o estado inicial ou o ultimo enviado.
    const same = look === (sent.has(inst.actionid) ? sent.get(inst.actionid) : INITIAL) && (!inst.fresh || look === INITIAL);
    inst.fresh = false;
    if (same && !inst.force) continue;
    inst.force = false;
    sent.set(inst.actionid, look);
    statelist.push({ uuid: inst.uuid, actionid: inst.actionid, key: inst.key, type: 0, state: v.state, showtext: !!text, textdata: text, textData: text });
  }
  if (statelist.length) send({ uuid: PLUGIN_UUID, cmd: 'state', param: { statelist } });
}

function remember(msg) {
  const name = actionName(msg);
  if (!KEYS[name] && !DIALS[name]) return null;
  const id = instanceId(msg);
  if (!instances.has(id)) instances.set(id, { uuid: msg.uuid, actionid: msg.actionid, key: msg.key, name, notice: '', timer: null, fresh: true, force: false });
  return instances.get(id);
}

function forget(msg) {
  const inst = instances.get(instanceId(msg));
  if (inst) { clearTimeout(inst.timer); instances.delete(instanceId(msg)); }
}

function notify(inst, result) {
  clearTimeout(inst.timer);
  inst.notice = NOTICES[result] || '';
  draw([inst]);
  if (inst.notice) inst.timer = setTimeout(() => { inst.notice = ''; draw([inst]); }, NOTICE_MS);
}

// ---- ponte com o SixF ----
const agent = new http.Agent({ keepAlive: true, maxSockets: 1 });
let bridge = null; // { port, token }
let queued = 0;

function readBridge() {
  try {
    const b = JSON.parse(fs.readFileSync(BRIDGE_FILE, 'utf8'));
    return Number.isInteger(b.port) && b.port > 0 && b.port < 65536 && typeof b.token === 'string' ? b : null;
  } catch (e) { return null; }
}

function options(method, url) {
  return { host: '127.0.0.1', port: bridge.port, method, path: url, headers: { Authorization: 'Bearer ' + bridge.token } };
}

function command(cmd, inst) {
  if (!bridge || !state) { notify(inst, 'fechado'); return; }
  if (queued >= 12) return; // giro muito rapido: descarta em vez de acumular atraso
  queued++;
  let done = false;
  const finish = result => {
    if (done) return;
    done = true; queued--;
    if (result !== 'ok') log(cmd + ' -> ' + result);
    if (result !== 'ok' || inst.notice) notify(inst, result);
  };
  if (cmd === 'toggle_device') notify(inst, 'conectando');
  // Podem esperar a conexao da TV: conexao separada, para nao segurar as outras teclas.
  const slow = cmd === 'toggle_device' || cmd === 'power';
  const req = http.request(Object.assign(options('POST', '/v1/command'), { agent: slow ? false : agent, timeout: 25000 }), res => {
    let body = '';
    res.setEncoding('utf8');
    res.on('data', d => { body += d; });
    res.on('end', () => { try { finish(JSON.parse(body).result); } catch (e) { finish('sem_conexao'); } });
    res.on('error', () => finish('sem_conexao'));
  });
  req.on('timeout', () => req.destroy(new Error('tempo esgotado')));
  req.on('error', e => finish(e.code === 'ECONNREFUSED' ? 'fechado' : 'sem_conexao'));
  req.end(JSON.stringify({ cmd }));
}

function listen() {
  let ended = false;
  const retry = () => {
    if (ended) return;
    ended = true;
    if (state) { log('SixF desconectado'); state = null; draw(instances.values()); }
    setTimeout(listen, RETRY_MS);
  };
  bridge = readBridge();
  if (!bridge) { retry(); return; }
  const req = http.request(Object.assign(options('GET', '/v1/events'), { agent: false }), res => {
    if (res.statusCode !== 200) { res.resume(); retry(); return; }
    log('SixF conectado');
    let rest = '';
    res.setEncoding('utf8');
    res.on('data', d => {
      const lines = (rest + d).split('\n');
      rest = lines.pop();
      for (const line of lines) {
        if (!line) continue;
        try { state = JSON.parse(line); } catch (e) { continue; }
        draw(instances.values());
      }
    });
    res.on('close', retry);
    res.on('error', retry);
  });
  // O SixF manda uma linha vazia a cada 15 s; 40 s de silencio = conexao morta.
  req.setTimeout(40000, () => req.destroy());
  req.on('error', retry);
  req.end();
}

// ---- mensagens do Ulanzi Studio ----
function onMessage(text) {
  let msg;
  try { msg = JSON.parse(text); } catch (e) { return; }
  if (msg.cmd === 'clear') {
    for (const item of Array.isArray(msg.param) ? msg.param : [msg]) forget(item);
    return;
  }
  if (msg.cmd === 'setactive') {
    if (msg.active !== true) { forget(msg); return; }
    send({ uuid: msg.uuid, cmd: 'setactive', code: 0, active: true, key: msg.key, actionid: msg.actionid });
  }
  if (!['add', 'setactive', 'run', 'dialrotate', 'dialdown'].includes(msg.cmd)) return;
  const inst = remember(msg);
  if (!inst) return;
  const dial = DIALS[inst.name];
  if (msg.cmd === 'run' && !dial) {
    // O Studio pode avancar sozinho o icone de teclas com dois estados.
    if (KEYS[inst.name].length > 1) { inst.force = true; draw([inst]); }
    command(pick(KEYS[inst.name]), inst);
  } else if (msg.cmd === 'dialrotate' && dial) {
    const right = msg.rotateEvent === 'right' || msg.rotateEvent === 'hold-right';
    command(pick(right ? dial.right : dial.left), inst);
  } else if (msg.cmd === 'dialdown' && dial) {
    command(pick(dial.press), inst);
  } else if (msg.cmd !== 'run') {
    inst.fresh = true;
    settle();
  }
}

// ---- cliente WebSocket minimo ----
const socket = net.connect(port, host);
let buffer = Buffer.alloc(0);
let upgraded = false;
let fragments = [];

function sendFrame(opcode, payload) {
  const mask = crypto.randomBytes(4);
  const n = payload.length;
  let head;
  if (n < 126) head = Buffer.from([0x80 | opcode, 0x80 | n]);
  else if (n < 65536) { head = Buffer.alloc(4); head[0] = 0x80 | opcode; head[1] = 0x80 | 126; head.writeUInt16BE(n, 2); }
  else { head = Buffer.alloc(10); head[0] = 0x80 | opcode; head[1] = 0x80 | 127; head.writeBigUInt64BE(BigInt(n), 2); }
  const body = Buffer.from(payload);
  for (let i = 0; i < body.length; i++) body[i] ^= mask[i % 4];
  socket.write(Buffer.concat([head, mask, body]));
}
function send(obj) { if (upgraded) sendFrame(1, Buffer.from(JSON.stringify(obj))); }

function readFrames() {
  for (;;) {
    if (buffer.length < 2) return;
    const fin = (buffer[0] & 0x80) !== 0;
    const opcode = buffer[0] & 0x0f;
    const masked = (buffer[1] & 0x80) !== 0;
    let n = buffer[1] & 0x7f;
    let offset = 2;
    if (n === 126) { if (buffer.length < 4) return; n = buffer.readUInt16BE(2); offset = 4; }
    else if (n === 127) { if (buffer.length < 10) return; n = Number(buffer.readBigUInt64BE(2)); offset = 10; }
    const total = offset + (masked ? 4 : 0) + n;
    if (buffer.length < total) return;
    const payload = Buffer.from(buffer.subarray(total - n, total));
    if (masked) { const m = buffer.subarray(offset, offset + 4); for (let i = 0; i < payload.length; i++) payload[i] ^= m[i % 4]; }
    buffer = buffer.subarray(total);
    if (opcode === 8) { socket.end(); return; }
    if (opcode === 9) { sendFrame(10, payload); continue; }
    if (opcode === 10) continue;
    fragments.push(payload);
    if (fin) { onMessage(Buffer.concat(fragments).toString('utf8')); fragments = []; }
  }
}

socket.on('connect', () => {
  socket.write('GET / HTTP/1.1\r\nHost: ' + host + ':' + port + '\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ' + crypto.randomBytes(16).toString('base64') + '\r\nSec-WebSocket-Version: 13\r\n\r\n');
});
socket.on('data', data => {
  buffer = Buffer.concat([buffer, data]);
  if (!upgraded) {
    const end = buffer.indexOf('\r\n\r\n');
    if (end < 0) return;
    if (!/^HTTP\/1\.1 101/.test(buffer.subarray(0, end).toString())) { log('conexao recusada'); process.exit(1); }
    buffer = buffer.subarray(end + 4);
    upgraded = true;
    send({ uuid: PLUGIN_UUID, cmd: 'connected', code: 0 });
    log('conectado ao Ulanzi Studio');
    listen();
  }
  readFrames();
});
socket.on('close', () => process.exit(0));
socket.on('error', e => { log('erro de conexao: ' + e.message); process.exit(1); });
