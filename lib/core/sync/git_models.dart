enum SyncRelation { upToDate, remoteAhead, localAhead, diverged }

class SyncSnapshot {
  const SyncSnapshot({
    required this.branch,
    required this.localHead,
    required this.remoteHead,
    required this.relation,
    required this.workingTreeDirty,
    required this.localStateChanges,
  });

  final String branch;
  final String? localHead;
  final String? remoteHead;
  final SyncRelation relation;
  final bool workingTreeDirty;
  final bool localStateChanges;

  bool get hasLocalChanges => workingTreeDirty || localStateChanges;
  bool get canPullCleanly =>
      relation == SyncRelation.remoteAhead && !hasLocalChanges;
  bool get canPushFastForward =>
      relation == SyncRelation.localAhead && !workingTreeDirty;
  bool get needsConflict =>
      relation == SyncRelation.diverged ||
      (relation == SyncRelation.remoteAhead && hasLocalChanges);
  bool get isUpToDate => relation == SyncRelation.upToDate;
}

class GitProgress {
  const GitProgress({required this.stage, this.fraction, this.detail});

  final String stage;
  final double? fraction;
  final String? detail;
}

typedef GitProgressCallback = void Function(GitProgress progress);

String localizeGitProgressTitle(String title) {
  final lower = title.toLowerCase();
  if (lower.contains('receiving objects')) return 'Получение данных из Git…';
  if (lower.contains('writing objects')) return 'Отправка в Git…';
  if (lower.contains('compressing objects')) return 'Сжатие объектов…';
  if (lower.contains('resolving deltas')) return 'Обработка изменений…';
  if (lower.contains('counting objects')) return 'Подсчёт объектов…';
  if (lower.contains('finding sources')) return 'Поиск изменений…';
  if (lower.contains('finding local objects')) return 'Подготовка объектов…';
  if (lower.contains('remote:')) return 'Обмен с сервером…';
  return title.trim();
}

class GitCommit {
  const GitCommit({
    required this.sha,
    required this.shortSha,
    required this.author,
    required this.date,
    required this.subject,
  });
  final String sha;
  final String shortSha;
  final String author;
  final DateTime date;
  final String subject;
}
