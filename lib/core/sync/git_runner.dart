import 'dart:async';
import 'dart:convert';
import 'dart:io';

class GitProcessResult {
  const GitProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

abstract interface class GitRunner {
  Future<GitProcessResult> run(
    String executable,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
    String? stdinText,
    void Function(String line)? onStderrLine,
  });
}

class SystemGitRunner implements GitRunner {
  const SystemGitRunner({this.timeout = const Duration(minutes: 30)});
  final Duration timeout;

  @override
  Future<GitProcessResult> run(
    String executable,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
    String? stdinText,
    void Function(String line)? onStderrLine,
  }) async {
    final process = await Process.start(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: false,
    );
    final out = StringBuffer();
    final err = StringBuffer();
    var stderrBuffer = '';
    void emitLines(String chunk, {required bool flush}) {
      stderrBuffer += chunk;
      var start = 0;
      for (var i = 0; i < stderrBuffer.length; i++) {
        final code = stderrBuffer.codeUnitAt(i);
        if (code == 10 || code == 13) {
          final line = stderrBuffer.substring(start, i).trim();
          if (line.isNotEmpty) onStderrLine?.call(line);
          start = i + 1;
        }
      }
      stderrBuffer = stderrBuffer.substring(start);
      if (flush && stderrBuffer.trim().isNotEmpty) {
        onStderrLine?.call(stderrBuffer.trim());
        stderrBuffer = '';
      }
    }

    final outDone = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(out.write)
        .asFuture<void>();
    final errDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((chunk) {
          err.write(chunk);
          emitLines(chunk, flush: false);
        })
        .asFuture<void>();
    if (stdinText != null) process.stdin.write(stdinText);
    try {
      await process.stdin.close();
    } on IOException {
      // Process may close stdin early.
    }
    final int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await outDone.catchError((_) {});
      await errDone.catchError((_) {});
      throw GitTimeoutException(executable, timeout);
    }
    await Future.wait([outDone, errDone]);
    emitLines('', flush: true);
    return GitProcessResult(
      exitCode: exitCode,
      stdout: out.toString(),
      stderr: err.toString(),
    );
  }
}

class GitTimeoutException implements Exception {
  const GitTimeoutException(this.executable, this.timeout);
  final String executable;
  final Duration timeout;
  @override
  String toString() =>
      'GitTimeoutException($executable, ${timeout.inSeconds}s)';
}
