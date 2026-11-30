const assert = require('node:assert/strict');
const { test } = require('node:test');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { createRequire } = require('node:module');

const root = path.resolve(__dirname, '..', '..');
const quiet = { log() {}, error() {}, warn() {} };
const serialport = { SerialPort: class {
  constructor() { throw new Error('Tests must never open a physical serial port'); }
} };

function load(filename, replacements = {}, globals = {}) {
  const module = { exports: {} };
  const localRequire = createRequire(filename);
  vm.runInNewContext(fs.readFileSync(filename, 'utf8'), {
    module, exports: module.exports, Buffer, console: quiet,
    setTimeout, clearTimeout, __filename: filename, __dirname: path.dirname(filename),
    require: (name) => name === 'serialport' ? serialport
      : Object.hasOwn(replacements, name) ? replacements[name] : localRequire(name),
    ...globals,
  }, { filename });
  return module.exports;
}

class FakePort extends EventEmitter {
  constructor(options = {}) {
    super();
    this.options = options;
    this.header = '';
    this.pages = [];
    this.events = options.events || [];
  }

  write(data, callback) {
    this.events.push(Buffer.isBuffer(data) ? 'page' : data);
    if (Buffer.isBuffer(data)) {
      assert.equal(data.length, 256);
      this.pages.push(Buffer.from(data));
      this.emit('data', Buffer.from(this.options.pageReply || 'OE'));
    } else if (data === 'H') {
      this.emit('data', Buffer.from('H'));
    } else if (this.header.length < 4) {
      this.header += data;
      this.emit('data', Buffer.from(data + (this.header.length === 4
        ? this.options.initialReply || 'OE' : '')));
    } else if (data === 'Y') {
      this.emit('data', Buffer.from(this.options.yEcho || 'Y'));
    } else if (data === 'N') {
      this.emit('data', Buffer.from(this.options.nAck || 'N'));
      this.header = '';
    } else {
      throw new Error(`Unexpected serial write ${data}`);
    }
    // Replies deliberately arrive before the write callback/drain completes.
    callback();
  }

  drain(callback) { callback(); }
}

function driver(folder, options) {
  const Stack = load(path.join(root, folder, 'SerialStack.js'));
  const stack = new Stack('FAKE');
  stack.isOpen = true;
  stack.port = new FakePort(options);
  stack.charTimeout = 30;
  stack.commandTimeout = 30;
  stack._flushSerialBuffer = async () => { stack.readBuffer = Buffer.alloc(0); };
  return stack;
}

async function waitFor(condition) {
  const deadline = Date.now() + 2000;
  while (!condition()) {
    if (Date.now() > deadline) throw new Error('Timed out waiting for simulated relay');
    await new Promise((resolve) => setTimeout(resolve, 1));
  }
}

