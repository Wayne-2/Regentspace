import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../components/shine_button.dart';
import '../../service/build_tracker.dart';
import '../../theme/app_theme.dart';

/// Parse a stored `#RRGGBB` / `#AARRGGBB` hex colour (Canva + generator
/// both emit these). Returns null for anything unrecognised.
Color? parseHexColor(String? hex) {
  if (hex == null) return null;
  var h = hex.trim().replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  if (h.length != 8) return null;
  final value = int.tryParse(h, radix: 16);
  return value == null ? null : Color(value);
}

/// App icon for a generated app: the user's uploaded icon when available,
/// otherwise a gradient monogram derived from the app name.
class GeneratedAppIcon extends StatelessWidget {
  final BuildInfo buildInfo;
  final double size;
  final String? heroTag;

  const GeneratedAppIcon({super.key, required this.buildInfo, this.size = 56, this.heroTag});

  static const _palettes = <List<Color>>[
    [Color(0xFF6C0090), Color(0xFF9C4DC4)],
    [Color(0xFF0D9488), Color(0xFF2DD4BF)],
    [Color(0xFFF59E0B), Color(0xFFF97316)],
    [Color(0xFF2563EB), Color(0xFF38BDF8)],
    [Color(0xFFDB2777), Color(0xFFF472B6)],
    [Color(0xFF7C3AED), Color(0xFFA78BFA)],
  ];

  String get _initials {
    final words = buildInfo.appName.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) return words.first[0].toUpperCase();
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.28);
    Widget icon;
    final bytes = _decodedIcon();
    if (bytes != null && bytes.isNotEmpty) {
      icon = ClipRRect(
        borderRadius: radius,
        child: Image.memory(
          bytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _monogram(radius),
        ),
      );
    } else {
      icon = _monogram(radius);
    }
    if (heroTag == null) return icon;
    return Hero(
      tag: heroTag!,
      child: Material(type: MaterialType.transparency, child: icon),
    );
  }

  Uint8List? _decodedIcon() {
    final b64 = buildInfo.iconBase64;
    if (b64 == null || b64.isEmpty) return null;
    try {
      return base64Decode(b64);
    } catch (_) {
      return null;
    }
  }

  Widget _monogram(BorderRadius radius) {
    final palette = _palettes[buildInfo.appId.hashCode.abs() % _palettes.length];
    final primary = parseHexColor(buildInfo.primaryColorHex);
    final accent = parseHexColor(buildInfo.accentColorHex);
    final colors = (primary != null && accent != null)
        ? [primary, accent]
        : palette;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        boxShadow: AppShadows.card,
      ),
      child: Center(
        child: Text(
          _initials,
          style: TextStyle(
            fontFamily: 'DMSans',
            fontSize: size * 0.36,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}

/// Premium route to the preview page: fade + rise + scale.
Route<void> generatedAppPreviewRoute(BuildInfo build) {
  return PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 460),
    reverseTransitionDuration: const Duration(milliseconds: 320),
    pageBuilder: (_, _, _) => GeneratedAppPreviewPage(build: build),
    transitionsBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 0.055), end: Offset.zero).animate(curved),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.965, end: 1).animate(curved),
            child: child,
          ),
        ),
      );
    },
  );
}

/// Full-screen preview of a generated app: live phone mockup of its screens
/// (rendered from the submitted build JSON), build metadata, and install /
/// download options.
class GeneratedAppPreviewPage extends StatefulWidget {
  final BuildInfo build;
  const GeneratedAppPreviewPage({super.key, required this.build});

  @override
  State<GeneratedAppPreviewPage> createState() => _GeneratedAppPreviewPageState();
}

class _GeneratedAppPreviewPageState extends State<GeneratedAppPreviewPage> {
  int _tab = 0;
  bool _busy = false;
  double _progress = 0;

  BuildInfo get info => widget.build;

  bool get _isCompleted => info.status == 'completed' && info.downloadUrl != null;

  String get _absoluteDownloadUrl {
    final raw = info.downloadUrl ?? '';
    return raw.startsWith('http') ? raw : '$kBuildServerUrl$raw';
  }

