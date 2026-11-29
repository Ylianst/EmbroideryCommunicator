# Bernina Artista 165-185: how the V4.04 firmware update works

## 1. Summary

The firmware update is a **PC-controlled sequence of addressed, 256-byte flash
page transfers**. It is not a command that tells the machine to fetch or install
an entire `.BE` file by itself.

The updater:

1. Selects the sewing-machine image by model and language, and the separate
   embroidery-module image if that device is selected.
2. Decodes the `.BE` container on the PC into addressed memory-bank records.
3. Asks the user to power-cycle the sewing machine and captures its startup
   serial handshake at **19200 baud**.
4. For embroidery, sends **`G`** and performs another **`EB`** handshake through
   the sewing machine to reach the module.
5. Optionally switches to **115200 baud**.
6. Sends **`PB`** commands, followed by 256-byte binary pages.
7. Optionally verifies memory with **`L`** checksum commands.
8. Asks the user to power-cycle again to run the installed application.

**The two CPUs receive different firmware, even though their CPU hardware is
identical.** Both images use addresses starting at `0x200000`, but those
addresses belong to whichever CPU is currently answering the serial protocol.

The normal firmware images in this package do **not** contain a boot-ROM bank.
This is an application-firmware update, not a BIOS replacement.

### Evidence and limitations

This document combines:

- Static x86 disassembly of [BEAGLink.dll](BEAGLink.dll), where the update logic
  actually resides.
- The wrapper's imports in [ArtistaUpdate.exe](ArtistaUpdate.exe).
- The package's configuration files and decoded `.BE` records.
- The boot-ROM wire behavior documented in
  [SerialProtocol.md](SerialProtocol.md).

**No updater executable was run, no serial device was opened, and no hardware
was programmed during this investigation.** Command sequences below are
reconstructed from code, not recorded serial captures.

The PC-side command order, file layout, and transfer sizes are confirmed from
the supplied files. Low-level flash behavior and v2/v3 BIOS differences are
taken from [SerialProtocol.md](SerialProtocol.md). The internal implementation
of the sewing application's `G` entry and the exact electrical routing to the
module have not been independently disassembled here.

---

## 2. Which files do what?

[ArtistaUpdate.exe](ArtistaUpdate.exe) imports `UpdateArtista` from
[BEAGLink.dll](BEAGLink.dll). The DLL supplies the dialogs, configuration-file
processing, connection management, file decoding, and actual download loop.

[UpdateBE.ini](UpdateBE.ini) lists three configuration categories:

| Category | Purpose |
| --- | --- |
| `[languages]` | Select sewing-machine firmware language and model mapping. |
| `[embroidery]` | Select embroidery-module firmware. |
| `[pattern]` | Select an optional embroidery pattern collection. |

For example, [English.ini](English.ini) selects:

| Model | Firmware file | Expected identity |
| --- | --- | --- |
| 185 | [185gb404.BE](185gb404.BE) | `NMMV04.04`, English |
| 180 | [a18gb404.BE](a18gb404.BE) | `NMMV04.04`, English |
| 170 | [a18gb404.BE](a18gb404.BE) | `NMMV04.04`, English |
| 165 | [a18gb404.BE](a18gb404.BE) | `NMMV04.04`, English |

[Embroid.ini](Embroid.ini) selects [srm404.BE](srm404.BE), identified as
`SRMV04.04`.

`NMMV` identifies the sewing application; `SRMV` identifies the embroidery
application. The updater checks image identity at address `0x200100`.

Optional collections are specified by [Card5.ini](Card5.ini) and
[Card7.ini](Card7.ini). They are **data images**, not the embroidery CPU's
application firmware; see section 10.

---

## 3. Preparing the firmware on the PC

### 3.1 A `.BE` file is not a raw flash dump

The bytes stored in these `.BE` files are obfuscated. Sending the file directly
as page data would program the wrong bytes.

The DLL reads the file into a temporary buffer with eight extra leading bytes.
Those extra bytes hold bookkeeping, including the total buffer size. They are
**not** an on-disk header and are **not** transmitted.

