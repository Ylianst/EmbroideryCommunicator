import 'dart:ffi' show Abi;

/// The update list for this computer.
///
/// A list has room for one Linux build per version, and doesn't say which
/// processor it is for. The common one has the x64 build, so Linux on ARM has
/// a list of its own. The release workflow writes both.
String updateIndexFile([Abi? abi]) => (abi ?? Abi.current()) == Abi.linuxArm64
    ? 'app-archive-linux-arm64.json'
    : 'app-archive.json';
