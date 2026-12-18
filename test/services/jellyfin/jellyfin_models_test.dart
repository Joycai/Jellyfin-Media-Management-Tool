import 'package:flutter_test/flutter_test.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';

void main() {
  test('tick and duration helpers convert accurately', () {
    const dur = Duration(hours: 1, minutes: 23, seconds: 45);
    final ticks = durationToTicks(dur);
    expect(ticks, dur.inSeconds * jellyfinTicksPerSecond);
    expect(ticksToDuration(ticks), dur);
    expect(formatPlaybackDuration(dur), '1:23:45');
    expect(
      formatPlaybackDuration(const Duration(minutes: 4, seconds: 9)),
      '4:09',
    );
  });

  test('JellyfinMediaStream distinguishes text vs bitmap subtitle codecs', () {
    const srt = JellyfinMediaStream(
      index: 2,
      type: JellyfinStreamType.subtitle,
      codec: 'subrip',
    );
    const ass = JellyfinMediaStream(
      index: 3,
      type: JellyfinStreamType.subtitle,
      codec: 'ass',
    );
    const pgs = JellyfinMediaStream(
      index: 4,
      type: JellyfinStreamType.subtitle,
      codec: 'PGSSUB',
    );
    const vobsub = JellyfinMediaStream(
      index: 5,
      type: JellyfinStreamType.subtitle,
      codec: 'dvdsub',
      deliveryMethod: 'Encode',
    );

    expect(srt.isTextSubtitleStream, isTrue);
    expect(srt.isBitmapSubtitleStream, isFalse);
    expect(srt.externalSubtitleFormat, 'vtt');

    expect(ass.isTextSubtitleStream, isTrue);
    expect(ass.externalSubtitleFormat, 'ass');

    expect(pgs.isBitmapSubtitleStream, isTrue);
    expect(pgs.isTextSubtitleStream, isFalse);
    expect(vobsub.isBitmapSubtitleStream, isTrue);
  });

  test('JellyfinItem parses episode codes, resume fraction, and sources', () {
    final item = JellyfinItem.fromJson({
      'Id': 'ep-1',
      'Name': 'Arrival',
      'Type': 'Episode',
      'SeriesId': 'series-1',
      'SeriesName': 'Andor',
      'ParentIndexNumber': 1,
      'IndexNumber': 4,
      'RunTimeTicks': 3000 * jellyfinTicksPerSecond,
      'PartCount': 2,
      'UserData': {
        'PlaybackPositionTicks': 1500 * jellyfinTicksPerSecond,
        'PlayedPercentage': 50.0,
        'Played': false,
        'IsFavorite': true,
      },
      'MediaSources': [
        {
          'Id': 'src-4k',
          'Name': '4K HDR',
          'Container': 'mkv',
          'DefaultAudioStreamIndex': 1,
          'MediaStreams': [
            {
              'Index': 0,
              'Type': 'Video',
              'Codec': 'hevc',
              'Width': 3840,
              'Height': 2160,
              'VideoRangeType': 'HDR10',
            },
            {
              'Index': 1,
              'Type': 'Audio',
              'Codec': 'truehd',
              'Language': 'eng',
              'ChannelLayout': '7.1',
              'IsDefault': true,
            },
          ],
        },
      ],
    });

    expect(item.isEpisode, isTrue);
    expect(item.episodeCode, 'S01·E04');
    expect(item.resumeFraction, closeTo(0.5, 0.001));
    expect(item.partCount, 2);
    expect(item.userData.isFavorite, isTrue);
    expect(item.mediaSources.single.primaryVideo?.resolutionLabel, '4K');
    expect(item.mediaSources.single.primaryAudio?.codec, 'truehd');
  });

  test(
    'JellyfinDecodeMode wire parsing and JellyfinPlaybackPrefs round-trip',
    () {
      expect(JellyfinDecodeMode.fromWire('auto'), JellyfinDecodeMode.auto);
      expect(
        JellyfinDecodeMode.fromWire('localHardware'),
        JellyfinDecodeMode.localHardware,
      );
      expect(
        JellyfinDecodeMode.fromWire('serverTranscode'),
        JellyfinDecodeMode.serverTranscode,
      );
      expect(JellyfinDecodeMode.fromWire('unknown'), JellyfinDecodeMode.auto);
      expect(JellyfinDecodeMode.fromWire(null), JellyfinDecodeMode.auto);

      const defaults = JellyfinPlaybackPrefs();
      expect(defaults.decodeMode, JellyfinDecodeMode.auto);

      final encoded = defaults
          .copyWith(
            decodeMode: JellyfinDecodeMode.serverTranscode,
            maxStreamingBitrate: 8000000,
          )
          .toJson();
      final restored = JellyfinPlaybackPrefs.fromJson(encoded);
      expect(restored.decodeMode, JellyfinDecodeMode.serverTranscode);
      expect(restored.maxStreamingBitrate, 8000000);
    },
  );
}
