import 'dart:io';

import '../archive/android_seven_zip.dart';
import '../archive/seven_zip.dart';
import '../archive/seven_zip_backend.dart';
import '../archive/seven_zip_locator.dart';
import '../archive/track_archive_service.dart';
import '../backup/backup_service.dart';
import '../default_readme.dart';
import '../playback/track_cache.dart';
import '../security/secret_vault.dart';
import '../settings/local_settings.dart';
import '../state/atomic_file.dart';
import '../state/music_config.dart';
import '../state/music_library.dart';
import '../sync/android_jgit_client.dart';
import '../sync/git_client.dart';
import '../sync/git_models.dart';
import '../sync/git_operations.dart';
import '../sync/github_commits.dart';

enum MusicServiceErrorCode {
  notInitialized,
  noSession,
  invalidInput,
  conflict,
  pullRequired,
  notSynced,
  missingConfig,
  ioFailure,
}

class MusicServiceException implements Exception {
  const MusicServiceException(
    this.code,
    this.message, {
    this.snapshot,
    this.cause,
  });
  final MusicServiceErrorCode code;
  final String message;
  final SyncSnapshot? snapshot;
  final Object? cause;

  @override
  String toString() => 'MusicServiceException(${code.name}): $message';
}

class InitOutcome {
  const InitOutcome({required this.secretsPersisted, this.warning});
  final bool secretsPersisted;
  final String? warning;
}

