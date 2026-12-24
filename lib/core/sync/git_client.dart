import 'dart:convert';
import 'dart:io';

import '../state/atomic_file.dart';
import 'git_models.dart';
import 'git_operations.dart';
import 'git_runner.dart';

enum GitErrorCode {
  notARepository,
  invalidBranch,
  branchMissing,
  authFailed,
  network,
  nonFastForward,
  notSynced,
  dirtyWorkingTree,
  commandFailed,
  gitNotFound,
  timeout,
}

class GitException implements Exception {
  const GitException(this.code, this.message, {this.stderr, this.exitCode});

  final GitErrorCode code;
  final String message;
  final String? stderr;
  final int? exitCode;

  @override
  String toString() => 'GitException(${code.name}): $message';
}

class GitAuth {
  const GitAuth({required this.token, this.username = 'x-access-token'});

  final String username;
  final String token;

  Map<String, String> environment() {
    final basic = base64.encode(utf8.encode('$username:$token'));
    return {
      'GIT_TERMINAL_PROMPT': '0',
      'GCM_INTERACTIVE': 'never',
      'GIT_CONFIG_COUNT': '1',
      'GIT_CONFIG_KEY_0': 'http.extraHeader',
      'GIT_CONFIG_VALUE_0': 'Authorization: Basic $basic',
    };
  }
}

class GitClient implements GitOperations {
  GitClient({this.executable = 'git', GitRunner? runner})
    : runner = runner ?? const SystemGitRunner();

  final String executable;
  final GitRunner runner;

  static const String defaultBranch = 'main';

  @override
  Future<void> validateBranchName(String branch) async {
    if (branch.trim().isEmpty || branch != branch.trim()) {
      throw const GitException(
        GitErrorCode.invalidBranch,
        'Имя ветки не может быть пустым или содержать пробелы по краям.',
      );
    }
    final result = await _run([
      'check-ref-format',
      '--branch',
      branch,
    ], allowFailure: true);
    if (result.exitCode != 0) {
      throw GitException(
        GitErrorCode.invalidBranch,
        'Некорректное имя ветки: $branch',
        stderr: result.stderr,
      );
    }
  }

  @override
  Future<void> initLocalRepository({
    required Directory repoDir,
    required String remoteUrl,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  }) async {
    await validateBranchName(branch);
    await repoDir.create(recursive: true);
    final gitDir = Directory('${repoDir.path}/.git');
    final isNew = !await gitDir.exists();
    if (isNew) {
      await _run(['init', '-b', branch], workingDirectory: repoDir.path);
      await _run([
        'remote',
        'add',
        'origin',
        remoteUrl,
      ], workingDirectory: repoDir.path);
    } else {
      final remotes = await _run(['remote'], workingDirectory: repoDir.path);
      if (remotes.stdout.split(RegExp(r'\r?\n')).contains('origin')) {
        await _run([
          'remote',
          'set-url',
          'origin',
          remoteUrl,
        ], workingDirectory: repoDir.path);
      } else {
        await _run([
          'remote',
          'add',
          'origin',
          remoteUrl,
        ], workingDirectory: repoDir.path);
      }
    }

    // Deterministic local configuration; the app never depends on global git config.
    await _run([
      'config',
      'user.name',
      'Music',
    ], workingDirectory: repoDir.path);
    await _run([
      'config',
      'user.email',
      'music@local',
    ], workingDirectory: repoDir.path);
    await _run([
      'config',
      'core.autocrlf',
      'false',
    ], workingDirectory: repoDir.path);
    await _run([
      'config',
      'commit.gpgsign',
      'false',
    ], workingDirectory: repoDir.path);

    onProgress?.call(const GitProgress(stage: 'Проверка удалённой ветки…'));
    final heads = await lsRemoteHeads(
      remoteUrl: remoteUrl,
      auth: auth,
      repoDir: repoDir,
    );
    final hasBranch = heads.containsKey('refs/heads/$branch');
    if (hasBranch) {
      await fetch(
        branch: branch,
        auth: auth,
        repoDir: repoDir,
        onProgress: onProgress,
      );
      onProgress?.call(const GitProgress(stage: 'Обновление файлов…'));
      final remoteSha = await remoteHead(branch, repoDir: repoDir);
      if (remoteSha != null) {
        await _run([
          'checkout',
          '-B',
          branch,
          'refs/remotes/origin/$branch',
        ], workingDirectory: repoDir.path);
      }
    } else if (heads.isNotEmpty) {
      throw GitException(
        GitErrorCode.branchMissing,
        'В репозитории нет ветки $branch.',
      );
    }
  }