  Color get _primary => parseHexColor(info.primaryColorHex) ?? AppColors.primary;
  Color get _accent => parseHexColor(info.accentColorHex) ?? AppColors.accent;
  Color get _screenBg => parseHexColor(info.backgroundHex) ?? const Color(0xFFF7F7FA);

  // ── Preview data lookups (from the submitted build JSON) ──────────────

  Map<String, dynamic>? _elementsFor(String screenType) {
    final screens = info.previewData?['screens'];
    if (screens is List) {
      for (final screen in screens) {
        if (screen is Map && screen['type'] == screenType) {
          final elements = screen['elements'];
          if (elements is Map) return Map<String, dynamic>.from(elements);
        }
      }
    }
    return null;
  }

  String _elText(String screenType, String elementId, String fallback) {
    final el = _elementsFor(screenType)?[elementId];
    if (el is Map && el['text'] is String && (el['text'] as String).isNotEmpty) {
      return el['text'] as String;
    }
    return fallback;
  }

  Color _elColor(String screenType, String elementId, String key, Color fallback) {
    final el = _elementsFor(screenType)?[elementId];
    if (el is Map) return parseHexColor(el[key] as String?) ?? fallback;
    return fallback;
  }

  // ── Install / download ─────────────────────────────────────────────────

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

