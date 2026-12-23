import 'dart:async';
import 'dart:convert';
import 'dart:io';

class ProcessOutput {
  const ProcessOutput({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

abstract interface class ProcessRunner {
  Future<ProcessOutput> run(
    String executable,
    List<String> args, {
    String? workingDirectory,
    String? stdinText,
  });
}

class SystemProcessRunner implements ProcessRunner {
  const SystemProcessRunner({this.timeout = const Duration(minutes: 10)});

  final Duration timeout;

  @override
  Future<ProcessOutput> run(
    String executable,
    List<String> args, {
    String? workingDirectory,
    String? stdinText,
  }) async {
    final Process process;
    try {
      process = await Process.start(
        executable,
        args,
        workingDirectory: workingDirectory,
        runInShell: false,
      );
    } on ProcessException catch (error) {
      throw ArchiveProcessStartException(executable, error);
    }

    final stdoutBuffer = StringBuffer();
    final stderrBuffer = StringBuffer();
    final stdoutDone = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stdoutBuffer.write)
        .asFuture<void>();
    final stderrDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stderrBuffer.write)
        .asFuture<void>();

    if (stdinText != null) {
      process.stdin.write(stdinText);
    }
    try {
      await process.stdin.close();
    } on IOException {
      // The process may exit before reading stdin; the exit code is authoritative.
    }

    final int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await stdoutDone.catchError((_) {});
      await stderrDone.catchError((_) {});
      throw ArchiveProcessTimeoutException(executable, timeout);
    }
    await Future.wait([stdoutDone, stderrDone]);

    return ProcessOutput(
      exitCode: exitCode,
      stdout: stdoutBuffer.toString(),
      stderr: stderrBuffer.toString(),
    );
  }
}

class ArchiveProcessStartException implements Exception {
  const ArchiveProcessStartException(this.executable, this.cause);

  final String executable;
  final Object cause;

  @override
  String toString() => 'ArchiveProcessStartException($executable): $cause';
}

class ArchiveProcessTimeoutException implements Exception {
  const ArchiveProcessTimeoutException(this.executable, this.timeout);

  final String executable;
  final Duration timeout;

  @override
  String toString() =>
      'ArchiveProcessTimeoutException($executable, ${timeout.inSeconds}s)';
}
