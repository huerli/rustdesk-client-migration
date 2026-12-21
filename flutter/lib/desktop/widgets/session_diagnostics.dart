import 'package:flutter/material.dart';

import '../../common.dart';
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
    return MenuAnchor(
      consumeOutsideTap: true,
      crossAxisUnconstrained: false,
      alignmentOffset: const Offset(0, 3),
      style: const MenuStyle(
        alignment: AlignmentDirectional.bottomStart,
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
      ),
      menuChildren: [
        ListenableBuilder(
          listenable: model,
          builder: (context, _) => _SessionDetails(
            data: model.data,
            timings: model.visibleTimings,
            peer: ffi.ffiModel.pi,
            connection: connection,
          ),
        ),
      ],
      builder: (context, controller, _) => Tooltip(
        message: translate('Network'),
        child: TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(28, 24),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.network_check, size: 16),
              if (showDuration) ...[
                const SizedBox(width: 4),
                ListenableBuilder(
                  listenable: model,
                  builder: (context, _) => Text(
                    formatDurationToTime(connectedDuration()),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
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

  const _SessionDetails({
    required this.data,
    required this.timings,
    required this.peer,
    required this.connection,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final resolution = peer
        .getCurDisplays()
        .map((display) => '${display.width} × ${display.height}')
        .join(' / ');
    // MenuAnchor supplies the scroll view and primary controller.
    return SizedBox(
      width: 286,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.network_check,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(translate('Network'),
                      style: theme.textTheme.titleSmall),
                ),
                Text('RTT ${data.rttLabel}',
                    style: theme.textTheme.titleSmall),
              ],
            ),
            const Divider(),
            _row(context, translate('FPS'), data.fps),
            _row(context, translate('Speed'), data.speed),
            _row(
                context,
                translate('Bitrate'),
                data.targetBitrate == null
                    ? null
                    : '${data.targetBitrate} kb/s'),
            const Divider(),
            _row(context, translate('Connection'), connection),
            _row(context, translate('Version'), peer.version),
            _row(context, translate('Platform'), peer.platform),
            const Divider(),
            _row(context, translate('Codec'), data.codecFormat),
            _row(context, translate('Resolution'), resolution),
            if (timings.isNotEmpty) ...[
              const Divider(),
              _FrameDetails(timings: timings, sendWaitUs: data.sendWaitUs),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, String? value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(label,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: Text(value == null || value.isEmpty ? '—' : value,
                style: theme.textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}

class _FrameDetails extends StatelessWidget {
  final Map<int, VideoTiming?> timings;
  final int? sendWaitUs;

  const _FrameDetails({required this.timings, required this.sendWaitUs});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall
        ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    Widget metric(String label, int? micros) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              Expanded(
                child: Text(translate(label),
                    style: style?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant)),
              ),
              const SizedBox(width: 3),
              Text(VideoTiming.ms(micros), style: style),
            ]),
          ),
        );

    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 6),
      dense: true,
      title: Text('${translate("Frame timing")} · ms',
          style: theme.textTheme.labelMedium),
      children: [
        for (final display in timings.entries) ...[
          Row(children: [
            Expanded(
              child: Text(
                  '#${display.key + 1}  ${display.value?.path ?? translate("Idle")}',
                  style: theme.textTheme.labelMedium),
            ),
            if (display.value != null)
              Text('${translate("Skipped")} ${display.value!.skipped}',
                  style: style?.copyWith(
                      color: display.value!.skipped > 0
                          ? theme.colorScheme.tertiary
                          : theme.colorScheme.onSurfaceVariant)),
          ]),
          Row(children: [
            metric('Capture and prep', display.value?.capture),
            const SizedBox(width: 14),
            metric('Encode', display.value?.encode),
          ]),
          Row(children: [
            metric('Send queue', display.value == null ? null : sendWaitUs),
            const SizedBox(width: 14),
            metric('Receive queue', display.value?.queue),
          ]),
          Row(children: [
            metric('Decode', display.value?.decode),
            const SizedBox(width: 14),
            metric('Submit', display.value?.submit),
          ]),
        ],
        const SizedBox(height: 4),
        Text(translate('frame_timing_note'),
            style: style?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ],
    );
  }
}
