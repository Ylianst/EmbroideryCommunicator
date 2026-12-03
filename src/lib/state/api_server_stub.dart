import 'package:flutter_riverpod/flutter_riverpod.dart';

const apiServerSupported = false;

final embeddedApiServerProvider = FutureProvider<Uri?>((ref) async => null);
