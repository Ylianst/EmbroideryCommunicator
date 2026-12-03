import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';

const String projectUrl = 'https://github.com/Ylianst/EmbroideryCommunicator';

/// Shows the standard about dialog with the app version, license and project link.
Future<void> showAppAbout(BuildContext context) async {
  final info = await PackageInfo.fromPlatform();
  if (!context.mounted) return;
  final l10n = AppLocalizations.of(context);
  showAboutDialog(
    context: context,
    applicationName: 'Embroidery Communicator',
    applicationVersion: l10n.dialogsAppVersion(info.version, info.buildNumber),
    applicationIcon: Image.asset('assets/images/app_icon.png', width: 64, height: 64),
    applicationLegalese: '© 2025 Ylian Saint-Hilaire · Apache License 2.0',
    children: [
      const SizedBox(height: 12),
      Text(l10n.dialogsAboutDescription),
      const SizedBox(height: 12),
      InkWell(
        onTap: () => launchUrl(Uri.parse(projectUrl)),
        child: Text(
          projectUrl,
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            decoration: TextDecoration.underline,
          ),
        ),
      ),
    ],
  );
}
