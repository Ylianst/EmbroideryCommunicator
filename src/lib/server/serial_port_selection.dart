/// Prefer USB adapters over built-in ports. Never guess between two adapters.
/// macOS exposes both tty and cu names; use the outbound cu device.
String selectSerialPort(
  List<String> available, {
  Set<String> usbPorts = const {},
  bool isMacOS = false,
}) {
  final candidates = available
      .where(
        (port) =>
            !isMacOS ||
            port.startsWith('/dev/cu.') &&
                !port.toLowerCase().contains('bluetooth') &&
                !port.toLowerCase().contains('debug'),
      )
      .toList();
  final usb = candidates
      .where(
        (port) =>
            usbPorts.contains(port) ||
            RegExp(
              r'(usbserial|usbmodem|ttyUSB|ttyACM)',
              caseSensitive: false,
            ).hasMatch(port),
      )
      .toList();
  final ports = usb.isEmpty ? candidates : usb;
  if (ports.length == 1) return ports.single;
  throw FormatException(
    ports.isEmpty
        ? 'No serial adapter found. Plug it in, or choose a port with --serial PORT.'
        : 'Several serial ports found:\n  ${ports.join('\n  ')}\nChoose one with --serial PORT.',
  );
}
