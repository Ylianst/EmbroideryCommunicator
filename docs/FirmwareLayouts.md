# Artista 165-185 firmware layouts: all models and languages

## 1. Scope and conclusions

This inventory decodes **every `.BE` image in both supplied updater packages**:

| Package | Sewing images | Module images | Pattern collections | Bear images | Total files |
| --- | ---: | ---: | ---: | ---: | ---: |
| [V3.02](../Firmware_V3.02_artista_165-185/v30204/) | 14 | 1 | 6 | 1 | 22 |
| [V4.04](../Firmware_V4.04_artista_165-185/) | 29 | 1 | 2 | 1 | 33 |
| Total | 43 | 2 | 8 | 2 | **55** |

**There is a common structural pattern, but not one universal exact layout.**

- Sewing firmware occupies several sparse runs of flash banks. Their starting
  banks are consistent, but run endings and payload lengths vary.
- All **43 sewing images have different exact `(bank, payload length)` layouts**,
  even though they reduce to three V3.02 bank sets and five V4.04 bank sets.
- V4.04 uses the same image for models **165, 170, and 180**, with a separate
  image for **185**. Persian is supplied only for 185.
- V3.02 has no explicit model fields in its language configurations. Its
  package name alone does not establish compatibility with every named model.
- Embroidery-module firmware is separate, language-independent in these
  packages, and occupies a short contiguous run starting at bank `20`.
- Pattern collections are not module firmware. They begin at bank `28`, and
  the largest collections also use banks beginning at `C0`.
- Every partial record ends with a non-`FF` byte. This supports an `FF`-trim
  reconstruction hypothesis for clean memory, but does **not** prove it is
  safe for a machine with stale data in unprogrammed pages or omitted banks.

All results below are from static file analysis. **No original updater was
executed, no serial port was opened, and no hardware was programmed.** See
[FirmwareUpdate.md](FirmwareUpdate.md) for the transfer protocol and its
limitations.

## 2. How to read the tables

Bank numbers and record lengths are **hexadecimal**; byte totals and page
counts are **decimal**.

- Bank `BB` has base address `BB << 16`: bank `20` means `0x200000`.
- A bank range is inclusive: `20-25` includes `20,21,22,23,24,25`.
- A **short record** `BB:LLLL` has `0xLLLL` payload bytes beginning at that
  bank's base. Every represented bank not listed as short has **`0x10000`
  bytes**. Banks outside the listed set are **absent**, not empty records.
- Record end, exclusive: `(BB << 16) + payload_length`.
- Transfer length: `(payload_length + 255) & ~255`. Additional bytes in the
  last page are `FF`; the rest of a partial bank is not sent.
- Transfer bytes exclude command characters, echoes and status replies.
- `L bank 20` is the expected unsigned-byte sum for **`L200000010000`**.
  This is a checksum reference, not a model-compatibility test.

Together, a row's bank set and short-record list specify **every record's
address and exact extent**, without printing thousands of full-bank entries.

All 55 decoded files consist of:

```text
repeat:
    uint32 little-endian bank base address
    uint32 little-endian payload length
    payload bytes
end:
    uint32 zero address
    uint32 zero length
```

There are no trailing bytes after the end marker, duplicate banks, or
out-of-order records in these packages. The obfuscation adds no bytes, so:

```text
on_disk_file_bytes = payload_bytes + 8 * populated_bank_count + 8
pages             = sum(ceil(record_length / 256))
transfer_bytes    = pages * 256
```

For example, V4.04 English 165/170/180 has 38 records, so its on-disk length
is `2,265,923 + 38 * 8 + 8 = 2,266,235` bytes, whereas programming transmits
`2,266,880` binary payload bytes.

## 3. Model and language selection

The mappings come from each package's
[V3.02 UpdateBE.ini](../Firmware_V3.02_artista_165-185/v30204/UpdateBE.ini)
and [V4.04 UpdateBE.ini](../Firmware_V4.04_artista_165-185/UpdateBE.ini),
and every language configuration they reference.

V3.02 has one `a18<suffix>302.BE` entry per language, with **no model tag**.
V4.04 explicitly maps `a18<suffix>404.BE` to **180, 170, and 165**, and
`185<suffix>404.BE` to **185**. For example:

- [V3.02 English.ini](../Firmware_V3.02_artista_165-185/v30204/English.ini):
  one image, `NMMV03.02 Eng`.
- [V4.04 English.ini](../Firmware_V4.04_artista_165-185/English.ini):
  four model entries, two distinct images, `NMMV04.04 Eng`.
- [V4.04 Persian.ini](../Firmware_V4.04_artista_165-185/Persian.ini):
  one image and model entry, `NMMV04.04 Per`, model 185.

