import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../app/app_controller.dart';
import '../core/playback/playback_controller.dart';
import '../core/state/music_config.dart';
import '../core/state/music_library.dart';
import '../core/sync/git_models.dart';
import 'file_actions.dart';
import 'remote_commits_dialog.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.controller,
    required this.fileActions,
  });
  final AppController controller;
  final FileActions fileActions;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final Set<String> _expandedFolders = <String>{};
  String? _shownError;
  String? _shownInfo;
  bool _dialogVisible = false;
  bool _setupWarningShown = false;
  String? _conflictKeyShown;
  String _lastPlaybackKey = '';

  AppController get controller => widget.controller;
  PlaybackController get playback => controller.playback;

  @override
  void initState() {
    super.initState();
    controller.addListener(_onControllerChanged);
    playback.addListener(_onPlaybackChanged);
  }

  @override
  void dispose() {
    controller.removeListener(_onControllerChanged);
    playback.removeListener(_onPlaybackChanged);
    super.dispose();
  }

  void _onPlaybackChanged() {
    if (!mounted) return;
    final key = '${playback.currentTrack?.id}|${playback.playing}';
    if (key == _lastPlaybackKey) return;
    _lastPlaybackKey = key;
    setState(() {});
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final error = controller.lastError;
    if (error != null && error != _shownError) {
      _shownError = error;
      _showSnack(error);
    } else if (error == null) {
      _shownError = null;
    }
    final info = controller.lastInfo;
    if (info != null && info != _shownInfo) {
      _shownInfo = info;
      _showSnack(info);
    } else if (info == null) {
      _shownInfo = null;
    }
    if (controller.setupWarning != null && !_setupWarningShown) {
      _setupWarningShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showSetupWarning();
      });
    }
    final conflict = controller.conflictSnapshot;
    if (conflict != null && !_dialogVisible) {
      final key = '${conflict.localHead}-${conflict.remoteHead}';
      if (key != _conflictKeyShown) {
        _conflictKeyShown = key;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_dialogVisible) _showConflictDialog();
        });
      }
    }
  }

  void _showSnack(String text) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _showSetupWarning() async {
    final warning = controller.setupWarning;
    if (warning == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Системное хранилище недоступно'),
        content: Text(warning),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
    controller.clearSetupWarning();
  }

  Future<void> _showConflictDialog() async {
    if (_dialogVisible || !mounted) return;
    final snapshot = controller.conflictSnapshot;
    if (snapshot == null) return;
    _dialogVisible = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final busy = controller.busy;
            return AlertDialog(
              title: const Text('Конфликт версий'),
              content: Text(
                snapshot.relation == SyncRelation.diverged
                    ? 'Локальная история и история в облаке разошлись. '
                          'Выберите, какую версию считать главной.'
                    : 'В облаке есть изменения, а локально также есть '
                          'несохранённые изменения. Выберите действие.',
              ),
              actions: [
                TextButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final ok = await controller.takeCloud();
                          if (ok && dialogContext.mounted) {
                            Navigator.of(dialogContext).pop();
                          } else if (dialogContext.mounted) {
                            setDialogState(() {});
                          }
                        },
                  child: const Text('Взять версию из облака'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final ok = await controller.makeMineMain();
                          if (ok && dialogContext.mounted) {
                            Navigator.of(dialogContext).pop();
                          } else if (dialogContext.mounted) {
                            setDialogState(() {});
                          }
                        },
                  child: const Text('Сделать моё состояние главным'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => Navigator.of(dialogContext).pop(),
                  child: const Text('Закрыть'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      _dialogVisible = false;
    }
  }

  Future<void> _ensureNotificationPermission() async {
    if (!Platform.isAndroid) return;
    try {
      await Permission.notification.request();
    } catch (_) {}
  }

  Future<void> _importTracks({String? parentId}) async {
    final paths = await widget.fileActions.pickAudioFiles();
    if (paths.isEmpty) return;
    await controller.importTracks(
      paths.map(File.new).toList(),
      parentFolderId: parentId,
    );
    if (parentId != null && mounted) {
      setState(() => _expandedFolders.add(parentId));
    }
  }

  Future<void> _createFolder({String? parentId}) async {
    final nameController = TextEditingController();
    String? localError;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(parentId == null ? 'Новая папка' : 'Новая подпапка'),
          content: TextField(
            controller: nameController,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Имя папки',
              errorText: localError,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                final value = nameController.text.trim();
                if (value.isEmpty) {
                  setDialogState(
                    () => localError = 'Имя папки не может быть пустым.',
                  );
                } else {
                  Navigator.of(context).pop(value);
                }
              },
              child: const Text('Создать'),
            ),
          ],
        ),
      ),
    );
    nameController.dispose();
    if (name == null) return;
    await controller.createFolder(name, parentId: parentId);
    if (mounted && parentId != null) {
      setState(() => _expandedFolders.add(parentId));
    }
  }

  Future<void> _renameFolder(MusicTreeEntry folder) async {
    final nameController = TextEditingController(text: folder.name);
    String? localError;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Переименовать папку'),
          content: TextField(
            controller: nameController,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Имя папки',
              errorText: localError,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                final value = nameController.text.trim();
                if (value.isEmpty) {
                  setDialogState(
                    () => localError = 'Имя папки не может быть пустым.',
                  );
                } else {
                  Navigator.of(context).pop(value);
                }
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    nameController.dispose();
    if (name == null) return;
    await controller.renameFolder(folder.id, name);
  }

  Future<void> _deleteFolder(MusicTreeEntry folder) async {
    final count = _countTracks(folder);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить папку?'),
        content: Text(
          count == 0
              ? 'Папка «${folder.name}» будет удалена.'
              : 'Папка «${folder.name}» и все треки внутри ($count) будут удалены.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFB3261E),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.deleteFolder(folder.id);
    }
  }

  Future<void> _renameTrack(TrackMeta track) async {
    final textController = TextEditingController(text: track.title);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Переименовать трек'),
        content: TextField(
          controller: textController,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Название'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(textController.text),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    textController.dispose();
    if (result != null) await controller.renameTrack(track.id, result);
  }

  Future<void> _moveTrack(TrackMeta track) async {
    final folders = controller.service.library.folderList();
    final target = await showDialog<String?>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Переместить трек'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(''),
            child: const Row(
              children: [
                Icon(Icons.folder_outlined, size: 20),
                SizedBox(width: 10),
                Text('Корень'),
              ],
            ),
          ),
          for (final folder in folders)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(folder.id),
              child: Padding(
                padding: EdgeInsets.only(left: folder.depth * 16.0),
                child: Row(
                  children: [
                    const Icon(Icons.folder_outlined, size: 20),
                    const SizedBox(width: 10),
                    Expanded(child: Text(folder.path)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (target == null) return;
    await controller.moveTrack(
      track.id,
      targetFolderId: target.isEmpty ? null : target,
    );
  }

  Future<void> _deleteTrack(TrackMeta track) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить трек?'),
        content: Text(
          '«${track.title}» будет удалён из библиотеки и рабочей копии.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFB3261E),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.deleteTrack(track.id);
  }

  Future<void> _confirmCommit() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Зафиксировать состояние?'),
        content: const Text(
          'Изменения библиотеки будут закоммичены и отправлены в Git.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Зафиксировать'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.commitAndPush();
  }

  Future<void> _confirmPull() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Стянуть состояние?'),
        content: const Text(
          'Библиотека будет обновлена из Git-репозитория. '
          'Неизменённые треки повторно не скачиваются.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Стянуть'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.pull();
  }

  Future<void> _showRemoteCommits() async {
    await showDialog<void>(
      context: context,
      builder: (_) => RemoteCommitsDialog(controller: controller),
    );
  }

  Future<void> _createBackup() async {
    final destination = await widget.fileActions.pickBackupDestination();
    if (destination == null) return;
    if (destination.isSaf) {
      await controller.createBackup(safTreeUri: destination.safUri);
    } else if (destination.path != null) {
      await controller.createBackup(
        destinationDirectory: Directory(destination.path!),
      );
    }
  }

  Future<void> _trimHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Компакт истории?'),
        content: const Text(
          'История будет сжата в один коммит с текущим состоянием. '
          'Внимание: после force-push другое устройство может потерять общего '
          'предка и заново скачать все .7z-файлы. Делайте компакт только при '
          'необходимости.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Компактировать'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.trimHistory();
  }

  Future<void> _wipeAllData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Стереть локальные данные?'),
        content: const Text(
          'Будут удалены локальный репозиторий, кэш, настройки и секреты '
          'из системного хранилища. Данные в Git останутся.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFB3261E),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Стереть'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.wipeAllData();
  }

  int _countTracks(MusicTreeEntry entry) {
    if (entry.isTrack) return 1;
    return entry.children.fold(0, (sum, child) => sum + _countTracks(child));
  }

  List<Widget> _buildLevel(
    List<MusicTreeEntry> entries,
    int depth,
    String? parentId,
  ) {
    if (entries.isEmpty) return const [];
    return [
      ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        itemCount: entries.length,
        onReorderItem: (oldIndex, newIndex) {
          final reordered = List<MusicTreeEntry>.from(entries);
          final moved = reordered.removeAt(oldIndex);
          reordered.insert(newIndex, moved);
          unawaited(
            controller.reorderChildren(
              parentFolderId: parentId,
              orderedIds: reordered.map((e) => e.id).toList(),
            ),
          );
        },
        itemBuilder: (context, index) {
          final entry = entries[index];
          if (entry.isFolder) {
            final expanded = _expandedFolders.contains(entry.id);
            final count = _countTracks(entry);
            return Column(
              key: ValueKey('folder-item:${entry.id}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ReorderableDragStartListener(
                      index: index,
                      child: const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: Icon(
                          Icons.drag_indicator,
                          color: Color(0xFFCCCCCC),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListTile(
                        contentPadding: EdgeInsets.only(
                          left: 8.0 + depth * 14,
                          right: 4,
                        ),
                        leading: Icon(
                          expanded
                              ? Icons.folder_open_outlined
                              : Icons.folder_outlined,
                          color: const Color(0xFF8A8A8A),
                        ),
                        title: Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                          ),
                        ),
                        subtitle: Text(
                          '$count треков',
                          style: const TextStyle(color: Color(0xFF777777)),
                        ),
                        onTap: () {
                          setState(() {
                            if (expanded) {
                              _expandedFolders.remove(entry.id);
                            } else {
                              _expandedFolders.add(entry.id);
                            }
                          });
                        },
                        trailing: PopupMenuButton<String>(
                          tooltip: 'Действия с папкой',
                          onSelected: (value) {
                            switch (value) {
                              case 'tracks':
                                unawaited(_importTracks(parentId: entry.id));
                              case 'subfolder':
                                unawaited(_createFolder(parentId: entry.id));
                              case 'rename':
                                unawaited(_renameFolder(entry));
                              case 'delete':
                                unawaited(_deleteFolder(entry));
                            }
                          },
                          itemBuilder: (context) => const [
                            PopupMenuItem(
                              value: 'tracks',
                              child: Text('Добавить треки'),
                            ),
                            PopupMenuItem(
                              value: 'subfolder',
                              child: Text('Создать подпапку'),
                            ),
                            PopupMenuItem(
                              value: 'rename',
                              child: Text('Переименовать'),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text('Удалить'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (expanded)
                  ..._buildLevel(entry.children, depth + 1, entry.id),
              ],
            );
          }
          final track = controller.service.library.track(entry.id);
          if (track == null) {
            return const SizedBox.shrink(key: ValueKey('missing-track'));
          }
          final isCurrent = playback.currentTrack?.id == track.id;
          return Row(
            key: ValueKey('track-item:${entry.id}'),
            children: [
              ReorderableDragStartListener(
                index: index,
                child: const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(Icons.drag_indicator, color: Color(0xFFCCCCCC)),
                ),
              ),
              Expanded(
                child: ListTile(
                  selected: isCurrent,
                  selectedTileColor: const Color(0x14D94F3D),
                  contentPadding: EdgeInsets.only(
                    left: 8.0 + depth * 14,
                    right: 4,
                  ),
                  leading: Icon(
                    isCurrent && playback.playing
                        ? Icons.graphic_eq
                        : Icons.music_note,
                    color: isCurrent
                        ? const Color(0xFFD94F3D)
                        : const Color(0xFF999999),
                  ),
                  title: Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                      color: isCurrent
                          ? const Color(0xFFD94F3D)
                          : const Color(0xFF1F1F1F),
                    ),
                  ),
                  subtitle: Text(
                    track.artist.isEmpty ? track.name : track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFF777777)),
                  ),
                  onTap: () async {
                    await _ensureNotificationPermission();
                    await playback.playFromTrack(
                      track,
                      controller.service.library,
                    );
                  },
                  trailing: PopupMenuButton<String>(
                    tooltip: 'Действия с треком',
                    onSelected: (value) {
                      switch (value) {
                        case 'rename':
                          unawaited(_renameTrack(track));
                        case 'move':
                          unawaited(_moveTrack(track));
                        case 'delete':
                          unawaited(_deleteTrack(track));
                      }
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(
                        value: 'rename',
                        child: Text('Переименовать'),
                      ),
                      PopupMenuItem(value: 'move', child: Text('Переместить')),
                      PopupMenuItem(value: 'delete', child: Text('Удалить')),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final library = controller.service.library;
        final tree = library.tree;
        return Stack(
          children: [
            Scaffold(
              appBar: AppBar(
                title: const Text('Музыка'),
                actions: [
                  IconButton(
                    tooltip: 'Зафиксировать состояние',
                    icon: controller.busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cloud_upload_outlined),
                    onPressed: controller.busy ? null : _confirmCommit,
                  ),
                  IconButton(
                    tooltip: 'Стянуть состояние',
                    icon: const Icon(Icons.cloud_download_outlined),
                    onPressed: controller.busy ? null : _confirmPull,
                  ),
                  IconButton(
                    tooltip: 'История коммитов',
                    icon: const Icon(Icons.history),
                    onPressed: controller.busy ? null : _showRemoteCommits,
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Меню',
                    onSelected: (value) {
                      switch (value) {
                        case 'check':
                          controller.checkRemote();
                        case 'trim':
                          _trimHistory();
                        case 'backup':
                          _createBackup();
                        case 'commits':
                          _showRemoteCommits();
                        case 'wipe':
                          _wipeAllData();
                      }
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(
                        value: 'check',
                        child: Text('Проверить облако'),
                      ),
                      PopupMenuItem(
                        value: 'trim',
                        child: Text('Компакт истории'),
                      ),
                      PopupMenuItem(
                        value: 'backup',
                        child: Text('Сохранить бэкап'),
                      ),
                      PopupMenuItem(
                        value: 'commits',
                        child: Text('История коммитов'),
                      ),
                      PopupMenuItem(
                        value: 'wipe',
                        child: Text('Стереть локальные данные'),
                      ),
                    ],
                  ),
                ],
              ),
              body: Column(
                children: [
                  if (controller.showPullPrompt)
                    Material(
                      color: const Color(0xFFEAF4FF),
                      child: ListTile(
                        leading: const Icon(
                          Icons.cloud_download_outlined,
                          color: Color(0xFF1A6FC4),
                        ),
                        title: const Text('В облаке есть изменения'),
                        subtitle: const Text('Стянуть актуальное состояние?'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: controller.dismissPullPrompt,
                              child: const Text('Позже'),
                            ),
                            FilledButton(
                              onPressed: controller.busy
                                  ? null
                                  : () => controller.pull(),
                              child: const Text('Стянуть'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (controller.conflictSnapshot != null)
                    Material(
                      color: const Color(0xFFFFF2E0),
                      child: ListTile(
                        leading: const Icon(
                          Icons.warning_amber_rounded,
                          color: Color(0xFFB86A00),
                        ),
                        title: const Text('Есть конфликт версий'),
                        trailing: FilledButton(
                          onPressed: controller.busy
                              ? null
                              : _showConflictDialog,
                          child: const Text('Разрешить'),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          TextButton.icon(
                            onPressed: controller.busy
                                ? null
                                : () => _importTracks(),
                            icon: const Icon(Icons.add),
                            label: const Text('Добавить треки'),
                          ),
                          const SizedBox(width: 4),
                          TextButton.icon(
                            onPressed: controller.busy
                                ? null
                                : () => _createFolder(),
                            icon: const Icon(Icons.create_new_folder_outlined),
                            label: const Text('Новая папка'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: tree.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.queue_music,
                                    size: 56,
                                    color: Color(0xFF999999),
                                  ),
                                  const SizedBox(height: 16),
                                  const Text(
                                    'Музыки пока нет',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  const Text(
                                    'Добавьте треки или создайте папки',
                                    style: TextStyle(color: Color(0xFF777777)),
                                  ),
                                  const SizedBox(height: 20),
                                  FilledButton.icon(
                                    onPressed: controller.busy
                                        ? null
                                        : () => _importTracks(),
                                    icon: const Icon(Icons.add),
                                    label: const Text('Добавить треки'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.only(bottom: 16),
                            children: _buildLevel(tree, 0, null),
                          ),
                  ),
                  _MiniPlayer(
                    playback: playback,
                    library: controller.service.library,
                  ),
                ],
              ),
            ),
            if (controller.progress != null)
              Positioned.fill(
                child: ColoredBox(
                  color: const Color(0x66000000),
                  child: Center(
                    child: Card(
                      margin: const EdgeInsets.all(24),
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 16),
                            Text(
                              controller.progress!.stage,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (controller.progress!.fraction != null) ...[
                              const SizedBox(height: 12),
                              SizedBox(
                                width: 220,
                                child: LinearProgressIndicator(
                                  value: controller.progress!.fraction,
                                ),
                              ),
                            ],
                            if (controller.progress!.detail != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                controller.progress!.detail!,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF666666),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _MiniPlayer extends StatefulWidget {
  const _MiniPlayer({required this.playback, required this.library});
  final PlaybackController playback;
  final MusicLibrary library;

  @override
  State<_MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<_MiniPlayer> {
  double? _dragValue;

  String _format(Duration d) {
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Widget _modeButton({
    required IconData icon,
    required String tooltip,
    required bool active,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 19),
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      style: IconButton.styleFrom(
        foregroundColor: active
            ? const Color(0xFFD94F3D)
            : const Color(0xFF888888),
        backgroundColor: active ? const Color(0x1FD94F3D) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.playback,
      builder: (context, _) {
        final playback = widget.playback;
        final track = playback.currentTrack;
        if (track == null) return const SizedBox.shrink();
        final durationMs = playback.duration.inMilliseconds > 0
            ? playback.duration.inMilliseconds
            : (track.durationMs ?? 0);
        final maxMs = durationMs > 0 ? durationMs.toDouble() : 1.0;
        final currentMs =
            (_dragValue ?? playback.position.inMilliseconds.toDouble()).clamp(
              0.0,
              maxMs,
            );
        return Material(
          color: const Color(0xFFF4F4F4),
          child: SafeArea(
            top: false,
            left: false,
            right: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (playback.loading)
                  const LinearProgressIndicator(minHeight: 2),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 8, 2),
                  child: Row(
                    children: [
                      const Icon(Icons.music_note, color: Color(0xFFD94F3D)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              playback.loading
                                  ? 'Подготовка трека…'
                                  : (playback.error ??
                                        (track.artist.isEmpty
                                            ? track.name
                                            : track.artist)),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: playback.error != null
                                    ? const Color(0xFFB3261E)
                                    : const Color(0xFF777777),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Предыдущий',
                        icon: const Icon(Icons.skip_previous),
                        onPressed: playback.loading ? null : playback.previous,
                      ),
                      IconButton(
                        tooltip: playback.playing ? 'Пауза' : 'Играть',
                        icon: Icon(
                          playback.playing ? Icons.pause : Icons.play_arrow,
                        ),
                        onPressed: playback.loading
                            ? null
                            : playback.togglePlayPause,
                      ),
                      IconButton(
                        tooltip: 'Следующий',
                        icon: const Icon(Icons.skip_next),
                        onPressed: playback.loading ? null : playback.next,
                      ),
                      IconButton(
                        tooltip: 'Закрыть плеер',
                        icon: const Icon(Icons.close),
                        onPressed: () => playback.stop(),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 12, 2),
                  child: Row(
                    children: [
                      _modeButton(
                        icon: Icons.playlist_play,
                        tooltip: 'Играть по порядку',
                        active: playback.mode == PlaybackMode.sequential,
                        onPressed: () => unawaited(
                          playback.setMode(
                            PlaybackMode.sequential,
                            widget.library,
                          ),
                        ),
                      ),
                      _modeButton(
                        icon: Icons.shuffle,
                        tooltip: 'Случайный порядок',
                        active: playback.mode == PlaybackMode.shuffle,
                        onPressed: () => unawaited(
                          playback.setMode(
                            PlaybackMode.shuffle,
                            widget.library,
                          ),
                        ),
                      ),
                      _modeButton(
                        icon: Icons.repeat_one,
                        tooltip: 'Повторять трек',
                        active: playback.repeatCurrent,
                        onPressed: playback.toggleRepeatCurrent,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        _format(Duration(milliseconds: currentMs.round())),
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFF777777),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: currentMs,
                          min: 0,
                          max: maxMs,
                          onChanged: durationMs <= 0
                              ? null
                              : (value) {
                                  setState(() => _dragValue = value);
                                },
                          onChangeEnd: durationMs <= 0
                              ? null
                              : (value) {
                                  setState(() => _dragValue = null);
                                  playback.seek(
                                    Duration(milliseconds: value.round()),
                                  );
                                },
                        ),
                      ),
                      Text(
                        _format(Duration(milliseconds: durationMs)),
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFF777777),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