The decoder derives an eight-byte rolling state from the **on-disk file
length**. For each encoded byte it XORs three state bytes with the input byte,
updates one state byte with the encoded input, and moves the state cursor.

Specifically, with an eight-byte state `k` and cursor `c`:

```text
decoded = encoded XOR k[(c + 2) & 7]
                  XOR k[(c - 1) & 7]
                  XOR k[(c + 1) & 7]
k[c] = encoded
c = (c - 3) & 7
```

The starting cursor is `(file_length >> 1) & 7`. Initial state construction
uses length-dependent constants and four size classes: up to `0x0FFF`,
`0x3FFF`, `0xCFFF`, and larger files.

This decoding is entirely **PC-side**. No decryption command or encoded `.BE`
container is sent to either CPU.

### 3.2 Decoded records

The decoded file contains records of this form:

```text
4 bytes: target bank's byte address, little-endian
4 bytes: payload byte count, little-endian
N bytes: decoded payload
```

For example, an address of `0x200000` followed by a count of `0x10000` describes
a full 64 KiB bank.

The supplied images end with an eight-byte zero address/zero count marker.
It is **not** a request to program bank zero.

The DLL:

1. Allocates a 64 KiB buffer for each represented bank.
2. Initializes it to `FF`.
3. Copies the record's payload into the beginning of that buffer.
4. Records the payload extent.
5. Iterates populated banks in ascending address order for transmission.

Record addresses must be bank-aligned and record counts cannot exceed 64 KiB.
The parser also rejects records in `0x400000` through `0x47FFFF`.

### 3.3 Page rounding, not whole-bank padding

The programming helper starts at a 64 KiB bank boundary, but a `PB` session can
stop before sending all 256 pages of that bank.

For these records, transfer length is the payload extent rounded up to the
next 256-byte boundary:

```text
transfer_length = (payload_extent + 255) & ~255
```

Any added bytes in the last page are `FF`.

**An absent bank is not programmed. The unsent remainder of a partial bank is
not automatically cleared.** The last-page padding is the only padding
necessarily written beyond the record payload.

### 3.4 Actual image sizes

These figures were calculated after decoding and validating the records:

| Image | Populated banks | Decoded payload bytes | Binary bytes sent after page rounding | Pages |
| --- | ---: | ---: | ---: | ---: |
| [a18gb404.BE](a18gb404.BE) | 38 | 2,265,923 | 2,266,880 | 8,855 |
| [185gb404.BE](185gb404.BE) | 37 | 2,248,431 | 2,249,216 | 8,786 |
| [srm404.BE](srm404.BE) | 5 | 265,787 | 265,984 | 1,039 |

The English sewing images use banks:

```text
a18gb404: 20-26, 28-2E, 30-3F, 50-57
185gb404: 20-26, 28-2E, 30-3F, 50-56
```

All bank numbers above are hexadecimal. A bank number `BB` means a base address
of `BB << 16`.

The embroidery application uses:

| Bank | Base address | Record bytes | Transmitted bytes | Pages |
| --- | --- | ---: | ---: | ---: |
| `20` | `0x200000` | 65,536 | 65,536 | 256 |
| `21` | `0x210000` | 65,536 | 65,536 | 256 |
| `22` | `0x220000` | 65,536 | 65,536 | 256 |
| `23` | `0x230000` | 65,536 | 65,536 | 256 |
| `24` | `0x240000` | 3,643 | 3,840 | 15 |

Other languages have different bank counts and partial-bank lengths. Do not
hard-code the English image's layout as a universal model layout.

---

## 4. Step-by-step: update the sewing machine

### Step 1: choose the correct image and settings

The dialog selects the device, model, language, **Fast update**, and **Verify**.

The code initializes **Verify unchecked**. A successful update message does
not necessarily mean that an independent range-checksum pass occurred.

The normal update dialog initializes **Fast update checked**. Both paths
capture startup at 19200 baud; the fast option changes the subsequent transfer
rate.

### Step 2: ask for a power cycle

The updater displays a sewing-machine-specific instruction to turn the
machine off and on.

It closes/reopens the PC serial interface at **19200, 8N1** and waits for:

```text
Machine -> PC: BOS
```