| Language / configuration basename | Filename suffix | INI identity suffix | V3.02 image | V4.04 models 165/170/180 | V4.04 model 185 |
| --- | --- | --- | --- | --- | --- |
| Danish | `dk` | `Dan` | `a18dk302.BE` | `a18dk404.BE` | `185dk404.BE` |
| Dutch | `nl` | `Dut` | `a18nl302.BE` | `a18nl404.BE` | `185nl404.BE` |
| English | `gb` | `Eng` | `a18gb302.BE` | `a18gb404.BE` | `185gb404.BE` |
| Finnish | `sf` | `Fin` | `a18sf302.BE` | `a18sf404.BE` | `185sf404.BE` |
| French | `f` | `Fre` | `a18f302.BE` | `a18f404.BE` | `185f404.BE` |
| German | `d` | `Deu` | `a18d302.BE` | `a18d404.BE` | `185d404.BE` |
| Italian | `i` | `Ita` | `a18i302.BE` | `a18i404.BE` | `185i404.BE` |
| Japanese | `j` | `Jap` | `a18j302.BE` | `a18j404.BE` | `185j404.BE` |
| Norwegian | `n` | `Nor` | `a18n302.BE` | `a18n404.BE` | `185n404.BE` |
| Persian | `fa` | `Per` | Not supplied | Not supplied | `185fa404.BE` |
| Polish | `pl` | `Pol` | `a18pl302.BE` | `a18pl404.BE` | `185pl404.BE` |
| Russian | `ru` | `Rus` | `a18ru302.BE` | `a18ru404.BE` | `185ru404.BE` |
| Spanish | `e` | `Spa` | `a18e302.BE` | `a18e404.BE` | `185e404.BE` |
| Swedish | `s` | `Swe` | `a18s302.BE` | `a18s404.BE` | `185s404.BE` |
| Turkish | `tr` | `Tur` | `a18tr302.BE` | `a18tr404.BE` | `185tr404.BE` |

All sewing images identify themselves at `0x200100` as `NMMV03.02` or
`NMMV04.04`, followed by their language, `Fritz Gegauf AG`, and `May 01`
(fields contain padding spaces). The Japanese language field is `Japan`,
not `Japanese`. The date text is not sufficient to distinguish these releases.

Both module configurations select one image without language or model tags:
[V3.02 Embroid.ini](../Firmware_V3.02_artista_165-185/v30204/Embroid.ini)
and [V4.04 Embroid.ini](../Firmware_V4.04_artista_165-185/Embroid.ini).

## 4. V3.02 sewing firmware: all 14 images

### 4.1 Bank sets

| Set | Represented banks | Count | Languages |
| --- | --- | ---: | --- |
| `3A` | `20-25, 28-3E, 50-57` | 37 | Dutch, English, Finnish, French, German, Japanese, Polish, Russian, Spanish |
| `3B` | `20-25, 28-3D, 50-56` | 35 | Danish, Norwegian, Swedish |
| `3C` | `20-25, 28-3D, 50-57` | 36 | Italian, Turkish |

For structural comparisons, split the contiguous `28-3E` or `28-3D` run at
`30`: bank `2F` is partial even though bank `30` follows it.

### 4.2 Exact record extents and transfer sizes

