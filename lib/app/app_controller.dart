import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/app/music_service.dart';
import '../core/archive/archive_errors.dart';
import '../core/playback/playback_controller.dart';
import '../core/security/secret_vault.dart';
import '../core/settings/local_settings.dart';
import '../core/state/music_config.dart';
import '../core/sync/git_client.dart';
import '../core/sync/git_models.dart';

enum AppPhase { loading, setup, credentials, ready }

class OperationProgress {
  const OperationProgress({required this.stage, this.fraction, this.detail});
  final String stage;
  final double? fraction;
  final String? detail;
}

class AppController extends ChangeNotifier {
  AppController({required this.service, required this.playback});

  final MusicService service;
  final PlaybackController playback;

  AppPhase _phase = AppPhase.loading;
  bool _busy = false;
  bool _fallbackRequired = false;
  String? _lastError;
  String? _lastInfo;
  String? _setupWarning;
  String? _vaultWarning;
  OperationProgress? _progress;
  SyncSnapshot? _remoteSnapshot;
  SyncSnapshot? _conflictSnapshot;
  bool _showPullPrompt = false;

  AppPhase get phase => _phase;
  bool get busy => _busy;
  bool get fallbackRequired => _fallbackRequired;
  String? get lastError => _lastError;
  String? get lastInfo => _lastInfo;
  String? get setupWarning => _setupWarning;
  String? get vaultWarning => _vaultWarning;
  OperationProgress? get progress => _progress;
  SyncSnapshot? get remoteSnapshot => _remoteSnapshot;
  SyncSnapshot? get conflictSnapshot => _conflictSnapshot;
  bool get showPullPrompt => _showPullPrompt;
  LocalSettings get settings => service.settings;
  String gitErrorMessage(GitException error) => _gitErrorText(error);
  String archiveErrorMessage(ArchiveException error) =>
      _archiveErrorText(error);

  void clearMessages() {
    _lastError = null;
    _lastInfo = null;
    notifyListeners();
  }

  void clearSetupWarning() {
    _setupWarning = null;
    notifyListeners();
  }

  void dismissPullPrompt() {
    _showPullPrompt = false;
    notifyListeners();
  }

  Future<void> bootstrap() async {
    if (_phase != AppPhase.loading) return;
    if (!service.isInitialized) {
      _phase = AppPhase.setup;
      notifyListeners();
      return;
    }
    await _openFromVault();
  }

