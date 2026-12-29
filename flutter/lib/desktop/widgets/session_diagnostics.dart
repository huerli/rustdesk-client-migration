import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/overlay.dart';
import '../../models/model.dart';
import '../../models/video_timing.dart';

class DesktopQualityMonitor extends StatelessWidget {
  final QualityMonitorModel model;

  const DesktopQualityMonitor({super.key, required this.model});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: QualityMonitor(model),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}

double? _rttMs(QualityMonitorData data) {
  if ((data.rttUs ?? 0) > 0) return data.rttUs! / 1000.0;
  final ms = int.tryParse(data.delay ?? '');
  return ms != null && ms > 0 ? ms.toDouble() : null;
}

Color _rttHealthDotColor(double? rtt) {
  if (rtt == null || rtt < 60) return const Color(0xFF10B981);
  if (rtt < 150) return const Color(0xFFF59E0B);
  return const Color(0xFFEF4444);
}

class SessionDiagnosticsButton extends StatelessWidget {
  final FFI ffi;
  final String connection;
  final Duration Function() connectedDuration;

  const SessionDiagnosticsButton({
    super.key,
    required this.ffi,
    required this.connection,
    required this.connectedDuration,
  });

  @override
  Widget build(BuildContext context) {
    final model = ffi.qualityMonitorModel;
    final showDuration = MediaQuery.sizeOf(context).width >= 480;
    final p = ClientPalette.of(context);
    final isDark = p.dark;
    final showLatency = MediaQuery.sizeOf(context).width >= 780;
    return MenuAnchor(
      consumeOutsideTap: true,
      crossAxisUnconstrained: false,
      alignmentOffset: const Offset(0, 6),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomStart,
        backgroundColor: WidgetStatePropertyAll(
          isDark ? const Color(0xFF181E29) : Colors.white,
        ),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(10),
        shadowColor: WidgetStatePropertyAll(
          isDark ? const Color(0x80000000) : const Color(0x240F172A),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: isDark ? const Color(0xFF2A3446) : const Color(0xFFE2E8F0),
              width: 1,
            ),
          ),
        ),
      ),
      menuChildren: [
        ListenableBuilder(
          listenable: model,
          builder: (context, _) => _SessionDetails(
            data: model.data,
            timings: model.visibleTimings,
            peer: ffi.ffiModel.pi,
            connection: connection,
            isDirect: ffi.ffiModel.direct,
          ),
        ),
      ],
      builder: (context, controller, _) => Tooltip(
        message: translate('Network'),
        child: ListenableBuilder(
          listenable: model,
          builder: (context, _) {
            final isOpen = controller.isOpen;
            final latency = _rttMs(model.data);
            final dotColor =
                latency == null ? p.muted : _rttHealthDotColor(latency);
            final iconColor = isOpen ? p.primaryFg : p.label;
            final textColor = isOpen ? p.primaryFg : p.title;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: SizedBox(
                height: 22,
                child: TextButton(
                  style: ButtonStyle(
                    minimumSize: const WidgetStatePropertyAll(Size.zero),
                    padding: const WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 8),
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    overlayColor:
                        const WidgetStatePropertyAll(Colors.transparent),
                    backgroundColor: WidgetStateProperty.resolveWith((states) {
                      if (isOpen) {
                        return isDark
                            ? const Color(0x332563EB)
                            : const Color(0xFFEFF6FF);
                      }
                      if (states.contains(WidgetState.hovered) ||
                          states.contains(WidgetState.pressed)) {
                        return isDark
                            ? const Color(0xFF252E3F)
                            : const Color(0xFFEEF2F7);
                      }
                      return isDark
                          ? const Color(0xFF1A212E)
                          : const Color(0xFFF8FAFC);
                    }),
                    side: WidgetStateProperty.resolveWith((states) {
                      final Color borderColor;
                      if (isOpen) {
                        borderColor = isDark
                            ? const Color(0x663B82F6)
                            : const Color(0xFFBFDBFE);
                      } else if (states.contains(WidgetState.hovered) ||
                          states.contains(WidgetState.pressed)) {
                        borderColor = isDark
                            ? const Color(0xFF364257)
                            : const Color(0xFFCBD5E1);
                      } else {
                        borderColor = isDark
                            ? const Color(0xFF2A3446)
                            : const Color(0xFFE2E8F0);
                      }
                      return BorderSide(color: borderColor, width: 1);
                    }),
                    shape: WidgetStatePropertyAll(
                      RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                  onPressed: () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Icon(
                        Icons.speed_rounded,
                        size: 13.5,
                        color: iconColor,
                      ),
                      if (showLatency && latency != null) ...[
                        const SizedBox(width: 4),
                        Text('${latency.round()} ms',
                            style: TextStyle(
                                fontSize: 11.5,
                                color: textColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ])),
                        VerticalDivider(
                            width: 13,
                            indent: 5,
                            endIndent: 5,
                            color: p.strongBorder)
                      ],
                      if (showDuration) ...[
                        const SizedBox(width: 4),
                        Text(
                          formatDurationToTime(connectedDuration()),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: textColor,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SessionDetails extends StatelessWidget {
  final QualityMonitorData data;
  final Map<int, VideoTiming?> timings;
  final PeerInfo peer;
  final String connection;
  final bool? isDirect;

  const _SessionDetails({
    required this.data,
    required this.timings,
    required this.peer,
    required this.connection,
    required this.isDirect,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolution = peer
        .getCurDisplays()
        .map((display) => '${display.width} × ${display.height}')
        .join(' / ');
    final rtt = _rttMs(data);
    final Color rttBg;
    final Color rttBorder;
    final Color rttFg;
    if (rtt == null) {
      rttBg = isDark ? const Color(0xFF1E2634) : const Color(0xFFF1F5F9);
      rttBorder = isDark ? const Color(0xFF2D384B) : const Color(0xFFE2E8F0);
      rttFg = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    } else if (rtt < 60) {
      rttBg = isDark ? const Color(0x2410B981) : const Color(0xFFECFDF5);
      rttBorder = isDark ? const Color(0x4734D399) : const Color(0xFFA7F3D0);
      rttFg = isDark ? const Color(0xFF34D399) : const Color(0xFF059669);
    } else if (rtt < 150) {
      rttBg = isDark ? const Color(0x24F59E0B) : const Color(0xFFFFFBEB);
      rttBorder = isDark ? const Color(0x47FBBF24) : const Color(0xFFFDE68A);
      rttFg = isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);
    } else {
      rttBg = isDark ? const Color(0x24EF4444) : const Color(0xFFFEF2F2);
      rttBorder = isDark ? const Color(0x47F87171) : const Color(0xFFFECACA);
      rttFg = isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
    }

    final cardBg = isDark ? const Color(0xFF111620) : const Color(0xFFF8FAFC);
    final cardBorder =
        isDark ? const Color(0xFF222B3B) : const Color(0xFFEAEFF5);
    final hairlineColor =
        isDark ? const Color(0xFF1E2634) : const Color(0xFFEAEFF5);
    final codec = data.codecFormat?.trim();
    final fpsText = (data.fps == null || data.fps!.isEmpty) ? '—' : data.fps!;
    final speedText =
        (data.speed == null || data.speed!.isEmpty) ? '—' : data.speed!;
    final bitrateText =
        (data.targetBitrate == null || data.targetBitrate!.isEmpty)
            ? '—'
            : '${data.targetBitrate} kb/s';

    // MenuAnchor supplies the scroll view and primary controller.
    return SizedBox(
      width: 312,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0x293B82F6)
                        : const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    Icons.analytics_outlined,
                    size: 14.5,
                    color: isDark
                        ? const Color(0xFF60A5FA)
                        : const Color(0xFF2563EB),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    translate('Network'),
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: isDark
                          ? const Color(0xFFF1F5F9)
                          : const Color(0xFF0F172A),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: rttBg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: rttBorder, width: 1),
                  ),
                  child: Text(
                    'RTT ${data.rttLabel}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: rttFg,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _metricCard(
                  isDark: isDark,
                  bg: cardBg,
                  border: cardBorder,
                  label: translate('FPS'),
                  value: fpsText,
                  valueSize: 13.5,
                ),
                const SizedBox(width: 6),
                _metricCard(
                  isDark: isDark,
                  bg: cardBg,
                  border: cardBorder,
                  label: translate('Speed'),
                  value: speedText,
                  valueSize: 12.5,
                ),
                const SizedBox(width: 6),
                _metricCard(
                  isDark: isDark,
                  bg: cardBg,
                  border: cardBorder,
                  label: translate('Bitrate'),
                  value: bitrateText,
                  valueSize: 12.5,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: cardBorder, width: 1),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _customRow(
                    isDark: isDark,
                    label: translate('Connection'),
                    trailing: _connectionBadge(isDark, connection, isDirect),
                  ),
                  _customRow(
                    isDark: isDark,
                    label: translate('Codec'),
                    trailing: (codec != null && codec.isNotEmpty)
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0x293B82F6)
                                  : const Color(0xFFEFF6FF),
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: isDark
                                    ? const Color(0x4760A5FA)
                                    : const Color(0xFFBFDBFE),
                                width: 1,
                              ),
                            ),
                            child: Text(
                              codec.toUpperCase(),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.3,
                                color: isDark
                                    ? const Color(0xFF93C5FD)
                                    : const Color(0xFF1D4ED8),
                              ),
                            ),
                          )
                        : _valueText(isDark, null),
                  ),
                  _specRow(isDark, translate('Resolution'), resolution),
                  Divider(height: 10, thickness: 1, color: hairlineColor),
                  _specRow(isDark, translate('Platform'), peer.platform),
                  _specRow(isDark, translate('Version'), peer.version),
                ],
              ),
            ),
            if (timings.isNotEmpty) ...[
              const SizedBox(height: 8),
              _FrameDetails(timings: timings, sendWaitUs: data.sendWaitUs),
            ],
          ],
        ),
      ),
    );
  }

  Widget _metricCard({
    required bool isDark,
    required Color bg,
    required Color border,
    required String label,
    required String value,
    required double valueSize,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: border, width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
                color:
                    isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: 18,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: TextStyle(
                    fontSize: valueSize,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: isDark
                        ? const Color(0xFFF1F5F9)
                        : const Color(0xFF0F172A),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _connectionBadge(bool isDark, String text, bool? direct) {
    final display = text.isEmpty ? '—' : text;
    final bool isDirectConn = direct == true;
    final Color dotColor = isDirectConn
        ? (isDark ? const Color(0xFF34D399) : const Color(0xFF059669))
        : (isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B));
    final Color pillBg = isDirectConn
        ? (isDark ? const Color(0x1F10B981) : const Color(0xFFECFDF5))
        : (isDark ? const Color(0xFF1E2634) : const Color(0xFFF1F5F9));
    final Color pillFg = isDirectConn
        ? (isDark ? const Color(0xFF6EE7B7) : const Color(0xFF047857))
        : (isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5.5,
            height: 5.5,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              display,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: pillFg,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _valueText(bool isDark, String? value) {
    return Text(
      value == null || value.isEmpty ? '—' : value,
      textAlign: TextAlign.right,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B),
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _specRow(bool isDark, String label, String? value) {
    return _customRow(
      isDark: isDark,
      label: label,
      trailing: _valueText(isDark, value),
    );
  }

  Widget _customRow({
    required bool isDark,
    required String label,
    required Widget trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: trailing,
            ),
          ),
        ],
      ),
    );
  }
}

