import 'package:flutter/material.dart';

/// Shared colors for account, connection and session controls on both platforms.
class ClientPalette {
  final bool dark;
  const ClientPalette(this.dark);

  factory ClientPalette.of(BuildContext context) =>
      ClientPalette(Theme.of(context).brightness == Brightness.dark);

  static const Color accent = Color(0xFF2563EB);
  static const Color accentHover = Color(0xFF1D4ED8);

  Color get surface => dark ? const Color(0xFF181E29) : Colors.white;
  Color get subtleSurface =>
      dark ? const Color(0xFF131822) : const Color(0xFFF8FAFC);
  Color get recessedSurface =>
      dark ? const Color(0xFF11151D) : const Color(0xFFF4F7FB);
  Color get trackSurface =>
      dark ? const Color(0xFF12161E) : const Color(0xFFF3F6FA);
  Color get elevatedControl => dark ? const Color(0xFF1E2533) : Colors.white;
  Color get controlHover =>
      dark ? const Color(0xFF263042) : const Color(0xFFEEF2F7);

  Color get border => dark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
  Color get strongBorder =>
      dark ? const Color(0xFF374258) : const Color(0xFFCBD5E1);

  Color get title => dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
  Color get body => dark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);
  Color get label => dark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
  Color get muted => dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

  Color get primaryBg =>
      dark ? const Color(0x2E2563EB) : const Color(0xFFEFF6FF);
  Color get primaryBorder =>
      dark ? const Color(0x663B82F6) : const Color(0xFFBFDBFE);
  Color get primaryFg =>
      dark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);

  Color get successBg =>
      dark ? const Color(0x2410B981) : const Color(0xFFECFDF5);
  Color get successBorder =>
      dark ? const Color(0x4734D399) : const Color(0xFFA7F3D0);
  Color get successFg =>
      dark ? const Color(0xFF34D399) : const Color(0xFF059669);

  Color get warningBg =>
      dark ? const Color(0x24F59E0B) : const Color(0xFFFFFBEB);
  Color get warningBorder =>
      dark ? const Color(0x4DFBBF24) : const Color(0xFFFDE68A);
  Color get warningFg =>
      dark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);

  Color get danger => dark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
  Color get dangerSolid =>
      dark ? const Color(0xFFDC2626) : const Color(0xFFDC2626);
  Color get dangerBg =>
      dark ? const Color(0x26DC2626) : const Color(0xFFFEF2F2);
  Color get dangerBorder =>
      dark ? const Color(0x55F87171) : const Color(0xFFFECACA);
}
