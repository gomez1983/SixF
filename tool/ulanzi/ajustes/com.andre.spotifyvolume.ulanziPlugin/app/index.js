'use strict';
// Plugin local do Ulanzi Studio: volume do Spotify pelo misturador do Windows.
// Sem internet e sem dependencias: conecta apenas no Ulanzi Studio (127.0.0.1).
const net = require('net');
const crypto = require('crypto');
const path = require('path');
const fs = require('fs');
const { spawn } = require('child_process');

const PLUGIN_UUID = 'com.ulanzi.ulanzideck.spotifyvolumelocal';
const ENCODER_UUID = PLUGIN_UUID + '.encoder';
const STEP = 5; // pontos percentuais por clique do botao giratorio
const ACTIONS = { [PLUGIN_UUID + '.up']: STEP, [PLUGIN_UUID + '.down']: -STEP };

const host = process.argv[2] || '127.0.0.1';
const port = Number(process.argv[3] || 3906);

const LOG = path.join(__dirname, '..', 'plugin.log');
try { fs.writeFileSync(LOG, ''); } catch (e) {}
let logLines = 0;
function log(text) {
  if (logLines++ > 2000) { logLines = 0; try { fs.writeFileSync(LOG, ''); } catch (e) {} }
  try { fs.appendFileSync(LOG, new Date().toISOString() + ' ' + text + '\n'); } catch (e) {}
}

// Instancias ativas do encoder (actionid -> { uuid, actionid, key })
const encoderInstances = new Map();

// ---- ajudante PowerShell mantido aberto, para responder sem atraso ----
let helper = null;
let helperReady = false;
let lastLine = '';
let pendingCommands = [];

function startHelper() {
  helperReady = false;
  helper = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, 'volume.ps1')], { windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'] });
  helper.stdout.on('data', d => {
    String(d).split(/\r?\n/).filter(Boolean).forEach(line => {
      if (line !== lastLine) log('mixer: ' + line);
      lastLine = line;
      if (line === 'pronto') {
        helperReady = true;
        const queued = pendingCommands;
        pendingCommands = [];
        queued.forEach(cmd => helper && helper.stdin.write(cmd + '\n'));
        if (encoderInstances.size > 0) command('get');
        return;
      }
      const m = line.match(/^volume=(\d+)\s+muted=([01])/);
      if (m) {
        updateEncoderVisuals(Number(m[1]), m[2] === '1');
      } else if (line === 'sem-sessao') {
        updateEncoderVisuals(null, false);
      }
    });
  });
  helper.stderr.on('data', d => log('mixer erro: ' + String(d).trim().slice(0, 400)));
  helper.on('error', e => { log('mixer falhou: ' + e.message); helper = null; helperReady = false; });
  helper.on('exit', code => { log('mixer encerrou: ' + code); helper = null; helperReady = false; });
  helper.stdin.on('error', () => {});
}

function command(text) {
  if (!helper) startHelper();
  if (!helperReady) {
    pendingCommands.push(text);
    return;
  }
  if (helper) helper.stdin.write(text + '\n');
}

// Reflete o Spotify que comecou a tocar ou mudou de volume por fora do deck.
const POLL_MS = 2000;
let pollTimer = null;
function ensurePolling() {
  if (encoderInstances.size > 0 && !pollTimer) {
    pollTimer = setInterval(() => { if (helperReady) command('get'); }, POLL_MS);
  } else if (encoderInstances.size === 0 && pollTimer) {
    clearInterval(pollTimer);
    pollTimer = null;
  }
}

// O Studio envia a pagina inteira ao deck e so depois avisa os plugins. Redesenhar nesse
// instante atropela a troca de pagina e deixa icones da pagina anterior no visor. Por isso
// espera a pagina assentar; ao entrar nela, sempre redesenha, mesmo sem mudanca.
const SETTLE_MS = 600;
let settling = null;
let current = null; // { state, text }: ultima leitura do misturador