The cold-capture helper watches for `B`, then checks `O` and `S`. It services
the Windows message loop while waiting, allowing cancellation.

This is a physical power-cycle workflow. The normal update routine does not
start by sending `X`.

### Step 3: capture the bootloader

The PC claims the startup link:

```text
PC -> Machine: E       Machine -> PC: E
PC -> Machine: B       Machine -> PC: B
                      Machine -> PC: M
```

The echoed `EB` plus terminal `M` means the host has captured the download
loop. Without the claim, a valid application would normally receive the
bootloader's `N` outcome and start running.

For the sewing-machine update, there is **no `G` handoff** at this point.
The sewing CPU itself is the target.

### Step 4: optionally switch to 115200

With Fast update selected, the update routine requests:

```text
PC -> Machine: J02     command characters echoed at the old rate
PC:                   switch local COM port to 115200
Machine -> PC: BOS     at 115200
PC -> Machine: EB      echoed, then the bootloader's M outcome
```

`J02`, not `J05`, is the final fast-update divisor.

The DLL's general connection routines also use **57600 / `J05`** during some
session setup. That does not make 57600 the final rate selected by this
updater's fast-download branch.

Without Fast update, programming proceeds at 19200.

### Step 5: program each represented bank with `PB`

Starting at bank `20`, the updater sends one `PB` session for each populated
bank. The detailed page exchange is in section 6.

The decoded record header is **not** sent. Instead:

- Its address becomes the bank argument of `PB`.
- Its decoded data becomes the binary page payloads.
- Its extent determines when the PC stops the bank session.

### Step 6: optionally verify each bank

If Verify is selected, the updater performs the `L` comparisons described in
section 7 after programming each bank.

A communications error, unexpected acknowledgement, or checksum mismatch
causes the update to take its failure path rather than continuing normally.

### Step 7: finish, then power-cycle

After the bank loop succeeds, the dialog reports success and reminds the user
to turn the sewing machine off and on again.

**The normal completion path does not send `S`, `G`, or `X` to launch the
new application automatically.** The final power cycle lets the bootloader
validate and start the newly installed application.

---

## 5. Step-by-step: update the embroidery module through the machine

The PC still connects to the sewing machine's external serial port. The
additional work is to make the module, rather than the sewing CPU, answer the
same low-level protocol.

```text
PC -- serial --> sewing CPU -- internal serial --> embroidery CPU
```

### Step 1: load the module's image

The updater loads [srm404.BE](srm404.BE), not the selected sewing-machine
language image. Its application identity is `SRMV04.04`.

### Step 2: capture sewing-machine startup

The dialog explicitly asks to turn the **sewing machine** off and on, even
when the device being updated is the embroidery frame.

The first handshake is identical to the sewing update:

```text
Sewing machine -> PC: BOS
PC -> Sewing machine: EB
Sewing machine -> PC: echoed EB, then M
```

### Step 3: enter the sewing application's alternate entry

The cold-capture helper's embroidery branch then performs:

```text
PC -> Sewing machine: G
Sewing machine -> PC: G
PC waits for:         O
```

Per [SerialProtocol.md](SerialProtocol.md), the boot ROM's `G` handler jumps
through the application's alternate entry pointer at `0x200004`.

The additional `O` is **not** a generic extra reply from the boot-ROM `G`
command. It is a readiness byte that this updater expects after control has
been handed to the application path.

This is why the module update is not simply “send `PB` with a different
address.” The PC first changes the serial endpoint using sewing-application
code.

### Step 4: claim the module-facing download session

After `G` and the readiness `O`, the PC repeatedly sends:

```text
PC -> through sewing machine: E
PC -> through sewing machine: B       about 2 ms after E
PC waits for:                 M
```

The helper drains received bytes while looking for `M`. Unlike the first
startup claim, it does not insist on checking separate `E` and `B` echoes in
this loop. Its retry budget starts at 300 and is consumed during polling.

**Confirmed PC behavior:** `G`, wait for `O`, then send `EB` until `M`.

