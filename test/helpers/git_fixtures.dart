import 'dart:io';

Future<ProcessResult> runGit(List<String> args, {String? cwd}) {
  return Process.run('git', args, workingDirectory: cwd);
}

Future<void> createBareRepo(Directory dir) async {
  final result = await runGit(['init', '--bare', dir.path]);
  if (result.exitCode != 0) {
    throw StateError('git init --bare failed: ${result.stderr}');
  }
}

Future<void> initDefaultBranch(Directory repoDir, String branch) async {
  final result = await runGit([
    'symbolic-ref',
    'HEAD',
    'refs/heads/$branch',
  ], cwd: repoDir.path);
  if (result.exitCode != 0) {
    throw StateError('symbolic-ref failed: ${result.stderr}');
  }
}

Future<List<String>> remoteHeads(Directory bareRepo) async {
  final result = await runGit([
    'for-each-ref',
    '--format=%(refname)',
    'refs/heads',
  ], cwd: bareRepo.path);
  if (result.exitCode != 0) {
    throw StateError('for-each-ref failed: ${result.stderr}');
  }
  return (result.stdout as String)
      .split(RegExp(r'\r?\n'))
      .where((line) => line.trim().isNotEmpty)
      .toList();
}

Future<int> commitCount(Directory bareRepo, String branch) async {
  final result = await runGit([
    'rev-list',
    '--count',
    'refs/heads/$branch',
  ], cwd: bareRepo.path);
  if (result.exitCode != 0) {
    return 0;
  }
  return int.parse((result.stdout as String).trim());
}

Future<String> remoteFile(
  Directory bareRepo,
  String branch,
  String path,
) async {
  final result = await runGit([
    'show',
    'refs/heads/$branch:$path',
  ], cwd: bareRepo.path);
  if (result.exitCode != 0) {
    throw StateError('git show failed: ${result.stderr}');
  }
  return result.stdout as String;
}
