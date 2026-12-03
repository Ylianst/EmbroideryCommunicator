# Embroidery Communicator API Server

Run this on the computer with the USB-to-serial adapter attached. The API talks
directly to the machine; no relay or graphical app needs to be running.
It supports machine information, EXP upload with progress, listing, download,
preview, and deletion. Sewing controls stay on the machine.

## Start it

### From the desktop app

Open **File > Settings** and turn on **Enable local API server**. The setting is
remembered across restarts and defaults to off. The app listens only at
**http://127.0.0.1:8090**, without a token, using the same endpoints below.
This option is not available in the web app.

Machine requests share the app's existing serial or relay connection; they never
open a second connection. Connect the app first. Machine requests return HTTP
`503` (`machine_unavailable`) while disconnected and HTTP `409` (`machine_busy`)
while the app or another API request is using the machine, including background
memory reads. While an API operation runs, UI machine operations and disconnect
are blocked. Status and upload-job polling remain available.

Preview requests reuse matching cached thumbnails when available. Uploads and
deletes refresh the app's file lists and thumbnails before releasing the machine.
Disabling the server stops accepting requests; an already accepted machine
operation finishes before the shared session becomes idle.
If port 8090 is occupied, Settings displays the startup error; stop the other
listener and toggle the setting off and on to retry.

### From the command line

From the repository root on macOS or Linux:

```sh
./api-server
```

On Windows, run `api-server.cmd` (the same options apply).

The server picks the single USB serial adapter and listens at
**http://127.0.0.1:8090**. Local clients need no token by default. Baud detection
matches the desktop app's Auto mode: it tries 19200, 57600, 115200, and
4800, keeping the detected machine rate without switching it. The serial port is
opened for each machine operation and released afterward, including on failure.
Disconnect the desktop app's machine session before making API requests.

If there is more than one adapter, choose one explicitly:

```sh
./api-server --list-ports
./api-server --serial /dev/cu.usbserial-FTYO5KCM   # macOS example
./api-server --serial /dev/ttyUSB0                # Linux example
# Windows: api-server.cmd --serial COM3
```

Check the server, then check the actual machine connection:

```sh
curl http://127.0.0.1:8090/api/v1/status
curl http://127.0.0.1:8090/api/v1/machine
curl 'http://127.0.0.1:8090/api/v1/designs?storage=module'
```

`/status` reports `{"status":"running","busy":false}` without opening the
serial port. The machine must be on and connected for `/machine` and design
operations. Ctrl+C stops the server after any active operation finishes.
On macOS/Linux, SIGTERM also drains active operations.

### Request logging

The server writes timestamped access logs to stderr: HTTP method, path, response
status, and elapsed milliseconds. Query strings, authorization headers, and
request bodies are omitted. Uploads also log their final job state and failure
code, because HTTP 202 means accepted rather than successfully saved.

```sh
./api-server 2>api-server.log
```

### First-time source setup

Install Flutter (including Dart). The launcher runs `flutter pub get` if the
project dependencies haven't been resolved yet. After changing dependencies,
run `cd src && flutter pub get` again.

Serial access uses libserialport. The macOS/Linux launcher automatically reuses
it from a desktop build in this checkout, a macOS app in `/Applications`, or
common system locations. For a source-only installation without a desktop build:

- macOS: install it with `brew install libserialport`.
- Debian/Ubuntu/Raspberry Pi OS: `sudo apt install libserialport0`. Your user may
  also need membership in `dialout` to open the device (log in again afterward).
- Windows: set `LIBSERIALPORT_PATH` to the full path of `libserialport.dll`
  shipped with a desktop build. The Windows launcher also checks this
  checkout's desktop build directories.

`LIBSERIALPORT_PATH` can specify the full native library path on any platform.
A relay-only server does not need that library.

### Run without a development environment

On macOS/Linux, build a native bundle once on a computer with Flutter and the
serial library available:

```sh
./api-server --build
./build/api-server/bundle/api-server
```

Copy the **whole `build/api-server/bundle` directory** to another computer with
the same OS and CPU architecture, and run its `api-server` launcher. It includes
the executable and serial library; the destination needs neither Dart nor
Flutter. Build on a Pi/Linux ARM64 host for a Pi, rather than copying a macOS
binary to it. Use the launcher, which resolves the bundled library independent
of your working directory. Keep the service in the foreground when configuring
a process manager; use its absolute launcher path as the service command.

## Optional network access

For a client on another computer, bind to the server's LAN address:

```sh
./api-server --listen 192.168.1.10:8090
```

This automatically generates a saved token and prints `Client token: ...` at
startup. Network clients send `Authorization: Bearer <token>`. Use HTTPS through
a reverse proxy or a trusted private connection; plain HTTP sends the token
without encryption. A non-loopback listener cannot run without a token.

The default saved token location is:

| Platform | Token file |
| --- | --- |
| macOS | `~/Library/Application Support/EmbroideryCommunicator/api-token` |
| Linux | `$XDG_CONFIG_HOME/EmbroideryCommunicator/api-token` or `~/.config/EmbroideryCommunicator/api-token` |
| Windows | `%LOCALAPPDATA%\EmbroideryCommunicator\api-token` (falls back to `%APPDATA%`) |