  Future<Map<String, String>> lsRemoteHeads({
    required String remoteUrl,
    GitAuth? auth,
    Directory? repoDir,
  }) async {
    final result = await _run(
      ['ls-remote', '--heads', remoteUrl],
      workingDirectory: repoDir?.path,
      auth: auth,
      allowFailure: true,
    );
    if (result.exitCode != 0) {
      throw _mapFailure(
        result,
        auth,
        'Не удалось получить список веток репозитория.',
      );
    }
    final heads = <String, String>{};
    for (final line in result.stdout.split(RegExp(r'\r?\n'))) {
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length >= 2 && parts[0].isNotEmpty) {
        heads[parts[1]] = parts[0];
      }
    }
    return heads;
  }

  @override
  Future<void> fetch({
    required String branch,
    GitAuth? auth,
    required Directory repoDir,
    GitProgressCallback? onProgress,
  }) async {
    final result = await _run(
      ['fetch', '--progress', '--prune', 'origin'],
      workingDirectory: repoDir.path,
      auth: auth,
      allowFailure: true,
      onStderrLine: (line) => _emitGitProgress(onProgress, line),
    );
    if (result.exitCode != 0) {
      throw _mapFailure(result, auth, 'Не удалось получить изменения из Git.');
    }
  }

  Future<String?> localHead({required Directory repoDir}) async {
    final result = await _run(
      ['rev-parse', '--verify', 'HEAD'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    if (result.exitCode != 0) {
      return null;
    }
    final sha = result.stdout.trim();
    return sha.isEmpty ? null : sha;
  }

  @override
  Future<String?> remoteHead(
    String branch, {
    required Directory repoDir,
  }) async {
    final result = await _run(
      ['rev-parse', '--verify', 'refs/remotes/origin/$branch'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    if (result.exitCode != 0) {
      return null;
    }
    final sha = result.stdout.trim();
    return sha.isEmpty ? null : sha;
  }

  Future<bool> isAncestor({
    required String ancestor,
    required String descendant,
    required Directory repoDir,
  }) async {
    final result = await _run(
      ['merge-base', '--is-ancestor', ancestor, descendant],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    if (result.exitCode == 0) {
      return true;
    }
    if (result.exitCode == 1) {
      return false;
    }
    throw _mapFailure(result, null, 'Не удалось сравнить истории Git.');
  }

  Future<bool> isWorkingTreeDirty({required Directory repoDir}) async {
    final result = await _run(
      ['status', '--porcelain', '--untracked-files=all'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    if (result.exitCode != 0) {
      throw _mapFailure(result, null, 'Не удалось получить состояние Git.');
    }
    return result.stdout.trim().isNotEmpty;
  }

  @override
  Future<List<GitCommit>> remoteCommits({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    int limit = 50,
    GitProgressCallback? onProgress,
  }) async {
    await validateBranchName(branch);
    onProgress?.call(const GitProgress(stage: 'Получение истории из Git…'));
    await fetch(
      branch: branch,
      auth: auth,
      repoDir: repoDir,
      onProgress: onProgress,
    );
    final remote = await remoteHead(branch, repoDir: repoDir);
    if (remote == null) {
      throw GitException(
        GitErrorCode.branchMissing,
        'В удалённом репозитории нет ветки $branch.',
      );
    }
    final safeLimit = limit.clamp(1, 200);
    final result = await _run(
      [
        'log',
        '--max-count=$safeLimit',
        '--date=iso-strict',
        '--format=%H%x1f%h%x1f%aI%x1f%an%x1f%s%x1e',
        'refs/remotes/origin/$branch',
      ],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    if (result.exitCode != 0) {
      throw _mapFailure(
        result,
        auth,
        'Не удалось получить список коммитов из облака.',
      );
    }
    final commits = <GitCommit>[];
    for (final record in result.stdout.split('\x1e')) {
      final trimmed = record.replaceAll(RegExp(r'^\r?\n|\r?\n$'), '');
      if (trimmed.trim().isEmpty) {
        continue;
      }
      final parts = trimmed.split('\x1f');
      if (parts.length < 5) {
        continue;
      }
      final date = DateTime.tryParse(parts[2].trim());
      if (date == null) {
        continue;
      }
      commits.add(
        GitCommit(
          sha: parts[0].trim(),
          shortSha: parts[1].trim(),
          date: date.toUtc(),
          author: parts[3].trim(),
          subject: parts.sublist(4).join('\x1f'),
        ),
      );
      if (commits.length >= safeLimit) {
        break;
      }
    }
    return commits;
  }

  Future<String> originUrl({required Directory repoDir}) async {
    final result = await _run(
      ['config', '--get', 'remote.origin.url'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    final url = result.stdout.trim();
    if (result.exitCode != 0 || url.isEmpty) {
      throw const GitException(
        GitErrorCode.commandFailed,
        'Не настроен адрес удалённого репозитория origin.',
      );
    }
    return url;
  }

  @override
  Future<SyncSnapshot> inspectRemote({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    bool localStateChanges = false,
    GitProgressCallback? onProgress,
  }) async {
    await validateBranchName(branch);
    onProgress?.call(const GitProgress(stage: 'Проверка удалённой ветки…'));
    final local = await localHead(repoDir: repoDir);
    final remoteTracked = await remoteHead(branch, repoDir: repoDir);
    final dirty = await isWorkingTreeDirty(repoDir: repoDir);
    final remoteUrl = await originUrl(repoDir: repoDir);
    final heads = await lsRemoteHeads(
      remoteUrl: remoteUrl,
      auth: auth,
      repoDir: repoDir,
    );
    final remote = heads['refs/heads/$branch'];

    final SyncRelation relation;
    if (local == remote) {
      relation = SyncRelation.upToDate;
    } else if (remote == null) {
      relation = SyncRelation.localAhead;
    } else if (local == null) {
      relation = SyncRelation.remoteAhead;
    } else if (remoteTracked == remote) {
      if (await isAncestor(
        ancestor: local,
        descendant: remote,
        repoDir: repoDir,
      )) {
        relation = SyncRelation.remoteAhead;
      } else if (await isAncestor(
        ancestor: remote,
        descendant: local,
        repoDir: repoDir,
      )) {
        relation = SyncRelation.localAhead;
      } else {
        relation = SyncRelation.diverged;
      }
    } else if (local == remoteTracked) {
      // The remote moved since the last fetch, but there are no local commits.
      // The objects are intentionally not downloaded until an explicit pull.
      relation = SyncRelation.remoteAhead;
    } else {
      // Both local and remote have new commits since the last fetch.
      relation = SyncRelation.diverged;
    }

    return SyncSnapshot(
      branch: branch,
      localHead: local,
      remoteHead: remote,
      relation: relation,
      workingTreeDirty: dirty,
      localStateChanges: localStateChanges,
    );
  }

  /// Copies [source] into the repository at [relativePath] and commits it.
  /// Returns true when a commit was created.
  Future<bool> commitFile({
    required Directory repoDir,
    required File source,
    required String relativePath,
    required String message,
  }) async {
    if (relativePath.contains('..') ||
        relativePath.startsWith('/') ||
        relativePath.startsWith(r'\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(relativePath)) {
      throw const GitException(
        GitErrorCode.commandFailed,
        'Недопустимый путь файла в репозитории.',
      );
    }
    final target = File('${repoDir.path}/$relativePath');
    await AtomicFile.copy(source, target);
    return commitWorkingTree(repoDir: repoDir, message: message);
  }

  Future<bool> commitWorkingTree({
    required Directory repoDir,
    required String message,
  }) async {
    await _run(['add', '-A'], workingDirectory: repoDir.path);
    final staged = await _run(
      ['diff', '--cached', '--quiet'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    if (staged.exitCode == 0) {
      return false;
    }
    await _run(
      ['commit', '-m', message],
      workingDirectory: repoDir.path,
      allowFailure: false,
    );
    return true;
  }

  @override
  Future<bool> commitAll({
    required Directory repoDir,
    required String message,
  }) => commitWorkingTree(repoDir: repoDir, message: message);

  @override
  Future<void> push({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  }) async {
    final result = await _run(
      ['push', '--progress', 'origin', 'HEAD:refs/heads/$branch'],
      workingDirectory: repoDir.path,
      auth: auth,
      allowFailure: true,
      onStderrLine: (line) => _emitGitProgress(onProgress, line),
    );
    if (result.exitCode != 0) {
      throw _mapFailure(result, auth, 'Не удалось отправить изменения в Git.');
    }
    await _updateRemoteTrackingRef(repoDir: repoDir, branch: branch);
  }

  @override
  Future<void> forcePushWithLease({
    required Directory repoDir,
    required String branch,
    required String expectedRemoteSha,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  }) async {
    final result = await _run(
      [
        'push',
        '--progress',
        '--force-with-lease=refs/heads/$branch:$expectedRemoteSha',
        'origin',
        'HEAD:refs/heads/$branch',
      ],
      workingDirectory: repoDir.path,
      auth: auth,
      allowFailure: true,
      onStderrLine: (line) => _emitGitProgress(onProgress, line),
    );
    if (result.exitCode != 0) {
      throw _mapFailure(result, auth, 'Не удалось перезаписать ветку в Git.');
    }
    await _updateRemoteTrackingRef(repoDir: repoDir, branch: branch);
  }

  @override
  Future<void> resetToRemote({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  }) async {
    await validateBranchName(branch);
    await fetch(
      branch: branch,
      auth: auth,
      repoDir: repoDir,
      onProgress: onProgress,
    );
    onProgress?.call(const GitProgress(stage: 'Обновление файлов…'));
    final remote = await remoteHead(branch, repoDir: repoDir);
    if (remote == null) {
      throw GitException(
        GitErrorCode.branchMissing,
        'В удалённом репозитории нет ветки $branch.',
      );
    }
    final reset = await _run(
      ['reset', '--hard', 'refs/remotes/origin/$branch'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    if (reset.exitCode != 0) {
      throw _mapFailure(reset, auth, 'Не удалось перейти на версию из облака.');
    }
    // Untracked leftovers would keep the working tree dirty.
    await _run(
      ['clean', '-fd'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
  }

  /// Replaces the branch history with a single orphan commit containing the
  /// current tree. Requires a clean, synced repository. No backup branches are
  /// created.
  @override
  Future<String> trimHistory({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    String message = 'Trim history',
    GitProgressCallback? onProgress,
  }) async {
    await validateBranchName(branch);
    if (await isWorkingTreeDirty(repoDir: repoDir)) {
      throw const GitException(
        GitErrorCode.dirtyWorkingTree,
        'Нельзя скомпактировать историю при незакоммиченных изменениях.',
      );
    }
    final local = await localHead(repoDir: repoDir);
    final remote = await remoteHead(branch, repoDir: repoDir);
    if (local == null || remote == null || local != remote) {
      throw const GitException(
        GitErrorCode.notSynced,
        'Компакт истории доступен только при синхронизированном состоянии.',
      );
    }
    final treeResult = await _run([
      'rev-parse',
      'HEAD^{tree}',
    ], workingDirectory: repoDir.path);
    final tree = treeResult.stdout.trim();
    final commitResult = await _run([
      'commit-tree',
      tree,
      '-m',
      message,
    ], workingDirectory: repoDir.path);
    final newCommit = commitResult.stdout.trim();
    if (newCommit.isEmpty) {
      throw const GitException(
        GitErrorCode.commandFailed,
        'Не удалось создать orphan-коммит.',
      );
    }

    onProgress?.call(const GitProgress(stage: 'Отправка очищенной истории…'));
    final pushResult = await _run(
      [
        'push',
        '--progress',
        '--force-with-lease=refs/heads/$branch:$remote',
        'origin',
        '$newCommit:refs/heads/$branch',
      ],
      workingDirectory: repoDir.path,
      auth: auth,
      allowFailure: true,
      onStderrLine: (line) => _emitGitProgress(onProgress, line),
    );
    if (pushResult.exitCode != 0) {
      throw _mapFailure(
        pushResult,
        auth,
        'Не удалось отправить очищенную историю.',
      );
    }

    await _run(['reset', '--hard', newCommit], workingDirectory: repoDir.path);
    await _run([
      'update-ref',
      'refs/remotes/origin/$branch',
      newCommit,
    ], workingDirectory: repoDir.path);
    onProgress?.call(const GitProgress(stage: 'Очистка локальной истории…'));
    // Best-effort local garbage collection; failures do not invalidate the trim.
    await _run(
      ['reflog', 'expire', '--expire=now', '--all'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    await _run(
      ['gc', '--prune=now', '--quiet'],
      workingDirectory: repoDir.path,
      allowFailure: true,
    );
    return newCommit;
  }

  Future<void> _updateRemoteTrackingRef({
    required Directory repoDir,
    required String branch,
  }) async {
    final head = await localHead(repoDir: repoDir);
    if (head != null) {
      await _run(
        ['update-ref', 'refs/remotes/origin/$branch', head],
        workingDirectory: repoDir.path,
        allowFailure: true,
      );
    }
  }

  Future<GitProcessResult> _run(
    List<String> args, {
    String? workingDirectory,
    GitAuth? auth,
    bool allowFailure = false,
    void Function(String line)? onStderrLine,
  }) async {
    final environment = <String, String>{
      if (auth != null) ...auth.environment(),
      'LC_ALL': 'C',
    };
    final GitProcessResult result;
    try {
      result = await runner.run(
        executable,
        args,
        workingDirectory: workingDirectory,
        environment: environment.isEmpty ? null : environment,
        onStderrLine: onStderrLine,
      );
    } on GitTimeoutException {
      throw const GitException(
        GitErrorCode.timeout,
        'Операция Git превысила допустимое время.',
      );
    } on ProcessException catch (error) {
      throw GitException(
        GitErrorCode.gitNotFound,
        'Не удалось запустить git: $executable',
        stderr: error.message,
      );
    }
    if (result.exitCode != 0 && !allowFailure) {
      throw _mapFailure(result, auth, 'Операция Git завершилась с ошибкой.');
    }
    return result;
  }

  void _emitGitProgress(GitProgressCallback? onProgress, String line) {
    if (onProgress == null) return;
    var text = line.trim();
    if (text.isEmpty) return;
    if (text.toLowerCase().startsWith('remote:')) {
      text = text.substring(7).trim();
    }
    final match = RegExp(r'^([^:]+):\s*(\d+)%').firstMatch(text);
    if (match != null) {
      final title = match.group(1)!.trim();
      final fraction = (int.parse(match.group(2)!) / 100).clamp(0.0, 1.0);
      onProgress(
        GitProgress(
          stage: localizeGitProgressTitle(title),
          fraction: fraction,
          detail: text,
        ),
      );
      return;
    }
    if (text.contains('Compressing objects') ||
        text.contains('Counting objects') ||
        text.contains('Finding sources')) {
      onProgress(
        GitProgress(stage: localizeGitProgressTitle(text), detail: text),
      );
    }
  }

  GitException _mapFailure(
    GitProcessResult result,
    GitAuth? auth,
    String message,
  ) {
    var stderr = result.stderr.trim();
    if (stderr.isEmpty) {
      stderr = result.stdout.trim();
    }
    if (auth != null && auth.token.isNotEmpty) {
      stderr = stderr.replaceAll(auth.token, '***');
    }
    final lower = stderr.toLowerCase();
    var code = GitErrorCode.commandFailed;
    if (lower.contains('authentication failed') ||
        lower.contains('could not read username') ||
        lower.contains('permission denied') ||
        lower.contains('403') ||
        lower.contains('401') ||
        lower.contains('invalid username or password') ||
        lower.contains('repository not found')) {
      code = GitErrorCode.authFailed;
    } else if (lower.contains('could not resolve host') ||
        lower.contains('failed to connect') ||
        lower.contains('connection timed out') ||
        lower.contains('network is unreachable') ||
        lower.contains('unable to access')) {
      code = GitErrorCode.network;
    } else if (lower.contains('rejected') ||
        lower.contains('non-fast-forward') ||
        lower.contains('fetch first') ||
        lower.contains('stale info')) {
      code = GitErrorCode.nonFastForward;
    }
    return GitException(
      code,
      message,
      stderr: stderr.length > 2000
          ? stderr.substring(stderr.length - 2000)
          : stderr,
      exitCode: result.exitCode,
    );
  }
}