| Image | Set | Short records (`bank:length`) | Payload bytes | Transfer bytes | Pages | L bank 20 |
| --- | --- | --- | ---: | ---: | ---: | --- |
| [a18d302.BE](../Firmware_V3.02_artista_165-185/v30204/a18d302.BE) | `3A` | `25:0DBE, 2F:FAEF, 3E:217A, 52:192D, 57:1750` | 2,185,892 | 2,186,496 | 8,541 | `005C2961` |
| [a18dk302.BE](../Firmware_V3.02_artista_165-185/v30204/a18dk302.BE) | `3B` | `25:0DBE, 2F:FAEF, 3D:8E6C, 52:192D, 56:F454` | 2,139,290 | 2,139,904 | 8,359 | `005C295E` |
| [a18e302.BE](../Firmware_V3.02_artista_165-185/v30204/a18e302.BE) | `3A` | `25:0DBE, 2F:FAEF, 3E:0887, 52:192D, 57:1944` | 2,180,005 | 2,180,608 | 8,518 | `005C29BD` |
| [a18f302.BE](../Firmware_V3.02_artista_165-185/v30204/a18f302.BE) | `3A` | `25:0DBE, 2F:FAEF, 3E:41CA, 52:192D, 57:2300` | 2,197,156 | 2,197,504 | 8,584 | `005C295D` |
| [a18gb302.BE](../Firmware_V3.02_artista_165-185/v30204/a18gb302.BE) | `3A` | `25:0DC6, 2F:FAEF, 3E:E03F, 52:192D, 57:3B54` | 2,243,957 | 2,244,608 | 8,768 | `005C1878` |
| [a18i302.BE](../Firmware_V3.02_artista_165-185/v30204/a18i302.BE) | `3C` | `25:0DBE, 2F:FAEF, 3D:D243, 52:192D, 57:061C` | 2,161,209 | 2,161,920 | 8,445 | `005C29A9` |
| [a18j302.BE](../Firmware_V3.02_artista_165-185/v30204/a18j302.BE) | `3A` | `25:0E2C, 2F:FAF7, 3E:0A16, 52:E54D, 57:5F62` | 2,250,728 | 2,251,520 | 8,795 | `005BC110` |
| [a18n302.BE](../Firmware_V3.02_artista_165-185/v30204/a18n302.BE) | `3B` | `25:0DBE, 2F:FAEF, 3D:B2A9, 52:192D, 56:EB24` | 2,146,215 | 2,146,816 | 8,386 | `005C2A51` |
| [a18nl302.BE](../Firmware_V3.02_artista_165-185/v30204/a18nl302.BE) | `3A` | `25:0DBE, 2F:FAEF, 3E:21D4, 52:192D, 57:0902` | 2,182,320 | 2,182,912 | 8,527 | `005C291F` |
| [a18pl302.BE](../Firmware_V3.02_artista_165-185/v30204/a18pl302.BE) | `3A` | `25:0DC6, 2F:FAEF, 3E:12A0, 52:192D, 57:4F18` | 2,196,378 | 2,196,992 | 8,582 | `005C183D` |
| [a18ru302.BE](../Firmware_V3.02_artista_165-185/v30204/a18ru302.BE) | `3A` | `25:0DBE, 2F:FAEF, 3E:DEF7, 52:192D, 57:6C42` | 2,256,147 | 2,256,640 | 8,815 | `005C29CC` |
| [a18s302.BE](../Firmware_V3.02_artista_165-185/v30204/a18s302.BE) | `3B` | `25:0DBE, 2F:FAEF, 3D:A0A5, 52:192D, 56:F4D8` | 2,144,087 | 2,144,512 | 8,377 | `005C29BE` |
| [a18sf302.BE](../Firmware_V3.02_artista_165-185/v30204/a18sf302.BE) | `3A` | `25:0DBE, 2F:FAEF, 3E:873B, 52:192D, 57:012A` | 2,206,271 | 2,206,976 | 8,621 | `005C29B6` |
| [a18tr302.BE](../Firmware_V3.02_artista_165-185/v30204/a18tr302.BE) | `3C` | `25:0DC6, 2F:FAEF, 3D:A342, 52:192D, 57:55B4` | 2,169,560 | 2,170,112 | 8,477 | `005C1898` |

## 5. V4.04 sewing firmware: all 29 images

### 5.1 Bank sets

| Set | Represented banks | Count | Number of images |
| --- | --- | ---: | ---: |
| `4A` | `20-26, 28-2E, 30-3F, 50-57` | 38 | 9 |
| `4B` | `20-26, 28-2E, 30-3E, 50-56` | 36 | 8 |
| `4C` | `20-26, 28-2E, 30-3E, 50-57` | 37 | 6 |
| `4D` | `20-26, 28-2E, 30-3F, 50-56` | 37 | 5 |
| `4E` | `20-26, 28-2E, 30-3D, 50-56` | 35 | 1 (Persian 185) |

### 5.2 Models 165, 170 and 180

Each row is the **same file** for all three models, as selected by the INIs.