**Interpretation:** the sewing application's alternate entry establishes the
path that lets the PC capture the embroidery CPU's loader. The exact
forwarding routine, module reset signaling, and origin of the readiness `O`
need machine-side disassembly or a serial capture to resolve completely.

### Step 5: optionally establish the fast module session

The fast embroidery branch calls the DLL's session/target setup helper and
then its halt helper before downloading.

Depending on cached connection state, that setup includes:

- `TrME` to select the upstream/PC-facing protocol channel.
- Reads such as `R200100` to distinguish `SRMV` from sewing firmware.
- `J05` and `YQ`, with an application/session readiness `O`, during general
  session establishment.
- A request for **115200 baud**, using `J02`.
- A module-session flag exchange: write `01` to `0xFFFEE0`, then read that
  address repeatedly until bit `0x02` is set.
- Finally **`H`**, echoed, to halt the target while retaining serial service.

The flag exchange uses the ordinary memory commands, not a new update opcode:

```text
WFFFEE001?        write one byte using the DLL's W-stream helper
RFFFEE0          read a 32-byte block; inspect its first byte
                 repeat reads until bit 02 is present
H                halt; expect H
```

The polling helper allows approximately five seconds and sleeps about 10 ms
between polls.

These details belong to the **fast/session setup path**. They should not be
inserted as unconditional steps in the slow cold-capture sequence. Their
machine-side flag semantics are not established by the basic boot-ROM command
reference alone.

### Step 6: program the module's banks

Once the module is the endpoint, the PC sends:

```text
PB20: 256 pages
PB21: 256 pages
PB22: 256 pages
PB23: 256 pages
PB24:  15 pages
```

Those addresses refer to **the embroidery CPU's memory**, not the sewing
CPU's identically numbered banks.

Optional verification uses the same `L` protocol. Completion again requires
the user to power-cycle.

### When both devices are selected

The outer update routine processes the embroidery/pattern side **first**,
then the sewing-machine side, with separate calls to the cold-capture and
download routine.

There is no atomic “update both CPUs” transaction. Each target is captured
and programmed separately. Follow the target-specific power-cycle prompts;
do not assume a single uninterrupted stream updates both.

---

## 6. The exact bulk-programming exchange

### 6.1 Command bytes versus binary bytes

All command letters and address digits are ASCII. For example:

```text
PB20 = 50 42 32 30 in hexadecimal byte notation
```

Bank `20` is hexadecimal and means base address `0x200000`.

The DLL sends command characters individually and checks their echoes.
The **256-byte page data is raw binary, not ASCII hex, and the DLL does not
wait for an echo of every payload byte**.

### 6.2 A full bank

Ignoring the character-by-character command echoes for readability:

```text
PC                                      Target CPU
--                                      ----------
PB20 ---------------------------------->
     <---------------------------------- O
     <---------------------------------- E
Y -------------------------------------> (Y echoed)
[256 raw bytes for 200000-2000FF] ------->
     <---------------------------------- O
     <---------------------------------- E
Y -------------------------------------> (Y echoed)
[256 raw bytes for 200100-2001FF] ------->
     <---------------------------------- O
     <---------------------------------- E
...
Y -------------------------------------> (Y echoed)
[256 raw bytes for 20FF00-20FFFF] ------->
     <---------------------------------- O
     <---------------------------------- E
N ------------------------------------->
     <---------------------------------- N
```

The PC reads `O`, then `E`, **before each continuation or termination
decision**. On the Atmel flash path, the status is pipelined: after payload
transmission, the following status belongs to the preceding page.

The important implementation detail is the final iteration:

1. Send the last page.
2. Still read its following `O`/`E` pair.
3. Send `N` instead of another `Y`.
4. Check the returned `N`.

Do not stop immediately after writing the last 256-byte payload: that would
miss its final status and leave the receiver waiting for a continuation byte.

`N` here ends a **successful bank session**. It is not the same situation as
an unexpected negative acknowledgement in another command.

### 6.3 A partial bank

For the module's final bank:

```text
PB24
repeat the O/E -> Y -> 256-byte exchange 15 times
read the final O/E pair
send N and receive N
```

Its 3,643 record bytes are padded with **197 `FF` bytes**, giving 3,840 bytes.
The written range is `0x240000` through `0x240EFF`.

