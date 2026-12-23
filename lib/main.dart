import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'app/app_controller.dart';
import 'core/app/music_service.dart';
import 'core/playback/audio_player_adapter.dart';
import 'core/playback/music_audio_handler.dart';
import 'core/playback/playback_controller.dart';
import 'ui/file_actions.dart';
import 'ui/music_app.dart';

String? _bundledLibmpvPath() {
  if (!Platform.isLinux) return null;
  final exeDir = File(Platform.resolvedExecutable).parent;
  final candidate = File('${exeDir.path}/lib/libmpv.so.2');
  if (candidate.existsSync()) return candidate.path;
  return null;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: _bundledLibmpvPath());
  final supportDir = await getApplicationSupportDirectory();
  final appDataDir = Directory('${supportDir.path}/music_data');
  await appDataDir.create(recursive: true);
  final service = await MusicService.open(appDataDir: appDataDir);
  final playback = PlaybackController(
    player: MediaKitAudioPlayerAdapter(),
    extractTrack: (track, {protectedIds = const {}}) =>
        service.prepareTrack(track, protectedIds: protectedIds),
  );
  if (Platform.isAndroid) {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      await Permission.notification.request();
      await AudioService.init(
        builder: () => MusicAudioHandler(playback),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.smelnikowww.music.playback',
          androidNotificationChannelName: 'Музыка',
          androidStopForegroundOnPause: false,
        ),
      );
    } catch (_) {
      // Background service setup must not prevent app start.
    }
  }
  final controller = AppController(service: service, playback: playback);
  runApp(
    MusicApp(controller: controller, fileActions: const PlatformFileActions()),
  );
}