| Image | Set | Short records (`bank:length`) | Payload bytes | Transfer bytes | Pages | L bank 20 |
| --- | --- | --- | ---: | ---: | ---: | --- |
| [a18d404.BE](../Firmware_V4.04_artista_165-185/a18d404.BE) | `4A` | `26:0260, 2E:7683, 3F:19CF, 52:192D, 57:1DF8` | 2,214,359 | 2,214,912 | 8,652 | `00599BD9` |
| [a18dk404.BE](../Firmware_V4.04_artista_165-185/a18dk404.BE) | `4B` | `26:01C4, 2E:7683, 3E:81EE, 52:192D, 56:F97C` | 2,165,982 | 2,166,528 | 8,463 | `0059BA88` |
| [a18e404.BE](../Firmware_V4.04_artista_165-185/a18e404.BE) | `4C` | `26:01C4, 2E:7683, 3E:FC96, 52:192D, 57:1F7E` | 2,207,112 | 2,207,744 | 8,624 | `0059BD6E` |
| [a18f404.BE](../Firmware_V4.04_artista_165-185/a18f404.BE) | `4A` | `26:01C4, 2E:7683, 3F:3DD6, 52:192D, 57:2A7E` | 2,226,632 | 2,227,200 | 8,700 | `0059BAE0` |
| [a18gb404.BE](../Firmware_V4.04_artista_165-185/a18gb404.BE) | `4A` | `26:0268, 2E:7683, 3F:C617, 52:192D, 57:3B14` | 2,265,923 | 2,266,880 | 8,855 | `005986A0` |
| [a18i404.BE](../Firmware_V4.04_artista_165-185/a18i404.BE) | `4C` | `26:01C4, 2E:7683, 3E:C170, 52:192D, 57:098C` | 2,186,352 | 2,187,008 | 8,543 | `0059BCB1` |
| [a18j404.BE](../Firmware_V4.04_artista_165-185/a18j404.BE) | `4C` | `26:0232, 2E:7683, 3E:F9C0, 52:E54E, 57:6492` | 2,276,437 | 2,277,120 | 8,895 | `0059FDBD` |
| [a18n404.BE](../Firmware_V4.04_artista_165-185/a18n404.BE) | `4B` | `26:01C4, 2E:7683, 3E:A2AC, 52:192D, 56:F28E` | 2,172,590 | 2,173,184 | 8,489 | `0059BB54` |
| [a18nl404.BE](../Firmware_V4.04_artista_165-185/a18nl404.BE) | `4A` | `26:01C4, 2E:7683, 3B:FFFF, 3F:1C54, 52:192D, 57:175C` | 2,213,155 | 2,213,888 | 8,648 | `0059BB9D` |
| [a18pl404.BE](../Firmware_V4.04_artista_165-185/a18pl404.BE) | `4A` | `26:01C4, 2E:7683, 3F:0F02, 52:192D, 57:5662` | 2,225,880 | 2,226,688 | 8,698 | `0059BAD8` |
| [a18ru404.BE](../Firmware_V4.04_artista_165-185/a18ru404.BE) | `4A` | `26:01C4, 2E:7683, 3F:D470, 52:192D, 57:71E8` | 2,283,468 | 2,284,032 | 8,922 | `0059BB4A` |
| [a18s404.BE](../Firmware_V4.04_artista_165-185/a18s404.BE) | `4B` | `26:01C4, 2E:7683, 3E:9100, 52:192D, 56:FA1A` | 2,169,998 | 2,170,624 | 8,479 | `0059BAA6` |
| [a18sf404.BE](../Firmware_V4.04_artista_165-185/a18sf404.BE) | `4A` | `26:01C4, 2E:7683, 3F:818C, 52:192D, 57:0634` | 2,234,676 | 2,235,392 | 8,732 | `0059BAC4` |
| [a18tr404.BE](../Firmware_V4.04_artista_165-185/a18tr404.BE) | `4C` | `26:01C4, 2E:7683, 3E:8B70, 52:192D, 57:5CB4` | 2,193,816 | 2,194,432 | 8,572 | `0059BC85` |

### 5.3 Model 185