  // ── Build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final sizeText = info.apkSize != null
        ? '${(info.apkSize! / 1024 / 1024).toStringAsFixed(1)} MB'
        : '—';
    final dateText = DateFormat('d MMM yyyy · h:mm a').format(info.createdAt);

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Hero header ──
            Container(
              decoration: const BoxDecoration(gradient: AppGradients.primary),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 16, 26),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                          ),
                          Text(
                            'Your App',
                            style: AppTextStyles.title(color: Colors.white),
                          ),
                          const Spacer(),
                          _StatusPill(status: info.status),
                        ],
                      ),
                      const SizedBox(height: 10),
                      GeneratedAppIcon(
                        buildInfo: info,
                        size: 88,
                        heroTag: 'gen-app-icon-${info.buildId}',
                      ).animate().fadeIn(duration: 450.ms).scaleXY(begin: 0.85, end: 1, curve: Curves.easeOutBack),
                      const SizedBox(height: 14),
                      Text(
                        info.appName,
                        textAlign: TextAlign.center,
                        style: AppTextStyles.headline(color: Colors.white),
                      ).animate(delay: 80.ms).fadeIn(duration: 400.ms).slideY(begin: 0.15, end: 0),
                      const SizedBox(height: 6),
                      Text(
                        info.packageName ?? info.appId,
                        style: AppTextStyles.caption(color: Colors.white.withValues(alpha: 0.75)),
                      ).animate(delay: 140.ms).fadeIn(duration: 400.ms),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _HeroChip(icon: Icons.straighten_rounded, label: sizeText),
                          const SizedBox(width: 8),
                          _HeroChip(icon: Icons.verified_rounded, label: 'v${info.version ?? '1.0.0'}'),
                          const SizedBox(width: 8),
                          _HeroChip(icon: Icons.calendar_today_rounded, label: dateText),
                        ],
                      ).animate(delay: 200.ms).fadeIn(duration: 400.ms).slideY(begin: 0.2, end: 0),
                    ],
                  ),
                ),
              ),
            ),

            // ── Live preview ──
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
              child: Row(
                children: [
                  Text('Live preview', style: AppTextStyles.title()),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      gradient: AppGradients.primarySoft,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.smartphone_rounded, size: 11, color: Colors.white),
                        SizedBox(width: 4),
                        Text('Generated app', style: TextStyle(fontFamily: 'DMSans', fontSize: 10, fontWeight: FontWeight.w700, color: Colors.white)),
                      ],
                    ),
                  ),
                ],
              ).animate().fadeIn(duration: 350.ms).slideX(begin: -0.08, end: 0),
            ),
            const SizedBox(height: 12),
            _PreviewTabs(
              selected: _tab,
              onChanged: (i) => setState(() => _tab = i),
            ).animate(delay: 60.ms).fadeIn(duration: 350.ms),
            const SizedBox(height: 16),
            Center(
              child: _PhoneMockup(
                primary: _primary,
                accent: _accent,
                bg: _screenBg,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 380),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    final slide = Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(animation);
                    return FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: slide,
                        child: ScaleTransition(scale: Tween<double>(begin: 0.97, end: 1).animate(animation), child: child),
                      ),
                    );
                  },
                  child: KeyedSubtree(
                    key: ValueKey<int>(_tab),
                    child: _previewScreen(_tab),
                  ),
                ),
              ),
            ).animate(delay: 120.ms).fadeIn(duration: 500.ms).slideY(begin: 0.08, end: 0),
            const SizedBox(height: 22),

            // ── Install card ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _installCard(),
            ).animate(delay: 180.ms).fadeIn(duration: 450.ms).slideY(begin: 0.1, end: 0),
            const SizedBox(height: 14),

            // ── Meta card ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _metaCard(sizeText, dateText),
            ).animate(delay: 240.ms).fadeIn(duration: 450.ms).slideY(begin: 0.1, end: 0),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  Widget _previewScreen(int tab) {
    switch (tab) {
      case 1:
        return _HomeMock(data: _PreviewData.of(this));
      case 2:
        return _FinanceMock(data: _PreviewData.of(this));
      case 3:
        return _ProfileMock(data: _PreviewData.of(this));
      default:
        return _IntroMock(data: _PreviewData.of(this));
    }
  }

  Widget _installCard() {
    final canInstall = _isCompleted;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: const BoxDecoration(
                  gradient: AppGradients.primarySoft,
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                ),
                child: const Icon(Icons.install_mobile_rounded, color: Colors.white, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Install ${info.appName}', style: AppTextStyles.title()),
                    const SizedBox(height: 2),
                    Text(
                      canInstall
                          ? 'Download and install directly on this device.'
                          : info.status == 'failed'
                              ? (info.error ?? 'This build failed. Rebuild from the Canva to try again.')
                              : 'Your app is still building — install unlocks when it finishes.',
                      style: AppTextStyles.caption(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_busy) ...[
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
            const SizedBox(height: 12),
          ],
          ShineButton(
            label: _busy ? 'Preparing install…' : 'Install app',
            icon: _busy ? Icons.downloading_rounded : Icons.download_rounded,
            enabled: canInstall && !_busy,
            loading: _busy,
            height: 54,
            onTap: _install,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: canInstall && !_busy ? _downloadInBrowser : null,
                  icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                  label: const Text('Download APK'),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Copy download link',
                onPressed: canInstall ? _copyLink : null,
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

  Widget _metaCard(String sizeText, String dateText) {
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            children: [
              Text(label, style: AppTextStyles.captionStrong()),
              const Spacer(),
              Flexible(
                child: Text(
                  value,
                  style: AppTextStyles.bodyStrong(),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        children: [
          row('Package', info.packageName ?? info.appId),
          const Divider(height: 1),
          row('Version', 'v${info.version ?? '1.0.0'}'),
          const Divider(height: 1),
          row('Size', sizeText),
          const Divider(height: 1),
          row('Built', dateText),
          const Divider(height: 1),
          row('Build ID', info.buildId),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Shared bits
// ─────────────────────────────────────────────────────────────────────────

class _PreviewData {
  final _GeneratedAppPreviewPageState state;
  const _PreviewData.of(this.state);

  BuildInfo get build => state.info;
  Color get primary => state._primary;
  Color get accent => state._accent;
  Color get bg => state._screenBg;
  String elText(String screen, String id, String fallback) => state._elText(screen, id, fallback);
  Color elColor(String screen, String id, String key, Color fallback) =>
      state._elColor(screen, id, key, fallback);
}

class _StatusPill extends StatelessWidget {
  final String status;
  const _StatusPill({required this.status});

  @override
  Widget build(BuildContext context) {
    final (label, icon, gradient) = switch (status) {
      'completed' => ('Ready', Icons.check_circle_rounded, AppGradients.success),
      'failed' => ('Failed', Icons.error_rounded, const LinearGradient(colors: [Color(0xFFE53935), Color(0xFFC62828)])),
      'cancelled' => ('Cancelled', Icons.cancel_rounded, const LinearGradient(colors: [Color(0xFF757575), Color(0xFF616161)])),
      _ => ('Building', Icons.build_rounded, AppGradients.primarySoft),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontFamily: 'DMSans', fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white)),
        ],
      ),
    );
  }
}

class _HeroChip extends StatelessWidget {
  final IconData icon;
  final String label;
  const _HeroChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(fontFamily: 'DMSans', fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white)),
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

class _PreviewTabs extends StatelessWidget {
  final int selected;
  final ValueChanged<int> onChanged;
  const _PreviewTabs({required this.selected, required this.onChanged});

  static const _tabs = <(IconData, String)>[
    (Icons.rocket_launch_rounded, 'Intro'),
    (Icons.home_rounded, 'Home'),
    (Icons.account_balance_wallet_rounded, 'Finance'),
    (Icons.person_rounded, 'Profile'),
  ];

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          for (var i = 0; i < _tabs.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 280),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    gradient: i == selected ? AppGradients.primarySoft : null,
                    color: i == selected ? null : Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: i == selected ? Colors.transparent : AppColors.border),
                    boxShadow: i == selected ? AppShadows.glowPrimary : null,
                  ),
                  child: Column(
                    children: [
                      Icon(_tabs[i].$1, size: 18, color: i == selected ? Colors.white : AppColors.textSecondary),
                      const SizedBox(height: 4),
                      Text(
                        _tabs[i].$2,
                        style: TextStyle(
                          fontFamily: 'DMSans',
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: i == selected ? Colors.white : AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Phone frame: dark bezel, notch, fake status bar, screen area.
class _PhoneMockup extends StatelessWidget {
  final Widget child;
  final Color primary;
  final Color accent;
  final Color bg;

  const _PhoneMockup({required this.child, required this.primary, required this.accent, required this.bg});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 278,
      decoration: BoxDecoration(
        color: const Color(0xFF17171C),
        borderRadius: BorderRadius.circular(44),
        boxShadow: AppShadows.floating,
      ),
      padding: const EdgeInsets.all(10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(36),
        child: Container(
          height: 518,
          color: bg,
          child: Stack(
            children: [
              Positioned.fill(child: child),
              // Status bar + notch
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(22, 10, 22, 6),
                  child: Row(
                    children: [
                      const Text('9:41', style: TextStyle(fontFamily: 'DMSans', fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF1A1A1E))),
                      const Spacer(),
                      Container(
                        width: 72,
                        height: 18,
                        decoration: BoxDecoration(color: const Color(0xFF17171C), borderRadius: BorderRadius.circular(99)),
                      ),
                      const Spacer(),
                      const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.signal_cellular_alt_rounded, size: 12, color: Color(0xFF1A1A1E)),
                          SizedBox(width: 3),
                          Icon(Icons.wifi_rounded, size: 12, color: Color(0xFF1A1A1E)),
                          SizedBox(width: 3),
                          Icon(Icons.battery_full_rounded, size: 14, color: Color(0xFF1A1A1E)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Screen mockups (rendered from the generated app's own build JSON)
// ─────────────────────────────────────────────────────────────────────────

TextStyle _mockText(double size, FontWeight weight, Color color, {double? letterSpacing}) => TextStyle(
      fontFamily: 'DMSans',
      fontSize: size,
      fontWeight: weight,
      color: color,
      letterSpacing: letterSpacing,
    );

class _IntroMock extends StatelessWidget {
  final _PreviewData data;
  const _IntroMock({required this.data});

  @override
  Widget build(BuildContext context) {
    final title = data.elText('intro', 'intro_title', data.build.appName);
    final desc = data.elText('intro', 'intro_description', 'Welcome to ${data.build.appName}');
    final titleColor = data.elColor('intro', 'intro_title', 'color', const Color(0xFF1A1A1E));
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 64, 22, 24),
      child: Column(
        children: [
          GeneratedAppIcon(buildInfo: data.build, size: 76),
          const SizedBox(height: 22),
          Text(title, textAlign: TextAlign.center, style: _mockText(21, FontWeight.w700, titleColor, letterSpacing: -0.4)),
          const SizedBox(height: 8),
          Text(desc, textAlign: TextAlign.center, style: _mockText(12.5, FontWeight.w400, const Color(0xFF8E8E96))),
          const Spacer(),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    gradient: i == 0 ? LinearGradient(colors: [data.primary, data.accent]) : null,
                    color: i == 0 ? null : AppColors.borderStrong,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Container(
            height: 48,
            width: double.infinity,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [data.primary, data.accent]),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Center(child: Text('Get started', style: _mockText(13.5, FontWeight.w700, Colors.white))),
          ),
        ],
      ),
    );
  }
}

class _HomeMock extends StatelessWidget {
  final _PreviewData data;
  const _HomeMock({required this.data});

  @override
  Widget build(BuildContext context) {
    final name = data.build.appName;
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 58, 18, 20),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 17,
              backgroundColor: data.primary.withValues(alpha: 0.14),
              child: Text(
                name.isNotEmpty ? name[0].toUpperCase() : '?',
                style: _mockText(14, FontWeight.w700, data.primary),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Hello,', style: _mockText(11, FontWeight.w500, const Color(0xFF8E8E96))),
                  Text(
                    data.elText('home', 'home_greeting', name),
                    style: _mockText(14, FontWeight.w700, const Color(0xFF1A1A1E)),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const Icon(Icons.notifications_none_rounded, size: 20, color: Color(0xFF5A5A64)),
          ],
        ),
        const SizedBox(height: 18),
        // Wallet card
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [data.primary, data.accent],
            ),
            borderRadius: BorderRadius.circular(20),
            boxShadow: AppShadows.card,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                data.elText('home', 'home_wallet_title', 'Total Balance'),
                style: _mockText(11, FontWeight.w500, Colors.white.withValues(alpha: 0.8)),
              ),
              const SizedBox(height: 4),
              Text(
                data.elText('home', 'home_wallet_amount', '₦0.00'),
                style: _mockText(26, FontWeight.w700, Colors.white, letterSpacing: -0.5),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      data.elText('home', 'home_wallet_button', 'Add money'),
                      style: _mockText(11, FontWeight.w700, Colors.white),
                    ),
                  ),
                  const Spacer(),
                  const Icon(Icons.contactless_rounded, color: Colors.white, size: 20),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(
          data.elText('home', 'home_services_title', 'Services'),
          style: _mockText(14, FontWeight.w700, const Color(0xFF1A1A1E)),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _ServiceTile(icon: Icons.phone_android_rounded, label: 'Airtime', color: data.primary),
            _ServiceTile(icon: Icons.wifi_rounded, label: 'Data', color: data.accent),
            _ServiceTile(icon: Icons.tv_rounded, label: 'Cable TV', color: data.primary),
            _ServiceTile(icon: Icons.bolt_rounded, label: 'Power', color: data.accent),
          ],
        ),
        const SizedBox(height: 20),
        Text('Recent activity', style: _mockText(14, FontWeight.w700, const Color(0xFF1A1A1E))),
        const SizedBox(height: 10),
        _ActivityRow(icon: Icons.arrow_upward_rounded, title: 'Transfer sent', amount: '-₦2,000', color: data.primary),
        const SizedBox(height: 8),
        _ActivityRow(icon: Icons.arrow_downward_rounded, title: 'Money received', amount: '+₦10,000', color: data.accent),
      ],
    );
  }
}

class _ServiceTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _ServiceTile({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(icon, size: 20, color: color),
        ),
        const SizedBox(height: 6),
        Text(label, style: _mockText(10.5, FontWeight.w600, const Color(0xFF5A5A64))),
      ],
    );
  }
}

class _ActivityRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String amount;
  final Color color;
  const _ActivityRow({required this.icon, required this.title, required this.amount, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: Icon(icon, size: 15, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(title, style: _mockText(12, FontWeight.w600, const Color(0xFF1A1A1E)))),
          Text(amount, style: _mockText(12, FontWeight.w700, const Color(0xFF1A1A1E))),
        ],
      ),
    );
  }
}