async function relaySession(folder) {
  const Stack = load(path.join(root, folder, 'SerialStack.js'));
  const protocol = new (require(path.join(root, folder, 'TcpProtocol.js')))();
  let stack;
  class SimulatedStack extends Stack {
    constructor(...args) {
      super(...args);
      stack = this;
      this.events = [];
      this.port = new FakePort({ events: this.events });
      this.identity = 'NMMV04.04';
      this.activeReads = 0;
      this.maxActiveReads = 0;
      this.charTimeout = 30;
      this.commandTimeout = 30;
    }
    async open() { this.isOpen = true; }
    async close() { this.events.push('close'); this.isOpen = false; }
    async IsEmbroiderySessionOpen() { return false; }
    async EndEmbroiderySession() { this.events.push('TrME'); }
    async upgradeSpeed() { this.events.push('upgrade'); this.baudRate = 57600; }
    async changeBaudRate(rate) {
      this.events.push(`baud:${rate}`);
      if (this.baudChangeError) throw new Error(this.baudChangeError);
      this.baudRate = rate;
    }
    async _flushSerialBuffer() { this.readBuffer = Buffer.alloc(0); }
    async read(address) {
      this.events.push(`R${address}`);
      this.maxActiveReads = Math.max(this.maxActiveReads, ++this.activeReads);
      await new Promise((resolve) => setTimeout(resolve, 2));
      this.activeReads--;
      const data = Buffer.alloc(32);
      if (address === 'FFFEE0') data[0] = 3;
      else data.write(this.identity);
      return data.toString('hex').toUpperCase();
    }
    async write(address, data) { this.events.push(`W${address}${data}?`); }
  }
  const frames = [];
  let onFrame = () => {};
  const receive = (data) => {
    const frame = protocol.decodeMessage(data);
    frames.push(frame);
    onFrame(frame);
  };
  let send;
  let dispose;
  let shutdown;
  let socketClosed;
  const exits = [];
  if (folder === 'server') {
    const Session = load(path.join(root, folder, 'RelaySession.js'), {
      './SerialStack': SimulatedStack,
    });
    const session = new Session({ send: receive, serialPort: 'FAKE', logger: quiet });
    await session.init();
    send = (data) => session.handleData(data);
    dispose = () => session.dispose();
  } else {
    const fakeServer = new EventEmitter();
    let accept;
    const signals = {};
    fakeServer.listen = (port, host, ready) => ready();
    fakeServer.close = (done) => done();
    load(path.join(root, folder, 'Relay.js'), {
      './SerialStack': SimulatedStack,
      net: { createServer: (handler) => { accept = handler; return fakeServer; } },
      fs: { readFileSync: () => { throw new Error('No test config'); } },
    }, {
      process: {
        argv: ['node', 'Relay.js', '--run'], env: {},
        on: (name, handler) => { signals[name] = handler; },
        exit: (code) => exits.push(code),
      },
    });
    const socket = new EventEmitter();
    socket.remoteAddress = 'test';
    socket.remotePort = 1234;
    socket.destroyed = false;
    socket.write = receive;
    socket.destroy = () => {
      if (socket.destroyed) return;
      socket.destroyed = true;
      socket.emit('close');
    };
    socket.end = socket.destroy;
    assert.deepEqual(exits, []);
    shutdown = () => signals.SIGTERM();
    socketClosed = () => socket.destroyed;
    accept(socket);
    send = (data) => socket.emit('data', data);
    dispose = async () => {
      socket.destroy();
      await waitFor(() => stack.events.includes('close'));
    };
  }
  let nextId = 1;
  const dispatch = (type, payload = '') => {
    const id = (nextId++).toString(16).padStart(8, '0').toUpperCase();
    send(protocol.encodeMessage(type, id, payload));
    return id;
  };
  const request = async (type, payload) => {
    const id = dispatch(type, payload);
    await waitFor(() => frames.some((f) => f.requestId === id && f.messageType !== 'BPRG'));
    return frames.find((f) => f.requestId === id && f.messageType !== 'BPRG');
  };
  const config = await request('GCFG');
  assert.equal(JSON.parse(config.payload).firmwareUpload, true);
  assert.equal(JSON.parse(config.payload).firmwareSnapshotBanks, true);
  return { stack, frames, dispatch, request, dispose, shutdown, socketClosed, exits,
    onFrame: (handler) => { onFrame = handler; } };
}

for (const folder of ['relay', 'server']) {
  test(`${folder}: BAUD honors all requested rates and rejects malformed payloads`, async () => {
    const session = await relaySession(folder);
    try {
      assert.equal(session.stack.baudRate, 19200);
      assert.equal(session.stack.events.includes('upgrade'), false);
      const config = await session.request('GCFG');
      assert.equal(JSON.parse(config.payload).baudChange, true);
      for (const rate of [115200, 57600, 19200]) {
        const ack = await session.request('BAUD', String(rate));
        assert.equal(ack.messageType, 'BACK');
        assert.equal(ack.payload.toString(), 'O');
        assert.equal(JSON.parse((await session.request('GCFG')).payload).baudRate, rate);
      }
      for (const payload of ['11520', '57600extra', '19200\n', '99999', '']) {
        const response = await session.request('BAUD', payload);
        assert.equal(response.messageType, 'ERRO');
        assert.equal(session.stack.baudRate, 19200);
      }
      session.stack.baudChangeError = 'No baud confirmation';
      const failed = await session.request('BAUD', '115200');
      assert.equal(failed.messageType, 'ERRO');
      assert.match(JSON.parse(failed.payload).error, /No baud confirmation/);
    } finally {
      await session.dispose();
    }
  });

  test(`${folder}: serial baud switch updates the open port and confirms BOS/EBYQ`, async () => {
    const stack = driver(folder);
    const commands = [];
    let confirmations = true;
    stack.EndEmbroiderySession = async () => { commands.push('end'); };
    stack.port.update = ({ baudRate }, callback) => {
      commands.push(`update:${baudRate}`);
      stack.port.emit('data', Buffer.from('BOS'));
      callback();
    };
    stack.sendCommand = async (command, options) => {
      commands.push(command);
      if (command === 'EBYQ') {
        assert.equal(options.flush, false);
        stack.readBuffer = Buffer.from(confirmations ? 'O' : 'N');
      }
      return command;
    };
    for (const [rate, command] of [[115200, 'TrMEJ02'], [57600, 'TrMEJ05'], [19200, 'TrMEJ04']]) {
      commands.length = 0;
      assert.equal(await stack.changeBaudRate(rate), true);
      assert.equal(stack.baudRate, rate);
      assert.deepEqual(commands, ['end', command, `update:${rate}`, 'EBYQ', 'RF?']);
      assert.equal(stack.port.listenerCount('data'), 0);
    }
    commands.length = 0;
    await stack.changeBaudRate(19200);
    assert.deepEqual(commands, []);
    confirmations = false;
    await assert.rejects(stack.changeBaudRate(115200), /Expected "O" confirmation/);
    await assert.rejects(stack.changeBaudRate(9600), /Unsupported baud rate/);
  });
}

