/// Parsed variants from a Bilibili live HLS master playlist.
///
/// `xlive/play-gateway/master/url` answers with
/// `application/vnd.apple.mpegurl` instead of the JSON envelope used by
/// `getRoomPlayInfo`, so the playlist has to be read here before any URL
/// reaches the player.
final class ApiLivePlaylistVariant {
  const ApiLivePlaylistVariant({
    required this.url,
    required this.host,
    required this.quality,
    required this.width,
    required this.height,
    required this.bandwidth,
    required this.displayName,
    required this.codecs,
  });

  /// Signed, short-lived CDN URL. Do not persist or log this value.
  final Uri url;
  final String host;
  final int quality;
  final int width;
  final int height;
  final int bandwidth;
  final String displayName;

  /// Raw `CODECS` attribute, for example `avc1.64002a,mp4a.40.2`.
  final String codecs;

  /// Bilibili names its own origin CDN this way; it is the lowest-latency
  /// pathway observed for untranscoded pushes.
  bool get isOriginCdn => host.startsWith('d1--cn-gotcha');

  String get videoCodec {
    final first = codecs.split(',').first.trim();
    return first;
  }
}

// Only these suffixes may reach the player: the playlist is remote input.
const _allowedManifestHostSuffixes = <String>[
  'bilivideo.com',
  'bilivideo.cn',
  'bilibili.com',
  'hdslb.com',
];

/// Parses `#EXT-X-STREAM-INF` blocks. Unknown tags are ignored, so content
/// steering and Bilibili-specific attributes do not affect the result.
List<ApiLivePlaylistVariant> parseLiveMasterPlaylist(
  String text, {
  int maxVariants = 64,
}) {
  final lines = text.split('\n');
  final variants = <ApiLivePlaylistVariant>[];
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
    if (variants.length >= maxVariants) break;
    String? target;
    for (var next = index + 1; next < lines.length; next++) {
      final candidate = lines[next].trim();
      if (candidate.isEmpty) continue;
      if (candidate.startsWith('#')) continue;
      target = candidate;
      index = next;
      break;
    }
    if (target == null) continue;
    final url = Uri.tryParse(target);
    if (url == null || !_isAllowedManifestUri(url)) continue;
    variants.add(
      ApiLivePlaylistVariant(
        url: url,
        host: url.host,
        quality: _qualityOf(line),
        width: _resolutionOf(line).$1,
        height: _resolutionOf(line).$2,
        bandwidth: _bandwidthOf(line),
        displayName: _quotedAttribute(line, 'BILI-DISPLAY') ?? '',
        codecs: _quotedAttribute(line, 'CODECS') ?? '',
      ),
    );
  }
  return List.unmodifiable(variants);
}

/// Returns the variants for [quality] only. An untranscoded push is the only
/// source of qn 25000, so an empty result means the room has no such stream and
/// the extra option must not be offered.
///
/// Ordering puts the origin CDN first, then the highest bitrate, because the
/// player uses index 0 as the default line.
List<ApiLivePlaylistVariant> selectLiveOriginVariants(
  List<ApiLivePlaylistVariant> variants, {
  int quality = 25000,
  int maxLines = 8,
}) {
  final matched = variants.where((variant) => variant.quality == quality);
  if (matched.isEmpty) return const [];
  final seen = <String>{};
  final selected = <ApiLivePlaylistVariant>[];
  for (final variant in matched) {
    if (!seen.add(variant.url.toString())) continue;
    if (selected.length >= maxLines) break;
    selected.add(variant);
  }
  selected.sort((a, b) {
    if (a.isOriginCdn != b.isOriginCdn) return a.isOriginCdn ? -1 : 1;
    final bitrate = b.bandwidth.compareTo(a.bandwidth);
    if (bitrate != 0) return bitrate;
    return b.width * b.height - a.width * a.height;
  });
  return List.unmodifiable(selected);
}

bool _isAllowedManifestUri(Uri uri) {
  if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || uri.port != 443) {
    return false;
  }
  if (!uri.path.toLowerCase().endsWith('.m3u8')) return false;
  final host = uri.host.toLowerCase();
  return _allowedManifestHostSuffixes.any(
    (suffix) => host == suffix || host.endsWith('.$suffix'),
  );
}

int _qualityOf(String line) {
  final match = RegExp(r'BILI-QN=(\d{1,8})').firstMatch(line);
  return int.tryParse(match?.group(1) ?? '') ?? 0;
}

int _bandwidthOf(String line) {
  final match = RegExp(r'BANDWIDTH=(\d{1,12})').firstMatch(line);
  return int.tryParse(match?.group(1) ?? '') ?? 0;
}

(int, int) _resolutionOf(String line) {
  final match = RegExp(r'RESOLUTION=(\d{1,5})x(\d{1,5})').firstMatch(line);
  if (match == null) return (0, 0);
  return (
    int.tryParse(match.group(1)!) ?? 0,
    int.tryParse(match.group(2)!) ?? 0,
  );
}

String? _quotedAttribute(String line, String name) {
  final match = RegExp('$name="([^"]*)"').firstMatch(line);
  final value = match?.group(1)?.trim();
  return value == null || value.isEmpty ? null : value;
}
