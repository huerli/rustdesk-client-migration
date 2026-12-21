import 'dart:convert';

/// Measurements for a single display, from one quality-monitor interval.
/// The connection-wide send queue and RTT arrive on a separate probe.
class VideoTiming {
  final int? capture;
  final int? encode;
  final int queue;
  final int decode;
  final int? submit;
  final int skipped;
  final String path;

  VideoTiming._(Map<String, dynamic> sample)
      : capture = sample['capture_us'] as int?,
        encode = sample['encode_us'] as int?,
        queue = sample['queue_us'] as int,
        decode = sample['decode_us'] as int,
        submit = sample['submit_us'] as int?,
        skipped = sample['skipped'] as int,
        path = sample['texture'] == true ? 'VRAM' : 'RAM';

  static Map<int, VideoTiming> parse(String raw) {
    final samples = jsonDecode(raw) as Map<String, dynamic>;
    return {
      for (final entry in samples.entries)
        int.parse(entry.key):
            VideoTiming._(entry.value as Map<String, dynamic>),
    };
  }

  static String ms(int? us) {
    if (us == null) return '—';
    if (us < 100) return '<0.1';
    return (us / 1000).toStringAsFixed(1);
  }
}
