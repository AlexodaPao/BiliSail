import 'dart:convert';
import 'dart:typed_data';

import 'package:bili_api/bili_api.dart';
import 'package:bilisail/core/network/api_requests.dart';
import 'package:bilisail/domain/request_cancellation.dart';
import 'package:bilisail/domain/media_cdn.dart';
import 'package:bilisail/features/playback/data/api_content_playback_repository.dart';
import 'package:bilisail/features/playback/domain/content_playback.dart';
import 'package:bilisail/features/playback/domain/playback_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (protocol, format, codec) in [
    ('http_stream', 'flv', 'avc'),
    ('http_hls', 'fmp4', 'hevc'),
    ('http_hls', 'ts', 'av1'),
  ]) {
    test(
      'selects and retains live combination $protocol/$format/$codec',
      () async {
        final requests = ApiRequests();
        final api = BiliApiClient(
          transport: _Transport(),
          sessionProvider: requests,
        );
        addTearDown(api.close);
        final repository = ApiContentPlaybackRepository(
          PgcClient(api),
          LiveClient(api),
          requests,
        );
        final preference = LiveStreamPreference(
          protocol: protocol,
          format: format,
          codec: codec,
        );
        final media = await repository.resolveLive(
          const LivePlaybackTarget('8'),
          quality: 400,
          preference: preference,
          cancellation: RequestCancellation(),
        );
        expect(media.liveStream, preference);
        expect(media.video.codec, codec);
        expect(media.liveStreams.length, 5);
        expect(
          media.kind,
          format == 'flv'
              ? PlaybackMediaKind.liveFlv
              : PlaybackMediaKind.liveHls,
        );
        final fallback = await repository.resolveLive(
          const LivePlaybackTarget('8'),
          quality: 400,
          preference: const LiveStreamPreference(
            protocol: 'http_stream',
            format: 'flv',
            codec: 'av1',
          ),
          cancellation: RequestCancellation(),
        );
        expect(fallback.liveStream?.format, 'flv');
        expect(fallback.liveStream?.codec, 'hevc');
      },
    );
  }
  test(
    'unavailable HLS preference keeps the deepest available match',
    () async {
      final requests = ApiRequests();
      final api = BiliApiClient(
        transport: _Transport(),
        sessionProvider: requests,
      );
      addTearDown(api.close);
      final repository = ApiContentPlaybackRepository(
        PgcClient(api),
        LiveClient(api),
        requests,
      );
      for (final (format, codec) in [('fmp4', 'av1'), ('absent', 'hevc')]) {
        final media = await repository.resolveLive(
          const LivePlaybackTarget('8'),
          quality: 400,
          preference: LiveStreamPreference(
            protocol: 'http_hls',
            format: format,
            codec: codec,
          ),
          cancellation: RequestCancellation(),
        );
        expect(media.liveStream?.protocol, 'http_hls');
        expect(media.liveStream?.format, format == 'fmp4' ? 'fmp4' : 'ts');
        expect(media.video.codec, format == 'fmp4' ? 'avc' : 'av1');
      }
    },
  );
  for (final (quality, hlsFirst) in [(0, false), (400, true), (10000, false)]) {
    test(
      'automatic live playback follows server stream and line order: qn=$quality hlsFirst=$hlsFirst',
      () async {
        final transport = _Transport(hlsFirst: hlsFirst);
        final requests = ApiRequests();
        final api = BiliApiClient(
          transport: transport,
          sessionProvider: requests,
        );
        addTearDown(api.close);
        final repository = ApiContentPlaybackRepository(
          PgcClient(api),
          LiveClient(api),
          requests,
          cdnPreference: () async => MediaCdnPreference.tencent,
        );
        final media = await repository.resolve(
          const LivePlaybackTarget('8'),
          quality: quality,
          cancellation: RequestCancellation(),
        );
        expect(transport.request?.queryParameters['qn'], '$quality');
        expect(media.liveStreams.first.preference, media.liveStream);
        expect(media.liveStream?.format, hlsFirst ? 'ts' : 'flv');
        expect(
          media.kind,
          hlsFirst ? PlaybackMediaKind.liveHls : PlaybackMediaKind.liveFlv,
        );
        expect(media.video.codec, hlsFirst ? 'av1' : 'hevc');
        expect(media.quality, quality == 0 ? 250 : quality);
        expect(media.qualities, [if (!hlsFirst) 20000, 10000, 400, 250]);
        expect(media.qualityLabels[400], '1080P 蓝光');
        expect(media.video.urls.map((uri) => uri.host), [
          'primary.example',
          'backup.example',
        ]);
        expect(media.video.urls.last.queryParameters['sign'], 'backup');
        expect(media.headers['Referer'], 'https://www.bilibili.com');
        expect(media.headers['User-Agent'], contains('Version/15.2 Safari/'));
        expect(media.audio, isNull);
        expect(media.duration, Duration.zero);
      },
    );
  }

  test(
    'untranscoded origin quality is offered and selected by quality',
    () async {
      final transport = _Transport(originPlaylist: true);
      final requests = ApiRequests();
      final api = BiliApiClient(
        transport: transport,
        sessionProvider: requests,
      );
      addTearDown(api.close);
      final repository = ApiContentPlaybackRepository(
        PgcClient(api),
        LiveClient(api),
        requests,
      );

      final offered = await repository.resolveLive(
        const LivePlaybackTarget('8'),
        quality: 10000,
        preference: LiveStreamPreference.automatic,
        cancellation: RequestCancellation(),
      );
    expect(
      offered.liveStreams.any((stream) => stream.quality == 25000),
      isTrue,
    );
    expect(offered.qualityLabels[25000], '未转码原画');
      // Automatic playback keeps the transcoded line the service lists first.
      expect(offered.quality, 10000);

      final origin = await repository.resolveLive(
        const LivePlaybackTarget('8'),
        quality: 25000,
        preference: LiveStreamPreference.automatic,
        cancellation: RequestCancellation(),
      );
      expect(origin.quality, 25000);
      expect(origin.kind, PlaybackMediaKind.liveHls);
      expect(origin.liveStream?.protocol, 'http_hls');
      expect(origin.liveStream?.format, 'fmp4');
      expect(origin.video.codec, 'avc1.64002a');
      expect(origin.video.urls.first.host, 'd1--cn-gotcha209b.bilivideo.com');
      expect(origin.video.urls.length, 2);
      // The menu still offers every quality after switching to the origin line.
      expect(origin.qualities, containsAll(<int>[25000, 10000, 400]));
    },
  );
}