class _FrameDetails extends StatefulWidget {
  final Map<int, VideoTiming?> timings;
  final int? sendWaitUs;

  const _FrameDetails({required this.timings, required this.sendWaitUs});

  @override
  State<_FrameDetails> createState() => _FrameDetailsState();
}

class _FrameDetailsState extends State<_FrameDetails> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mutedColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final valueColor =
        isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B);
    final cardBg = isDark ? const Color(0xFF111620) : const Color(0xFFF8FAFC);
    final cardBorder =
        isDark ? const Color(0xFF222B3B) : const Color(0xFFEAEFF5);
    final hairlineColor =
        isDark ? const Color(0xFF1E2634) : const Color(0xFFEAEFF5);

    Widget metric(String label, int? micros) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    translate(label),
                    style: TextStyle(
                      fontSize: 11,
                      color: mutedColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  VideoTiming.ms(micros),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: valueColor,
                  ),
                ),
              ],
            ),
          ),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(7),
            hoverColor:
                isDark ? const Color(0xFF1E2634) : const Color(0xFFF1F5F9),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.timelapse_rounded,
                    size: 13.5,
                    color: mutedColor,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${translate("Frame timing")} · ms',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isDark
                            ? const Color(0xFFCBD5E1)
                            : const Color(0xFF334155),
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 16,
                      color: mutedColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_expanded)
          for (final display in widget.timings.entries)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: cardBorder, width: 1),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '#${display.key + 1}  ${display.value?.path ?? translate("Idle")}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: valueColor,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (display.value != null)
                        Text(
                          '${translate("Skipped")} ${display.value!.skipped}',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: display.value!.skipped > 0
                                ? (isDark
                                    ? const Color(0xFFFBBF24)
                                    : const Color(0xFFD97706))
                                : mutedColor,
                          ),
                        ),
                    ],
                  ),
                  Divider(height: 10, thickness: 1, color: hairlineColor),
                  Row(
                    children: [
                      metric('Capture and prep', display.value?.capture),
                      const SizedBox(width: 12),
                      metric('Encode', display.value?.encode),
                    ],
                  ),
                  Row(
                    children: [
                      metric(
                        'Send queue',
                        display.value == null ? null : widget.sendWaitUs,
                      ),
                      const SizedBox(width: 12),
                      metric('Receive queue', display.value?.queue),
                    ],
                  ),
                  Row(
                    children: [
                      metric('Decode', display.value?.decode),
                      const SizedBox(width: 12),
                      metric('Submit', display.value?.submit),
                    ],
                  ),
                ],
              ),
            ),
      ],
    );
  }
}