No page is sent for `0x240F00` onward in this session.

### 6.4 What actually programs flash?

The PC sends data; the target's boot-ROM programming routine performs the
flash operation and local read-back verification.

According to [SerialProtocol.md](SerialProtocol.md):

- The writable flash path identifies the supported Atmel-A4 device.
- Page reception/programming can be pipelined in `PB`.
- The target reports `O` for success and `V` for a flash/verify failure.

The updater expects `O`; an unexpected `V` takes the error path.

There is **no separate erase opcode in this update loop**. Device-specific
programming is handled by the target's page-programming implementation.
Nor is there a PC-supplied CRC or record header attached to each binary page.

`PS`, `Z`, and `M` are available boot-ROM commands, but the normal firmware
bank loop uses **`PB`**, not those alternatives. `PS` and `W` are used by
other generic memory-transfer helpers in the DLL.

---

## 7. Verification: what the Verify checkbox really does

### 7.1 Local page verification is always distinct from host checksums

Even with Verify unchecked, the PC checks echoes and `PB` statuses, including
the final page's status. The flash routine's own verification still occurs.

Checking Verify adds PC-versus-target arithmetic-sum comparisons using `L`.
It does not change the transfer into a different file protocol.

### 7.2 The updater checks growing prefixes

The actual loop is slightly unusual: it checks progressively longer prefixes
of the same bank, rather than reading the bank back or checking each page
independently.

For a bank beginning at `0x200000`, it requests:

```text
L200000000100     sum the first 256 bytes
L200000000200     sum the first 512 bytes
L200000000300     sum the first 768 bytes
...
L200000010000     sum all 65,536 bytes
```

Each result is eight ASCII hex digits followed by `O`.

The PC computes the same 32-bit sum from its bank buffer and compares it
with the returned value. This is an **unsigned byte sum**, not a CRC,
cryptographic hash, or byte-for-byte comparison.

For example, the full first-bank sums of the supplied decoded images are:

| Image / target | Command | Expected sum |
| --- | --- | --- |
| English 165/170/180 sewing image | `L200000010000` | `005986A0` |
| English 185 sewing image | `L200000010000` | `005A70C6` |
| Embroidery V4.04 image | `L200000010000` | `00518E59` |

These values exclude command echoes; the complete result also ends in `O`.

### 7.3 Partial-bank caveat

The verification loop still extends to **64 KiB even for a partial-bank
transfer**. The PC's unfilled buffer suffix is `FF`, but those trailing target
pages were not necessarily transmitted.

Consequently, stale non-`FF` bytes in an unsent suffix can cause Verify to fail
even if every transmitted page programmed correctly.

The generic checksum helper also bypasses verification when its **starting
address** falls in `0x204000` through `0x207FFF`. The firmware loop's growing
prefixes start at bank boundaries, so that bypass is not a general guarantee
that this region is excluded from a full bank-`20` checksum.

Do not infer that calibration, settings, or every reserved area is preserved
merely because ordinary `r`/`R` reads are masked there.

---

## 8. Commands you should expect in a capture

| Command / bytes | Role in this updater |
| --- | --- |
| `BOS` | Target startup or baud-change announcement; target-to-PC, not a PC command. |
| `EB` | Claim the loader, first locally and again after the embroidery handoff. |
| `G` | Sewing alternate-entry handoff for an embroidery update. Not the normal final launch command. |
| `J02` | Final fast-update rate: 115200. |
| `TrME` | Upstream-channel selection during general/session connection handling. |
| `J05` | 57600 during some DLL session setup, not the final fast-update setting. |
| `YQ` | Session confirmation during general connection setup. |
| `R200100` | Read application identity/version. |
| `WFFFEE001?`, `RFFFEE0` | Module-session flag request/poll in the fast module path. |
| `H` | Halt target in the fast embroidery setup while keeping serial service. |
| `PBBB` | Begin programming bank `BB`; for example `PB20`. |
| `Y` + 256 binary bytes | Continue the active bank session with one page. |
| `N` | End the active bank session after reading the final status/request pair. |
| `L` + address + count | Optional independent arithmetic-sum verification. |
| `RF?` | DLL connection probing/resynchronization, especially after link errors. |

