import 'package:flutter/material.dart';

import '../../consts.dart';
import 'client_palette.dart';

/// A local, platform-specific illustration. No screen capture or connection
/// request is made when a device appears in the grid.
class PeerPreview extends CustomPainter {
  final String platform;
  final bool online;
  final ClientPalette palette;
  const PeerPreview(this.platform, this.online, this.palette);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final p = palette;
    final brush = Paint()..isAntiAlias = true;
    final width = size.width;
    final height = size.height;
    canvas.drawColor(p.subtleSurface, BlendMode.srcOver);
    void panel(
        double x, double y, double w, double h, double radius, Color color,
        {bool outline = false}) {
      final shape = RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h), Radius.circular(radius));
      brush
        ..style = PaintingStyle.fill
        ..color = color;
      canvas.drawRRect(shape, brush);
      if (outline) {
        brush
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = p.strongBorder;
        canvas.drawRRect(shape, brush);
      }
    }

    final w = width * .84;
    final h = height * .76;
    final left = (width - w) * .5;
    final top = (height - h) * .5;
    final muted = p.muted.withOpacity(.22);
    if (!online) {
      panel(left, top, w, h, 7, p.surface.withOpacity(.54));
      panel(width * .45, height * .5 - 1, width * .1, 2, 1,
          p.muted.withOpacity(.55));
      return;
    }
    if (platform == kPeerPlatformAndroid || platform == 'iOS') {
      panel(width * .42, top - 3, width * .16, h + 6, 7, p.surface,
          outline: true);
      panel(width * .435, top + 5, width * .13, h * .55, 3, p.primaryBg);
      panel(width * .445, top + h * .72, width * .11, 3, 2, muted);
    } else {
      panel(left, top, w, h, 6, p.surface, outline: true);
      if (platform == kPeerPlatformLinux || platform == kPeerPlatformMacOS) {
        panel(left + 1, top + 1, w - 2, h * .22, 4, p.trackSurface);
        for (var i = 0; i < 3; ++i) {
          panel(left + 8 + i * 7, top + h * .11 - 1, 3, 3, 1.5, p.muted);
        }
        panel(left + 12, top + h * .37, w * .38, 3, 1.5,
            p.primaryFg.withOpacity(.75));
        panel(left + 12, top + h * .51, w * .58, 3, 1.5, muted);
        panel(left + 12, top + h * .65, w * .25, 3, 1.5, muted);
        panel(left + w * .7, top + h * .34, w * .21, h * .4, 3, p.primaryBg);
      } else {
        panel(left + 8, top + 7, w * .54, h - 15, 4, p.subtleSurface);
        panel(
            left + 15, top + 13, w * .19, 3, 1.5, p.primaryFg.withOpacity(.8));
        panel(left + 15, top + 21, w * .4, 3, 1.5, muted);
        panel(left + 15, top + 28, w * .34, 3, 1.5, muted);
        panel(left + w * .62, top + 7, w * .33, h * .69, 4, p.primaryBg);
        panel(left + w * .66, top + 14, w * .21, 3, 1.5,
            p.primaryFg.withOpacity(.6));
        panel(left + w * .66, top + 23, w * .24, h * .24, 3, p.surface);
      }
    }
  }

  @override
  bool shouldRepaint(PeerPreview oldDelegate) =>
      oldDelegate.platform != platform ||
      oldDelegate.online != online ||
      oldDelegate.palette.dark != palette.dark;
}