const _originMasterPlaylist = '''
#EXTM3U
#EXT-X-CONTENT-STEERING:SERVER-URI="reserved",PATHWAY-ID="https://cn-sdqd-cu-01-11.bilivideo.com",BILI-PATHWAY-PRIORITY="https://cn-sdqd-cu-01-11.bilivideo.com,https://d1--cn-gotcha209b.bilivideo.com"
#EXT-X-STREAM-INF:BANDWIDTH=10415892,RESOLUTION=1920x1080,CODECS="avc1.64002a,avc1.64002a",BILI-ORDER=0,BILI-DISPLAY="原画真彩",BILI-QN=25000,PATHWAY-ID="https://cn-sdqd-cu-01-11.bilivideo.com"
https://cn-sdqd-cu-01-11.bilivideo.com/live-bvc/1/live_x/index.m3u8?qn=25000&sign=a
#EXT-X-STREAM-INF:BANDWIDTH=10415892,RESOLUTION=1920x1080,CODECS="avc1.64002a,avc1.64002a",BILI-ORDER=0,BILI-DISPLAY="原画真彩",BILI-QN=25000,PATHWAY-ID="https://d1--cn-gotcha209b.bilivideo.com"
https://d1--cn-gotcha209b.bilivideo.com/live-bvc/1/live_x/index.m3u8?qn=25000&sign=b
#EXT-X-STREAM-INF:BANDWIDTH=5102072,RESOLUTION=1920x1080,CODECS="avc1.640032,avc1.640032",BILI-ORDER=1,BILI-DISPLAY="原画",BILI-QN=10000,PATHWAY-ID="https://d1--cn-gotcha209b.bilivideo.com"
https://d1--cn-gotcha209b.bilivideo.com/live-bvc/2/live_x_bluray/index.m3u8?qn=10000&sign=c
''';

final class _Transport implements ApiTransport {
  _Transport({this.hlsFirst = false, this.originPlaylist = false});

  final bool hlsFirst;

  /// When true the play gateway answers like the real service: an HLS master
  /// playlist carrying the untranscoded qn 25000 variant on two CDNs.
  final bool originPlaylist;
  Uri? request;
  @override
  Future<ApiHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    ApiCancellation? cancellation,
  }) async {
    if (uri.path == '/x/web-interface/nav') {
      return ApiHttpResponse(
        200,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'code': 0,
              'data': {
                'wbi_img': {
                  'img_url': 'https://i0.hdslb.com/bfs/wbi/${'a' * 32}.png',
                  'sub_url': 'https://i0.hdslb.com/bfs/wbi/${'b' * 32}.png',
                },
              },
            }),
          ),
        ),
        const {},
      );
    }
    if (uri.path == '/xlive/play-gateway/master/url') {
      return ApiHttpResponse(
        200,
        Uint8List.fromList(
          utf8.encode(originPlaylist ? _originMasterPlaylist : '#EXTM3U\n'),
        ),
        const {},
      );
    }
    request = uri;
    final requested = int.parse(uri.queryParameters['qn'] ?? '0');
    Map<String, Object?> codec(String name, List<int> qualities) => {
      'codec_name': name,
      'current_qn': requested == 0
          ? 250
          : (requested > 10000 ? 10000 : requested),
      'accept_qn': qualities,
      'base_url': '/live.m3u8?',
      'url_info': [
        {'host': 'https://primary.example', 'extra': 'sign=primary'},
        {'host': 'https://backup.example', 'extra': 'sign=backup'},
      ],
    };
    final flv = {
      'protocol_name': 'http_stream',
      'format': [
        {
          'format_name': 'flv',
          'codec': [
            codec('unknown', [400]),
            codec('hevc', [20000, 10000, 400, 250]),
            codec('avc', [10000, 400, 250]),
          ],
        },
      ],
    };
    final data = {
      'room_id': 8,
      'live_status': 1,
      'playurl_info': {
        'playurl': {
          'g_qn_desc': [
            {'qn': 250, 'desc': '超清'},
            {
              'qn': 400,
              'desc': '蓝光',
              'media_base_desc': {
                'detail_desc': {'desc': '1080P 蓝光'},
              },
            },
            {'qn': 10000, 'desc': '原画'},
            {'qn': 20000, 'desc': '4K'},
          ],
          'stream': [
            if (!hlsFirst) flv,
            {
              'protocol_name': 'http_hls',
              'format': [
                {
                  'format_name': 'ts',
                  'codec': [
                    codec('av1', [10000, 400, 250]),
                  ],
                },
                {
                  'format_name': 'fmp4',
                  'codec': [
                    codec('avc', [10000, 400, 250]),
                    codec('hevc', [20000, 10000, 400, 250]),
                  ],
                },
              ],
            },
            if (hlsFirst) flv,
          ],
        },
      },
    };
    return ApiHttpResponse(
      200,
      Uint8List.fromList(utf8.encode(jsonEncode({'code': 0, 'data': data}))),
      const {},
    );
  }
}
