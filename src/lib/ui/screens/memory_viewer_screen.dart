import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../services/hex_format.dart';
import '../../state/session.dart';

/// Reads and displays raw machine memory at an arbitrary address.
class MemoryViewerScreen extends ConsumerStatefulWidget {
  const MemoryViewerScreen({super.key});

  @override
  ConsumerState<MemoryViewerScreen> createState() => _MemoryViewerScreenState();
}

class _MemoryViewerScreenState extends ConsumerState<MemoryViewerScreen> {
  final TextEditingController _address = TextEditingController(text: '200100');
  bool _large = false;
  bool _reading = false;
  String _output = '';
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final address = int.tryParse(_address.text.trim(), radix: 16);
    if (address == null) {
      setState(
        () => _error = AppLocalizations.of(context).toolsInvalidHexAddress,
      );
      return;
    }
    setState(() {
      _reading = true;
      _error = null;
    });
    final result = await ref
        .read(machineSessionProvider.notifier)
        .readMemory(address, large: _large);
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (result == null || !result.success || result.binaryData == null) {
        _error =
            result?.errorMessage ??
            AppLocalizations.of(context).toolsReadFailed;
        _output = '';
      } else {
        _output = HexFormat.dump(result.binaryData!, baseAddress: address);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.toolsMemoryViewer)),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _address,
                    decoration: InputDecoration(
                      labelText: l10n.toolsAddressHex,
                      prefixText: '0x',
                      border: const OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _read(),
                  ),
                ),
                const SizedBox(width: 12),
                FilterChip(
                  label: Text(l10n.toolsBytes(256)),
                  selected: _large,
                  onSelected: (v) => setState(() => _large = v),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  icon: _reading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.search),
                  label: Text(l10n.toolsRead),
                  onPressed: _reading ? null : _read,
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _output.isEmpty ? l10n.toolsNoData : _output,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
