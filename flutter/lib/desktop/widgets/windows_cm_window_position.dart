import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;

Size currentCmTargetWindowSize = kCmBadgeWindowSize;
Size lastClosedChatCmWindowSize = kCmBadgeWindowSize;

Size? _pendingCmBoundsSize;
double _pendingCmBoundsMargin = kCmBottomRightMargin;
bool _applyingCmBounds = false;

Future<void> setWindowsCmWindowBounds(
  Size size, {
  double margin = kCmBottomRightMargin,
}) async {
  window_size.PlatformWindow? window;
  try {
    window = await window_size.getWindowInfo();
  } catch (e) {
    debugPrint('Failed to get the CM window screen: $e');
  }
  final screen = window?.screen;
  if (window == null || screen == null) {
    await windowManager.setSizeAlignment(size, Alignment.bottomRight);
    return;
  }

  // Keep monitor coordinates and window dimensions in physical pixels.
  final scaledSize = size * window.scaleFactor;
  final scaledMargin = margin * window.scaleFactor;
  final frame = screen.visibleFrame;
  final left =
      math.max(frame.left, frame.right - scaledSize.width - scaledMargin);
  final top =
      math.max(frame.top, frame.bottom - scaledSize.height - scaledMargin);
  await windowManager.setBounds(
    Rect.fromLTWH(
      left,
      top,
      scaledSize.width,
      scaledSize.height,
    ),
    ignoreDevicePixelRatio: true,
  );
}

Future<void> applyCmWindowBounds(
  Size size, {
  double margin = kCmBottomRightMargin,
}) async {
  currentCmTargetWindowSize = size;
  if (size.width < kConnectionManagerWindowSizeOpenChat.width) {
    lastClosedChatCmWindowSize = size;
  }

  _pendingCmBoundsSize = size;
  _pendingCmBoundsMargin = margin;
  if (_applyingCmBounds) {
    return;
  }
  _applyingCmBounds = true;
  try {
    while (_pendingCmBoundsSize != null) {
      final targetSize = _pendingCmBoundsSize!;
      final targetMargin = _pendingCmBoundsMargin;
      _pendingCmBoundsSize = null;
      if (isWindows) {
        await setWindowsCmWindowBounds(targetSize, margin: targetMargin);
      } else {
        await windowManager.setSizeAlignment(targetSize, Alignment.bottomRight);
        if (targetMargin > 0) {
          try {
            final pos = await windowManager.getPosition();
            if (pos.dx > targetMargin && pos.dy > targetMargin) {
              await windowManager.setPosition(
                Offset(pos.dx - targetMargin, pos.dy - targetMargin),
              );
            }
          } catch (e) {
            debugPrint('Failed to offset CM window margin: $e');
          }
        }
      }
    }
  } finally {
    _applyingCmBounds = false;
  }
}
