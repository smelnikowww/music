import 'dart:io';

import 'package:flutter/services.dart';

import 'git_client.dart';
import 'git_models.dart';
import 'git_operations.dart';

/// Git backend for Android backed by JGit through MethodChannels.
class AndroidJGitClient implements GitOperations {
  AndroidJGitClient({MethodChannel? channel, MethodChannel? progressChannel})
    : _channel = channel ?? const MethodChannel('music/git'),
      _progressChannel =
          progressChannel ?? const MethodChannel('music/gitProgress') {
    _progressChannel.setMethodCallHandler(_handleProgressEvent);
  }

  final MethodChannel _channel;
  final MethodChannel _progressChannel;
  GitProgressCallback? _activeProgress;

  Future<dynamic> _handleProgressEvent(MethodCall call) async {
    if (call.method != 'progress') return null;
    final args = call.arguments;
    if (args is! Map) return null;
    final map = Map<dynamic, dynamic>.from(args);
    final title = map['title']?.toString() ?? '';
    if (title.isEmpty) return null;
    final completed = map['completed'];
    final total = map['total'];
    final rawDetail = map['detail']?.toString();
    double? fraction;
    if (completed is num && total is num && total > 0) {
      fraction = (completed / total).clamp(0.0, 1.0).toDouble();
    }
    _activeProgress?.call(
      GitProgress(
        stage: localizeGitProgressTitle(title),
        fraction: fraction,
        detail: rawDetail != null && rawDetail.isNotEmpty
            ? rawDetail
            : (total is num && total > 0 ? '${completed ?? 0}/$total' : null),
      ),
    );
    return null;
  }

  Future<dynamic> _invoke(String method, Map<String, dynamic> args) async {
    try {
      return await _channel.invokeMethod<dynamic>(method, args);
    } on PlatformException catch (error) {
      final code = _mapCode(error.code);
      final message = error.message ?? 'Операция Git завершилась с ошибкой.';
      final details = error.details;
      throw GitException(
        code,
        message,
        stderr: details is String ? details : null,
      );
    } on MissingPluginException catch (error) {
      throw GitException(
        GitErrorCode.commandFailed,
        'JGit-мост недоступен на этом устройстве.',
        stderr: error.toString(),
      );
    }
  }

  Future<dynamic> _withProgress(
    String method,
    Map<String, dynamic> args,
    GitProgressCallback? onProgress,
  ) async {
    _activeProgress = onProgress;
    try {
      return await _invoke(method, args);
    } finally {
      _activeProgress = null;
    }
  }

  GitErrorCode _mapCode(String code) {
    switch (code) {
      case 'authFailed':
        return GitErrorCode.authFailed;
      case 'network':
        return GitErrorCode.network;
      case 'nonFastForward':
        return GitErrorCode.nonFastForward;
      case 'branchMissing':
        return GitErrorCode.branchMissing;
      case 'invalidBranch':
        return GitErrorCode.invalidBranch;
      case 'notSynced':
        return GitErrorCode.notSynced;
      case 'dirtyWorkingTree':
        return GitErrorCode.dirtyWorkingTree;
      case 'notARepository':
        return GitErrorCode.notARepository;
      case 'timeout':
        return GitErrorCode.timeout;
      case 'gitNotFound':
        return GitErrorCode.gitNotFound;
      default:
        return GitErrorCode.commandFailed;
    }
  }

  Map<String, dynamic> _base(
    Directory repoDir,
    String branch, [
    GitAuth? auth,
  ]) {
    return {
      'repoDir': repoDir.path,
      'branch': branch,
      'username': auth?.username ?? 'x-access-token',
      'token': auth?.token ?? '',
    };
  }