class _FinanceMock extends StatelessWidget {
  final _PreviewData data;
  const _FinanceMock({required this.data});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 58, 18, 20),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        Text(
          data.elText('finance', 'finance_heading', 'Finance'),
          style: _mockText(20, FontWeight.w700, const Color(0xFF1A1A1E), letterSpacing: -0.4),
        ),
        const SizedBox(height: 4),
        Text(
          data.elText('finance', 'finance_subtitle', 'Track your money and plans'),
          style: _mockText(12, FontWeight.w400, const Color(0xFF8E8E96)),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: data.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: data.primary.withValues(alpha: 0.16)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Balance', style: _mockText(11, FontWeight.w500, const Color(0xFF8E8E96))),
                    const SizedBox(height: 2),
                    Text('₦0.00', style: _mockText(22, FontWeight.w700, const Color(0xFF1A1A1E))),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('This month', style: _mockText(11, FontWeight.w500, const Color(0xFF8E8E96))),
                  const SizedBox(height: 2),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.trending_up_rounded, size: 14, color: Color(0xFF0D9229)),
                      const SizedBox(width: 4),
                      Text('+₦0', style: _mockText(13, FontWeight.w700, const Color(0xFF0D9229))),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [const Color(0xFF2B2B33), data.primary],
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                data.elText('finance', 'finance_plan_title', 'No active plan'),
                style: _mockText(15, FontWeight.w700, Colors.white),
              ),
              const SizedBox(height: 4),
              Text(
                data.elText('finance', 'finance_plan_subtitle', 'Subscribe to a data or cable plan'),
                style: _mockText(11.5, FontWeight.w400, Colors.white.withValues(alpha: 0.75)),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(99)),
                child: Text('View plans', style: _mockText(11.5, FontWeight.w700, data.primary)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Text(
          data.elText('finance', 'finance_transactions_title', 'Transactions'),
          style: _mockText(14, FontWeight.w700, const Color(0xFF1A1A1E)),
        ),
        const SizedBox(height: 10),
        _ActivityRow(icon: Icons.phone_android_rounded, title: 'Airtime purchase', amount: '-₦500', color: data.primary),
        const SizedBox(height: 8),
        _ActivityRow(icon: Icons.wifi_rounded, title: 'Data bundle', amount: '-₦1,500', color: data.accent),
      ],
    );
  }
}