`Y` inside a `PB` session is **not** the idle-state `YQ` confirmation command.
`M` after a handshake is an **outcome byte**, not the PC's `M` modify-flash
command.

Likewise, changing the Windows COM-port baud locally does not change the
target's baud: the `J` command and fresh handshake are necessary.

---

## 9. Failures and recovery

### No startup capture

The updater waits for the power-cycle announcement. Sending `PB` blindly to a
machine that did not enter the expected session is not equivalent.

For a v2 BIOS, [SerialProtocol.md](SerialProtocol.md) documents a startup
line-error problem and possible `EBM!` replies. This updater's cold helper
expects `M` and then drains remaining bytes, but that does not cure a receiver
made deaf by a latched hardware overrun.

### Baud transition fails

After `J02`, the PC must reconnect at 115200 while the target is offering the
new-rate handshake. The baud helper checks for the new `BOS` and sends `EB`.

The BIOS can fall back to 19200 after a missed claim. The DLL also has
multi-rate probing and `RF?` resynchronization routines. Neither makes an
interrupted flash update transactional.

### Flash or verification failure

Unexpected echoes/statuses, timeouts, and host checksum mismatches are recorded
as DLL errors. The UI reports failure and suggests trying the other update
speed.

Some low-level operations have retry/resynchronization loops, but there is
no demonstrated persistent page-resume journal or rollback image.

### Power lost during programming

Bank `20`, including the application's entry vectors and identity, is written
early. An interrupted update may leave the application unable to start.

Because these package firmware images contain no BIOS bank, the bootloader
remains the intended recovery entry point, assuming the hardware and boot ROM
are intact. Re-capture startup at 19200 and repeat the correct image update.

**Embroidery recovery has an extra dependency:** reaching the module through
this updater uses the sewing application's alternate `G` entry. An intact
sewing boot ROM alone does not prove that this forwarding entry is intact.
If sewing firmware is damaged, restoring sewing firmware may be necessary
before the module can be reached through it.

### Limits of a success message

The update is not atomic across pages, banks, or the two CPUs. With Verify
unchecked, success means the monitored transfer/programming operations
completed without detected errors, not that a cryptographic image check passed.

After the final restart, independently check the installed version on each
target. `R200100` should identify `NMMV04.04` or `SRMV04.04` as appropriate;
`V` reports **BIOS** version, not application version 4.04.

---

## 10. Optional pattern collections and the purpose of Bear.BE

[Bear.BE](Bear.BE) is **not a RAM-resident flash-programming stub**. Its decoded
record is 38,144 bytes at `0x280000`, with an embroidery collection header.
It is a small pattern-data image.

The optional collections decode as follows:

| Image | Data-bank layout | Pages |
| --- | --- | ---: |
| [Card5V102.BE](Card5V102.BE) | `28-36` | 3,838 |
| [Card7V102.BE](Card7V102.BE) | `28-3F`, `C0-C5` | 7,671 |

These are written through the embroidery endpoint with the same bank-transfer
machinery, but they should not be confused with the module application at
`0x200000`.

The outer update routine has a special branch when a selected embroidery-side
image occupies **more than 24 banks** and Fast update was unchecked:

1. Clear its prepared bank set.
2. Load [Bear.BE](Bear.BE).
3. Load the configured embroidery firmware into the same prepared set.
4. Update that combined set through the embroidery endpoint.
5. Reload the originally selected large collection.
6. Run a further embroidery update with the fast-path argument forced on.

For this package, the 30-bank Card 7 collection meets that size condition;
the five-bank module firmware by itself does not. The likely purpose is to
prepare the module with working firmware and a small collection before the
large transfer, but the vendor's reason is not explicitly documented in the
PC binary.

This special collection workflow does **not** mean every ordinary firmware
update first uploads a helper program.

---

## 11. Compact end-to-end sequences

These are logical sequences, not strings to send without waiting for replies.
Command echoes, status reads, and baud changes must be handled between steps.

### Sewing CPU, slow