| Image | Set | Short records (`bank:length`) | Payload bytes | Transfer bytes | Pages | L bank 20 |
| --- | --- | --- | ---: | ---: | ---: | --- |
| [185d404.BE](../Firmware_V4.04_artista_165-185/185d404.BE) | `4D` | `26:00DA, 2E:7683, 3F:170F, 52:192D, 56:DC52` | 2,196,459 | 2,197,248 | 8,583 | `005A8BF9` |
| [185dk404.BE](../Firmware_V4.04_artista_165-185/185dk404.BE) | `4B` | `26:003E, 2E:7683, 3E:7F2E, 52:192D, 56:BA8E` | 2,148,778 | 2,149,632 | 8,397 | `00594051` |
| [185e404.BE](../Firmware_V4.04_artista_165-185/185e404.BE) | `4B` | `26:003E, 2E:7683, 3E:F9D6, 52:192D, 56:DF54` | 2,189,592 | 2,190,336 | 8,556 | `0059403A` |
| [185f404.BE](../Firmware_V4.04_artista_165-185/185f404.BE) | `4D` | `26:003E, 2E:7683, 3F:3B16, 52:192D, 56:E968` | 2,208,876 | 2,209,792 | 8,632 | `00593EAB` |
| [185fa404.BE](../Firmware_V4.04_artista_165-185/185fa404.BE) | `4E` | `26:00DA, 2E:7683, 3D:7B10, 52:192D, 56:5974` | 2,057,486 | 2,058,240 | 8,040 | `005A8C30` |
| [185gb404.BE](../Firmware_V4.04_artista_165-185/185gb404.BE) | `4D` | `26:00E2, 2E:7683, 3F:C357, 52:192D, 56:FB06` | 2,248,431 | 2,249,216 | 8,786 | `005A70C6` |
| [185i404.BE](../Firmware_V4.04_artista_165-185/185i404.BE) | `4B` | `26:003E, 2E:7683, 3E:BEB0, 52:192D, 56:CA2A` | 2,169,032 | 2,169,856 | 8,476 | `0059407C` |
| [185j404.BE](../Firmware_V4.04_artista_165-185/185j404.BE) | `4C` | `26:00AC, 2E:7683, 3E:F700, 52:E54E, 57:2484` | 2,258,945 | 2,259,456 | 8,826 | `0059E227` |
| [185n404.BE](../Firmware_V4.04_artista_165-185/185n404.BE) | `4B` | `26:003E, 2E:7683, 3E:9FEC, 52:192D, 56:B2E4` | 2,155,198 | 2,155,776 | 8,421 | `0059411D` |
| [185nl404.BE](../Firmware_V4.04_artista_165-185/185nl404.BE) | `4D` | `26:003E, 2E:7683, 3F:1994, 52:192D, 56:D98A` | 2,196,236 | 2,196,992 | 8,582 | `00594166` |
| [185pl404.BE](../Firmware_V4.04_artista_165-185/185pl404.BE) | `4A` | `26:003E, 2E:7683, 3F:0C42, 52:192D, 57:172C` | 2,208,604 | 2,209,536 | 8,631 | `005940A1` |
| [185ru404.BE](../Firmware_V4.04_artista_165-185/185ru404.BE) | `4A` | `26:003E, 2E:7683, 3F:D1B0, 52:192D, 57:3446` | 2,266,596 | 2,267,392 | 8,857 | `00594014` |
| [185s404.BE](../Firmware_V4.04_artista_165-185/185s404.BE) | `4B` | `26:003E, 2E:7683, 3E:8E40, 52:192D, 56:BA50` | 2,152,574 | 2,153,472 | 8,412 | `0059406F` |
| [185sf404.BE](../Firmware_V4.04_artista_165-185/185sf404.BE) | `4D` | `26:003E, 2E:7683, 3F:7ECC, 52:192D, 56:C544` | 2,216,958 | 2,217,728 | 8,663 | `00593F8E` |
| [185tr404.BE](../Firmware_V4.04_artista_165-185/185tr404.BE) | `4C` | `26:003E, 2E:7683, 3E:88B0, 52:192D, 57:1C1E` | 2,176,188 | 2,177,024 | 8,504 | `00593F51` |

## 6. Embroidery-module firmware

These images target the embroidery CPU, not the sewing CPU's identically
numbered addresses. No per-language or per-model variants are configured.

| Image | Banks | Count | Short records | Payload bytes | Transfer bytes | Pages | L bank 20 |
| --- | --- | ---: | --- | ---: | ---: | ---: | --- |
| [srm302.BE](../Firmware_V3.02_artista_165-185/v30204/srm302.BE) | `20-23` | 4 | `23:03BD` | 197,565 | 197,632 | 772 | `004F8DAE` |
| [srm404.BE](../Firmware_V4.04_artista_165-185/srm404.BE) | `20-24` | 5 | `24:0E3B` | 265,787 | 265,984 | 1,039 | `00518E59` |

| Detail | V3.02 | V4.04 |
| --- | --- | --- |
| Identity at `0x200100` | `SRMV03.02` (one trailing space) | `SRMV04.04` |
| Manufacturer | `Fritz Gegauf AG` (trailing carriage return) | Same |
| Date field (trimmed) | `Dec  01` | `Janu 04` |
| Final payload length | `0x03BD` = 957 bytes | `0x0E3B` = 3,643 bytes |
| Final transfer length | `0x0400` = 1,024 bytes | `0x0F00` = 3,840 bytes |
| Added final-page `FF` bytes | 67 | 197 |
| Final payload end, exclusive | `0x2303BD` | `0x240E3B` |
| Final programmed end, exclusive | `0x230400` | `0x240F00` |

## 7. Pattern collections and Bear

Included for complete package coverage, **not as firmware-download layouts**.
All represented banks not listed as short are full `0x10000`-byte records.