class MusicService {
  MusicService({
    required this.appDataDir,
    required this.settingsStore,
    required this.git,
    required this.archiveBackend,
    required this.trackArchive,
    required this.vault,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Directory appDataDir;
  final LocalSettingsStore settingsStore;
  final GitOperations git;
  final SevenZipBackend archiveBackend;
  final TrackArchiveService trackArchive;
  final SecretVault vault;
  final DateTime Function() _clock;

  MusicLibrary? _library;
  VaultSecrets? _sessionSecrets;

  static Future<MusicService> open({
    required Directory appDataDir,
    GitOperations? git,
    SevenZipBackend? archiveBackend,
    SecretVault? vault,
    DateTime Function()? clock,
  }) async {
    await appDataDir.create(recursive: true);
    _hardenPermissions(appDataDir);
    final settingsStore = await LocalSettingsStore.open(appDataDir);
    final tmp = Directory('${appDataDir.path}/tmp');
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
    final backend =
        archiveBackend ??
        (Platform.isAndroid
            ? AndroidSevenZipService()
            : SevenZipService(
                executable: SevenZipLocator.forCurrentProcess().locate(),
              ));
    final gitClient =
        git ?? (Platform.isAndroid ? AndroidJGitClient() : GitClient());
    return MusicService(
      appDataDir: appDataDir,
      settingsStore: settingsStore,
      git: gitClient,
      archiveBackend: backend,
      trackArchive: TrackArchiveService(backend: backend, tempRoot: tmp),
      vault: vault ?? SecureStorageVault(),
      clock: clock,
    );
  }

  LocalSettings get settings => settingsStore.settings;
  Directory get repoDir => Directory('${appDataDir.path}/repo');
  Directory get tmpDir => Directory('${appDataDir.path}/tmp');
  Directory get stateDir => Directory('${appDataDir.path}/state');
  Directory get cacheDir => Directory('${appDataDir.path}/cache/audio');
  File get readmeFile => File('${repoDir.path}/README.md');
  File get stateConfigFile => File('${stateDir.path}/config.json');
  File get repoConfigArchive => File('${repoDir.path}/config.7z');

  bool get isInitialized => settings.initialized;
  bool get hasSession => _library != null && _sessionSecrets != null;

  MusicLibrary get library {
    final value = _library;
    if (value == null) {
      throw const MusicServiceException(
        MusicServiceErrorCode.noSession,
        'Библиотека ещё не загружена.',
      );
    }
    return value;
  }

  GitAuth? get _auth {
    final token = _sessionSecrets?.gitToken ?? '';
    return token.isEmpty ? null : GitAuth(token: token);
  }

  VaultSecrets? get sessionSecrets => _sessionSecrets;
  void setSessionSecrets(VaultSecrets secrets) => _sessionSecrets = secrets;

  TrackCache get cache => TrackCache(
    root: cacheDir,
    limitBytes: settings.cacheLimitMb * 1024 * 1024,
  );

  Future<InitOutcome> initialize({
    required String repoUrl,
    required String branch,
    required String token,
    required String archivePassword,
    GitProgressCallback? onProgress,
  }) async {
    final trimmedUrl = repoUrl.trim();
    final trimmedBranch = branch.trim().isEmpty
        ? GitClient.defaultBranch
        : branch.trim();
    if (trimmedUrl.isEmpty) {
      throw const MusicServiceException(
        MusicServiceErrorCode.invalidInput,
        'Укажите URL Git-репозитория.',
      );
    }
    if (archivePassword.isEmpty) {
      throw const MusicServiceException(
        MusicServiceErrorCode.invalidInput,
        'Пароль 7z не может быть пустым.',
      );
    }
    if (archivePassword.contains('\n') ||
        archivePassword.contains('\r') ||
        archivePassword.contains('\u0000')) {
      throw const MusicServiceException(
        MusicServiceErrorCode.invalidInput,
        'Пароль 7z не должен содержать перевод строки или NUL.',
      );
    }
    await git.validateBranchName(trimmedBranch);
    final secrets = VaultSecrets(
      archivePassword: archivePassword,
      gitToken: token,
    );
    final auth = token.isEmpty ? null : GitAuth(token: token);

    onProgress?.call(const GitProgress(stage: 'Получение данных из Git…'));
    await git.initLocalRepository(
      repoDir: repoDir,
      remoteUrl: trimmedUrl,
      branch: trimmedBranch,
      auth: auth,
      onProgress: onProgress,
    );

    await stateDir.create(recursive: true);
    if (!await repoConfigArchive.exists()) {
      await _syncReadme();
      final library = await MusicLibrary.load(
        repoDir,
        createIfMissing: true,
        configDirectory: stateDir,
      );
      await _writeConfigArchive(archivePassword);
      final committed = await git.commitAll(
        repoDir: repoDir,
        message: 'Initial music library',
      );
      if (committed) {
        await git.push(
          repoDir: repoDir,
          branch: trimmedBranch,
          auth: auth,
          onProgress: onProgress,
        );
      }
      _library = library;
    } else {
      onProgress?.call(const GitProgress(stage: 'Загрузка config.7z…'));
      await _extractConfigArchive(archivePassword);
      _library = await MusicLibrary.load(repoDir, configDirectory: stateDir);
    }
    _sessionSecrets = secrets;

    var vaultAvailable = await vault.isAvailable();
    String? warning;
    if (vaultAvailable) {
      try {
        await vault.write(secrets);
      } on SecretStoreUnavailable catch (error) {
        vaultAvailable = false;
        warning = '${error.reason}\n${error.hint}';
      }
    } else {
      warning =
          'Системное хранилище секретов недоступно. Пароль 7z и PAT не будут '
          'сохранены; их придётся вводить при каждом запуске.\n'
          '${SecretStoreVaultHint.text}';
    }

    settings
      ..initialized = true
      ..repoUrl = trimmedUrl
      ..branch = trimmedBranch
      ..localDirty = false
      ..secretsPersisted = vaultAvailable
      ..lastSyncAt = _clock().toUtc();
    await settingsStore.save();
    return InitOutcome(secretsPersisted: vaultAvailable, warning: warning);
  }

  Future<MusicLibrary> openSession({
    required String archivePassword,
    required String gitToken,
  }) async {
    if (!settings.initialized) {
      throw const MusicServiceException(
        MusicServiceErrorCode.notInitialized,
        'Приложение ещё не инициализировано.',
      );
    }
    if (archivePassword.isEmpty) {
      throw const MusicServiceException(
        MusicServiceErrorCode.invalidInput,
        'Введите пароль 7z.',
      );
    }
    _sessionSecrets = VaultSecrets(
      archivePassword: archivePassword,
      gitToken: gitToken,
    );
    final auth = gitToken.isEmpty ? null : GitAuth(token: gitToken);

    if (!await Directory('${repoDir.path}/.git').exists()) {
      await git.initLocalRepository(
        repoDir: repoDir,
        remoteUrl: settings.repoUrl,
        branch: settings.branch,
        auth: auth,
      );
    }
    if (!await repoConfigArchive.exists()) {
      await git.fetch(branch: settings.branch, auth: auth, repoDir: repoDir);
      await git.resetToRemote(
        repoDir: repoDir,
        branch: settings.branch,
        auth: auth,
      );
    }
    if (!await repoConfigArchive.exists()) {
      throw const MusicServiceException(
        MusicServiceErrorCode.missingConfig,
        'В репозитории отсутствует config.7z.',
      );
    }
    await _extractConfigArchive(_requireSecrets().archivePassword);
    _library = await MusicLibrary.load(repoDir, configDirectory: stateDir);
    return _library!;
  }

  void closeSession() {
    _library = null;
    _sessionSecrets = null;
  }

  Future<void> markLocalDirty({bool dirty = true}) async {
    if (settings.localDirty == dirty) return;
    settings.localDirty = dirty;
    await settingsStore.save();
  }

  Future<void> _writeConfigArchive(String password) async {
    await stateDir.create(recursive: true);
    await tmpDir.create(recursive: true);
    final tempPlain = File('${stateDir.path}/config.json');
    if (!await tempPlain.exists()) return;
    await trackArchive.createArchive(
      source: tempPlain,
      outputFile: repoConfigArchive,
      password: password,
    );
  }

  Future<void> _extractConfigArchive(String password) async {
    await stateDir.create(recursive: true);
    await trackArchive.extractArchive(
      archive: repoConfigArchive,
      destination: stateConfigFile,
      password: password,
    );
  }

  Future<void> _syncReadme() async {
    if (!await repoDir.exists()) return;
    await AtomicFile.writeString(readmeFile, defaultMusicReadme);
  }

  Future<List<GitCommit>> remoteCommits({
    int limit = 50,
    GitProgressCallback? onProgress,
  }) async {
    _requireSession();
    final slug = GitHubRepoSlug.tryParse(settings.repoUrl);
    if (slug != null) {
      // GitHub API returns actual remote history without a Git fetch, so
      // simply viewing commits never downloads media archives.
      return fetchGitHubCommits(
        owner: slug.owner,
        repo: slug.name,
        branch: settings.branch,
        token: _auth?.token,
        limit: limit,
        onProgress: onProgress,
      );
    }
    return git.remoteCommits(
      repoDir: repoDir,
      branch: settings.branch,
      auth: _auth,
      limit: limit,
      onProgress: onProgress,
    );
  }

  Future<SyncSnapshot> checkRemote({GitProgressCallback? onProgress}) async {
    _requireSession();
    return git.inspectRemote(
      repoDir: repoDir,
      branch: settings.branch,
      auth: _auth,
      localStateChanges: settings.localDirty,
      onProgress: onProgress,
    );
  }

  Future<MusicLibrary> pullClean({GitProgressCallback? onProgress}) async {
    _requireSession();
    final snapshot = await checkRemote(onProgress: onProgress);
    if (snapshot.needsConflict ||
        snapshot.relation == SyncRelation.localAhead) {
      throw MusicServiceException(
        MusicServiceErrorCode.conflict,
        'Есть локальные изменения или расхождение историй.',
        snapshot: snapshot,
      );
    }
    if (!snapshot.canPullCleanly && !snapshot.isUpToDate) {
      throw MusicServiceException(
        MusicServiceErrorCode.conflict,
        'Невозможно безопасно стянуть состояние.',
        snapshot: snapshot,
      );
    }
    onProgress?.call(const GitProgress(stage: 'Обновление файлов…'));
    await git.resetToRemote(
      repoDir: repoDir,
      branch: settings.branch,
      auth: _auth,
      onProgress: onProgress,
    );
    await _extractConfigArchive(_requireSecrets().archivePassword);
    _library = await MusicLibrary.load(repoDir, configDirectory: stateDir);
    settings
      ..localDirty = false
      ..lastSyncAt = _clock().toUtc();
    await settingsStore.save();
    return library;
  }

  Future<void> commitAndPush({
    String? message,
    GitProgressCallback? onProgress,
  }) async {
    _requireSession();
    final snapshot = await checkRemote(onProgress: onProgress);
    if (snapshot.needsConflict) {
      throw MusicServiceException(
        MusicServiceErrorCode.conflict,
        'Обнаружено расхождение с удалённым репозиторием.',
        snapshot: snapshot,
      );
    }
    if (snapshot.relation == SyncRelation.remoteAhead) {
      throw MusicServiceException(
        MusicServiceErrorCode.pullRequired,
        'В облаке есть изменения. Сначала стяните их.',
        snapshot: snapshot,
      );
    }
    onProgress?.call(const GitProgress(stage: 'Подготовка изменений…'));
    await _syncReadme();
    await _writeConfigArchive(_requireSecrets().archivePassword);
    final committed = await git.commitAll(
      repoDir: repoDir,
      message: message ?? 'Update music',
    );
    if (committed || snapshot.relation == SyncRelation.localAhead) {
      try {
        await git.push(
          repoDir: repoDir,
          branch: settings.branch,
          auth: _auth,
          onProgress: onProgress,
        );
      } on GitException catch (error) {
        if (error.code == GitErrorCode.nonFastForward) {
          final latest = await checkRemote();
          throw MusicServiceException(
            MusicServiceErrorCode.conflict,
            'Ветка в облаке изменилась во время отправки.',
            snapshot: latest,
            cause: error,
          );
        }
        rethrow;
      }
    }
    settings
      ..localDirty = false
      ..lastSyncAt = _clock().toUtc();
    await settingsStore.save();
  }

  Future<MusicLibrary> takeCloud({GitProgressCallback? onProgress}) async {
    _requireSession();
    await git.resetToRemote(
      repoDir: repoDir,
      branch: settings.branch,
      auth: _auth,
      onProgress: onProgress,
    );
    await _extractConfigArchive(_requireSecrets().archivePassword);
    _library = await MusicLibrary.load(repoDir, configDirectory: stateDir);
    settings
      ..localDirty = false
      ..lastSyncAt = _clock().toUtc();
    await settingsStore.save();
    return library;
  }

  Future<void> makeMineMain({GitProgressCallback? onProgress}) async {
    _requireSession();
    final snapshot = await checkRemote(onProgress: onProgress);
    onProgress?.call(const GitProgress(stage: 'Подготовка изменений…'));
    await _syncReadme();
    await git.commitAll(repoDir: repoDir, message: 'Make local state main');
    try {
      if (snapshot.remoteHead == null) {
        await git.push(
          repoDir: repoDir,
          branch: settings.branch,
          auth: _auth,
          onProgress: onProgress,
        );
      } else {
        await git.forcePushWithLease(
          repoDir: repoDir,
          branch: settings.branch,
          expectedRemoteSha: snapshot.remoteHead!,
          auth: _auth,
          onProgress: onProgress,
        );
      }
    } on GitException catch (error) {
      if (error.code == GitErrorCode.nonFastForward) {
        final latest = await checkRemote();
        throw MusicServiceException(
          MusicServiceErrorCode.conflict,
          'Ветка в облаке изменилась. Обновите состояние и повторите.',
          snapshot: latest,
          cause: error,
        );
      }
      rethrow;
    }
    settings
      ..localDirty = false
      ..lastSyncAt = _clock().toUtc();
    await settingsStore.save();
  }

  Future<String> trimHistory({GitProgressCallback? onProgress}) async {
    _requireSession();
    final snapshot = await checkRemote(onProgress: onProgress);
    if (!snapshot.isUpToDate || snapshot.hasLocalChanges) {
      throw const MusicServiceException(
        MusicServiceErrorCode.notSynced,
        'Компакт истории доступен только при синхронизированном состоянии без локальных изменений.',
      );
    }
    final newCommit = await git.trimHistory(
      repoDir: repoDir,
      branch: settings.branch,
      auth: _auth,
      message: 'Trim history',
      onProgress: onProgress,
    );
    settings.lastSyncAt = _clock().toUtc();
    await settingsStore.save();
    return newCommit;
  }

  Future<List<TrackMeta>> importTracks(
    List<File> sources, {
    String? parentFolderId,
    void Function(int done, int total)? onProgress,
  }) async {
    _requireSession();
    final password = _requireSecrets().archivePassword;
    final imported = <TrackMeta>[];
    var done = 0;
    for (final source in sources) {
      final fileName = source.path.split(Platform.pathSeparator).last;
      final ext = normalizeAudioExt(fileName);
      if (!supportedAudioExts.contains(ext)) {
        throw MusicServiceException(
          MusicServiceErrorCode.invalidInput,
          'Неподдерживаемый аудиоформат: $fileName',
        );
      }
      if (!await source.exists()) {
        throw MusicServiceException(
          MusicServiceErrorCode.ioFailure,
          'Файл не найден: $fileName',
        );
      }
      final id = MusicLibrary.generateId();
      await tmpDir.create(recursive: true);
      final tempArchive = File('${tmpDir.path}/import-$id.7z');
      try {
        await trackArchive.createArchive(
          source: source,
          outputFile: tempArchive,
          password: password,
        );
        final sourceSha = await TrackArchiveService.sha256OfFile(source);
        final archiveSha = await TrackArchiveService.sha256OfFile(tempArchive);
        final archiveSize = await tempArchive.length();
        final archiveFile = File('${library.mediaDir.path}/$id.7z');
        await library.mediaDir.create(recursive: true);
        await AtomicFile.copy(tempArchive, archiveFile);
        final title = fileName.toLowerCase().endsWith('.$ext')
            ? fileName.substring(0, fileName.length - ext.length - 1)
            : fileName;
        final meta = TrackMeta(
          id: id,
          name: fileName,
          ext: ext,
          title: title,
          artist: '',
          archiveSize: archiveSize,
          archiveSha256: archiveSha,
          sourceSha256: sourceSha,
          createdAt: _clock().toUtc(),
        );
        try {
          await library.addTrack(meta, parentId: parentFolderId);
        } catch (_) {
          if (await archiveFile.exists()) await archiveFile.delete();
          rethrow;
        }
        imported.add(meta);
        await _writeConfigArchive(password);
        await markLocalDirty();
        done++;
        onProgress?.call(done, sources.length);
      } finally {
        if (await tempArchive.exists()) {
          await tempArchive.delete();
        }
      }
    }
    return imported;
  }

  Future<MusicTreeEntry> createFolder(String name, {String? parentId}) async {
    _requireSession();
    final folder = await library.createFolder(name, parentId: parentId);
    await _writeConfigArchive(_requireSecrets().archivePassword);
    await markLocalDirty();
    return folder;
  }

  Future<void> renameFolder(String id, String newName) async {
    _requireSession();
    await library.renameFolder(id, newName);
    await _writeConfigArchive(_requireSecrets().archivePassword);
    await markLocalDirty();
  }

  Future<void> deleteFolder(String id) async {
    _requireSession();
    final removed = await library.deleteFolder(id);
    await _deleteTrackFiles(removed);
    await _writeConfigArchive(_requireSecrets().archivePassword);
    await markLocalDirty();
  }

  Future<void> renameTrack(String id, String newTitle) async {
    _requireSession();
    await library.renameTrack(id, newTitle);
    await _writeConfigArchive(_requireSecrets().archivePassword);
    await markLocalDirty();
  }

  Future<void> moveTrack(String id, {String? targetFolderId}) async {
    _requireSession();
    await library.moveTrack(id, targetFolderId: targetFolderId);
    await _writeConfigArchive(_requireSecrets().archivePassword);
    await markLocalDirty();
  }

  Future<void> deleteTrack(String id) async {
    _requireSession();
    final removed = await library.deleteTrack(id);
    await _deleteTrackFiles([removed]);
    await _writeConfigArchive(_requireSecrets().archivePassword);
    await markLocalDirty();
  }

  Future<void> reorderChildren({
    String? parentFolderId,
    required List<String> orderedIds,
  }) async {
    _requireSession();
    await library.reorderChildren(
      parentFolderId: parentFolderId,
      orderedIds: orderedIds,
    );
    await _writeConfigArchive(_requireSecrets().archivePassword);
    await markLocalDirty();
  }

  Future<void> _deleteTrackFiles(List<TrackMeta> tracks) async {
    for (final track in tracks) {
      final file = File('${library.mediaDir.path}/${track.id}.7z');
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<File> prepareTrack(
    TrackMeta track, {
    Set<String> protectedIds = const {},
  }) async {
    _requireSession();
    final archiveFile = File('${library.mediaDir.path}/${track.id}.7z');
    if (!await archiveFile.exists()) {
      throw MusicServiceException(
        MusicServiceErrorCode.ioFailure,
        'Архив трека не найден: ${track.name}',
      );
    }
    return cache.prepare(
      track: track,
      archiveFile: archiveFile,
      archiveService: trackArchive,
      password: _requireSecrets().archivePassword,
      protectedIds: protectedIds,
    );
  }

  Future<String> createBackup({
    Directory? destinationDirectory,
    String? safTreeUri,
    BackupProgressCallback? onProgress,
  }) async {
    _requireSession();
    final backup = BackupService(
      tempRoot: tmpDir,
      archiveService: trackArchive,
      password: _requireSecrets().archivePassword,
    );
    if (safTreeUri != null && safTreeUri.isNotEmpty) {
      return backup.backupToSaf(
        library: library,
        treeUri: safTreeUri,
        onProgress: onProgress,
      );
    }
    if (destinationDirectory == null) {
      throw const MusicServiceException(
        MusicServiceErrorCode.invalidInput,
        'Не выбрана папка для бэкапа.',
      );
    }
    return backup.backupToDirectory(
      library: library,
      parentDirectory: destinationDirectory,
      onProgress: onProgress,
    );
  }

  Future<String?> wipeLocalData() async {
    closeSession();
    String? warning;
    try {
      await vault.delete();
    } on SecretStoreUnavailable catch (error) {
      warning =
          'Не удалось очистить системное хранилище секретов: ${error.reason}\n${error.hint}';
    } catch (error) {
      warning = 'Не удалось очистить системное хранилище секретов: $error';
    }
    if (await appDataDir.exists()) {
      await appDataDir.delete(recursive: true);
    }
    await appDataDir.create(recursive: true);
    _hardenPermissions(appDataDir);
    settingsStore.settings = LocalSettings();
    await settingsStore.save();
    return warning;
  }

  VaultSecrets _requireSecrets() {
    final secrets = _sessionSecrets;
    if (secrets == null) {
      throw const MusicServiceException(
        MusicServiceErrorCode.noSession,
        'Сессия не открыта.',
      );
    }
    return secrets;
  }

  void _requireSession() {
    if (!hasSession) {
      throw const MusicServiceException(
        MusicServiceErrorCode.noSession,
        'Сессия не открыта.',
      );
    }
  }

  static void _hardenPermissions(Directory dir) {
    if (Platform.isAndroid || Platform.isWindows) return;
    try {
      Process.runSync('chmod', ['700', dir.path]);
    } on ProcessException {
      // Best-effort.
    }
  }
}

class SecretStoreVaultHint {
  static const String text =
      'Linux: установите и запустите keyring (sudo apt install gnome-keyring libsecret-1-0). '
      'Windows: используется DPAPI/Credential Manager. '
      'Android: используется Android Keystore.';
}
