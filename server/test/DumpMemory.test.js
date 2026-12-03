const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { Writable } = require('node:stream');
const { EventEmitter } = require('node:events');
const { parseArgs } = require('../DumpMemory');

test('parses supported download baud rates and rejects invalid values', () => {
  assert.equal(parseArgs([]).baudRate, undefined);
  for (const flag of ['--baudrate', '-b']) {
    for (const rate of [19200, 57600, 115200]) {
      assert.equal(parseArgs([flag, String(rate)]).baudRate, rate);
    }
    for (const value of ['4800', '115200junk', '0', '-1', '']) {
      assert.throws(() => parseArgs([flag, value]), /Invalid baud rate/);
    }
    assert.throws(() => parseArgs([flag]), /Missing value/);
  }
});

const identityReads = ['identity:200100', 'identity:200120', 'identity:200140'];

function simulatedDump(initialRate, changeError, { version = 'V3.01', firmwareError } = {}) {
  const events = [];
  const chunks = [];
  const messages = [];
  const outputPaths = [];
  class SerialStack {
    constructor() { this.baudRate = initialRate; }
    async open() { this.isOpen = true; }
    async changeBaudRate(rate) {
      events.push(`baud:${rate}`);
      if (changeError) throw new Error(changeError);
      this.baudRate = rate;
    }
    async IsEmbroiderySessionOpen() { return false; }
    async StartEmbroiderySession() { events.push('embroidery'); }
    async EndEmbroiderySession() { events.push('end-embroidery'); }
    async read(address) {
      const offset = parseInt(address, 16) - 0x200100;
      if (offset >= 0 && offset < 96) {
        events.push(`identity:${address}`);
        if (firmwareError) throw new Error(firmwareError);
        const identity = Buffer.alloc(96);
        identity.write(version, 'latin1');
        return identity.subarray(offset, offset + 32).toString('hex');
      }
      events.push('read');
      return 'ab'.repeat(32);
    }
    async close() { events.push('close'); this.isOpen = false; }
  }
  const output = new Writable({
    write(chunk, encoding, callback) {
      chunks.push(Buffer.from(chunk));
      callback();
    },
  });
  const fakeProcess = new EventEmitter();
  fakeProcess.stdout = fakeProcess.stderr = {
    write(message) { messages.push(message); },
  };
  const module = { exports: {} };
  const filename = path.resolve(__dirname, '..', 'DumpMemory.js');
  vm.runInNewContext(fs.readFileSync(filename, 'utf8'), {
    module, Buffer, process: fakeProcess, console: { ...console },
    setTimeout,
    Date: class extends Date {
      constructor() { super(2026, 11, 2, 21, 10, 0); }
    },
    require(name) {
      if (name === './SerialStack') return SerialStack;
      if (name === 'fs') return {
        createWriteStream(filename) { outputPaths.push(filename); return output; },
      };
      return require(name);
    },
  }, { filename });
  return {
    run: (opts = {}) => module.exports.run({
      port: 'FAKE', module: 'sewing', start: 0, end: 32, debug: 0, ...opts,
    }),
    events, chunks, messages, output, outputPaths,
  };
}

test('switches to each requested speed before downloading', async () => {
  for (const baudRate of [19200, 57600, 115200]) {
    const dump = simulatedDump(baudRate === 19200 ? 115200 : 19200);
    await dump.run({ baudRate, module: 'embroidery' });
    assert.deepEqual(dump.events, [
      `baud:${baudRate}`, 'embroidery', ...identityReads, 'read', 'end-embroidery', 'close',
    ]);
    assert.deepEqual(Buffer.concat(dump.chunks), Buffer.alloc(32, 0xab));
  }
});

test('does not switch speed when already at the requested or default rate', async () => {
  for (const opts of [{}, { baudRate: 115200 }]) {
    const dump = simulatedDump(115200);
    await dump.run(opts);
    assert.deepEqual(dump.events, [...identityReads, 'read', 'close']);
  }
});

test('defaults to 115200 baud and preserves fallback on failure', async () => {
  for (const changeError of [undefined, 'Speed change rejected']) {
    const dump = simulatedDump(19200, changeError);
    await dump.run();
    assert.deepEqual(dump.events, ['baud:115200', ...identityReads, 'read', 'close']);
    if (changeError) {
      assert.match(dump.messages.join(''), /Staying at 19200 baud: Speed change rejected/);
    }
  }
});

test('stops without reading when an explicit baud-rate change fails', async () => {
  const dump = simulatedDump(19200, 'Speed change rejected');
  await assert.rejects(dump.run({ baudRate: 115200 }),
    /Could not select 115200 baud: Speed change rejected/);
  assert.deepEqual(dump.events, ['baud:115200', 'close']);
  assert.equal(dump.chunks.length, 0);
  assert.equal(dump.outputPaths.length, 0);
});

test('uses the app filename format and selected module firmware version', async () => {
  for (const module of ['sewing', 'embroidery']) {
    const version = module === 'sewing' ? ' V3.01 ' : 'Module 3.09 / beta:1';
    const dump = simulatedDump(57600, undefined, { version });
    await dump.run({ module });
    const tag = module === 'sewing' ? 'V3.01' : 'Module_3.09_beta_1';
    assert.deepEqual(dump.outputPaths, [`memory-${module}-${tag}-20261202-211000.bin`]);
    assert.ok(dump.events.indexOf('identity:200100') < dump.events.indexOf('read'));
    if (module === 'embroidery') {
      assert.ok(dump.events.indexOf('embroidery') < dump.events.indexOf('identity:200100'));
    }
    assert.match(dump.messages.join(''), new RegExp(`Firmware:    ${version.trim()}`));
  }
});

test('reads version strings across identity blocks and ignores non-printable bytes', async () => {
  const version = 'V3.01-' + 'x'.repeat(30) + '\x01-tail';
  const dump = simulatedDump(57600, undefined, { version });
  await dump.run();
  assert.deepEqual(dump.outputPaths, [
    `memory-sewing-${version.replace('\x01', '')}-20261202-211000.bin`,
  ]);
});

test('warns and omits the version when detection fails or returns an empty version', async () => {
  for (const options of [{ firmwareError: 'Read failed' }, { version: '' }]) {
    const dump = simulatedDump(57600, undefined, options);
    await dump.run();
    assert.deepEqual(dump.outputPaths, ['memory-sewing-20261202-211000.bin']);
    assert.match(dump.messages.join(''), /Warning: could not detect firmware version:/);
    assert.equal(Buffer.concat(dump.chunks).length, 32);
    assert.equal(dump.output.writableFinished, true);
  }
});

test('preserves explicit output filenames while detecting firmware', async () => {
  const dump = simulatedDump(57600);
  await dump.run({ output: 'backup.bin' });
  assert.deepEqual(dump.outputPaths, ['backup.bin']);
  assert.match(dump.messages.join(''), /Firmware:    V3.01/);
});