function draw() {
  if (settling || !current) return;
  const statelist = [];
  for (const inst of encoderInstances.values()) {
    const look = current.state + '|' + current.text;
    if (inst.look === look) continue;
    inst.look = look;
    statelist.push({ uuid: inst.uuid, actionid: inst.actionid, key: inst.key, type: 0, state: current.state, showtext: true, textdata: current.text });
  }
  if (statelist.length) send({ uuid: PLUGIN_UUID, cmd: 'state', param: { statelist } });
}

function enter(msg) {
  encoderInstances.set(msg.actionid, { uuid: msg.uuid, actionid: msg.actionid, key: msg.key, look: '' });
  clearTimeout(settling);
  settling = setTimeout(() => { settling = null; draw(); }, SETTLE_MS);
  ensurePolling();
  command('get');
}

function leave(msg) {
  encoderInstances.delete(msg.actionid);
  ensurePolling();
}

// volume null = Spotify fechado ou aberto sem ter tocado nada: o Windows nao tem o que ajustar.
function updateEncoderVisuals(volume, muted) {
  const value = volume === null ? 'Parado' : (muted ? 'Mudo' : volume + '%');
  current = { state: volume !== null && (muted || volume === 0) ? 1 : 0, text: 'Spotify\n' + value };
  draw();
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
function send(obj) { sendFrame(1, Buffer.from(JSON.stringify(obj))); }

function onMessage(text) {
  let msg;
  try { msg = JSON.parse(text); } catch (e) { return; }

  // Saida da pagina: vem com um item ou com a lista de todos. Sem isto o plugin
  // continuaria desenhando por cima da pagina seguinte.
  if (msg.cmd === 'clear') {
    (Array.isArray(msg.param) ? msg.param : [msg]).forEach(leave);
    return;
  }

  if (msg.cmd === 'setactive') {
    if (msg.active !== true) { leave(msg); return; }
    send({ uuid: msg.uuid, cmd: 'setactive', code: 0, active: true, key: msg.key, actionid: msg.actionid });
    if (msg.uuid === ENCODER_UUID && msg.actionid) enter(msg);
    return;
  }

  if (msg.cmd === 'add' && msg.uuid === ENCODER_UUID && msg.actionid) {
    enter(msg);
    return;
  }

  if (msg.cmd === 'dialrotate' && msg.uuid === ENCODER_UUID) {
    if (msg.actionid && !encoderInstances.has(msg.actionid)) {
      enter(msg);
    }
    const right = msg.rotateEvent === 'right' || msg.rotateEvent === 'hold-right';
    const delta = right ? STEP : -STEP;
    log('dialrotate ' + msg.rotateEvent + ' (' + delta + ')');
    command('step ' + delta);
    return;
  }

  if (msg.cmd === 'dialdown' && msg.uuid === ENCODER_UUID) {
    if (msg.actionid && !encoderInstances.has(msg.actionid)) {
      enter(msg);
    }
    log('dialdown mute');
    command('mute');
    return;
  }

  if (msg.cmd === 'run' && Object.prototype.hasOwnProperty.call(ACTIONS, msg.uuid)) {
    log('run ' + msg.uuid.split('.').pop());
    command('step ' + ACTIONS[msg.uuid]);
  }
}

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
    let payload = Buffer.from(buffer.subarray(total - n, total));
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
    const header = buffer.subarray(0, end).toString();
    if (!/^HTTP\/1\.1 101/.test(header)) { log('conexao recusada'); process.exit(1); }
    buffer = buffer.subarray(end + 4);
    upgraded = true;
    send({ uuid: PLUGIN_UUID, cmd: 'connected', code: 0 });
    log('conectado ao Ulanzi Studio');
    startHelper();
  }
  readFrames();
});
function quit() { if (helper) helper.stdin.end(); setTimeout(() => process.exit(0), 300); }
socket.on('close', quit);
socket.on('error', e => { log('erro de conexao: ' + e.message); quit(); });
