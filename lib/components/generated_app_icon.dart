import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../service/build_tracker.dart';
import '../theme/app_theme.dart';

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
    [Color(0xFFF472B6), Color(0xFFDB2777)],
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
    final colors = (primary != null && accent != null) ? [primary, accent] : palette;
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
