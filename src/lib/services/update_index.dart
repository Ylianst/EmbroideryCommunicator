// Which of the published update lists this computer goes by. In a browser
// there is nothing to update, and `dart:ffi` can't be compiled for one.
export 'update_index_stub.dart' if (dart.library.io) 'update_index_io.dart';
