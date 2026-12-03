import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../state/api_server.dart';
import '../state/preferences.dart';

class SettingsDialog extends ConsumerStatefulWidget {
  const SettingsDialog({super.key});

  @override
  ConsumerState<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends ConsumerState<SettingsDialog> {
  bool _saving = false;
  String? _error;
  String? _apiError;

  Future<void> _selectApiServer(bool enabled) async {
    setState(() {
      _saving = true;
      _apiError = null;
    });
    try {
      await ref.read(apiServerEnabledProvider.notifier).select(enabled);
    } catch (error) {
      if (mounted) setState(() => _apiError = '$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _selectLanguage(String? language) async {
    if (language == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(preferredLocaleProvider.notifier)
          .select(language.isEmpty ? null : Locale(language));
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final locale = ref.watch(preferredLocaleProvider);
    final apiEnabled = ref.watch(apiServerEnabledProvider);
    final apiServer = ref.watch(embeddedApiServerProvider);
    return AlertDialog(
      title: Text(l10n.settingsTitle),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InputDecorator(
                decoration: InputDecoration(labelText: l10n.language),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: locale?.languageCode ?? '',
                    isExpanded: true,
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(l10n.systemLanguage),
                      ),
                      const DropdownMenuItem(
                        value: 'de',
                        child: Text('Deutsch'),
                      ),
                      const DropdownMenuItem(
                        value: 'en',
                        child: Text('English'),
                      ),
                      const DropdownMenuItem(
                        value: 'es',
                        child: Text('Español'),
                      ),
                      const DropdownMenuItem(
                        value: 'fr',
                        child: Text('Français'),
                      ),
                      const DropdownMenuItem(
                        value: 'it',
                        child: Text('Italiano'),
                      ),
                      const DropdownMenuItem(value: 'ja', child: Text('日本語')),
                      const DropdownMenuItem(value: 'zh', child: Text('简体中文')),
                    ],
                    onChanged: _saving ? null : _selectLanguage,
                  ),
                ),
              ),
              if (apiServerSupported) ...[
                const SizedBox(height: 16),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.enableApiServer),
                  subtitle: Text(l10n.apiServerDescription),
                  value: apiEnabled,
                  onChanged: _saving ? null : _selectApiServer,
                ),
                if (apiEnabled)
                  apiServer.when(
                    loading: () => const LinearProgressIndicator(),
                    error: (error, stack) => Text(
                      l10n.apiServerError('$error'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    data: (address) => address == null
                        ? const SizedBox.shrink()
                        : SelectableText(l10n.apiServerListening('$address')),
                  ),
                if (_apiError != null)
                  Text(
                    l10n.apiServerError(_apiError!),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.saveLanguageError(_error!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
