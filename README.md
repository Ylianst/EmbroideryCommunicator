> [!NOTE]
> Official web site at: [https://ylianst.github.io/EmbroideryCommunicator/](https://ylianst.github.io/EmbroideryCommunicator/).

# Embroidery Communicator

![image](https://github.com/Ylianst/EmbroideryCommunicator/blob/main/docs/images/EmbroideryCommunicator.png)

In the late 90's Bernina released the Artista 180 embroidery machine. At the time it costs 3000 to 4000 US dollars and is still available today second hand for 800$ and up. This robust machines can be connected to a PC via a serial port (RS232) and Bernina provided at the time Windows application to upload embroidery patterns. Sadly, the software of the time only works with Windows XP and so this open source tool was created to fill the gap. If your curious how I built this software, [read the history](https://github.com/Ylianst/EmbroideryCommunicator/blob/main/docs/History.md).

## Download

**Run it now in your browser: [Launch the Web App](https://ylianst.github.io/EmbroideryCommunicator/app/)** (requires a Web Serial–capable browser such as Chrome or Edge).

- [Windows (x64) (.zip)](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-windows-x64.zip). Runs on 64-bit Windows 10 and 11.
- [macOS (.dmg)](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-macos.dmg). Universal binary.
- [Linux x64 (.tar.gz)](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-linux-x64.tar.gz) | [.deb](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-linux-x64.deb) | [.AppImage](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-linux-x64.AppImage).
- [Linux ARM64 (.tar.gz)](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-linux-arm64.tar.gz) | [.deb](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-linux-arm64.deb) | [.AppImage](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest/download/EmbroideryCommunicator-linux-arm64.AppImage).
- [Web Version](https://ylianst.github.io/EmbroideryCommunicator/app/). Browsers with Web Serial support (Chrome & Edge).

## Features

- English, French, Spanish, German, Italian, Simplified Chinese and Japanese
  interface, selected automatically from the operating system's preferred
  languages (or browser languages on the web). Regional variants are supported;
  English is the fallback for other languages.
  Use **File > Settings…** to choose a language explicitly, or keep
  **System default**. The language changes immediately and is remembered
  across restarts.
- Auto-detect new serial ports when USB-to-Serial adapters are connected.
- Detect machines at 19200, 57600, 115200 or 4800 baud. Use **Tools > Baud Rate**
  to select **Don't change**, **19200**, **57600** or **115200** (default).
  Existing saved selections are preserved.
  The selection is remembered, applied after connecting, and applied immediately
  when changed while connected. Machine information shows the actual baud rate,
  including for updated TCP/WebSocket relays.
- View machine information, including firmware version.
- Select firmware from a vendor ZIP by model, version and language, or automatically match installed firmware against its images. Individual .BE images remain supported.
- Upload firmware over direct serial or an updated network relay, with progress and a required restart.
- Install the V5.12, V5.11, V5.10, V5.09, V5.07, V5.06, V5.05 or V5.04 application firmware,
  which Remote Control Embroidery needs, from the **Firmware** menu. The machine must have V3 or V5 firmware already.
  Bernina's own V3.01 is there too, to go back to.
  See [how it works](docs/FirmwareUpdate.md#15-burning-the-v5-application-firmware).
- Change the sewing machine's own settings from the **Machine Settings** menu, as
  in its setup menu: the upper thread tension (**Tension Setting**), the motor's
  top speed (**Motor**), and the beeper, sewing light and Welcome screen
  (**General**). It needs a direct serial connection to an Artista with NMMV
  firmware. **Hoop Guard Time** adds time on each side of every hoop move in
  embroidery sent from this program, for designs that pull or break needles;
  it needs the V5.07 firmware. With the V5.09 firmware, **Motor** also has two
  limits for that embroidery, for designs that break the thread: the top sewing
  speed, and how far the hoop goes in one move at full speed.
- List embroidery patterns stored in the embroidery module and PC card.
  Names and previews appear incrementally without rebuilding the menus or
  machine-information panels for each file. Decoded thumbnails are cached for
  reuse while scrolling in list and tile views.
- Upload embroidery patterns in .EXP format to the embroidery module.
- Download embroidery patterns from the embroidery module and PC card in .EXP format.
  Use the save icon in an opened pattern to save the already-downloaded design,
  or right-click a pattern and choose **Download**.
  An alphabet is saved as it is stored, in a .bin file, for working out its format.
- Delete embroidery patterns from the embroidery module and PC card.
- **Remote Control Embroidery**: add one or more PES, EXP, DST, JEF, VP3 or XXX designs, put them in
  the order to be sewn, edit their colors, move, rotate and resize each of them over an outline of
  the large, medium or small hoop, and have the machine sew them from the
  computer with the xystitch protocol. One button adds or removes stitches in a
  resized design, to keep it as dense as it was. Another puts everything in the hoop
  into a single color, to be sewn without stopping for thread changes. What is in
  the hoop can also be saved as one PES, EXP, DST, JEF, VP3 or XXX file. Sewing needs a direct serial connection and
  sewing machine firmware 5.04. Version 5.03 may work, but 5.04 is recommended.
  Pausing needs 5.05, and going on from another stitch 5.06.
  See the [release notes](docs/ReleaseNotes.md).
- **Text**: type text in the fonts of the computer, or in the open ones that come
  with the program, and turn it into stitches: a line round each letter, an open
  zig-zag along it and a dense satin on top. **Send to embroidery hoop** puts it
  straight into the hoop of Remote Control Embroidery, and it can also be saved as
  a PES, EXP, DST, JEF, VP3 or XXX file.

## Tested Machines

So far, this software has only been tested on my own machine:

- **Bernina Artista 180 with firmware v1.47 and v3.01** on both sewing machine and embroidery module. Uploads tested to the memory in the embroidery module. Read-only PC cards have been tested on v3.
- Other machines may work as well, but have not been tested.
- Remote Control Embroidery has been tested on an Artista 180 with firmware 5.04
  and a v1.48 embroidery module, with single designs and with several designs in
  the hoop at once.
    
## Getting Started

- Get yourself a USB-to-Serial DB9 adapter, they cost 9 to 15$ US online.
- Download the software for your platform from the [latest release](https://github.com/Ylianst/EmbroideryCommunicator/releases/latest), extract and run.
- If you connect the USB-to-Serial cable while the software is running, it will auto-detect the new serial port.
- Hit "Connect" to connect to the embroidery machine.
- You should see the machine information appear and existing patterns in the embroidery module and PC card.
- I suggest using [InkScape](https://inkscape.org/) with the [Ink/Stitch](https://inkstitch.org/) extension to create or edit embroidery patterns. Work in Ink/Stitch using the .SVG format, and when ready export to .EXP format to upload to the machine.

## Local API server

Run `./api-server` on the computer with the serial cable attached (Windows:
`api-server.cmd`). It selects the USB serial adapter and serves the API at
`http://127.0.0.1:8090`. No relay or local token setup is required.
See [API server setup and requests](docs/ApiServer.md) for uploads, port selection,
portable native bundles, and optional network access.

## Extras

For advanced users, you can help contribute and access your embroidery machine over the network.

- [Memory Dump](https://github.com/Ylianst/EmbroideryCommunicator/blob/main/docs/MemoryDump.md) - Copy the entire memory content of the sewing machine and embroidery module to a file.
- [Firmware](docs/FirmwareUpdate.md#14-embroidery-communicator-firmware-dialog) - Verify/upload application firmware or download full candidate-bank snapshots as `.BE` images.
- [Live Debug](https://github.com/Ylianst/EmbroideryCommunicator/blob/main/docs/Debug.md) - See all of the serial traffic and commands sent and received on the serial port.
- [Serial Capture](https://github.com/Ylianst/EmbroideryCommunicator/blob/main/docs/SerialCapture.md) - Capture traffic between original software and the machine.
- [Embroidery Relay](https://github.com/Ylianst/EmbroideryCommunicator/tree/main/relay) - For advanced users, this allows you to talk to your older Bernina machine over the network.

## More Information

### Translations

UI messages live in `src/lib/l10n/app_<language>.arb`. English (`app_en.arb`) is the
template; add matching keys and preserve their placeholder names rather than
embedding display text in widgets. Run `flutter gen-l10n` from `src` after
editing translations (`flutter pub get` also generates them). Generated
`app_localizations*.dart` files are not checked in. To add another language, add
an `app_<language>.arb` file; Flutter generates the supported locale list.
Keep English first using `preferred-supported-locales` in `src/l10n.yaml` so
unsupported languages continue to fall back to English.
Also add the language to `CFBundleLocalizations` in the macOS runner's
`Info.plist` and to the language selector in `src/lib/ui/settings_dialog.dart`.

Machine-reported firmware strings, pattern filenames and raw protocol
diagnostics are preserved rather than translated.

If you have any technical information on this machine, have test results or any question, [please open an issue in GitHub](https://github.com/Ylianst/EmbroideryCommunicator/issues). The binary files in the zip file are code-signed. This tool is based on [protocol work done here](https://github.com/Ylianst/EMB-Serial).