| Package / image | Banks | Count | Short records | Payload bytes | Transfer bytes | Pages |
| --- | --- | ---: | --- | ---: | ---: | ---: |
| V3.02 [Card1V100.BE](../Firmware_V3.02_artista_165-185/v30204/Card1V100.BE) | `28-2F` | 8 | `2F:DA00` | 514,560 | 514,560 | 2,010 |
| V3.02 [Card2V100.BE](../Firmware_V3.02_artista_165-185/v30204/Card2V100.BE) | `28-2F` | 8 | `2F:6700` | 485,120 | 485,120 | 1,895 |
| V3.02 [Card3V100.BE](../Firmware_V3.02_artista_165-185/v30204/Card3V100.BE) | `28-2F` | 8 | `2F:AC00` | 502,784 | 502,784 | 1,964 |
| V3.02 [Card4V100.BE](../Firmware_V3.02_artista_165-185/v30204/Card4V100.BE) | `28-2F` | 8 | `2F:8600` | 493,056 | 493,056 | 1,926 |
| V3.02 [Card5V100.BE](../Firmware_V3.02_artista_165-185/v30204/Card5V100.BE) | `28-36` | 15 | `36:F900` | 981,248 | 981,248 | 3,833 |
| V3.02 [card6v101.BE](../Firmware_V3.02_artista_165-185/v30204/card6v101.BE) | `28-3F, C0-C4` | 29 | `C4:4600` | 1,852,928 | 1,852,928 | 7,238 |
| V4.04 [Card5V102.BE](../Firmware_V4.04_artista_165-185/Card5V102.BE) | `28-36` | 15 | `36:FE00` | 982,528 | 982,528 | 3,838 |
| V4.04 [Card7V102.BE](../Firmware_V4.04_artista_165-185/Card7V102.BE) | `28-3F, C0-C5` | 30 | `C5:F700` | 1,963,776 | 1,963,776 | 7,671 |
| V3.02 [Bear.BE](../Firmware_V3.02_artista_165-185/v30204/Bear.BE) | `28` | 1 | `28:9500` | 38,144 | 38,144 | 149 |
| V4.04 [Bear.BE](../Firmware_V4.04_artista_165-185/Bear.BE) | `28` | 1 | `28:9500` | 38,144 | 38,144 | 149 |

All collection/Bear payload lengths are page-aligned, so no extra page padding
is added. The two Bear files are byte-identical; Bear is pattern data, not a
RAM flash-programming helper.

### Pattern configuration fields

These are the literal fields following the filename, not inferred CPU versions:

| Configuration | V3.02 fields | V4.04 fields |
| --- | --- | --- |
| Card1 | `"0001"` | Not supplied |
| Card2 | `"0002"` | Not supplied |
| Card3 | `"0003"` | Not supplied |
| Card4 | `"0004"` | Not supplied |
| Card5 | `"0005" "V1"` | `"0005" "V1"` |
| Card6 | `"0006" "V2"` | Not supplied |
| Card7 | Not supplied | `"0007" "V2"` |

In particular, [Card6.ini](../Firmware_V3.02_artista_165-185/v30204/Card6.ini)
references `Card6V101.BE`; the actual supplied filename is lowercase
[card6v101.BE](../Firmware_V3.02_artista_165-185/v30204/card6v101.BE).
Matching is case-insensitive in the original Windows package.

## 8. Common patterns and exceptions

### 8.1 Sewing firmware has five extent regions

This is an **observed layout grouping**, not proof of the purpose of each
region's bytes:

| Region | V3.02 | V4.04 | Stable feature / variation |
| --- | --- | --- | --- |
| First run | `20-25` | `20-26` | Full banks followed by one short bank; contains application entry vectors and identity |
| Second run | `28-2F` | `28-2E` | Full banks followed by one short bank |
| Third run | `30-3D` or `30-3E` | `30-3D`, `30-3E`, or `30-3F` | End bank and length depend on language/model |
| Fourth run | `50-52` | `50-52` | `50,51` full; `52` short |
| Fifth run | `53-56` or `53-57` | `53-56` or `53-57` | End bank and length depend on language/model |

Thus most sewing images have exactly **five short records**, including
interior short bank `52`. The Dutch V4.04 `a18` image has **six** (see below).
It is incorrect to assume only the highest-address bank needs an extent.

For the inspected sewing images, the combined candidate-bank union is:

```text
V3.02: 20-25, 28-3E, 50-57           (37 banks)
V4.04: 20-26, 28-2E, 30-3F, 50-57    (38 banks)
Both:  20-26, 28-3F, 50-57           (39 banks)
```

This is a **scan envelope**, not a safe programming list. It is not established
for versions outside these two packages. Neither package represents bank `27`,
banks `40-4F`, or a boot-ROM bank in any sewing-firmware image.

### 8.2 Some extents are almost constant

- V3.02 bank `25`: usually `0DBE`; English, Polish and Turkish use `0DC6`;
  Japanese uses `0E2C`.
- V3.02 bank `2F`: `FAEF`, except Japanese `FAF7`.
- V4.04 bank `2E`: **`7683` in all 29 sewing images**.
- Bank `52`: **`192D` in every non-Japanese sewing image in both packages**;
  Japanese uses `E54D` in V3.02 and `E54E` in V4.04.
- V4.04 bank `26` depends on language and model, even though it is small.

For each of the 14 V4.04 language pairs:

