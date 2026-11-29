import 'dart:convert';
import 'dart:typed_data';

import 'package:bili_api/bili_api.dart';
import 'package:test/test.dart';

const _masterPlaylist = '''
#EXTM3U
#EXT-X-CONTENT-STEERING:SERVER-URI="reserved",PATHWAY-ID="https://cn-sdqd-cu-01-11.bilivideo.com",BILI-PATHWAY-PRIORITY="https://cn-sdqd-cu-01-11.bilivideo.com,https://d1--cn-gotcha209b.bilivideo.com"
#EXT-X-STREAM-INF:BANDWIDTH=10415892,RESOLUTION=1920x1080,CODECS="avc1.64002a,avc1.64002a",BILI-ORDER=0,BILI-DISPLAY="原画真彩",BILI-QN=25000,PATHWAY-ID="https://cn-sdqd-cu-01-11.bilivideo.com",BILI-STREAM="live_103128201_64134939"
https://cn-sdqd-cu-01-11.bilivideo.com/live-bvc/1/live_x/index.m3u8?qn=25000&sign=a
#EXT-X-STREAM-INF:BANDWIDTH=10415892,RESOLUTION=1920x1080,CODECS="avc1.64002a,avc1.64002a",BILI-ORDER=0,BILI-DISPLAY="原画真彩",BILI-QN=25000,PATHWAY-ID="https://d1--cn-gotcha209b.bilivideo.com",BILI-STREAM="live_103128201_64134939"
https://d1--cn-gotcha209b.bilivideo.com/live-bvc/1/live_x/index.m3u8?qn=25000&sign=b
#EXT-X-STREAM-INF:BANDWIDTH=5102072,RESOLUTION=1920x1080,CODECS="avc1.640032,avc1.640032",BILI-ORDER=1,BILI-DISPLAY="原画",BILI-QN=10000,PATHWAY-ID="https://cn-gddg-cu-01-43.bilivideo.com"
https://cn-gddg-cu-01-43.bilivideo.com/live-bvc/2/live_x_bluray/index.m3u8?qn=10000&sign=c
''';