test('standalone SIGTERM stops the current bank before closing its socket', async () => {
  const session = await relaySession('relay');
  await session.request('FWRD', 'S');
  let shutdown;
  session.onFrame((frame) => {
    if (frame.messageType === 'BPRG' && frame.payload.toString() === '0001') {
      shutdown = session.shutdown();
    }
  });
  session.dispatch('PBAN', Buffer.concat([Buffer.from('20'), Buffer.alloc(512)]));
  await waitFor(() => shutdown !== undefined);
  await shutdown;
  assert.equal(session.stack.port.pages.length, 1);
  assert.ok(session.stack.events.indexOf('N') < session.stack.events.indexOf('close'));
  assert.equal(session.stack.events.includes('TrME'), false);
  assert.equal(session.socketClosed(), true);
  assert.deepEqual(session.exits, [0]);
});

for (const folder of ['relay', 'server']) {
  test(`${folder}: exact PB exchange preserves coalesced responses and programs 256 pages`, async () => {
    const stack = driver(folder);
    const pages = Array.from({ length: 256 }, (_, i) => Buffer.alloc(256, i));
    const progress = [];
    assert.equal(await stack.downloadBank('20', pages, {
      progress: (done) => progress.push(done),
    }), true);
    assert.deepEqual(stack.port.pages, pages);
    assert.deepEqual(progress, Array.from({ length: 257 }, (_, i) => i));
    assert.equal(stack.port.events.filter((e) => e === 'Y').length, 256);
    assert.equal(stack.port.events.at(-1), 'N');
    assert.equal(stack.port.listenerCount('data'), 0);
  });

  for (const [option, value, expected] of [
    ['initialReply', 'VE', "'O'"],
    ['pageReply', 'VE', "'O'"],
    ['pageReply', 'OQ', "'E'"],
    ['yEcho', 'Q', "'Y'"],
    ['nAck', 'Q', "'N'"],
    ['nAck', '', 'timeout'],
  ]) {
    test(`${folder}: rejects ${option}=${JSON.stringify(value)}`, async () => {
      const stack = driver(folder, { [option]: value });
      // Use an empty emitted chunk for the missing final acknowledgement.
      if (value === '') {
        const original = stack.port.write.bind(stack.port);
        stack.port.write = (data, callback) => data === 'N' ? callback() : original(data, callback);
      }
      await assert.rejects(stack.downloadBank('20', [Buffer.alloc(256)]),
        (error) => error.message.includes(expected));
      assert.equal(stack.port.listenerCount('data'), 0);
    });
  }

  test(`${folder}: rejects invalid bank/page input without serial writes`, async () => {
    const stack = driver(folder);
    for (const [bank, pages] of [
      ['ZZ', [Buffer.alloc(256)]], ['20', []],
      ['20', [Buffer.alloc(255)]], ['20', Array(257).fill(Buffer.alloc(256))],
    ]) {
      await assert.rejects(stack.downloadBank(bank, pages));
    }
    assert.equal(stack.port.events.length, 0);
  });

  test(`${folder}: cancellation acknowledges a page then ends with N`, async () => {
    const stack = driver(folder);
    let cancel = false;
    assert.equal(await stack.downloadBank('20', [Buffer.alloc(256), Buffer.alloc(256)], {
      progress: (done) => { cancel = done === 1; },
      cancelled: () => cancel,
    }), false);
    assert.equal(stack.port.pages.length, 1);
    assert.equal(stack.port.events.at(-1), 'N');
  });

  test(`${folder}: halt receives an echo arriving before the write completes`, async () => {
    const stack = driver(folder);
    await stack.halt();
    assert.deepEqual(stack.port.events, ['H']);
    assert.equal(stack.port.listenerCount('data'), 0);
  });

  test(`${folder}: dispatcher serializes normal requests and rejects commands after halt`, async () => {
    const session = await relaySession(folder);
    try {
      await Promise.all([session.request('READ', '200100'), session.request('READ', '200100')]);
      assert.equal(session.stack.maxActiveReads, 1);
      const before = session.stack.events.filter((e) => e === 'upgrade').length;
      assert.equal((await session.request('FWRD', 'S')).messageType, 'FACK');
      assert.equal((await session.request('PBAN',
        Buffer.concat([Buffer.from('20'), Buffer.alloc(512, 0xA5)]))).messageType, 'BPOK');
      assert.deepEqual(session.frames.filter((f) => f.messageType === 'BPRG')
        .map((f) => f.payload.toString()), ['0000', '0001', '0002']);
      assert.equal((await session.request('SCLO')).messageType, 'ERRO');
      assert.equal(session.stack.events.filter((e) => e === 'upgrade').length, before);
    } finally {
      await session.dispose();
    }
    assert.equal(session.stack.events.includes('TrME'), false);
  });

  test(`${folder}: fast module readiness uses the remote baud before H`, async () => {
    const session = await relaySession(folder);
    try {
      session.stack.identity = 'SRMV04.04';
      assert.equal((await session.request('BAUD', '115200')).messageType, 'BACK');
      assert.equal((await session.request('FWRD', 'S')).messageType, 'ERRO');
      assert.equal(session.stack.events.includes('H'), false);
      assert.equal((await session.request('FWRD', 'E')).messageType, 'FACK');
      const events = session.stack.events;
      assert.ok(events.indexOf('WFFFEE001?') < events.indexOf('RFFFEE0'));
      assert.ok(events.indexOf('RFFFEE0') < events.indexOf('H'));
      assert.equal((await session.request('PBAN',
        Buffer.concat([Buffer.from('50'), Buffer.alloc(256)]))).messageType, 'ERRO');
      assert.equal(session.stack.port.pages.length, 0);
    } finally {
      await session.dispose();
    }
  });

  test(`${folder}: out-of-band cancellation finishes the current page`, async () => {
    const session = await relaySession(folder);
    try {
      await session.request('FWRD', 'S');
      session.onFrame((frame) => {
        if (frame.messageType === 'BPRG' && frame.payload.toString() === '0001') {
          session.dispatch('BCAN', frame.requestId);
        }
      });

      const result = await session.request('PBAN',
        Buffer.concat([Buffer.from('20'), Buffer.alloc(512)]));
      assert.equal(result.messageType, 'ERRO');
      assert.match(result.payload.toString(), /cancelled/);
      assert.equal(session.stack.port.pages.length, 1);
      assert.equal(session.stack.port.events.at(-1), 'N');
      assert.equal((await session.request('PBAN',
        Buffer.concat([Buffer.from('20'), Buffer.alloc(256)]))).messageType, 'ERRO');
    } finally {
      await session.dispose();
    }
  });

  test(`${folder}: slow module skips readiness and malformed banks never reach serial PB`, async () => {
    const session = await relaySession(folder);
    try {
      session.stack.identity = 'SRMV04.04';
      session.stack.baudRate = 19200;
      assert.equal((await session.request('FWRD', 'E')).messageType, 'FACK');
      assert.equal(session.stack.events.includes('WFFFEE001?'), false);
      for (const payload of [
        Buffer.concat([Buffer.from('ZZ'), Buffer.alloc(256)]),
        Buffer.concat([Buffer.from('20'), Buffer.alloc(255)]),
        Buffer.concat([Buffer.from('20'), Buffer.alloc(65792)]),
      ]) {
        assert.equal((await session.request('PBAN', payload)).messageType, 'ERRO');
      }
      assert.equal(session.stack.port.pages.length, 0);
    } finally {
      await session.dispose();
    }
  });

  test(`${folder}: extended sewing snapshot banks require full 64 KiB payloads`, async () => {
    const session = await relaySession(folder);
    try {
      const config = await session.request('GCFG');
      assert.equal(JSON.parse(config.payload).firmwareSnapshotBanks, true);
      assert.equal((await session.request('FWRD', 'S')).messageType, 'FACK');
      for (const bank of ['58', '5F', '60']) {
        assert.equal((await session.request('PBAN',
          Buffer.concat([Buffer.from(bank), Buffer.alloc(256)]))).messageType, 'ERRO');
      }
      assert.equal(session.stack.port.pages.length, 0);
      assert.equal((await session.request('PBAN',
        Buffer.concat([Buffer.from('5F'), Buffer.alloc(65536)]))).messageType, 'BPOK');
      assert.equal(session.stack.port.pages.length, 256);
    } finally {
      await session.dispose();
    }
  });

  test(`${folder}: disconnect waits for N and never sends TrME`, async () => {
    const session = await relaySession(folder);
    await session.request('FWRD', 'S');
    let disposed;
    session.onFrame((frame) => {
      if (frame.messageType === 'BPRG' && frame.payload.toString() === '0001') {
        disposed = session.dispose();
      }
    });
    session.dispatch('PBAN', Buffer.concat([Buffer.from('20'), Buffer.alloc(512)]));
    await waitFor(() => disposed !== undefined);
    await disposed;
    assert.equal(session.stack.port.pages.length, 1);
    assert.ok(session.stack.events.indexOf('N') < session.stack.events.indexOf('close'));
    assert.equal(session.stack.events.includes('TrME'), false);
  });
}