class _ProfileMock extends StatelessWidget {
  final _PreviewData data;
  const _ProfileMock({required this.data});

  @override
  Widget build(BuildContext context) {
    final name = data.build.appName;
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 58, 18, 20),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        Text(
          data.elText('profile', 'profile_heading', 'Profile'),
          style: _mockText(20, FontWeight.w700, const Color(0xFF1A1A1E), letterSpacing: -0.4),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            CircleAvatar(
              radius: 26,
              backgroundColor: data.primary.withValues(alpha: 0.14),
              child: Text(
                name.isNotEmpty ? name[0].toUpperCase() : '?',
                style: _mockText(20, FontWeight.w700, data.primary),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: _mockText(15, FontWeight.w700, const Color(0xFF1A1A1E)), overflow: TextOverflow.ellipsis),
                  Text('My account', style: _mockText(11.5, FontWeight.w400, const Color(0xFF8E8E96))),
                ],
              ),
            ),
            const Icon(Icons.settings_outlined, size: 20, color: Color(0xFF5A5A64)),
          ],
        ),
        const SizedBox(height: 20),
        _ProfileRow(icon: Icons.person_outline_rounded, label: 'Personal info', color: data.primary),
        _ProfileRow(icon: Icons.account_balance_wallet_outlined, label: 'Payment methods', color: data.accent),
        _ProfileRow(icon: Icons.lock_outline_rounded, label: 'Security', color: data.primary),
        _ProfileRow(icon: Icons.notifications_none_rounded, label: 'Notifications', color: data.accent),
        _ProfileRow(icon: Icons.help_outline_rounded, label: 'Help & support', color: data.primary),
        const SizedBox(height: 10),
        _ProfileRow(icon: Icons.logout_rounded, label: 'Log out', color: const Color(0xFFE53935)),
      ],
    );
  }
}

class _ProfileRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _ProfileRow({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: _mockText(12.5, FontWeight.w600, const Color(0xFF1A1A1E)))),
          const Icon(Icons.chevron_right_rounded, size: 16, color: Color(0xFFC7C7CC)),
        ],
      ),
    );
  }
}