```text
a18 bank-26 length       = 185 bank-26 length + 0x0186  (390 bytes)
a18 third-run end length = 185 third-run end length + 0x02C0  (704 bytes)
```

The third run ends in the same bank for both models of each paired language.
However, the fifth-run differences are **not constant** and may change whether
bank `57` exists. These relationships therefore do not provide a complete
formula for model conversion or reconstruction.

### 8.3 Dutch V4.04 has a non-terminal short record

[a18nl404.BE](../Firmware_V4.04_artista_165-185/a18nl404.BE) contains
**`3B:FFFF`**, i.e. 65,535 bytes, while banks `3C` onward are also represented.
It is not a full-bank record in the original container.

The transfer rounds this to `0x10000` bytes and writes one added `FF` byte at
`0x3BFFFF`. An exact `.BE` reconstruction must preserve the `FFFF` length,
not silently replace it with `10000`.

### 8.4 Shared payloads do not imply interchangeable images

Comparing decoded payload bytes by SHA-256, including their exact extents:

- All 14 V3.02 sewing images have identical banks `28-2D`.
- All 29 V4.04 sewing images have identical banks `29,2A,2B,2D,2E`.
- Within each V4.04 same-language `a18`/185 pair, banks
  `29,2A,2B,2D,2E,31,50-55` are identical.
- Other banks differ. In particular, the two model families have different
  bank-`20` checksums despite sharing the `NMMV04.04` version identity.

These observations identify common sections, **not permission to upload one
model's image to another model** or to replace language-dependent banks.

### 8.5 All partial payloads end immediately after a non-FF byte

Across both packages there are **1,714 populated records**, including
**228 partial records**. None of those 228 partial payloads has a trailing
`FF` byte. This includes the unusual Dutch `3B:FFFF` record.

If the remainder of each partial bank is erased (`FF`), stripping only its
trailing `FF` bytes would recover the original extent of every partial record
in this inventory. This does not test arbitrary future images, identify absent
banks, or prove that a real machine's unsent suffix is erased.

## 9. What this means for the proposed download feature

There are three distinct outcomes:

| Approach | What it can preserve | Important limitation |
| --- | --- | --- |
| Exact catalog keyed by target, version, language, and sewing model | Original bank list and every record length for these 45 application images | Unsupported versions need an explicit alternative; V3.02 model compatibility is not established by its INIs |
| Original `.BE` used as a layout template | Exact container layout for the selected template, populated from device memory | Template must match the installed target/image; metadata similarity alone is not enough |
| Scan candidate flash, discard empty banks, trim trailing `FF` | Potentially reconstruct a compatible addressed container without an original image | Heuristic: stale pages/omitted banks may become extra records or extend payloads; not necessarily the original update layout |

**The common structure is sufficient to guide scanning, but not to promise
exact reconstruction from arbitrary installed memory.** For these known
versions, a built-in layout catalog could avoid asking the user for a template,
provided target/version/language/model selection is reliable and unknown
versions are handled explicitly.

Why trimming alone is not conclusive:

1. `PB` only writes represented pages. The unsent remainder of a partial bank
   may retain older data; omitted banks are not erased.
2. V3.02 sewing images represent bank `2F`; V4.04 images do not. After an update,
   a scan may still find the old V3.02 bank and incorrectly include it.
3. Other run endings change between languages/models, so the same problem
   applies to banks `3E`, `3F`, `56`, and `57`.
4. Firmware reads must preserve actual flash bytes. As described in
   [SerialProtocol.md](SerialProtocol.md), `R`/`r` mask `0x204000-0x207FFF`
   as `FF`, while `N` reads through it. A fallback to masked reads must not
   silently produce a supposedly faithful firmware image.
5. The original updater's optional host verification uses growing `L` prefixes
   to **64 KiB even for partial banks**, assuming an `FF` suffix. Matching only
   transferred pages is not the same verification.

If a download preserves record ordering, addresses, extents and payload bytes,
and applies the original length-dependent obfuscation, it can reproduce the
original file byte-for-byte. The codec round-trip was verified for every
supplied image; the unresolved issue is determining the correct layout and
reading faithful device bytes, not whether re-obfuscation is possible.

### V2.00 French dump: best-effort recovery candidate

The supplied 16 MiB V2.00 dump identifies itself as `NMMV02.00`, French,
`Bernina Electronic AG`, `July 98`; its machine model is unknown.
The [reconstruction script](../Firmware_V2.00/reconstruct_v2.py) creates an
**untested candidate, not a recovered original vendor release**. See its
[analysis](../Firmware_V2.00/reconstruction-analysis.txt) and
[record/checksum manifest](../Firmware_V2.00/reconstruction-analysis.json).

