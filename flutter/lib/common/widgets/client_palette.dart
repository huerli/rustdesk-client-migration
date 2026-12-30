import 'package:flutter/material.dart';

/// Shared surfaces and semantic colors for the mobile and desktop client.
class ClientPalette {
  final bool dark;
  const ClientPalette(this.dark);

  factory ClientPalette.of(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return switch (theme.platform) {
      TargetPlatform.windows ||
      TargetPlatform.linux ||
      TargetPlatform.macOS =>
        DesktopPalette(dark),
      _ => ClientPalette(dark),
    };
  }

  static const accent = Color(0xFF024EFF);
  static const mutedLight = Color(0xFF5F6C82);
  static const accentHover = Color(0xFF0040D6);
  static const accentDark = Color(0xFF2563EB);
  static const session = Color(0xFF151C28);
  static const sessionBar = Color(0xF2131924);
  static const terminal = Color(0xFF10151F);

  Color get brand => dark ? accentDark : accent;
  Color get brandSolid => brand;
  Color get brandHover => dark ? const Color(0xFF1D54D4) : accentHover;

  Color get canvas => dark ? const Color(0xFF090D14) : const Color(0xFFEEF1F6);
  Color get surface => dark ? const Color(0xFF131924) : Colors.white;
  Color get subtleSurface =>
      dark ? const Color(0xFF1A2230) : const Color(0xFFF6F8FB);
  Color get recessedSurface => subtleSurface;
  Color get trackSurface =>
      dark ? const Color(0xFF222C3D) : const Color(0xFFEDF1F7);
  Color get elevatedControl => dark ? const Color(0xFF1A2230) : Colors.white;
  Color get controlHover => trackSurface;

  Color get border => dark ? const Color(0x14FFFFFF) : const Color(0xFFE6EAF0);
  Color get strongBorder =>
      dark ? const Color(0x26FFFFFF) : const Color(0xFFD0D7E2);

  Color get title => dark ? const Color(0xFFF1F5F9) : const Color(0xFF111827);
  Color get body => dark ? const Color(0xFFCBD5E1) : const Color(0xFF344054);
  Color get label => dark ? const Color(0xFFA9B5C7) : const Color(0xFF4B5565);
  // Keep small text legible on both the canvas and the adjacent panels.
  Color get muted => dark ? const Color(0xFF94A3B8) : mutedLight;

  Color get primaryBg =>
      dark ? const Color(0x292563EB) : const Color(0xFFEEF4FF);
  Color get primaryBorder =>
      dark ? const Color(0x476BA3FF) : const Color(0xFFC8DCFF);
  Color get primaryFg => dark ? const Color(0xFF6BA3FF) : accent;

  Color get successBg =>
      dark ? const Color(0x2416A34A) : const Color(0xFFECFBF2);
  Color get successBorder =>
      dark ? const Color(0x424ADE80) : const Color(0xFFBCEAD0);
  Color get successFg =>
      dark ? const Color(0xFF4ADE80) : const Color(0xFF147D44);

  Color get warningBg =>
      dark ? const Color(0x26D97706) : const Color(0xFFFFF8EB);
  Color get warningBorder =>
      dark ? const Color(0x47FBBF24) : const Color(0xFFF6DFAF);
  Color get warningFg =>
      dark ? const Color(0xFFFBBF24) : const Color(0xFFA15C07);

  Color get danger => dark ? const Color(0xFFF87171) : const Color(0xFFC62828);
  Color get dangerSolid => const Color(0xFFC62828);
  Color get dangerBg =>
      dark ? const Color(0x26DC2626) : const Color(0xFFFEF2F2);
  Color get dangerBorder =>
      dark ? const Color(0x47F87171) : const Color(0xFFF9CBCB);
}

/// Slate surfaces for desktop windows. Mobile colors stay independent.
class DesktopPalette extends ClientPalette {
  const DesktopPalette(super.dark);

  @override
  Color get brand => dark ? const Color(0xFF60A5FA) : const Color(0xFF0071FF);
  @override
  Color get brandSolid => dark ? accent : brand;
  @override
  Color get brandHover => dark ? const Color(0xFF93C5FD) : accentHover;
  @override
  Color get canvas => dark ? const Color(0xFF0F141D) : const Color(0xFFF6F8FB);

  static const Color accent = Color(0xFF2563EB);
  static const Color accentHover = Color(0xFF1D4ED8);

  @override
  Color get surface => dark ? const Color(0xFF181E29) : Colors.white;
  @override
  Color get subtleSurface =>
      dark ? const Color(0xFF131822) : const Color(0xFFF8FAFC);
  @override
  Color get recessedSurface =>
      dark ? const Color(0xFF11151D) : const Color(0xFFF4F7FB);
  @override
  Color get trackSurface =>
      dark ? const Color(0xFF12161E) : const Color(0xFFF3F6FA);
  @override
  Color get elevatedControl => dark ? const Color(0xFF1E2533) : Colors.white;
  @override
  Color get controlHover =>
      dark ? const Color(0xFF263042) : const Color(0xFFEEF2F7);

  @override
  Color get border => dark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
  @override
  Color get strongBorder =>
      dark ? const Color(0xFF374258) : const Color(0xFFCBD5E1);

  @override
  Color get title => dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
  @override
  Color get body => dark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);
  @override
  Color get label => dark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
  @override
  Color get muted => dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

  @override
  Color get primaryBg =>
      dark ? const Color(0x2E2563EB) : const Color(0xFFEFF6FF);
  @override
  Color get primaryBorder =>
      dark ? const Color(0x663B82F6) : const Color(0xFFBFDBFE);
  @override
  Color get primaryFg =>
      dark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);

  @override
  Color get successBg =>
      dark ? const Color(0x2410B981) : const Color(0xFFECFDF5);
  @override
  Color get successBorder =>
      dark ? const Color(0x4734D399) : const Color(0xFFA7F3D0);
  @override
  Color get successFg =>
      dark ? const Color(0xFF34D399) : const Color(0xFF059669);

  @override
  Color get warningBg =>
      dark ? const Color(0x24F59E0B) : const Color(0xFFFFFBEB);
  @override
  Color get warningBorder =>
      dark ? const Color(0x4DFBBF24) : const Color(0xFFFDE68A);
  @override
  Color get warningFg =>
      dark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);

  @override
  Color get danger => dark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
  @override
  Color get dangerSolid =>
      dark ? const Color(0xFFDC2626) : const Color(0xFFDC2626);
  @override
  Color get dangerBg =>
      dark ? const Color(0x26DC2626) : const Color(0xFFFEF2F2);
  @override
  Color get dangerBorder =>
      dark ? const Color(0x55F87171) : const Color(0xFFFECACA);
}