```text
Load and decode correct NMM image
Power-cycle prompt
19200: receive BOS -> send EB -> receive M
For each populated bank:
    PB + bank -> O/E
    repeat: Y + 256 raw bytes -> next O/E
    N -> N
    optional L prefix checks
Report result
User power-cycles to run new application
```

### Sewing CPU, fast

```text
Same cold capture
J02 -> switch PC to 115200 -> BOS -> EB
Same PB bank loop and optional L checks
User power-cycles
```

### Embroidery CPU, slow

```text
Load and decode SRM image
Power-cycle sewing machine
19200: BOS -> EB -> M
G -> echoed G -> readiness O
Send EB through sewing machine until M
PB20, PB21, PB22, PB23: 256 pages each
PB24: 15 pages
Optional L prefix checks after each bank
User power-cycles
```

### Embroidery CPU, fast

```text
Same embroidery cold capture and G/EB handoff
Establish fast module session (conditional DLL setup described in section 5)
Final requested rate 115200; module-session flag request/poll; H
Same five-bank PB transfer and optional L checks
User power-cycles
```

---

## 12. Reproducible evidence locations

Addresses below are **preferred x86 virtual addresses in the supplied DLL**,
whose image base is `0x10000000`. They are not H8 CPU memory addresses.

| Evidence | Location in [BEAGLink.dll](BEAGLink.dll) |
| --- | --- |
| Exported updater entry | `UpdateArtista`, `0x10009CA0` |
| Update dialog and outer target sequencing | `0x10012A80`, embroidery branch near `0x10012FD8`, sewing branch near `0x100131CC` |
| Verify / Fast update checkbox bindings | `0x100117BC`, `0x100117CE` |
| Initial Verify off / Fast update on | `0x10012B87`, `0x10012B8D` |
| Per-target cold capture, transfer, verification, result | `0x10011EC0` |
| Startup capture and embroidery `G` / readiness `O` / `EB` | `0x10005450` |
| `PB` writer; `ProgramFlash` wraps this routine | `0x10004F10`; export at `0x10005100` |
| Final page status consumed before `N` | `0x10005010` through `0x10005062` |
| Growing-prefix verification calls | `0x100120D3` through `0x1001211F` |
| Host checksum calculation and `L` exchange | `0x10005120` |
| Halt helper sends `H` | `0x10005300` |
| Baud divisor mapping and `J` / `BOS` / `EB` | `0x100057B0` |
| Session identity/target setup | `0x10005980`, `0x10005E30` |
| Module flag write/poll at `0xFFFEE0` | `0x10006070` |
| ASCII `W` streaming helper | `0x10002B20`, normal-rate branch at `0x10002C2E` |
| Eight-byte-state codec initialization / byte decoding | `0x1000A3A0`, `0x1000A4F0` |
| Whole-buffer codec wrapper | `0x1000A670` |
| File reader and addressed record parser | `0x10012380`, especially `0x100125EA` |
| `FF` bank initialization and payload extent | `0x10011B70`, `0x10011B10`, `0x10011AD0` |
| Large-collection / Bear preparation branch | `0x10013074` through `0x10013179` |
| Final user power-cycle reminder | `0x10013444`; string at `0x10041538` |

All **33 `.BE` files** in the folder were decoded and checked for complete,
bank-aligned records, valid payload lengths, and the final zero marker.
Expected `NMMV04.04` and `SRMV04.04` identity strings were also recovered.

Source SHA-256 fingerprints:

```text
BEAGLink.dll
AD1F116D762F8048A75A72FF7374D84B28E8C5E49E100511845CF8D379C0D54D

ArtistaUpdate.exe
5197AE16D73F335D5C87E92ABD1A5EEE8B66D08C28E90D065EDA3F3F2545A4B5

a18gb404.BE
DF02B71993173D2CFA6770ACDA355043A75B0C405EEC08AE674E83566A058576

185gb404.BE
CA47C7546D1A77E88FEE090E858D1725686CB5CBE9AC42E18F72418EDA76C2DC

srm404.BE
56461B8240ECE2BBA139ABF3B0C60349E91B34EF1A1EED168901E89A7F5DC261
```
