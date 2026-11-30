class FirmwareRelay {
  constructor({ serialStack, protocol, send, disconnected }) {
    this.serialStack = serialStack;
    this.protocol = protocol;
    this.send = send;
    this.disconnected = disconnected;
    this.requiresPowerCycle = false;
    this.target = null;
    this.bankRequestId = null;
    this.cancelled = false;
  }

  cancel({ requestId, payload }) {
    const bankId = payload.toString('latin1');
    if (!/^[0-9A-Fa-f]{8}$/.test(bankId) || bankId !== this.bankRequestId) {
      throw new Error('Cancellation must reference the active PBAN request');
    }
    this.cancelled = true;
    this.send(this.protocol.encodeMessage('BCAK', requestId, 'O'));
  }

  async handle({ messageType, requestId, payload }) {
    if (!this.serialStack.isOpen) throw new Error('Serial port not connected');
    if (messageType === 'FWRD') {
      if (this.requiresPowerCycle) throw new Error('Power-cycle and reconnect before preparing firmware again');
      const target = payload.toString('latin1');
      if (target !== 'S' && target !== 'E') throw new Error('Firmware target must be S or E');
      const identity = await this.serialStack.read('200100');
      const expected = target === 'S' ? 'NMMV' : 'SRMV';
      if (!/^[0-9A-Fa-f]{64}$/.test(identity) ||
          Buffer.from(identity, 'hex').toString('latin1', 0, 4) !== expected) {
        throw new Error(`Connected processor does not report ${expected}; no firmware was written`);
      }
      if (this.disconnected()) throw new Error('Client disconnected');
      this.requiresPowerCycle = true;
      if (target === 'E' && this.serialStack.baudRate > 19200) {
        await this.serialStack.write('FFFEE0', '01');
        const deadline = Date.now() + 5000;
        let ready = false;
        while (Date.now() < deadline) {
          if (this.disconnected()) throw new Error('Client disconnected');
          const data = await this.serialStack.read('FFFEE0');
          if (!/^[0-9A-Fa-f]{64}$/.test(data)) throw new Error('Invalid module readiness response');
          if ((parseInt(data.slice(0, 2), 16) & 2) !== 0) {
            ready = true;
            break;
          }
          await new Promise((resolve) => setTimeout(resolve, 10));
        }
        if (!ready) throw new Error('Module did not acknowledge firmware-update readiness');
      }
      if (this.disconnected()) throw new Error('Client disconnected');
      await this.serialStack.halt();
      this.target = target;
      this.send(this.protocol.encodeMessage('FACK', requestId, 'O'));
      return;
    }

    if (!this.target) throw new Error('Prepare firmware with FWRD before programming a bank');
    const bank = payload.toString('latin1', 0, 2);
    const length = payload.length - 2;
    if (!/^[0-9A-Fa-f]{2}$/.test(bank) || length < 256 ||
        length > 65536 || length % 256 !== 0) {
      throw new Error('PBAN requires 2 HEX bank digits and 1 to 256 complete pages');
    }
    const number = parseInt(bank, 16);
    const allowed = this.target === 'E'
      ? number >= 0x20 && number <= 0x27
      : (number >= 0x20 && number <= 0x3F) || (number >= 0x50 && number <= 0x57) ||
        (number >= 0x58 && number <= 0x5F && length === 65536);
    if (!allowed) throw new Error('Bank is not application firmware for the selected target');
    const pages = [];
    for (let offset = 2; offset < payload.length; offset += 256) {
      pages.push(payload.slice(offset, offset + 256));
    }
    this.bankRequestId = requestId;
    this.cancelled = false;
    try {
      const complete = await this.serialStack.downloadBank(bank, pages, {
        cancelled: () => this.cancelled || this.disconnected(),
        progress: (done) => this.send(this.protocol.encodeMessage(
          'BPRG', requestId, done.toString(16).toUpperCase().padStart(4, '0'),
        )),
      });
      if (!complete) throw new Error('Firmware upload cancelled; power-cycle and reconnect');
      this.send(this.protocol.encodeMessage('BPOK', requestId, 'O'));
    } catch (error) {
      this.target = null;
      throw error;
    } finally {
      this.bankRequestId = null;
    }
  }
}

module.exports = FirmwareRelay;