  @override
  Future<void> validateBranchName(String branch) async {
    final trimmed = branch.trim();
    if (trimmed.isEmpty || trimmed != branch) {
      throw const GitException(
        GitErrorCode.invalidBranch,
        'Имя ветки не может быть пустым или содержать пробелы по краям.',
      );
    }
    final result = await _invoke('validateBranch', {'branch': branch});
    if (result != true) {
      throw GitException(
        GitErrorCode.invalidBranch,
        'Некорректное имя ветки: $branch',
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
    await _withProgress('initRepository', {
      ..._base(repoDir, branch, auth),
      'remoteUrl': remoteUrl,
    }, onProgress);
  }

  @override
  Future<void> fetch({
    required String branch,
    GitAuth? auth,
    required Directory repoDir,
    GitProgressCallback? onProgress,
  }) async {
    await _withProgress('fetch', _base(repoDir, branch, auth), onProgress);
  }

  @override
  Future<String?> remoteHead(
    String branch, {
    required Directory repoDir,
  }) async {
    final result = await _invoke('remoteHead', _base(repoDir, branch));
    return result as String?;
  }

  @override
  Future<List<GitCommit>> remoteCommits({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    int limit = 50,
    GitProgressCallback? onProgress,
  }) async {
    final result = await _withProgress('remoteCommits', {
      ..._base(repoDir, branch, auth),
      'limit': limit.clamp(1, 200),
    }, onProgress);
    if (result is! List) return const [];
    final commits = <GitCommit>[];
    for (final raw in result) {
      if (raw is! Map) continue;
      final map = Map<dynamic, dynamic>.from(raw);
      final sha = map['sha'] as String? ?? '';
      final shortSha = map['shortSha'] as String? ?? '';
      final dateMillis = map['dateMillis'];
      if (sha.isEmpty || shortSha.isEmpty || dateMillis is! num) continue;
      commits.add(
        GitCommit(
          sha: sha,
          shortSha: shortSha,
          author: map['author'] as String? ?? '',
          date: DateTime.fromMillisecondsSinceEpoch(
            dateMillis.toInt(),
            isUtc: true,
          ),
          subject: map['subject'] as String? ?? '',
        ),
      );
    }
    return commits;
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
    final result = await _invoke('inspectRemote', {
      ..._base(repoDir, branch, auth),
      'localStateChanges': localStateChanges,
    });
    final map = Map<dynamic, dynamic>.from(result as Map);
    final relationName = map['relation'] as String;
    final relation = SyncRelation.values.firstWhere(
      (value) => value.name == relationName,
      orElse: () => SyncRelation.diverged,
    );
    return SyncSnapshot(
      branch: branch,
      localHead: map['localHead'] as String?,
      remoteHead: map['remoteHead'] as String?,
      relation: relation,
      workingTreeDirty: map['workingTreeDirty'] as bool? ?? false,
      localStateChanges: map['localStateChanges'] as bool? ?? localStateChanges,
    );
  }

  @override
  Future<bool> commitAll({
    required Directory repoDir,
    required String message,
  }) async {
    final result = await _invoke('commitAll', {
      'repoDir': repoDir.path,
      'message': message,
    });
    return result == true;
  }

  @override
  Future<void> push({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  }) async {
    await _withProgress('push', _base(repoDir, branch, auth), onProgress);
  }

  @override
  Future<void> forcePushWithLease({
    required Directory repoDir,
    required String branch,
    required String expectedRemoteSha,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  }) async {
    await _withProgress('forcePushWithLease', {
      ..._base(repoDir, branch, auth),
      'expectedRemoteSha': expectedRemoteSha,
    }, onProgress);
  }

  @override
  Future<void> resetToRemote({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  }) async {
    await _withProgress(
      'resetToRemote',
      _base(repoDir, branch, auth),
      onProgress,
    );
  }

  @override
  Future<String> trimHistory({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    String message = 'Trim history',
    GitProgressCallback? onProgress,
  }) async {
    final result = await _withProgress('trimHistory', {
      ..._base(repoDir, branch, auth),
      'message': message,
    }, onProgress);
    return result as String;
  }
}