void main() {
  test('master playlist keeps qn, display name and codec', () {
    final variants = parseLiveMasterPlaylist(_masterPlaylist);
    expect(variants.length, 3);
    expect(variants.first.quality, 25000);
    expect(variants.first.displayName, '原画真彩');
    expect(variants.first.width, 1920);
    expect(variants.first.height, 1080);
    expect(variants.first.bandwidth, 10415892);
    expect(variants.first.videoCodec, 'avc1.64002a');
    expect(variants.first.isOriginCdn, isFalse);
    expect(variants[1].isOriginCdn, isTrue);
    expect(variants.last.quality, 10000);
  });

  test(
    'only the requested untranscoded quality is returned, origin CDN first',
    () {
      final selected = selectLiveOriginVariants(
        parseLiveMasterPlaylist(_masterPlaylist),
      );
      expect(selected.length, 2);
      expect(selected.every((variant) => variant.quality == 25000), isTrue);
      expect(selected.first.host, 'd1--cn-gotcha209b.bilivideo.com');
      expect(selected.last.host, 'cn-sdqd-cu-01-11.bilivideo.com');
    },
  );

  test('a transcoded-only room yields no origin variant', () {
    final transcodedOnly = _masterPlaylist
        .split('\n')
        .where((line) => !line.contains('BILI-QN=25000'))
        .join('\n');
    expect(
      selectLiveOriginVariants(parseLiveMasterPlaylist(transcodedOnly)),
      isEmpty,
    );
  });

  test('unsafe or non-playlist URLs are rejected', () {
    const text = '''
#EXTM3U
#EXT-X-STREAM-INF:BILI-QN=25000,CODECS="avc1.64002a",BANDWIDTH=100
http://d1--cn-gotcha1.bilivideo.com/live/index.m3u8
#EXT-X-STREAM-INF:BILI-QN=25000,CODECS="avc1.64002a",BANDWIDTH=100
https://evil.example.com/live/index.m3u8
#EXT-X-STREAM-INF:BILI-QN=25000,CODECS="avc1.64002a",BANDWIDTH=100
https://d1--cn-gotcha1.bilivideo.com/live/index.ts
#EXT-X-STREAM-INF:BILI-QN=25000,CODECS="avc1.64002a",BANDWIDTH=100
https://d1--cn-gotcha1.bilivideo.com/live/index.m3u8
''';
    final variants = parseLiveMasterPlaylist(text);
    expect(variants.length, 1);
    expect(variants.single.host, 'd1--cn-gotcha1.bilivideo.com');
  });

  test('client asks for the room id and qn only, then orders lines', () async {
    final transport = _TextTransport(_masterPlaylist);
    final api = BiliApiClient(transport: transport, prepareWebRequests: false);
    addTearDown(api.close);
    final origin = await LiveClient(api).getOriginStream('24158116');
    expect(transport.request?.host, 'api.live.bilibili.com');
    expect(transport.request?.path, '/xlive/play-gateway/master/url');
    expect(transport.request?.queryParameters, {
      'cid': '24158116',
      'qn': '25000',
    });
    expect(origin?.quality, 25000);
    expect(origin?.qualityLabel, '臻彩原画');
    expect(origin?.codec, 'avc1.64002a');
    expect(origin?.urls.first.host, 'd1--cn-gotcha209b.bilivideo.com');
    expect(origin?.urls.length, 2);
  });

  test('client reports no origin stream for a transcoded-only room', () async {
    final transport = _TextTransport('''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=5102072,RESOLUTION=1920x1080,CODECS="avc1.640032",BILI-QN=10000
https://cn-gddg-cu-01-43.bilivideo.com/live-bvc/2/live_x_bluray/index.m3u8?qn=10000
''');
    final api = BiliApiClient(transport: transport, prepareWebRequests: false);
    addTearDown(api.close);
    expect(await LiveClient(api).getOriginStream('24158116'), isNull);
  });

  test(
    'an unusable answer is retried before reporting no origin stream',
    () async {
      final transport = _SequenceTransport(['', _masterPlaylist]);
      final api = BiliApiClient(
        transport: transport,
        prepareWebRequests: false,
      );
      addTearDown(api.close);
      final origin = await LiveClient(api).getOriginStream('24158116');
      expect(transport.calls, 2);
      expect(origin?.quality, 25000);
      expect(origin?.qualityLabel, '臻彩原画');
    },
  );

  test('the push name unlocks the untranscoded variant', () async {
    final transport = _TextTransport(_masterPlaylist);
    final api = BiliApiClient(transport: transport, prepareWebRequests: false);
    addTearDown(api.close);
    await LiveClient(
      api,
    ).getOriginStream('923833', streamName: 'live_kmllu_SPUqEsu_taw5');
    expect(transport.request?.queryParameters, {
      'cid': '923833',
      'qn': '25000',
      'stream_name': 'live_kmllu_SPUqEsu_taw5',
    });
  });
}

/// Returns one body per request, repeating the last one afterwards.
final class _SequenceTransport implements ApiTransport {
  _SequenceTransport(this.bodies);
  final List<String> bodies;
  int calls = 0;

  @override
  Future<ApiHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    ApiCancellation? cancellation,
  }) async {
    final body = bodies[calls < bodies.length ? calls : bodies.length - 1];
    calls++;
    return ApiHttpResponse(
      200,
      Uint8List.fromList(utf8.encode(body)),
      const {},
    );
  }
}

final class _TextTransport implements ApiTransport {
  _TextTransport(this.body);
  final String body;
  Uri? request;

  @override
  Future<ApiHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    ApiCancellation? cancellation,
  }) async {
    request = uri;
    return ApiHttpResponse(
      200,
      Uint8List.fromList(utf8.encode(body)),
      const {},
    );
  }
}
