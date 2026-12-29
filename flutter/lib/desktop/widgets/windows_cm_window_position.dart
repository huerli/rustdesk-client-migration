import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;

Size currentCmTargetWindowSize = kCmBadgeWindowSize;
Size lastClosedChatCmWindowSize = kCmBadgeWindowSize;

bool _userMovedCmWindow = false;
bool _cmWindowTopRightAnchor = false;
Size? _pendingCmBoundsSize;
double _pendingCmBoundsMargin = kCmBottomRightMargin;
bool _applyingCmBounds = false;

void markCmWindowMovedByUser() {
  _userMovedCmWindow = true;
}

void setCmWindowTopRightAnchor(bool value) {
  _cmWindowTopRightAnchor = value;
}

Future<void> _setCmBounds(Rect bounds) async {
  if (isLinux) {
    const channel = MethodChannel('org.rustdesk.rustdesk/host');
    final applied = await channel.invokeMethod<bool>(
      'setCmBounds',
      Int32List.fromList([
        bounds.left.round(),
        bounds.top.round(),
        bounds.width.round(),
        bounds.height.round(),
      ]),
    );
    if (applied == true) return;
  }
  await windowManager.setBounds(bounds);
}

Future<void> _resizeCmWindowAnchored(Size size) async {
  if (isWindows) {
    window_size.PlatformWindow? window;
    try {
      window = await window_size.getWindowInfo();
    } catch (e) {
      debugPrint('Failed to get the CM window screen: $e');
    }
    final screen = window?.screen;
    if (window == null || screen == null) {
      await windowManager.setSize(size);
      return;
    }
    final current = await windowManager.getBounds(ignoreDevicePixelRatio: true);
    final scaledSize = size * window.scaleFactor;
    final frame = screen.visibleFrame;
    final left = (current.right - scaledSize.width)
        .clamp(frame.left, math.max(frame.left, frame.right - scaledSize.width))
        .toDouble();
    final top = (current.bottom - scaledSize.height)
        .clamp(frame.top, math.max(frame.top, frame.bottom - scaledSize.height))
        .toDouble();
    await windowManager.setBounds(
      Rect.fromLTWH(left, top, scaledSize.width, scaledSize.height),
      ignoreDevicePixelRatio: true,
    );
    return;
  }

  final current = await windowManager.getBounds();
  var left = current.right - size.width;
  var top =
      _cmWindowTopRightAnchor ? current.top : current.bottom - size.height;
  if (current.left >= 0 && left < 0) left = 0;
  if (current.top >= 0 && top < 0) top = 0;
  await _setCmBounds(
    Rect.fromLTWH(left, top, size.width, size.height),
  );
}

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

// Leave room for the taskbar and scale the expanded view to the same
// logical coordinates as the rest of the connection manager.
Future<Size> _managementSize(double margin) async {
  const compact = kConnectionManagerWindowSizeOpenChat;
  if (!isWindows && !isLinux) return compact;
  try {
    final window = await window_size.getWindowInfo();
    final frame = window.screen?.visibleFrame;
    if (frame == null || !frame.isFinite) return compact;
    final scale = isWindows ? window.scaleFactor : 1.0;
    final w = frame.width / scale - 2 * margin;
    final h = frame.height / scale - 2 * margin;
    if (w >= 760 && h >= 430) {
      return Size(math.min(960.0, w), math.min(540.0, h));
    }
  } catch (e) {
    debugPrint('Cannot read the work area for connection management: $e');
  }
  return compact;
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
      final requested = _pendingCmBoundsSize!;
      final targetMargin = _pendingCmBoundsMargin;
      _pendingCmBoundsSize = null;
      final targetSize = requested == kConnectionManagerWindowSizeOpenChat
          ? await _managementSize(targetMargin)
          : requested;
      if (_pendingCmBoundsSize != null) continue;
      if (_userMovedCmWindow) {
        await _resizeCmWindowAnchored(targetSize);
      } else if (isWindows) {
        await setWindowsCmWindowBounds(targetSize, margin: targetMargin);
      } else if (_cmWindowTopRightAnchor) {
        final pos = await calcWindowPosition(targetSize, Alignment.topRight);
        await _setCmBounds(
          Rect.fromLTWH(
            pos.dx - targetMargin,
            pos.dy + targetMargin,
            targetSize.width,
            targetSize.height,
          ),
        );
      } else {
        // Compute bottom-right directly instead of calling getPosition() right
        // after an async setSizeAlignment() X11 move, which can read the stale
        // centered coordinates and pull the window back to the screen center.
        final pos = await calcWindowPosition(targetSize, Alignment.bottomRight);
        await _setCmBounds(
          Rect.fromLTWH(
            pos.dx - targetMargin,
            pos.dy - targetMargin,
            targetSize.width,
            targetSize.height,
          ),
        );
      }
    }
  } finally {
    _applyingCmBounds = false;
  }
}
