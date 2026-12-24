import 'dart:io';

import 'git_client.dart';
import 'git_models.dart';

abstract interface class GitOperations {
  Future<void> validateBranchName(String branch);

  Future<void> initLocalRepository({
    required Directory repoDir,
    required String remoteUrl,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  });

  Future<void> fetch({
    required String branch,
    GitAuth? auth,
    required Directory repoDir,
    GitProgressCallback? onProgress,
  });

  Future<String?> remoteHead(String branch, {required Directory repoDir});

  Future<List<GitCommit>> remoteCommits({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    int limit = 50,
    GitProgressCallback? onProgress,
  });

  Future<SyncSnapshot> fetchAndInspect({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    bool localStateChanges = false,
    GitProgressCallback? onProgress,
  });

  Future<bool> commitAll({required Directory repoDir, required String message});

  Future<void> push({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  });

  Future<void> forcePushWithLease({
    required Directory repoDir,
    required String branch,
    required String expectedRemoteSha,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  });

  Future<void> resetToRemote({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    GitProgressCallback? onProgress,
  });

  Future<String> trimHistory({
    required Directory repoDir,
    required String branch,
    GitAuth? auth,
    String message = 'Trim history',
    GitProgressCallback? onProgress,
  });
}
