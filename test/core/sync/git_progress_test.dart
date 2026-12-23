import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/core/sync/git_client.dart';
import 'package:music/core/sync/git_models.dart';
import 'package:music/core/sync/git_runner.dart';

class _ProgressRunner implements GitRunner {
  _ProgressRunner(this.linesByCommand);
  final Map<String, List<String>> linesByCommand;

  @override
  Future<GitProcessResult> run(
    String executable,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
    String? stdinText,
    void Function(String line)? onStderrLine,
  }) async {
    final command = args.first;
    for (final line in linesByCommand[command] ?? const <String>[]) {
      onStderrLine?.call(line);
    }
    return const GitProcessResult(exitCode: 0, stdout: '', stderr: '');
  }
}

void main() {
  test('parses desktop git progress lines for fetch and push', () async {
    final runner = _ProgressRunner({
      'fetch': [
        'Receiving objects:  42% (42/100), 1.20 MiB | 2.00 MiB/s',
        'Resolving deltas:  10% (1/10)',
      ],
      'push': ['Writing objects:  37% (37/100), 900 KiB | 1.00 MiB/s'],
    });
    final client = GitClient(runner: runner);
    final temp = await Directory.systemTemp.createTemp('music_git_progress_');
    addTearDown(() => temp.delete(recursive: true));
    final fetchProgress = <GitProgress>[];
    await client.fetch(
      branch: 'main',
      repoDir: temp,
      onProgress: fetchProgress.add,
    );
    expect(fetchProgress.first.stage, 'Получение данных из Git…');
    expect(fetchProgress.first.fraction, closeTo(0.42, 0.001));
    expect(fetchProgress.any((p) => p.stage == 'Обработка изменений…'), isTrue);
    final pushProgress = <GitProgress>[];
    await client.push(
      repoDir: temp,
      branch: 'main',
      onProgress: pushProgress.add,
    );
    expect(pushProgress.first.stage, 'Отправка в Git…');
    expect(pushProgress.first.fraction, closeTo(0.37, 0.001));
  });
}