  Future<void> _openFromVault() async {
    _busy = true;
    _lastError = null;
    _vaultWarning = null;
    notifyListeners();
    try {
      VaultSecrets? secrets;
      try {
        secrets = await service.vault.read();
      } on SecretStoreUnavailable catch (error) {
        _fallbackRequired = true;
        _vaultWarning = '${error.reason}\n${error.hint}';
        secrets = null;
      }
      if (secrets == null || secrets.archivePassword.isEmpty) {
        _fallbackRequired = true;
        _phase = AppPhase.credentials;
        return;
      }
      await service.openSession(
        archivePassword: secrets.archivePassword,
        gitToken: secrets.gitToken,
      );
      _fallbackRequired = false;
      _phase = AppPhase.ready;
      unawaitedCheckRemote();
    } catch (error) {
      _fallbackRequired = true;
      _lastError = error.toString();
      _phase = AppPhase.credentials;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  void unawaitedCheckRemote() {
    Future<void>.microtask(() async {
      await checkRemote(silent: true);
    });
  }

  Future<bool> setup({
    required String repoUrl,
    required String branch,
    required String token,
    required String password,
  }) async {
    _busy = true;
    _lastError = null;
    _setupWarning = null;
    _progress = const OperationProgress(stage: 'Подключение к Git…');
    notifyListeners();
    try {
      final outcome = await service.initialize(
        repoUrl: repoUrl,
        branch: branch,
        token: token,
        archivePassword: password,
        onProgress: _updateProgress,
      );
      _setupWarning = outcome.warning;
      _progress = null;
      _phase = AppPhase.ready;
      unawaitedCheckRemote();
      return true;
    } on MusicServiceException catch (error) {
      _lastError = error.message;
      return false;
    } on ArchiveException catch (error) {
      _lastError = _archiveErrorText(error);
      return false;
    } on GitException catch (error) {
      _lastError = _gitErrorText(error);
      return false;
    } catch (error) {
      _lastError = 'Ошибка инициализации: $error';
      return false;
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<bool> submitCredentials({
    required String password,
    required String token,
  }) async {
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      await service.openSession(archivePassword: password, gitToken: token);
      _fallbackRequired = false;
      _phase = AppPhase.ready;
      unawaitedCheckRemote();
      return true;
    } on MusicServiceException catch (error) {
      _lastError = error.message;
      return false;
    } on GitException catch (error) {
      _lastError = _gitErrorText(error);
      return false;
    } catch (error) {
      _lastError = 'Не удалось открыть библиотеку: $error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<bool> wipeAllData() async {
    _busy = true;
    _lastError = null;
    _lastInfo = null;
    notifyListeners();
    try {
      final warning = await service.wipeLocalData();
      if (playback.hasTrack) await playback.stop();
      _phase = AppPhase.setup;
      _fallbackRequired = false;
      _remoteSnapshot = null;
      _conflictSnapshot = null;
      _showPullPrompt = false;
      _setupWarning = warning;
      _lastInfo = warning == null
          ? 'Локальные данные удалены с устройства.'
          : 'Локальные данные удалены. $warning';
      return true;
    } catch (error) {
      _lastError = 'Не удалось стереть данные: $error';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _updateProgress(GitProgress progress) async {
    if (!_busy) return;
    _progress = OperationProgress(
      stage: progress.stage,
      fraction: progress.fraction,
      detail: progress.detail,
    );
    notifyListeners();
  }

  Future<void> importTracks(List<File> files, {String? parentFolderId}) async {
    if (files.isEmpty) return;
    _busy = true;
    _lastError = null;
    _progress = OperationProgress(
      stage: 'Шифрование и импорт треков…',
      fraction: 0,
      detail: '0 / ${files.length}',
    );
    notifyListeners();
    try {
      await service.importTracks(
        files,
        parentFolderId: parentFolderId,
        onProgress: (done, total) {
          _progress = OperationProgress(
            stage: 'Шифрование и импорт треков…',
            fraction: total == 0 ? null : done / total,
            detail: '$done / $total',
          );
          notifyListeners();
        },
      );
    } on MusicServiceException catch (error) {
      _lastError = error.message;
    } on ArchiveException catch (error) {
      _lastError = _archiveErrorText(error);
    } catch (error) {
      _lastError = 'Не удалось импортировать треки: $error';
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<void> createFolder(String name, {String? parentId}) async {
    try {
      await service.createFolder(name, parentId: parentId);
    } on MusicConfigException catch (error) {
      _lastError = error.message;
    } catch (error) {
      _lastError = 'Не удалось создать папку: $error';
    }
    notifyListeners();
  }

  Future<void> renameFolder(String id, String newName) async {
    try {
      await service.renameFolder(id, newName);
    } on MusicConfigException catch (error) {
      _lastError = error.message;
    } catch (error) {
      _lastError = 'Не удалось переименовать папку: $error';
    }
    notifyListeners();
  }

  Future<void> deleteFolder(String id) async {
    _busy = true;
    notifyListeners();
    try {
      final removedIds = service.library.trackIdsInFolder(id);
      if (playback.hasAnyTrack(removedIds)) {
        await playback.stop();
      }
      await service.deleteFolder(id);
    } on MusicConfigException catch (error) {
      _lastError = error.message;
    } catch (error) {
      _lastError = 'Не удалось удалить папку: $error';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> renameTrack(String id, String newTitle) async {
    try {
      await service.renameTrack(id, newTitle);
    } on MusicConfigException catch (error) {
      _lastError = error.message;
    } catch (error) {
      _lastError = 'Не удалось переименовать трек: $error';
    }
    notifyListeners();
  }

  Future<void> moveTrack(String id, {String? targetFolderId}) async {
    try {
      await service.moveTrack(id, targetFolderId: targetFolderId);
    } on MusicConfigException catch (error) {
      _lastError = error.message;
    } catch (error) {
      _lastError = 'Не удалось переместить трек: $error';
    }
    notifyListeners();
  }

  Future<void> deleteTrack(String id) async {
    try {
      if (playback.hasAnyTrack([id])) {
        await playback.stop();
      }
      await service.deleteTrack(id);
    } on MusicConfigException catch (error) {
      _lastError = error.message;
    } catch (error) {
      _lastError = 'Не удалось удалить трек: $error';
    }
    notifyListeners();
  }

  Future<void> reorderChildren({
    String? parentFolderId,
    required List<String> orderedIds,
  }) async {
    try {
      await service.reorderChildren(
        parentFolderId: parentFolderId,
        orderedIds: orderedIds,
      );
    } on MusicConfigException catch (error) {
      _lastError = error.message;
    } catch (error) {
      _lastError = 'Не удалось изменить порядок: $error';
    }
    notifyListeners();
  }

  Future<List<GitCommit>> fetchRemoteCommits({
    GitProgressCallback? onProgress,
  }) {
    return service.remoteCommits(limit: 50, onProgress: onProgress);
  }

  Future<String?> createBackup({
    Directory? destinationDirectory,
    String? safTreeUri,
  }) async {
    _busy = true;
    _lastError = null;
    _progress = const OperationProgress(stage: 'Создание бэкапа…');
    notifyListeners();
    try {
      final result = await service.createBackup(
        destinationDirectory: destinationDirectory,
        safTreeUri: safTreeUri,
        onProgress: (progress) {
          _progress = OperationProgress(
            stage: progress.stage,
            fraction: progress.fraction,
            detail: progress.detail,
          );
          notifyListeners();
        },
      );
      _lastInfo = 'Бэкап сохранён: $result';
      return result;
    } on MusicServiceException catch (error) {
      _lastError = error.message;
      return null;
    } catch (error) {
      _lastError = 'Не удалось создать бэкап: $error';
      return null;
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<void> checkRemote({bool silent = false}) async {
    if (!service.hasSession) return;
    if (!silent) {
      _busy = true;
      _lastError = null;
      _lastInfo = null;
      _progress = const OperationProgress(stage: 'Проверка облака…');
      notifyListeners();
    }
    try {
      final snapshot = await service.checkRemote(
        onProgress: silent ? null : _updateProgress,
      );
      _remoteSnapshot = snapshot;
      _conflictSnapshot = snapshot.needsConflict ? snapshot : null;
      _showPullPrompt = snapshot.canPullCleanly;
      if (!silent) {
        _lastError = null;
        if (!snapshot.needsConflict && !snapshot.canPullCleanly) {
          _lastInfo = 'Изменений в облаке нет';
        }
      }
    } on GitException catch (error) {
      if (!silent) _lastError = _gitErrorText(error);
    } catch (error) {
      if (!silent) _lastError = 'Не удалось проверить облако: $error';
    } finally {
      if (!silent) {
        _busy = false;
        _progress = null;
      }
      notifyListeners();
    }
  }

  Future<bool> commitAndPush() async {
    _busy = true;
    _lastError = null;
    _progress = const OperationProgress(stage: 'Фиксация состояния…');
    notifyListeners();
    try {
      await service.commitAndPush(onProgress: _updateProgress);
      _conflictSnapshot = null;
      _showPullPrompt = false;
      _lastInfo = 'Состояние зафиксировано и отправлено в Git.';
      return true;
    } on MusicServiceException catch (error) {
      _handleServiceError(error);
      return false;
    } on GitException catch (error) {
      _lastError = _gitErrorText(error);
      return false;
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<bool> pull() async {
    _busy = true;
    _lastError = null;
    _progress = const OperationProgress(stage: 'Стягивание из Git…');
    notifyListeners();
    try {
      await service.pullClean(onProgress: _updateProgress);
      _conflictSnapshot = null;
      _showPullPrompt = false;
      _lastInfo = 'Состояние стянуто из облака.';
      return true;
    } on MusicServiceException catch (error) {
      _handleServiceError(error);
      return false;
    } on GitException catch (error) {
      _lastError = _gitErrorText(error);
      return false;
    } catch (error) {
      _lastError = 'Не удалось стянуть состояние: $error';
      return false;
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<bool> takeCloud() async {
    _busy = true;
    _lastError = null;
    _progress = const OperationProgress(stage: 'Получение версии из облака…');
    notifyListeners();
    try {
      await service.takeCloud(onProgress: _updateProgress);
      _conflictSnapshot = null;
      _showPullPrompt = false;
      _lastInfo = 'Взята версия из облака.';
      return true;
    } on MusicServiceException catch (error) {
      _handleServiceError(error);
      return false;
    } on GitException catch (error) {
      _lastError = _gitErrorText(error);
      return false;
    } catch (error) {
      _lastError = 'Не удалось взять версию из облака: $error';
      return false;
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<bool> makeMineMain() async {
    _busy = true;
    _lastError = null;
    _progress = const OperationProgress(stage: 'Отправка локальной версии…');
    notifyListeners();
    try {
      await service.makeMineMain(onProgress: _updateProgress);
      _conflictSnapshot = null;
      _showPullPrompt = false;
      _lastInfo = 'Локальное состояние сделано главным.';
      return true;
    } on MusicServiceException catch (error) {
      _handleServiceError(error);
      return false;
    } on GitException catch (error) {
      _lastError = _gitErrorText(error);
      return false;
    } catch (error) {
      _lastError = 'Не удалось сделать локальное состояние главным: $error';
      return false;
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  Future<bool> trimHistory() async {
    _busy = true;
    _lastError = null;
    _progress = const OperationProgress(stage: 'Компакт истории…');
    notifyListeners();
    try {
      await service.trimHistory(onProgress: _updateProgress);
      _lastInfo = 'История Git скомпактирована.';
      return true;
    } on MusicServiceException catch (error) {
      _lastError = error.message;
      return false;
    } on GitException catch (error) {
      _lastError = _gitErrorText(error);
      return false;
    } catch (error) {
      _lastError = 'Не удалось скомпактировать историю: $error';
      return false;
    } finally {
      _busy = false;
      _progress = null;
      notifyListeners();
    }
  }

  void _handleServiceError(MusicServiceException error) {
    if (error.snapshot != null) {
      _remoteSnapshot = error.snapshot;
      _conflictSnapshot = error.snapshot!.needsConflict
          ? error.snapshot
          : _conflictSnapshot;
    }
    _lastError = error.message;
  }

  String _archiveErrorText(ArchiveException error) {
    switch (error.code) {
      case ArchiveErrorCode.wrongPasswordOrCorrupt:
        return 'Неверный пароль 7z или архив повреждён.';
      case ArchiveErrorCode.headersNotEncrypted:
        return 'Заголовки архива не зашифрованы.';
      case ArchiveErrorCode.dataNotEncrypted:
        return 'Данные архива не зашифрованы AES-256.';
      case ArchiveErrorCode.archiveNotFound:
        return 'Архив не найден.';
      case ArchiveErrorCode.sevenZipNotFound:
        return 'Не найден 7z. Установите 7-Zip или задайте MUSIC_7Z_PATH.';
      case ArchiveErrorCode.invalidPassword:
        return 'Некорректный пароль 7z.';
      case ArchiveErrorCode.unsafeArchivePath:
        return 'Архив содержит недопустимые пути.';
      case ArchiveErrorCode.processFailed:
      case ArchiveErrorCode.invalidArchive:
      case ArchiveErrorCode.ioFailure:
        return 'Ошибка работы с архивом: ${error.message}';
    }
  }

  String _gitErrorText(GitException error) {
    switch (error.code) {
      case GitErrorCode.authFailed:
        return 'Git отклонил авторизацию. Проверьте PAT.';
      case GitErrorCode.network:
        return 'Нет связи с Git-репозиторием.';
      case GitErrorCode.nonFastForward:
        return 'Ветка в облаке изменилась. Обновите состояние.';
      case GitErrorCode.invalidBranch:
      case GitErrorCode.branchMissing:
      case GitErrorCode.notSynced:
      case GitErrorCode.dirtyWorkingTree:
        return error.message;
      case GitErrorCode.gitNotFound:
        return 'Не найден git. Установите Git.';
      case GitErrorCode.timeout:
        return 'Операция Git заняла слишком много времени.';
      case GitErrorCode.notARepository:
      case GitErrorCode.commandFailed:
        return 'Ошибка Git: ${error.message}';
    }
  }
}