`--token-file PATH` enables a saved token even on loopback.
`EMBROIDERY_API_TOKEN` overrides the saved token and also enables authentication
on loopback. Local tokenless requests reject foreign Origin and Host headers.
No cross-origin browser access is enabled.

If the serial cable is attached to a different computer running a relay,
explicitly select it instead of a local serial port:

```sh
./api-server --relay tcp://emorypro:8888
# Hosted relay: ./api-server --relay ws://HOST:8080/ws
```

TCP, WebSocket, and secure WebSocket relays are supported. `--serial` and
`--relay` are mutually exclusive. Only one machine operation runs at a time;
another client holding the relay or serial port must release it first.

## Send a design

```sh
curl -H 'Content-Type: application/octet-stream' --data-binary @flower.exp \
  'http://127.0.0.1:8090/api/v1/designs?storage=card&name=Flower'
```

Specify `card` or `module` as the storage destination. The name must have
1–31 printable ASCII characters and no surrounding spaces. Percent-encode
the name as a query parameter. Send raw EXP bytes, with a non-empty body of
even length and a maximum of 256 KiB. The machine and storage may hold less.

On acceptance the server returns HTTP `202`. The response contains an integer
`id` and a `statusUrl` relative to the API server's origin. The `Location`
header contains the same URL.

```json
{"id": 1, "statusUrl": "/api/v1/uploads/1"}
```

Poll that URL with `GET`, sending the same authorization header if configured.
For example, a poll during transfer returns HTTP `200` with:

```json
{
  "id": 1,
  "name": "Flower",
  "state": "transferring",
  "bytesTransferred": 512,
  "bytesTotal": 1336
}
```

Use `state` to decide when the job is complete:

- `preparing`, `deleting`, `transferring`, or `saving` while in progress.
- `saved` once the machine acknowledges the save.
- `failed` also includes string fields `error` and `message` in the same JSON
  object. The poll still returns HTTP `200`.

`bytesTransferred` and `bytesTotal` count machine transfer bytes, including
the preview. Transfer progress can reach 100% before `saved`. Polling does
not open the machine connection. The service keeps the most recent 32 jobs in memory until
it exits. A missing job returns HTTP `404` with `error: "job_not_found"`.
If a job disappears or the upload response is lost, check the destination
before sending the design again.

A case-insensitive name match returns `409 name_exists`. To replace that
design, resubmit the same request with `&overwrite=true`. Replacement deletes
the old entry and writes the new design under the submitted name. The machine
decides whether to allow the deletion. If it rejects the deletion, the upload
stops. If it accepts the deletion and the upload fails, the name may be
absent. If the job reports `outcome_unknown`, list the destination before
retrying. There are no automatic retries or backups of replaced designs.

## Other requests

The paths below are relative to `/api/v1`.

| Request | Result |
| --- | --- |
| `GET /machine` | `200` JSON with `sewingMachine` and `embroideryModule`. Each is either `null` or an object with string fields `version` and `manufacturer` and a boolean `pcCardInserted`. Use the embroidery module's field to determine whether a card is present. |
| `GET /designs?storage=card` | `200` JSON such as `{"designs":[{"name":"Flower","readOnly":false}]}`. The read-only flag comes from the directory. The machine decides whether to accept an explicit delete. |
| `GET /design?storage=card&name=Flower` | `200` with EXP bytes as `application/octet-stream`. |
| `GET /preview?storage=card&name=Flower` | `200` with the machine preview as `application/octet-stream`. The 558 bytes encode 72 × 62 pixels, one bit per pixel, row by row, most significant bit first. |
| `DELETE /design?storage=card&name=Flower` | Deletes the named design. Returns `204` with an empty body on success. |
| `GET /uploads/1` | `200` with upload progress or the final result. |

HTTP errors return JSON with an `error` code and a human-readable `message`.
Use the code when choosing how to respond:

| HTTP status and code | Client behavior |
| --- | --- |
| `401 unauthorized` | Check the configured bearer token. |
| `409 name_exists` | Ask before resubmitting with `overwrite=true`. |
| `409 ambiguous_name` | Stop. There is more than one matching design. |
| `409 machine_busy` | Wait for the current operation or disconnect the desktop app's machine session. |
| `404 design_not_found` | Refresh the destination's design list. |
| `502 serial_unavailable`, `relay_unavailable`, `connection_unavailable`, `machine_unavailable`, or `directory_unavailable` | Report the error and let the user check the connection or destination. |

Invalid input returns `400`, an oversized EXP returns `413`, and the wrong
upload content type returns `415`. Only one machine operation can run at a time.
Use the upload job URL for progress and refresh the design list after the job
finishes.

## Integration tests

From `src`, run:

```sh
flutter test test/api_server_test.dart test/api_serial_test.dart
```

The suites use local HTTP clients, simulated serial machines, and fake relays.
They require neither an embroidery machine nor third-party design software.
