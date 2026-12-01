# Embroidery module firmware: what moved and what changed between versions

Where the embroidery module keeps things in memory, and which messages it
handles, in each firmware generation examined so far:

| | image | banner at `H'200100` |
| --- | --- | --- |
| **V1** | `host/embroidery_rom_SRMV01.48.bin` | `SRMV01.48`, Bernina Electronic AG, Feb 98 |
| **V2** | *not yet obtained* | — |
| **V3** | `MemoryDump-EmbroideryModule-SRMV03.01-NoPCCard-2026-08-25_21-03-18.bin` | `SRMV03.01`, Fritz Gegauf AG, Oct 00 |

Every table below has a V2 column. It is empty: no V2 module image has been
read. [Section 5](#5-filling-in-v2) says what is needed and how to fill it.

V3 is the reference. Its link protocol is described in full in
[embroidery_module_serial.md](embroidery_module_serial.md) and its application
is reconstructed in C under `application/`; this document does not repeat
that, it says where V1 differs.

**How much to trust it.** The V1 column comes from aligning the two programs
mechanically ([section 2.1](#21-how-the-correspondence-was-found)) and from
reading the V1 disassembly. Nothing in the V1 column has been run in the
simulator or compared against a reconstruction, with one exception: the
directory and preview addresses match a memory dump of a real V1 module entry
for entry, and listing a PC card through them works on a real machine. Where a
statement rests on a single reading of the disassembly it says so.

---

## 1. The two images at a glance

| | V1 (1.48) | V2 | V3 (3.01) |
| --- | --- | --- | --- |
| Boot ROM | BIOS 1.20, July 97 — the first 16K is byte for byte the sewing machine's boot ROM | — | `BOSV01.43`, BIOS 1.43, Sep 00 — the module's own |
| Flash | 1 Mbyte: `H'200000`–`H'2FFFFF`, repeated at `H'300000` | — | 2 Mbyte: `H'200000`–`H'3FFFFF`, no repeat |
| Application code | `H'200000`–`H'225FFF` | — | `H'200000`–`H'230FFF` |
| Other flash in use | `H'270000`–`H'2FDFFF` | — | `H'250000`–`H'25FFFF`, `H'270000`–`H'282FFF`, `H'284000`–`H'3FFFFF` |
| Reset entry (vector 0) | `H'2003B8` | — | `H'2004B8` |
| Interrupts in the application's table | 36, 40, 52, 53, 54 | — | 36, 40, 52, 53, 54 |

The interrupt set is the same: the two stepper timers (ITU channels 3 and 4)
and the three SCI0 interrupts. Nothing was added or dropped.

---

## 2. Memory positions

### 2.1 How the correspondence was found

`firmware_align.py`, beside this file, lines the two applications up
instruction by instruction. It replaces every address operand with a
placeholder, finds runs of seven instructions that occur exactly once in each
program, extends each for as long as the programs agree, and then pairs the
addresses that sit in the same operand of the same instruction. Each pairing
is a vote.

```
firmware_align.py ../../host/embroidery_rom_SRMV01.48.bin 226000 \
    MemoryDump-EmbroideryModule-SRMV03.01-NoPCCard-2026-08-25_21-03-18.bin 231000
```

* 32,342 instructions aligned: **78% of V1's code and 58% of V3's.** Most of
  V1 survives in V3; V3 is about a third larger.
* **608 RAM addresses** have two or more votes that agree.
* They fall into blocks that each moved by one amount, which is what makes
  the result believable: a wrong pairing would not land in line with its
  neighbours.

The vote counts are given throughout as *n*. An address with one vote is a
guess and is marked.

### 2.2 The blocks

Each row is a run of variables that kept their order and spacing and moved
together. "Moved" is V1 minus V3.

| V3 | V1 | V2 | moved | addresses (votes) | what is there |
| --- | --- | --- | --- | --- | --- |
| `H'0201DC`–`H'0203FA` | `H'020152`–`H'020370` | — | −`H'8A` | 22 (212) | item table, request block, two 16-bit values |
| `H'020422`–`H'020427` | `H'020372`–`H'020377` | — | −`H'B0` | 5 (112) | item index, mode value |
| `H'020582`–`H'0205A4` | `H'020388`–`H'0203AA` | — | −`H'1FA` | 12 (60) | not named |
| `H'020862`–`H'020880` | `H'0203B0`–`H'0203CA` | — | −`H'4AC`…−`H'4BC` | 11 (49) | page and session variables; the spacing changed here |
| `H'020884`–`H'0208B2` | `H'0203CC`–`H'0203FA` | — | −`H'4B8` | 25 (672) | **link protocol state** |
| `H'0208BC`–`H'020D49` | `H'020400`–`H'02088D` | — | −`H'4BC` | 30 (229) | not named |
| `H'021B8A`–`H'021EEC` | `H'0216CE`–`H'021A30` | — | −`H'4BC` | 31 (181) | not named |
| `H'021EF2`–`H'021FE0` | `H'021A32`–`H'021ADC` | — | −`H'4C0`…−`H'504` | 27 (105) | not named; drifts as it goes |
| `H'024080`–`H'02452E` | `H'024000`–`H'0244AE` | — | −`H'80` | 19 (81) | **directory block** |
| `H'028244`–`H'0282C0` | `H'0281D2`–`H'02820E` | — | −`H'43`…−`H'B2` | 10 (41) | parameter blocks; rearranged, see 2.3 |
| `H'028E79`–`H'028E90` | `H'0443F7`–`H'04440E` | — | +`H'1B57E` | 7 (20) | settings block, stop byte, identity — **a different place altogether** |
| `H'028E96`–`H'028F49` | `H'028DC6`–`H'028E79` | — | −`H'D0` | 12 (215) | **file-transfer block** |
| `H'03C7C8`–`H'03C7C9` | `H'03C6F8`–`H'03C6F9` | — | −`H'D0` | 2 (23) | bulk area 8 |
| `H'044E00`–`H'05EEC0` | the same | — | 0 | 251 (2,646) | **geometry and fitter work areas: did not move** |
| `H'FFFD42`–`H'FFFD48` | `H'FFFD3A`–`H'FFFD40` | — | −8 | 7 (32) | on-chip RAM |
| `H'FFFD50`–`H'FFFDC9` | `H'FFFD42`–`H'FFFDBB` | — | −`H'E` | 30 (364) | on-chip RAM, including the stitch position |
| `H'FFFDD0`–`H'FFFE78` | `H'FFFDC0`–`H'FFFE68` | — | −`H'10` | 66 (523) | on-chip RAM |
| `H'FFFE7E`–`H'FFFE8E` | `H'FFFE6A`–`H'FFFE7A` | — | −`H'14` | 5 (39) | on-chip RAM |
| `H'FFFED0`–`H'FFFEDB` | the same | — | 0 | 10 (329) | **function register and status bytes: did not move** |
| `H'FFFEE4`–`H'FFFEFB` | `H'FFFEDC`–`H'FFFEF3` | — | −8 | 16 (169) | session and mode bytes |

Two things stand out.

* **What the outside world reads at a fixed address did not move.** The
  function register `H'FFFED0`, the status word `H'FFFED4`, the card byte
  `H'FFFED9` and their neighbours are where they were. So is the identity
  block at `H'200100`.
* **Everything a host has to find by address did.** The directory, the
  transfer block and the argument bytes are all lower in V1, by three
  different amounts.

### 2.3 Named addresses

Meanings are V3's, from `embroidery_module_serial.md` and the reconstruction.
*n* is the number of agreeing votes; "—" in the V1 column means no aligned
instruction names a counterpart.

#### Status and session (on-chip)

| V3 | V1 | V2 | *n* | meaning |
| --- | --- | --- | --- | --- |
| `H'FFFED0` | `H'FFFED0` | — | 40 | host function register |
| `H'FFFED4` | `H'FFFED4` | — | 83 | status word |
| `H'FFFED7` | `H'FFFED7` | — | 16 | flags; bit 2 asks for phase 5 |
| `H'FFFED8` | `H'FFFED8` | — | 37 | flags |
| `H'FFFED9` | `H'FFFED9` | — | 13 | card and status bits; bit 0 = card present |
| `H'FFFEDB` | `H'FFFEDB` | — | 32 | card state bits |
| `H'FFFEE4` | `H'FFFEDC` | — | 3 | mode byte written by receive command 8 |
| `H'FFFEE5` | `H'FFFEDD` | — | 10 | set by a completed command 3 |
| `H'FFFEE6` | `H'FFFEDE` | — | 6 | parameter of a completed command 4 |
| `H'FFFEE8` | `H'FFFEE0` | — | 20 | **host session mode** (0 idle, 1 arming, 2+ in session, `H'FF` ended) |
| `H'FFFEEB` | `H'FFFEE3` | — | 2 | host session active |
| `H'FFFEEC` | `H'FFFEE4` | — | 11 | host function in progress (the code, low three bits cleared) |
| `H'FFFEF4` | `H'FFFEEC` | — | 5 | see receive commands 3 and E |
| `H'FFFEF5`, `H'FFFEF6` | `H'FFFEED`, `H'FFFEEE` | — | 6, 6 | set by a completed command D, parameter 1 and 2 |
| `H'FFFEF8` | `H'FFFEF0` | — | by position | set by a completed command 3 |
| `H'FFFD64` | `H'FFFD56` | — | 71 | **position in the stitch data** (`stitch_step`'s offset) |
| `H'FFFDBA`, `H'FFFDBB`, `H'FFFDBD` | `H'FFFDAC`, `H'FFFDAD`, `H'FFFDAF` | — | 10, 2, 5 | action-code bookkeeping |
| `H'FFFD2A`, `H'FFFD32`, `H'FFFD36` | the same | — | 1 each | pointers to the directory, preview and transfer blocks. The pointers are in the same place; what they point at is not |

#### Item tables and the request block

| V3 | V1 | V2 | *n* | meaning |
| --- | --- | --- | --- | --- |
| `H'0201DC` + idx×`H'12` | `H'020152` + idx×`H'12` | — | 61 | item table, 18-byte records. Byte 0 of the current record is the host's **argument 1** |
| `H'0201E1` | — | — | — | the host's **argument 2** in V3. V1's host functions do not use one |
| `H'02001C` + idx×16 | `H'020002` + idx×12 | — | 1 | second item table. **The record is 16 bytes in V3 and 12 in V1** |
| `H'020422` | `H'020372` | — | 91 | current item index |
| `H'020423`–`H'020425` | `H'020373`–`H'020375` | — | 10, 7, 1 | value carried by command 8 |
| `H'0203D4`–`H'0203DF` | `H'02034A`–`H'020355` | — | 11 | **request block**, twelve bytes |
| `H'0203F8`, `H'0203FA` | `H'02036E`, `H'020370` | — | 5, 5 | the two 16-bit values of command B |
| `H'020872`, `H'020873` | `H'0203C0`, `H'0203C1` | — | 6, 5 | directory page, and whether a page function has been used |
| `H'020411`… | — | — | — | sixteen bytes written by command 5 sub-command E. V1 has no such sub-command |

#### Link protocol state

All −`H'4B8`. This is the best-attested block: 672 votes.

| V3 | V1 | V2 | *n* | meaning |
| --- | --- | --- | --- | --- |
| `H'020886` | `H'0203CE` | — | 75 | transmit state |
| `H'020887` | `H'0203CF` | — | 20 | transmit block index |
| `H'020889` | `H'0203D1` | — | 46 | outgoing message type |
| `H'02088A` | `H'0203D2` | — | 33 | outgoing parameter |
| `H'02088B` | `H'0203D3` | — | 69 | outgoing header byte |
| `H'02088C` | `H'0203D4` | — | 4 | outgoing checksum |
| `H'02088E` | `H'0203D6` | — | 49 | outgoing byte counter |
| `H'020890` | `H'0203D8` | — | 68 | outgoing length |
| `H'02089A` | `H'0203E2` | — | 4 | "ended flush with a block" flag |
| `H'02089B` | `H'0203E3` | — | 7 | acknowledge byte to send (`H'AA` or `H'FF`) |
| `H'02089D` | `H'0203E5` | — | 5 | retry count |
| `H'02089E` | `H'0203E6` | — | 69 | **receive state** |
| `H'02089F` | `H'0203E7` | — | 12 | receive block index |
| `H'0208A1` | `H'0203E9` | — | 4 | command nibble |
| `H'0208A2` | `H'0203EA` | — | 6 | parameter nibble |
| `H'0208A3` | `H'0203EB` | — | 53 | byte just received |
| `H'0208A4` | `H'0203EC` | — | 11 | receive checksum |
| `H'0208A6` | `H'0203EE` | — | 46 | byte counter within the frame |
| `H'0208A8` | `H'0203F0` | — | 44 | expected payload length |
| `H'0208AA` | `H'0203F2` | — | 14 | address the last byte was stored at |
| `H'0208AE` | `H'0203F6` | — | 2 | base pointer for the bounded transfers |

#### Directory block (−`H'80`)

What a host reads to list designs. Confirmed against a memory dump of a real
V1 module: count, attributes, names and previews are all where this says.

| V3 | V1 | V2 | *n* | meaning |
| --- | --- | --- | --- | --- |
| `H'024080` | `H'024000` | — | 12 | file count; start of bulk area 1 |
| `H'02409C` | `H'02401C` | — | 3 | per-item byte |
| `H'02409D` | `H'02401D` | — | 7 | block-size byte |
| `H'0240B9` | `H'024039` | — | 7 | attribute bytes, one per file |
| `H'0240D5` | `H'024055` | — | 3 | names, 32 bytes each |
| `H'024455`, `H'024460` | `H'0243D5`, `H'0243E0` | — | 2, 2 | cleared when the directory is reset |
| `H'024480` | `H'024400` | — | 5 | preview block header; start of bulk area 3 |
| `H'024482`, `H'024483` | `H'024402`, `H'024403` | — | 7, 7 | preview dimensions |
| `H'02452E` | `H'0244AE` | — | 4 | first preview bitmap; 558 bytes each |

#### File-transfer block (−`H'D0`)

| V3 | V1 | V2 | *n* | meaning |
| --- | --- | --- | --- | --- |
| `H'028E98` | `H'028DC8` | — | 7 | transfer block header; start of bulk area 2 |
| `H'028ECE` | `H'028DFE` | — | 17 | per-item table |
| `H'028F06` | `H'028E36` | — | 18 | per-item table |
| `H'028F40` | `H'028E70` | — | 12 | staged design length |
| `H'028F44` | `H'028E74` | — | 12 | staged extra-data length |
| `H'028F46` | `H'028E76` | — | 2 | its low word, used as the length of bulk area 8 |
| `H'028F48` | `H'028E78` | — | 121 | **the design's stitch data** |
| `H'03C7C8` | `H'03C6F8` | — | 20 | bulk area 8 |

#### Blocks that were rearranged

| V3 | V1 | V2 | *n* | meaning |
| --- | --- | --- | --- | --- |
| `H'028244`… , 21 bytes | `H'0281F0`… , 15 bytes | — | by handler | the block command C carries. **Shorter in V1** |
| `H'028244`, `H'028245` | `H'028201`, `H'028202` | — | 9, 6 | two bytes the code names on their own. In V3 they are the block's first two; in V1 they lie beyond its end |
| `H'0282AE`… , 4 bytes | `H'028204`… , 3 bytes | — | 3 | command 5 sub-command C |
| `H'0282BC`–`H'0282C0` | `H'02820A`–`H'02820E` | — | 5, 3, 1, 1, 5 | bulk area 5 and its three parameter bytes |
| `H'028E7A`… , 20 bytes | `H'0443F8`… , 20 bytes | — | 6 | **settings block** (command D) |
| `H'028E8E` | `H'04440C` | — | 1 | **stop byte** (command E) |
| `H'028E90`… , 7 bytes | `H'04440E`… , 7 bytes | — | 3 | identity bytes (command 5 sub-command D) |
| `H'04D2D0` | `H'044E00` | — | 4 | bulk area B, as the transmit side reads it |

The settings block, the stop byte and the identity bytes are the one group
that went somewhere unrelated: in V1 they sit in the `H'044xxx` work area, not
next to the transfer block. In V1 the address V3 uses for the settings block,
`H'028E7A`, is inside the stitch data.

### 2.4 Code

| routine | V3 | V1 | V2 | how V1's was found |
| --- | --- | --- | --- | --- |
| reset entry | `H'2004B8` | `H'2003B8` | — | vector 0 |
| main loop, at the session-mode test | `H'20112A` | `H'200916` | — | alignment |
| host function handler | `H'20A934` | `H'2058EC` | — | read; same shape |
| `stitch_step` | `H'202D7A` | `H'2021BE` | — | its one call site |
| `ready_sequence` | `H'202790` | `H'201430` | — | its one call site |
| `session_end_sequence` | `H'2017F6` | `H'200E7A` | — | alignment |
| `startup_phase_init` | `H'201998` | `H'201382` | — | alignment |
| `phase5_enter` | `H'20192E` | `H'200FB2` | — | alignment |
| X stepper interrupt | `H'211894` | `H'2098B6` | — | vector 36 |
| Y stepper interrupt | `H'2119B4` | `H'209AD8` | — | vector 40 |
| SCI0 receive error | `H'215328` | `H'20C9D8` | — | vector 52 |
| SCI0 receive | `H'21543C` | `H'20CB00` | — | vector 53 |
| SCI0 transmit | `H'213C1A` | `H'20B596` | — | vector 54 |
| completed-frame actions | `H'21670A` | `H'20DA2E` | — | alignment |
| queue a transmission | `H'2167F2` | `H'20DAEC` | — | alignment |
| link timeout | `H'21689E` | `H'20DB98` | — | alignment |
| receive command table | `H'2155B4`, 15 entries | `H'20CC56`, 14 | — | read |
| command 5 sub-command table | `H'215A4E`, 14 | `H'20D0A8`, 13 | — | read |
| transmit type table | `H'213E1A`, 15 | `H'20B758`, 14 | — | read |
| type 5 sub-command table | `H'21443C`, 14 | `H'20BD50`, 13 | — | read |

---

## 3. Messages

Three kinds of message reach the module:

* **frames from the sewing machine** over SCI0 (3.1–3.4), and the frames the
  module sends back (3.5);
* the **request block** those frames deliver, which the main loop acts on
  (3.6);
* **host functions**, written into `H'FFFED0` by a PC through the sewing
  machine's bridge (3.7).

### 3.1 What is the same

The frame format did not change. In both versions:

* a header byte carries a command in its high nibble and a parameter in its
  low nibble;
* `H'00`, `H'FF` and `H'AA` are refused as headers;
* there is no length field: each command knows its own length;
* a running 8-bit sum is the checksum, and `H'AA` / `H'FF` are the
  acknowledge and the refusal;
* ITU channel 1 is the inter-byte timeout, zeroed on every byte;
* the receive states are the same four, and the bit-count link probe is
  there;
* bulk transfers go in 512-byte blocks with a block index.

V1's receive and transmit handlers align with V3's for most of their length.
The differences are in the tables below: commands that do not exist yet,
payloads that are a different size, and destinations that moved.

### 3.2 Frames received

"Payload" is the length the handler expects after the header.

| cmd | V3 | V1 | V2 | difference |
| --- | --- | --- | --- | --- |
| `1` | 18 bytes → item table | 18 bytes → item table | — | none but the address |
| `2` | 16 bytes → second item table, 16-byte records | **11 bytes**, 12-byte records | — | **shorter record in V1** |
| `3` | 12 bytes → request block | 12 bytes → request block | — | V1 also turns `H'FFFEEC` from `1` to `H'AA` on the header byte; V3's handler does not touch the counterpart `H'FFFEF4`. What a completed frame does differs too (3.4) |
| `4` | header only | header only | — | none |
| `5` | sub-dispatcher, 14 sub-commands | sub-dispatcher, **13** | — | see 3.3 |
| `6` | header only | header only | — | none |
| `7` | status block: 8 bytes, or **12 if `H'FFFED9` bit 5** | status block: 8 bytes, always | — | **the 12-byte form is V3's** |
| `8` | 3 bytes: mode byte and a 16-bit value | the same | — | none but the addresses |
| `9` | header only; a non-zero parameter **sets `H'FFFED9` bit 0** | header only; the parameter is not looked at | — | **V1 ignores the parameter** |
| `A` | no handler | no handler | — | none |
| `B` | 4 bytes: two 16-bit values | the same | — | none but the addresses |
| `C` | **21 bytes** → `H'028244` | **15 bytes** → `H'0281F0` | — | **shorter block in V1** |
| `D` | 20 bytes → settings block `H'028E7A` | 20 bytes → `H'0443F8` | — | same size, different place |
| `E` | stop: parameter → `H'028E8E`; also `H'BB` → `H'FFFEF4` if that was non-zero | stop: parameter → `H'04440C`; nothing else | — | V1 has no write to the counterpart of `H'FFFEF4` |
| `F` | 8 bytes, parameter 1 only, into the per-item tables | **does not exist** | — | **new in V3.** V1's table has fourteen entries and anything above `E` goes to the common tail |

### 3.3 Command 5's sub-commands

| sub | V3 | V1 | V2 | difference |
| --- | --- | --- | --- | --- |
| `1` | bulk → `H'024080` | bulk → `H'024000` | — | address |
| `2` | bulk → `H'028E98` | bulk → `H'028DC8` | — | address |
| `3` | bulk → `H'024480`, limit `H'3DB6` | bulk → `H'024400`, limit `H'3DB6` | — | address |
| `4` | parameter frame, **eight** header bytes, then bounded data | parameter frame, **six** header bytes, then bounded data | — | **V3 added a 16-bit field** (its bytes 4–5, to `H'0208B6`). Both bound the write to 64K above a base pointer and raise status bit 5 beyond it |
| `5` | bulk → `H'0282BC` | bulk → `H'02820A` | — | address |
| `6` | status block, 8 or 12 bytes | status block, 8 bytes | — | as command 7 |
| `7` | **stitch data** → `H'028F48` | **stitch data** → `H'028E78` | — | address |
| `8` | bulk → `H'03C7C8` | bulk → `H'03C6F8` | — | address |
| `9` | 12 bytes → `H'0203E0`… | 12 bytes → `H'020356`… | — | address |
| `A` | no handler | no handler | — | none |
| `B` | bulk, total limited to **`H'11940`** (72,000) | bulk, total limited to **`H'13880`** (80,000) | — | **the limit is larger in V1.** (`embroidery_module_serial.md` gives `H'011940` as this sub-command's destination; it is the limit. The data goes to the base pointer) |
| `C` | **4 bytes** → `H'0282AE`… | **3 bytes** → `H'028204`… | — | one byte shorter in V1 |
| `D` | 7 identity bytes → `H'028E90` | 7 identity bytes → `H'04440E` | — | address |
| `E` | 16 bytes → `H'020411`… | **does not exist** | — | **new in V3** |

### 3.4 What a completed frame does

Run once the checksum has been accepted (V3 `H'21670A`, V1 `H'20DA2E`).

| cmd | V3 | V1 | V2 | difference |
| --- | --- | --- | --- | --- |
| `1` | `H'FFFED7` bit 2 | the same | — | none |
| `3` | `H'FFFEE5` = 1. If `H'0203D7` is set: parameter bit 3 → `H'FFFEF8`, bit 0 → `H'FFFEFE` bit 0 | `H'FFFEDD` = 1. `H'FFFEF0` = 0 if `H'02034D` is set and the parameter is not `H'C`, otherwise 1 | — | **the parameter is read differently.** V3 takes two bits from it; V1 compares it with one value |
| `4` | `H'FFFEE6` = parameter | `H'FFFEDE` = parameter | — | none |
| `5` | `H'FFFED8` bit 1 cleared | the same | — | none |
| `9` | `H'FFFED9` bit 7 set | the same | — | none |
| `D` | parameter 1 → `H'FFFEF5`; 2 → `H'FFFEF6` | parameter 1 → `H'FFFEED`; 2 → `H'FFFEEE` | — | none |

### 3.5 Frames sent

The module's outgoing types mirror what it receives, and differ in the same
places.

| type | V3 | V1 | V2 | difference |
| --- | --- | --- | --- | --- |
| `1` | 18 bytes from the item table | the same | — | none |
| `2` | 16 bytes | **11 bytes** | — | as receive command 2 |
| `3` | 12 bytes, the request block | the same | — | none |
| `4`, `6`, `9` | header only | header only | — | none |
| `5` | sub-dispatcher, 14 | sub-dispatcher, **13** | — | below |
| `7` | status block, 8 or 12 | status block, 8 | — | as receive command 7 |
| `8` | 3 bytes; parameter from `H'FFFEE4` | 3 bytes; parameter from `H'FFFEDC` | — | none |
| `B` | 4 bytes | 4 bytes | — | none |
| `C` | **21 bytes** | **15 bytes** | — | as receive command C |
| `D` | 20 bytes from `H'028E7A` | 20 bytes from `H'0443F8` | — | address |
| `E` | header, then the transmitter is reset | the same | — | none |
| `F` | 8 bytes from the per-item tables | **does not exist** | — | new in V3 |

Type 5's sub-commands:

| sub | V3 | V1 | V2 | difference |
| --- | --- | --- | --- | --- |
| `1` | `H'400` bytes from `H'024080` | `H'400` bytes from `H'024000` | — | address |
| `2` | **`H'AC`** bytes from `H'028E98` | **`H'AA`** bytes from `H'028DC8` | — | **two bytes shorter in V1** |
| `3` | computed length, limit `H'3DB6`, from `H'024480` | the same, from `H'024400` | — | address |
| `4` | bounded read from a base pointer | the same | — | as receive sub-command 4 |
| `5` | computed length, limit `H'BBD`, from `H'0282BC` | the same, from `H'02820A` | — | address |
| `6` | status block, 8 or 12 | status block, 8 | — | as command 7 |
| `7` | stitch data from `H'028F48`, scanned for `80 81` | the same, from `H'028E78` | — | address |
| `8` | from `H'03C7C8`, limit `H'7D00` | from `H'03C6F8`, limit `H'7D00` | — | address |
| `9` | 12 bytes from `H'0203E0`… | 12 bytes from `H'020356`… | — | address |
| `B` | from `H'04D2D0`, limit `H'11940` | from `H'044E00`, limit `H'13880` | — | address and limit |
| `C` | 4 bytes | 3 bytes | — | as receive sub-command C |
| `D` | 7 identity bytes from `H'028E90` | from `H'04440E` | — | address |
| `E` | 16 bytes from `H'020411`… | **does not exist** | — | new in V3 |

### 3.6 The request block

Twelve bytes in both versions, delivered by receive command 3 and tested one
by one in the main loop. Each handler clears its own byte.

| byte | V3 address → handler | V1 address → handler | V2 | difference |
| --- | --- | --- | --- | --- |
| +0, +1 | `H'0203D4`/`D5` → `ready_sequence` `H'202790` | `H'02034A`/`4B` → `H'201430` | — | none |
| +2 | `H'0203D6` → `H'20545A` | `H'02034C` → `H'203506` | — | none |
| +3 | `H'0203D7` → `H'203380`, or `H'20398C` | `H'02034D` → `H'2027A2` | — | V1's second branch not traced |
| +4 | `H'0203D8`: 1, 2 or 4 | `H'02034E` | — | not compared |
| +5 | `H'0203D9` → a display path | `H'02034F` → `H'207486` | — | not compared |
| +6 | `H'0203DA` → `stitch_step` `H'202D7A` | `H'020350` → `H'2021BE` | — | none |
| +7 | `H'0203DB` → key code `H'2072DE` | `H'020351` → `H'2019AC`, for values 1–3 | — | V1 acts on 1–3 and clears anything else; V3's range was not compared |
| +8 | `H'0203DC` → **action code**, eleven of them | `H'020352` → action code, **seven** | — | below |
| +9 | `H'0203DD` → `H'20F250` | `H'020353` → `H'206184` | — | not confirmed to be the same routine |
| +A | `H'0203DE` → `H'20DBBA` | `H'020354`: **never read** | — | **new in V3** |
| +B | `H'0203DF` → `H'2109B0` | `H'020355`: **never read** | — | **new in V3** |

V1 receives all twelve bytes and stores them. Nothing in its code reads the
last two.

Action codes, byte +8:

| code | V3 | V1 | V2 |
| --- | --- | --- | --- |
| `H'01` | `H'207C1A` | `H'208716` | — |
| `H'02` | `H'213B94`, then clears two bytes | `H'20B526` | — |
| `H'04` | clears `H'FFFED8` bits 0–1 and `H'FFFED7` bit 3 | the same | — |
| `H'10` | `H'210A30` | `H'208CFE` | — |
| `H'12` | `H'210CFA` | `H'208FC8` | — |
| `H'13` | `H'210DB0` | `H'20907E` | — |
| `H'14` | `H'210A1C`; its result becomes the next code | `H'208CEA`; the same | — |
| `H'20`, `H'21`, `H'30`, `H'40` | handled | **not handled**: the byte is cleared | — |

### 3.7 Host functions

A PC, bridged through the sewing machine, writes a code to `H'FFFED0` and
polls it. The register and the way it is polled are the same in both. The
low byte's top five bits are the function, bit 0 says "go", and bits in the
high byte choose an action within a function.

| function (low byte) | meaning | V3 | V1 | V2 |
| --- | --- | --- | --- | --- |
| `H'08` | start a new directory (in V1: one empty entry) | yes | yes | — |
| `H'10` | prepare upload; with high bit 1 (`H'0201`), write the file | yes | yes | — |
| `H'20` | load directory; with high bit 2 (`H'0401`), stage a design | yes | yes | — |
| `H'30` | directory page 1 | yes | yes | — |
| `H'40` | prepare delete; with high bit 3 (`H'0801`), delete | yes | yes | — |
| `H'50` | select the PC card | yes | **no** | — |
| `H'60` | directory page 2 | yes | yes | — |
| `H'80` | format | yes | yes | — |
| `H'A0` | select module memory | yes | **no** | — |
| `H'C0` | directory page 3 | yes | **no** | — |
| high bit 0 (`H'0101`) | end the session | yes | yes | — |

Other differences in V1:

* **Every function but `H'08` is refused without a card.** Each tests
  `H'FFFED9` bit 0 first and answers with an error bit in the high byte.
  There being no storage selection, what the functions act on is the card.
* **A function it does not have is never completed.** The handler strips the
  code and leaves bit 0 set, so the register reads `H'0001` indefinitely.
* **No second argument.** V3 takes a page or flag from `H'0201E1`. V1 keeps
  the page in `H'0203C0`, sets it from the page functions, and corrects it
  from the file number when a design is staged.
* **V3 dispatches through a key table** (`H'20AA1A`, ten keys); V1 is a chain
  of comparisons. Same result, different code.

How a host should drive each version is in Embroidery Communicator's
`docs/HighLevel.md`, sections 3, 5 and 10.

---

## 4. Summary of what V3 added

* A second megabyte of flash, and its own boot ROM.
* Storage selection (`H'A0`, `H'50`) and a third directory page (`H'C0`) for
  the host.
* Link command `F` and its reply, and command 5 sub-command `E`.
* The 12-byte form of the status block.
* A parameter on command 9.
* Two more request bytes (+A, +B) and four more action codes.
* Longer records: the second item table (12 → 16), command C's block
  (15 → 21), sub-command C (3 → 4), sub-command 4's header (6 → 8), the
  type 5 sub 2 block (`H'AA` → `H'AC`).
* A smaller limit on bulk area B (80,000 → 72,000 bytes).

No V1 message or host function was found that V3 lacks.

---

## 5. Filling in V2

What is needed:

1. **A full memory dump of a V2 module**, taken with
   `host/artista180download -e`, ideally one with a card in and one without.
   The banner at `H'200100` gives the version.
2. **Its code range.** The application starts at `H'200000`; the end is the
   last page before the long run of `H'FF`.

Then:

```
firmware_align.py V2.bin <V2 code end> \
    MemoryDump-EmbroideryModule-SRMV03.01-NoPCCard-2026-08-25_21-03-18.bin 231000 \
    --lookup 0201DC 0201E1 024080 0240B9 0240D5 02452E 028E98 028F40 028F48 \
             0208A1 02089E FFFEE8 FFFEEC
```

gives section 2.2 directly and the named addresses of 2.3. Running it against
V1 as well shows which of the two V2 is closer to.

For section 3, with the vectors read from `H'2000D4` (receive) and `H'2000D8`
(transmit) in the V2 image:

* count the entries in the receive command table and the sub-command table —
  the bound is the `CMP.B` just before each table is indexed;
* for each handler, the length is the constant stored to the counterpart of
  `H'0208A8`, and the destination is the base added before the store;
* for the host functions, the list of codes is the key table, or the chain of
  comparisons, at the top of the handler that reads `H'FFFED0`.

Things worth settling with V2 in hand, because V1 and V3 disagree:

| question | V1 | V3 |
| --- | --- | --- |
| second item table record | 12 bytes | 16 bytes |
| command C block | 15 bytes | 21 bytes |
| status block | 8 bytes | 8 or 12 |
| command `F`, sub-command `E` | absent | present |
| storage selection and page 3 | absent | present |
| request bytes +A, +B | unused | used |
| directory block | `H'024000` | `H'024080` |
| stitch data | `H'028E78` | `H'028F48` |
| settings block | `H'0443F8` | `H'028E7A` |
| flash | 1 Mbyte | 2 Mbyte |

Embroidery Communicator's notes say a 2.08 module answers the host functions
at V3's addresses. That has not been checked here.

---

## 6. Open points

* **Nothing in the V1 column has been executed.** V3's handlers are rebuilt in
  C and compared case by case; V1's are read from a listing.
* **The request-block handlers at +3, +4, +5 and +9** were matched by position
  in the main loop, not shown to be the same routines.
* **`H'FFFEF8` ↔ `H'FFFEF0`** rests on its position in a block and on the
  completed-frame code, not on votes of its own.
* **The two bytes at V1 `H'028201`/`H'028202`** are named by the same
  instructions as V3's `H'028244`/`H'028245`, but lie outside V1's 15-byte
  block. What they are in V1 is not known.
* **V3 `H'044E00`** pairs with V1 `H'044E00` in some instructions and V3
  `H'04D2D0` pairs with it in others. Both cannot be the whole story: bulk
  area B was probably split or moved in V3.
* **Two numeric constants differ** and may be capacities: `H'13880` (80,000)
  in V1 against `H'11940` (72,000) in V3 for bulk area B, and `H'1B580`
  (112,000) in V1 against `H'23B90` (146,320) in V3 in the start-up code.
* **22% of V1's code and 42% of V3's did not align.** Differences inside
  those parts are not in this document.