The candidate represents banks `20-24, 28-3C, 50-59`. V2 code contains a
30-entry resource-pointer table at `0x247992` pointing into banks `58-59`,
so the V3/V4 envelope is insufficient. Writable state at
`0x578000-0x57FFFF`, including the live session marker at `0x57FF80`,
is excluded; bank `57` contains only its recovered prefix through
`0x570E1D`. All other selected banks are trimmed only at trailing `FF`.
The protected code region contains non-masked data.

Validation re-encodes all 55 example files byte-for-byte and compares every
candidate transfer page with the dump. An independent check with the existing
Dart fixture encoder also reproduces the entire candidate byte-for-byte;
the application decoder validates all 34 records within its supported banks,
but rejects the complete candidate because of banks `58-59`.
This does not establish original V2
record extents, absence of stale or modified data, model compatibility, or
hardware behavior. It does not clone saved settings. The existing app rejects
the additional banks `58-59`; its safety restrictions have not been changed.
No hardware was programmed.

#### Full-bank snapshot alternative

At the user's request, the
[full-bank snapshot script](../Firmware_V2.00/reconstruct_v2_full_banks.py)
also produces a separate
[full-bank `.BE` image](../Firmware_V2.00/NMMV02.00-French-full-bank-snapshot.BE):
all **48 banks `20-3F, 50-5F`**, each with exactly `0x10000` bytes. It includes
erased banks and captured writable state without trimming or substitution.
The container is **3,146,120 bytes**, with **3,145,728 payload/transfer bytes**
and **12,288 pages**. Every decoded record and transfer page matches the dump.

This is exact within the selected address ranges, not an original vendor
update or a complete 16 MiB machine clone. The flash-map selection, snapshot
consistency, model compatibility, and behavior after restoration remain
unverified. It includes state the trimmed candidate deliberately excludes.
The firmware dialog now downloads these full candidate-bank layouts and
recognizes them for Verify/Upload with explicit snapshot warnings. This does
not permit arbitrary extra banks or partial expanded-bank images. Remote
Upload requires an updated relay/server advertising snapshot-bank support.
See the
[snapshot analysis](../Firmware_V2.00/full-bank-snapshot-analysis.txt) and
[manifest](../Firmware_V2.00/full-bank-snapshot-analysis.json).

## 10. Evidence and validation

Analysis performed on 2026-11-29 using the files linked above:

1. Read every `.ini` in both extracted packages, resolving image filenames
   case-insensitively and checking every configuration listed in `UpdateBE.ini`.
2. Statically disassembled the codec initialization and byte-transform routines
   in both DLLs using Visual Studio `dumpbin /DISASM /RANGE`.
3. Independently implemented the codec from those instructions and decoded
   every `.BE`. No vendor binary was executed.
4. Checked bank alignment, 24-bit address bounds, the excluded `400000-47FFFF`
   region, record lengths `1..65536`, payload boundaries, sorted unique banks,
   and the final zero/zero marker with no trailing data.
5. Re-encoded every decoded container and compared the complete result with
   the original bytes: **55/55 exact round trips**.
6. Calculated every table's payload total, page rounding, transfer total and
   bank-`20` sum from the decoded records.
7. Cross-checked the English sewing and both module totals/checksums against
   the previously documented results in [FirmwareUpdate.md](FirmwareUpdate.md).
8. Compared per-bank decoded payload hashes for the common-content findings.

Codec routine locations are preferred x86 virtual addresses, not target CPU
addresses:

| Routine | V3.02 DLL | V4.04 DLL |
| --- | --- | --- |
| State initialization | `0x10009930` | `0x1000A3A0` |
| Byte decode / encode state update | `0x10009A80` | `0x1000A4F0` |

The initializer uses on-disk length `n` (the DLL subtracts its eight temporary
bookkeeping bytes), `n % 255`, `(n >> 8) % 255`, size-class constants, and a
final XOR of state byte `i` with `i << 3`. The initial cursor is `(n >> 1) & 7`.
For each encoded byte:

```text
decoded = encoded XOR k[(cursor + 2) & 7]
                  XOR k[(cursor - 1) & 7]
                  XOR k[(cursor + 1) & 7]
k[cursor] = encoded
cursor = (cursor - 3) & 7
```

Encoding uses the same XOR but updates `k[cursor]` with the **new encoded
output**, not the decoded input. State spans the entire container, including
record headers and the end marker; it does not restart at bank boundaries.

All inspected application and collection images use the initializer's
`n > 0xCFFF` branch; the two 38,160-byte Bear files use its
`0x3FFF < n <= 0xCFFF` branch. The two smaller size classes were visible in
disassembly but are not exercised by these supplied images.

The report establishes file layouts and observed invariants. It does not
establish flash contents on an actual machine, model compatibility beyond the
explicit configurations, or an automatic boundary-discovery mechanism for
other firmware versions.
