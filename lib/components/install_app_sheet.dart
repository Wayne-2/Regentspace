import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../service/build_tracker.dart';
import '../theme/app_theme.dart';
import 'generated_app_icon.dart';
import 'shine_button.dart';

/// Install sheet for a generated app — the direct replacement for the old
/// preview page. Shows the app identity and offers in-app download +
/// system install, browser download, link copy, and install help.
/// Status-aware: install actions unlock only for completed builds.
Future<void> showInstallAppSheet(BuildContext context, BuildInfo build) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _InstallAppSheet(build: build),
  );
}

class _InstallAppSheet extends StatefulWidget {
  final BuildInfo build;
  const _InstallAppSheet({required this.build});

  @override
  State<_InstallAppSheet> createState() => _InstallAppSheetState();
}

class _InstallAppSheetState extends State<_InstallAppSheet> {
  bool _busy = false;
  double _progress = 0;

  BuildInfo get info => widget.build;

  bool get _isCompleted => info.status == 'completed' && info.downloadUrl != null;

  String get _absoluteDownloadUrl {
    final raw = info.downloadUrl ?? '';
    return raw.startsWith('http') ? raw : '$kBuildServerUrl$raw';
  }

  Future<void> _install() async {
    if (_busy || !_isCompleted) return;
    final url = _absoluteDownloadUrl;

    // Non-Android: hand off to the browser download.
    if (!Platform.isAndroid) {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      return;
    }

    setState(() {
      _busy = true;
      _progress = 0;
    });
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${info.appId}-v${info.version ?? '1.0.0'}.apk');
      await Dio().download(
        url,
        file.path,
        onReceiveProgress: (received, total) {
          if (mounted && total > 0) setState(() => _progress = received / total);
        },
      );
      if (!mounted) return;
      setState(() => _progress = 1);
      final result = await OpenFilex.open(
        file.path,
        type: 'application/vnd.android.package-archive',
      );
      if (!mounted) return;
      if (result.type == ResultType.done) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Installer opened — follow the system prompts to install ${info.appName}.'),
            backgroundColor: const Color(0xFF00875A),
          ),
        );
      } else {
        _showInstallHelp(message: result.message);
      }
    } catch (e) {
      if (mounted) _showInstallHelp(message: '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _downloadInBrowser() async {
    final opened = await launchUrl(
      Uri.parse(_absoluteDownloadUrl),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the download link. Please try again or rebuild the app.')),
      );
    }
  }

  void _copyLink() {
    Clipboard.setData(ClipboardData(text: _absoluteDownloadUrl));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Download link copied to clipboard')),
    );
  }

  void _showInstallHelp({String? message}) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text('Install help', style: AppTextStyles.headline()),
            const SizedBox(height: 6),
            Text(
              message != null && message.isNotEmpty
                  ? message
                  : 'To install ${info.appName}, allow installs for this app, then try again.',
              style: AppTextStyles.body(),
            ),
            const SizedBox(height: 14),
            const _HelpStep(number: 1, text: 'Tap "Install app" below and wait for the download to finish.'),
            const _HelpStep(number: 2, text: 'When Android asks, allow RegentSpace to install apps (Settings → Install unknown apps → RegentSpace).'),
            const _HelpStep(number: 3, text: 'Tap Install in the system installer and open your new app from the home screen.'),
            const SizedBox(height: 10),
            Text(
              'Prefer the browser? Use "Download APK" to save the file and install it from your downloads.',
              style: AppTextStyles.caption(),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sizeText = info.apkSize != null
        ? '${(info.apkSize! / 1024 / 1024).toStringAsFixed(1)} MB'
        : 'APK';
    final statusHint = switch (info.status) {
      'completed' => 'Download and install directly on this device.',
      'failed' => info.error ?? 'This build failed. Rebuild from the Canva to try again.',
      'cancelled' => 'This build was cancelled. Rebuild from the Canva to install.',
      _ => 'Your app is still building — install unlocks when it finishes.',
    };

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              GeneratedAppIcon(buildInfo: info, size: 54),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Install ${info.appName}', style: AppTextStyles.title()),
                    const SizedBox(height: 3),
                    Text(
                      '${info.packageName ?? info.appId} • v${info.version ?? '1.0.0'} • $sizeText',
                      style: AppTextStyles.caption(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(statusHint, style: AppTextStyles.body(), maxLines: 3),
          if (_busy) ...[
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: Stack(
                children: [
                  Container(height: 10, color: AppColors.primarySoft),
                  FractionallySizedBox(
                    widthFactor: _progress.clamp(0.0, 1.0),
                    child: Container(
                      height: 10,
                      decoration: const BoxDecoration(gradient: AppGradients.primarySoft),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Downloading… ${(_progress * 100).toStringAsFixed(0)}%',
              style: AppTextStyles.captionStrong(),
            ),
          ],
          const SizedBox(height: 18),
          ShineButton(
            label: _busy ? 'Preparing install…' : 'Install app',
            icon: _busy ? Icons.downloading_rounded : Icons.download_rounded,
            enabled: _isCompleted && !_busy,
            loading: _busy,
            height: 54,
            onTap: _install,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isCompleted && !_busy ? _downloadInBrowser : null,
                  icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                  label: const Text('Download APK'),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Copy download link',
                onPressed: _isCompleted ? _copyLink : null,
                icon: const Icon(Icons.link_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.primarySoft,
                  foregroundColor: AppColors.primary,
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Install help',
                onPressed: () => _showInstallHelp(),
                icon: const Icon(Icons.help_outline_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.primarySoft,
                  foregroundColor: AppColors.primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HelpStep extends StatelessWidget {
  final int number;
  final String text;
  const _HelpStep({required this.number, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: const BoxDecoration(
              gradient: AppGradients.primarySoft,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text('$number', style: const TextStyle(fontFamily: 'DMSans', fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: AppTextStyles.body())),
        ],
      ),
    );
  }
}
