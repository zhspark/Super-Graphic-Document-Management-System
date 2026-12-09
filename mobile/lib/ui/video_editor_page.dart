import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../models/video.dart';
import '../services/api_client.dart';
import '../services/local_app_store.dart';
import 'app_theme.dart';
import 'chat_ui_state.dart';
import 'video_preview_page.dart';

const _editorBlue = AppTheme.accent;
const _editorInk = AppTheme.ink;
const _editorMuted = AppTheme.muted;
const _editorCanvas = AppTheme.canvas;

class VideoEditorPage extends StatefulWidget {
  const VideoEditorPage({super.key, this.onClose, this.initialVideo});

  final VoidCallback? onClose;
  final VideoItem? initialVideo;

  @override
  State<VideoEditorPage> createState() => _VideoEditorPageState();
}

enum _VideoEffect { original, blackWhite, warm, cool, retro, bright }

extension on _VideoEffect {
  String get label => switch (this) {
    _VideoEffect.original => '原片',
    _VideoEffect.blackWhite => '黑白',
    _VideoEffect.warm => '暖阳',
    _VideoEffect.cool => '清凉',
    _VideoEffect.retro => '复古',
    _VideoEffect.bright => '提亮',
  };

  String get apiValue => switch (this) {
    _VideoEffect.original => 'original',
    _VideoEffect.blackWhite => 'black_white',
    _VideoEffect.warm => 'warm',
    _VideoEffect.cool => 'cool',
    _VideoEffect.retro => 'retro',
    _VideoEffect.bright => 'bright',
  };

  ColorFilter? get previewFilter => switch (this) {
    _VideoEffect.original => null,
    _VideoEffect.blackWhite => const ColorFilter.matrix(<double>[
      .2126,
      .7152,
      .0722,
      0,
      0,
      .2126,
      .7152,
      .0722,
      0,
      0,
      .2126,
      .7152,
      .0722,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ]),
    _VideoEffect.warm => const ColorFilter.matrix(<double>[
      1.08,
      0,
      0,
      0,
      5,
      0,
      1.02,
      0,
      0,
      2,
      0,
      0,
      .9,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ]),
    _VideoEffect.cool => const ColorFilter.matrix(<double>[
      .94,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      0,
      1.12,
      0,
      5,
      0,
      0,
      0,
      1,
      0,
    ]),
    _VideoEffect.retro => const ColorFilter.matrix(<double>[
      1.08,
      .02,
      0,
      0,
      4,
      .02,
      1,
      0,
      0,
      1,
      0,
      .02,
      .88,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ]),
    _VideoEffect.bright => const ColorFilter.matrix(<double>[
      1.08,
      0,
      0,
      0,
      14,
      0,
      1.08,
      0,
      0,
      14,
      0,
      0,
      1.08,
      0,
      14,
      0,
      0,
      0,
      1,
      0,
    ]),
  };
}

class _EditClip {
  _EditClip(this.video, {double? start, double? end, String? key})
    : key = key ?? UniqueKey().toString(),
      start = start ?? 0,
      end = end ?? video.duration;

  final String key;
  final VideoItem video;
  double start;
  double end;
  _VideoEffect effect = _VideoEffect.original;
  bool mute = false;

  double get length => math.max(0, end - start);

  _EditClip clone({bool newKey = false}) {
    final copy =
        _EditClip(video, start: start, end: end, key: newKey ? null : key)
          ..effect = effect
          ..mute = mute;
    return copy;
  }

  Map<String, dynamic> toJson() => {
    'video_id': video.id,
    'start': start,
    'end': end,
    'effect': effect.apiValue,
    'mute': mute,
  };
}

class _EditorOverlay {
  _EditorOverlay({
    String? key,
    required this.type,
    this.text = '',
    this.photoId,
    required this.start,
    required this.end,
    this.x = .5,
    this.y = .5,
    this.style = 'highlight',
  }) : key = key ?? UniqueKey().toString();

  final String key;
  final String type;
  String text;
  final int? photoId;
  double start;
  double end;
  double x;
  double y;
  String style;

  _EditorOverlay clone() => _EditorOverlay(
    key: key,
    type: type,
    text: text,
    photoId: photoId,
    start: start,
    end: end,
    x: x,
    y: y,
    style: style,
  );

  Map<String, dynamic> toJson() => {
    'type': type,
    'text': text,
    if (photoId != null) 'photo_id': photoId,
    'start': start,
    'end': end,
    'x': x,
    'y': y,
    'style': style,
  };
}

class _EditorAudio {
  _EditorAudio({
    required this.id,
    required this.name,
    required this.url,
    required this.start,
    required this.end,
  });

  final int id;
  final String name;
  final String url;
  double start;
  double end;
  double volume = .85;
  double fadeIn = .3;
  double fadeOut = .5;

  _EditorAudio clone() =>
      _EditorAudio(id: id, name: name, url: url, start: start, end: end)
        ..volume = volume
        ..fadeIn = fadeIn
        ..fadeOut = fadeOut;

  Map<String, dynamic> toJson() => {
    'id': id,
    'start': start,
    'end': end,
    'volume': volume,
    'fade_in': fadeIn,
    'fade_out': fadeOut,
  };
}

class _EditorPip {
  _EditorPip({
    required this.video,
    required this.start,
    required this.end,
    this.x = .66,
    this.y = .67,
    this.scale = .32,
  });

  final VideoItem video;
  double start;
  double end;
  double x;
  double y;
  double scale;

  _EditorPip clone() => _EditorPip(
    video: video,
    start: start,
    end: end,
    x: x,
    y: y,
    scale: scale,
  );

  Map<String, dynamic> toJson() => {
    'video_id': video.id,
    'start': start,
    'end': end,
    'x': x,
    'y': y,
    'scale': scale,
  };
}

class _EditHistory {
  _EditHistory(
    this.clips,
    this.overlays,
    this.pip,
    this.audio,
    this.muted,
    this.quality,
  );
  final List<_EditClip> clips;
  final List<_EditorOverlay> overlays;
  final _EditorPip? pip;
  final _EditorAudio? audio;
  final bool muted;
  final String quality;
}

class _VideoEditorPageState extends State<VideoEditorPage> {
  List<VideoItem> _library = [];
  final List<_EditClip> _timeline = [];
  final List<_EditorOverlay> _overlays = [];
  final List<_EditHistory> _undo = [];
  final List<_EditHistory> _redo = [];
  final Map<int, List<Map<String, dynamic>>> _frames = {};
  int? _renamingVideoId;

  VideoPlayerController? _player;
  VideoPlayerController? _audioPlayer;
  VideoPlayerController? _pipPlayer;
  String? _activeKey;
  _EditorAudio? _audio;
  _EditorPip? _pip;
  String? _coverUrl;
  double _coverTime = 0;
  double _playhead = 0;
  String _quality = '1080p';
  bool _muteOriginal = false;
  bool _loading = true;
  bool _busy = false;
  String _busyMessage = '正在准备素材…';
  bool _advancing = false;
  int _playerRequest = 0;
  String? _error;

  double get _totalDuration =>
      _timeline.fold(0, (sum, clip) => sum + clip.length);
  _EditClip? get _activeClip => _timeline.cast<_EditClip?>().firstWhere(
    (clip) => clip?.key == _activeKey,
    orElse: () => null,
  );

  @override
  void initState() {
    super.initState();
    _loadLibrary();
    if (widget.initialVideo != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addVideo(widget.initialVideo!);
      });
    }
  }

  Future<void> _loadLibrary() async {
    try {
      final videos = await context.read<ApiClient>().listVideos();
      if (!mounted) return;
      setState(() {
        _library = videos;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '读取视频素材失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _renameVideoWithAi(VideoItem video) async {
    if (_renamingVideoId != null) return;
    setState(() => _renamingVideoId = video.id);
    try {
      final result = await context.read<ApiClient>().aiRenameVideo(video.id);
      final filename = result['filename']?.toString().trim() ?? '';
      if (filename.isEmpty) throw StateError('AI 未返回视频名称');
      final renamed = VideoItem(
        id: video.id,
        filename: filename,
        url: video.url,
        duration: video.duration,
        width: video.width,
        height: video.height,
      );
      if (!mounted) return;
      setState(() {
        final libraryIndex = _library.indexWhere((item) => item.id == video.id);
        if (libraryIndex >= 0) _library[libraryIndex] = renamed;
        for (var index = 0; index < _timeline.length; index++) {
          final clip = _timeline[index];
          if (clip.video.id != video.id) continue;
          _timeline[index] =
              _EditClip(
                  renamed,
                  start: clip.start,
                  end: clip.end,
                  key: clip.key,
                )
                ..effect = clip.effect
                ..mute = clip.mute;
        }
        final pip = _pip;
        if (pip?.video.id == video.id) {
          _pip = _EditorPip(
            video: renamed,
            start: pip!.start,
            end: pip.end,
            x: pip.x,
            y: pip.y,
            scale: pip.scale,
          );
        }
        _renamingVideoId = null;
      });
      _showMessage('已按视频内容命名：$filename');
    } catch (error) {
      if (mounted) {
        setState(() => _renamingVideoId = null);
        _showMessage('AI 命名失败：$error');
      }
    }
  }

  void _checkpoint() {
    _undo.add(
      _EditHistory(
        _timeline.map((clip) => clip.clone()).toList(),
        _overlays.map((item) => item.clone()).toList(),
        _pip?.clone(),
        _audio?.clone(),
        _muteOriginal,
        _quality,
      ),
    );
    if (_undo.length > 30) _undo.removeAt(0);
    _redo.clear();
  }

  Future<void> _restore(_EditHistory snapshot) async {
    setState(() {
      _timeline
        ..clear()
        ..addAll(snapshot.clips.map((clip) => clip.clone()));
      _overlays
        ..clear()
        ..addAll(snapshot.overlays.map((item) => item.clone()));
      _pip = snapshot.pip?.clone();
      _audio = snapshot.audio?.clone();
      _muteOriginal = snapshot.muted;
      _quality = snapshot.quality;
      _playhead = _playhead.clamp(0, _totalDuration);
    });
    final clip = _clipAt(_playhead);
    if (clip != null)
      await _activate(clip, seekSource: _sourceTimeAt(_playhead, clip));
    await _prepareAuxPlayers();
  }

  Future<void> _undoEdit() async {
    if (_undo.isEmpty || _busy) return;
    _redo.add(
      _EditHistory(
        _timeline.map((clip) => clip.clone()).toList(),
        _overlays.map((item) => item.clone()).toList(),
        _pip?.clone(),
        _audio?.clone(),
        _muteOriginal,
        _quality,
      ),
    );
    await _restore(_undo.removeLast());
  }

  Future<void> _redoEdit() async {
    if (_redo.isEmpty || _busy) return;
    _undo.add(
      _EditHistory(
        _timeline.map((clip) => clip.clone()).toList(),
        _overlays.map((item) => item.clone()).toList(),
        _pip?.clone(),
        _audio?.clone(),
        _muteOriginal,
        _quality,
      ),
    );
    await _restore(_redo.removeLast());
  }

  double _projectStartOf(_EditClip clip) {
    var total = 0.0;
    for (final item in _timeline) {
      if (item.key == clip.key) return total;
      total += item.length;
    }
    return total;
  }

  _EditClip? _clipAt(double seconds) {
    var cursor = 0.0;
    for (final clip in _timeline) {
      if (seconds < cursor + clip.length || clip == _timeline.last) return clip;
      cursor += clip.length;
    }
    return _timeline.isEmpty ? null : _timeline.last;
  }

  double _sourceTimeAt(double projectTime, _EditClip clip) =>
      clip.start + (projectTime - _projectStartOf(clip)).clamp(0, clip.length);

  Future<void> _activate(
    _EditClip clip, {
    double? seekSource,
    Set<int>? prunedVideoIds,
  }) async {
    final requestId = ++_playerRequest;
    try {
      final api = context.read<ApiClient>();
      final next = VideoPlayerController.networkUrl(
        api.buildUri('/api/videos/${clip.video.id}/file'),
      );
      await next.initialize();
      if (!mounted || requestId != _playerRequest) {
        await next.dispose();
        return;
      }
      final old = _player;
      old?.removeListener(_onPlayerTick);
      await old?.dispose();
      _player = next;
      _activeKey = clip.key;
      next.addListener(_onPlayerTick);
      await next.setVolume(_muteOriginal || clip.mute ? 0 : 1);
      final target = (seekSource ?? clip.start).clamp(0, clip.end);
      await next.seekTo(Duration(milliseconds: (target * 1000).round()));
      if (mounted) setState(() {});
      await _syncAuxPlayers();
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().toLowerCase();
      final isMissing = msg.contains('404') ||
          msg.contains('-12938') ||
          msg.contains('not found') ||
          msg.contains('file not found');
      if (isMissing) {
        final seen = prunedVideoIds ?? <int>{};
        if (seen.add(clip.video.id)) {
          final old = _player;
          old?.removeListener(_onPlayerTick);
          _player = null;
          _activeKey = null;
          await old?.dispose();
          if (!mounted) return;
          setState(() {
            _timeline.removeWhere((c) => c.video.id == clip.video.id);
            if (_pip?.video.id == clip.video.id) {
              _pip = null;
            }
            _playhead = _timeline.isEmpty ? 0 : _playhead.clamp(0, _totalDuration);
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('原视频素材已不存在，已自动从时间轴移除')),
          );
          final fallback = _clipAt(_playhead);
          if (fallback != null && !seen.contains(fallback.video.id)) {
            await _activate(
              fallback,
              seekSource: _sourceTimeAt(_playhead, fallback),
              prunedVideoIds: seen,
            );
          }
          return;
        }
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isMissing ? '视频素材已失效，请重新挑选素材' : '暂时无法播放该视频，请检查网络连接',
          ),
        ),
      );
    }
  }

  void _onPlayerTick() {
    final player = _player;
    final clip = _activeClip;
    if (player == null ||
        clip == null ||
        !player.value.isInitialized ||
        !mounted)
      return;
    final sourceSeconds = player.value.position.inMilliseconds / 1000;
    final projectSeconds =
        _projectStartOf(clip) +
        (sourceSeconds - clip.start).clamp(0, clip.length);
    if (player.value.isPlaying &&
        sourceSeconds >= clip.end - .045 &&
        !_advancing) {
      unawaited(_advanceToNext(clip));
      return;
    }
    if ((projectSeconds - _playhead).abs() >= .08) {
      setState(() => _playhead = projectSeconds.clamp(0, _totalDuration));
      unawaited(_syncAuxPlayers());
    }
  }

  Future<void> _advanceToNext(_EditClip clip) async {
    _advancing = true;
    final index = _timeline.indexWhere((item) => item.key == clip.key);
    if (index >= 0 && index + 1 < _timeline.length) {
      final next = _timeline[index + 1];
      final nextStart = _projectStartOf(next);
      await _activate(next, seekSource: next.start);
      if (mounted) {
        await _player?.play();
        setState(() => _playhead = nextStart);
      }
    } else {
      await _player?.pause();
      if (mounted) setState(() => _playhead = _totalDuration);
    }
    _advancing = false;
  }

  Future<void> _seekProject(double seconds) async {
    if (_timeline.isEmpty) return;
    final target = seconds
        .clamp(0.0, math.max(0.0, _totalDuration - .001))
        .toDouble();
    final clip = _clipAt(target);
    if (clip == null) return;
    final controller = _player;
    if (controller != null &&
        _activeKey == clip.key &&
        controller.value.isInitialized) {
      await controller.seekTo(
        Duration(milliseconds: (_sourceTimeAt(target, clip) * 1000).round()),
      );
      if (mounted) setState(() => _playhead = target);
      await _syncAuxPlayers();
    } else {
      setState(() => _playhead = target);
      await _activate(clip, seekSource: _sourceTimeAt(target, clip));
    }
  }

  Future<void> _togglePlayback() async {
    final player = _player;
    if (player == null || !player.value.isInitialized) return;
    if (player.value.isPlaying) {
      await player.pause();
    } else {
      if (_playhead >= _totalDuration - .05) await _seekProject(0);
      await _syncAuxPlayers(forceSeek: true);
      await _player?.play();
    }
    if (mounted) setState(() {});
  }

  Future<void> _syncAuxPlayers({bool forceSeek = false}) async {
    final mainPlaying = _player?.value.isPlaying ?? false;
    final music = _audio;
    final audioPlayer = _audioPlayer;
    if (music != null && audioPlayer?.value.isInitialized == true) {
      if (_playhead >= music.start && _playhead < music.end) {
        final target = (_playhead - music.start).clamp(
          0,
          music.end - music.start,
        );
        final current = audioPlayer!.value.position.inMilliseconds / 1000;
        if (forceSeek || (current - target).abs() > .7) {
          await audioPlayer.seekTo(
            Duration(milliseconds: (target * 1000).round()),
          );
        }
        await audioPlayer.setVolume(music.volume);
        if (mainPlaying && !audioPlayer.value.isPlaying)
          await audioPlayer.play();
        if (!mainPlaying && audioPlayer.value.isPlaying)
          await audioPlayer.pause();
      } else if (audioPlayer?.value.isPlaying == true) {
        await audioPlayer!.pause();
      }
    }
    final pip = _pip;
    final pipPlayer = _pipPlayer;
    if (pip != null && pipPlayer?.value.isInitialized == true) {
      if (_playhead >= pip.start && _playhead < pip.end) {
        final target = _playhead - pip.start;
        final current = pipPlayer!.value.position.inMilliseconds / 1000;
        if (forceSeek || (current - target).abs() > .7) {
          await pipPlayer.seekTo(
            Duration(milliseconds: (target * 1000).round()),
          );
        }
        await pipPlayer.setVolume(0);
        if (mainPlaying && !pipPlayer.value.isPlaying) await pipPlayer.play();
        if (!mainPlaying && pipPlayer.value.isPlaying) await pipPlayer.pause();
      } else if (pipPlayer?.value.isPlaying == true) {
        await pipPlayer!.pause();
      }
    }
  }

  Future<void> _prepareAuxPlayers() async {
    final api = context.read<ApiClient>();
    final music = _audio;
    if (music != null && _audioPlayer == null) {
      try {
        final controller = VideoPlayerController.networkUrl(
          api.buildUri(music.url),
        );
        await controller.initialize();
        await controller.setLooping(false);
        _audioPlayer = controller;
      } catch (_) {
        _audioPlayer = null;
      }
    }
    final pip = _pip;
    if (pip != null && _pipPlayer == null) {
      try {
        final controller = VideoPlayerController.networkUrl(
          api.buildUri('/api/videos/${pip.video.id}/file'),
        );
        await controller.initialize();
        _pipPlayer = controller;
      } catch (_) {
        _pipPlayer = null;
      }
    }
  }

  Future<void> _addVideo(VideoItem video) async {
    _checkpoint();
    final clip = _EditClip(video, end: video.duration > 0 ? video.duration : 3);
    setState(() {
      _timeline.add(clip);
      _playhead = _projectStartOf(clip);
      _busy = false;
    });
    unawaited(_loadFrames(video));
    await _activate(clip, seekSource: clip.start);
  }

  Future<void> _loadFrames(VideoItem video) async {
    if (_frames.containsKey(video.id)) return;
    try {
      final frames = await context.read<ApiClient>().videoFrames(
        video.id,
        count: 8,
      );
      if (mounted) setState(() => _frames[video.id] = frames);
    } catch (_) {
      if (mounted) setState(() => _frames[video.id] = const []);
    }
  }

  Future<void> _uploadVideo() async {
    if (_busy) return;
    final api = context.read<ApiClient>();
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.video,
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final file = picked.files.first;
      if (file.bytes == null) throw StateError('无法读取所选视频');
      setState(() => _busy = true);
      final added = await api.uploadVideoBytes(file.bytes!, file.name);
      await _loadLibrary();
      final video =
          added ??
          _library.where((item) => item.filename == file.name).firstOrNull;
      if (video != null && mounted) await _addVideo(video);
    } catch (e) {
      if (mounted) _showMessage('导入视频失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choosePhotos() async {
    final api = context.read<ApiClient>();
    try {
      final photos = (await api.getJsonList(
        '/api/photos?offset=0&limit=200',
      )).map((item) => Map<String, dynamic>.from(item as Map)).toList();
      if (!mounted) return;
      final selected = <int>{};
      final ids = await showModalBottomSheet<List<int>>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (sheet) => StatefulBuilder(
          builder: (context, update) => _EditorSheet(
            title: '从图库选择照片',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${selected.length} 张已选',
                  style: const TextStyle(color: _editorMuted),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  height: MediaQuery.sizeOf(context).height * .52,
                  child: photos.isEmpty
                      ? const Center(child: Text('MemoirScore 图库暂无照片'))
                      : GridView.builder(
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                              ),
                          itemCount: photos.length,
                          itemBuilder: (context, index) {
                            final photo = photos[index];
                            final id =
                                int.tryParse(photo['id']?.toString() ?? '') ??
                                0;
                            final checked = selected.contains(id);
                            return GestureDetector(
                              onTap: () => update(() {
                                if (checked) {
                                  selected.remove(id);
                                } else if (selected.length < 20) {
                                  selected.add(id);
                                }
                              }),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Image.network(
                                      api.photoUrl(id),
                                      fit: BoxFit.cover,
                                    ),
                                    if (checked)
                                      ColoredBox(
                                        color: _editorBlue.withValues(
                                          alpha: .28,
                                        ),
                                      ),
                                    Positioned(
                                      right: 6,
                                      top: 6,
                                      child: Icon(
                                        checked
                                            ? Icons.check_circle_rounded
                                            : Icons.circle_outlined,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
                const SizedBox(height: 14),
                _WideEditorButton(
                  icon: Icons.add_rounded,
                  label: '加入时间轴',
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.pop(sheet, selected.toList()),
                ),
              ],
            ),
          ),
        ),
      );
      if (ids == null || ids.isEmpty || !mounted) return;
      setState(() => _busy = true);
      final generated = await api.createVideosFromPhotos(ids, duration: 5);
      await _loadLibrary();
      if (generated.isEmpty) return;
      _checkpoint();
      final added = generated.map((video) => _EditClip(video)).toList();
      setState(() {
        _timeline.addAll(added);
        _playhead = _projectStartOf(added.first);
      });
      for (final video in generated) {
        unawaited(_loadFrames(video));
      }
      await _activate(added.first, seekSource: added.first.start);
    } catch (e) {
      if (mounted) _showMessage('照片素材添加失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<int?> _chooseGalleryPhotoId() async {
    final api = context.read<ApiClient>();
    final photos = (await api.getJsonList(
      '/api/photos?offset=0&limit=200',
    )).map((item) => Map<String, dynamic>.from(item as Map)).toList();
    if (!mounted) return null;
    return showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => _EditorSheet(
        title: '选择图片贴纸',
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .58,
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemCount: photos.length,
            itemBuilder: (context, index) {
              final id =
                  int.tryParse(photos[index]['id']?.toString() ?? '') ?? 0;
              return GestureDetector(
                onTap: () => Navigator.pop(sheet, id),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.network(api.photoUrl(id), fit: BoxFit.cover),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _splitClip() async {
    final clip = _activeClip;
    if (clip == null) return;
    final offset = _playhead - _projectStartOf(clip);
    if (offset < .15 || clip.length - offset < .15) {
      _showMessage('白色播放头需要位于片段中间才能分割');
      return;
    }
    _checkpoint();
    final sourceCut = clip.start + offset;
    final right = clip.clone(newKey: true)..start = sourceCut;
    clip.end = sourceCut;
    final index = _timeline.indexWhere((item) => item.key == clip.key);
    setState(() => _timeline.insert(index + 1, right));
    await _activate(clip, seekSource: sourceCut - .02);
  }

  Future<void> _deleteClip(_EditClip clip) async {
    _checkpoint();
    final index = _timeline.indexWhere((item) => item.key == clip.key);
    if (index < 0) return;
    final start = _projectStartOf(clip);
    setState(() {
      _timeline.removeAt(index);
      _playhead = math.min(start, _totalDuration);
    });
    if (_timeline.isEmpty) {
      await _player?.pause();
      await _player?.dispose();
      _player = null;
      _activeKey = null;
    } else {
      final next = _clipAt(_playhead) ?? _timeline.last;
      await _activate(next, seekSource: _sourceTimeAt(_playhead, next));
    }
  }

  Future<void> _duplicateClip(_EditClip clip) async {
    _checkpoint();
    final index = _timeline.indexWhere((item) => item.key == clip.key);
    final copy = clip.clone(newKey: true);
    setState(() => _timeline.insert(index + 1, copy));
    await _seekProject(_projectStartOf(copy));
  }

  Future<void> _moveClip(_EditClip clip, int offset) async {
    final index = _timeline.indexWhere((item) => item.key == clip.key);
    final target = index + offset;
    if (target < 0 || target >= _timeline.length) return;
    _checkpoint();
    setState(() {
      _timeline.removeAt(index);
      _timeline.insert(target, clip);
    });
    await _seekProject(_projectStartOf(clip));
  }

  Future<void> _trimActive(RangeValues range) async {
    final clip = _activeClip;
    if (clip == null || range.end - range.start < .15) return;
    setState(() {
      clip.start = range.start;
      clip.end = range.end;
      _playhead = _projectStartOf(clip);
    });
    await _activate(clip, seekSource: clip.start);
  }

  Future<void> _selectClip(_EditClip clip) async {
    await _seekProject(_projectStartOf(clip));
  }

  Future<void> _toggleMuteOriginal() async {
    _checkpoint();
    setState(() => _muteOriginal = !_muteOriginal);
    final clip = _activeClip;
    if (clip != null)
      await _player?.setVolume(_muteOriginal || clip.mute ? 0 : 1);
  }

  Future<void> _chooseAudio() async {
    final api = context.read<ApiClient>();
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final file = picked.files.first;
    final bytes = file.bytes;
    if (bytes == null) {
      _showMessage('无法读取所选音频');
      return;
    }
    setState(() => _busy = true);
    try {
      final data = await api.uploadEditorAudioBytes(bytes, file.name);
      final id = int.tryParse(data['id']?.toString() ?? '');
      final url = data['url']?.toString();
      if (id == null || url == null) throw StateError('后端没有返回音频素材信息');
      _checkpoint();
      final duration =
          (double.tryParse(data['duration']?.toString() ?? '') ?? 0);
      final start = _playhead.clamp(0.0, _totalDuration).toDouble();
      final end = math.min(
        _totalDuration,
        start + (duration > 0 ? duration : _totalDuration),
      );
      _audio = _EditorAudio(
        id: id,
        name: file.name,
        url: url,
        start: start,
        end: end,
      );
      await _audioPlayer?.dispose();
      _audioPlayer = null;
      await _prepareAuxPlayers();
      if (mounted) setState(() {});
      _showMessage('音频已加入时间轴');
    } catch (e) {
      if (mounted) _showMessage('添加音频失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addText() async {
    if (_timeline.isEmpty) {
      _showMessage('先添加照片或视频素材');
      return;
    }
    final controller = TextEditingController();
    var style = 'highlight';
    final text = await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('添加文字'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                maxLength: 30,
                autofocus: true,
                decoration: const InputDecoration(hintText: '输入文字，例如：记录生活'),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [
                  for (final preset in ['你好', '新的一天', '记录生活', '周末愉快', '获奖时刻'])
                    ActionChip(
                      label: Text(preset),
                      onPressed: () => controller.text = preset,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'highlight', label: Text('底色')),
                  ButtonSegment(value: 'subtitle', label: Text('字幕')),
                  ButtonSegment(value: 'plain', label: Text('简洁')),
                ],
                selected: {style},
                onSelectionChanged: (value) =>
                    update(() => style = value.first),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, controller.text.trim()),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    _checkpoint();
    setState(() {
      _overlays.add(
        _EditorOverlay(
          type: 'text',
          text: text,
          start: _playhead,
          end: math.min(_totalDuration, _playhead + 3),
          style: style,
        ),
      );
    });
  }

  void _addSticker(String emoji) {
    if (_timeline.isEmpty) {
      _showMessage('先添加照片或视频素材');
      return;
    }
    _checkpoint();
    setState(() {
      _overlays.add(
        _EditorOverlay(
          type: 'sticker',
          text: emoji,
          start: _playhead,
          end: math.min(_totalDuration, _playhead + 3),
          x: .72,
          y: .3,
        ),
      );
    });
  }

  Future<void> _addPhotoSticker() async {
    try {
      final photoId = await _chooseGalleryPhotoId();
      if (photoId == null || !mounted) return;
      _checkpoint();
      setState(() {
        _overlays.add(
          _EditorOverlay(
            type: 'photo',
            photoId: photoId,
            start: _playhead,
            end: math.min(_totalDuration, _playhead + 3),
            x: .72,
            y: .3,
          ),
        );
      });
    } catch (e) {
      if (mounted) _showMessage('读取图库失败：$e');
    }
  }

  Future<void> _choosePipVideo() async {
    if (_library.isEmpty) await _loadLibrary();
    if (!mounted || _library.isEmpty) {
      _showMessage('视频素材库为空，请先导入一段视频');
      return;
    }
    final selected = await showModalBottomSheet<VideoItem>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheet) => _EditorSheet(
        title: '选择画中画视频',
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .5,
          child: ListView.builder(
            itemCount: _library.length,
            itemBuilder: (context, index) {
              final video = _library[index];
              return ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFEAF1FF),
                  child: Icon(Icons.movie_rounded, color: _editorBlue),
                ),
                title: Text(
                  video.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(video.durationLabel),
                onTap: () => Navigator.pop(sheet, video),
              );
            },
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    _checkpoint();
    setState(() {
      _pip = _EditorPip(
        video: selected,
        start: _playhead,
        end: math.min(
          _totalDuration,
          _playhead + (selected.duration > 0 ? selected.duration : 3),
        ),
      );
    });
    await _pipPlayer?.dispose();
    _pipPlayer = null;
    await _prepareAuxPlayers();
    await _syncAuxPlayers(forceSeek: true);
  }

  Future<void> _setCover() async {
    final clip = _activeClip;
    if (clip == null) {
      _showMessage('先选中一段素材');
      return;
    }
    final api = context.read<ApiClient>();
    try {
      final sourceTime = _sourceTimeAt(_playhead, clip);
      final url = await api.createVideoCover(clip.video.id, sourceTime);
      if (!mounted) return;
      setState(() {
        _coverUrl = url;
        _coverTime = _playhead;
      });
      _showMessage('已把当前画面设为封面预览');
    } catch (e) {
      if (mounted) _showMessage('设置封面失败：$e');
    }
  }

  Future<void> _exportProject() async {
    if (_timeline.isEmpty || _busy) return;
    final api = context.read<ApiClient>();
    setState(() => _busy = true);
    try {
      final result = await api.renderVideoProject(
        _timeline.map((clip) => clip.toJson()).toList(),
        overlays: _overlays.map((item) => item.toJson()).toList(),
        audio: _audio?.toJson(),
        pip: _pip == null ? const [] : [_pip!.toJson()],
        quality: _quality,
        muteOriginal: _muteOriginal,
      );
      await _loadLibrary();
      if (!mounted) return;
      final rendered = VideoItem.fromJson(result);
      _showExportFinished(rendered);
    } catch (e) {
      if (mounted) _showMessage('导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showExportFinished(VideoItem video, {String? summary}) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheet) => _EditorSheet(
        title: '成片已生成',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.surfaceSoft,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.line, width: 0.75),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: AppTheme.accentSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.movie_rounded,
                      color: AppTheme.accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          video.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppTheme.ink,
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          summary != null && summary.isNotEmpty
                              ? summary
                              : '时长 ${video.durationLabel} · 已保存到视频库',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppTheme.muted,
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _WideEditorButton(
              icon: Icons.play_arrow_rounded,
              label: '立即播放成片',
              onPressed: () {
                Navigator.pop(sheet);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => VideoPreviewPage(video: video),
                  ),
                );
              },
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.pop(sheet),
              child: const Text(
                '留在剪辑台微调',
                style: TextStyle(color: AppTheme.muted),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _closeEditor() async {
    if (_timeline.isNotEmpty) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('离开剪辑？'),
          content: const Text('当前时间轴暂未保存为项目。已导出的成片仍保留在视频素材库。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('离开'),
            ),
          ],
        ),
      );
      if (leave != true) return;
    }
    await _player?.pause();
    widget.onClose?.call();
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  _VideoEffect _effectFromApi(String value) => switch (value) {
    'black_white' => _VideoEffect.blackWhite,
    'warm' => _VideoEffect.warm,
    'cool' => _VideoEffect.cool,
    'retro' => _VideoEffect.retro,
    'bright' => _VideoEffect.bright,
    _ => _VideoEffect.original,
  };

  Future<List<int>?> _pickGalleryPhotoIdsSheet({List<int> initial = const []}) async {
    final api = context.read<ApiClient>();
    final photos = (await api.getJsonList('/api/photos?offset=0&limit=200'))
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
    if (!mounted) return null;
    final selected = initial.toSet();
    return showModalBottomSheet<List<int>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => _EditorSheet(
          title: '从图库选择素材',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '已选 ${selected.length} / 12 张照片',
                style: const TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: MediaQuery.sizeOf(context).height * .48,
                child: photos.isEmpty
                    ? const Center(child: Text('图库暂无照片'))
                    : GridView.builder(
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemCount: photos.length,
                        itemBuilder: (context, index) {
                          final photo = photos[index];
                          final id = int.tryParse(photo['id']?.toString() ?? '') ?? 0;
                          final checked = selected.contains(id);
                          return GestureDetector(
                            onTap: () => update(() {
                              if (checked) {
                                selected.remove(id);
                              } else if (selected.length < 12) {
                                selected.add(id);
                              }
                            }),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.network(api.photoUrl(id), fit: BoxFit.cover),
                                  if (checked)
                                    ColoredBox(
                                      color: AppTheme.accent.withValues(alpha: .28),
                                    ),
                                  Positioned(
                                    right: 6,
                                    top: 6,
                                    child: Icon(
                                      checked
                                          ? Icons.check_circle_rounded
                                          : Icons.circle_outlined,
                                      color: Colors.white,
                                      size: 20,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 14),
              _WideEditorButton(
                icon: Icons.check_rounded,
                label: '确认使用 (${selected.length})',
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.pop(sheet, selected.toList()),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openAiAutoEdit() async {
    if (_busy) return;
    final promptController = TextEditingController();
    var mode = _timeline.isNotEmpty ? 'timeline' : 'auto';
    var chosenPhotoIds = <int>[];
    ChatUiState? chatState;
    LocalAppStore? localStore;
    try {
      chatState = context.read<ChatUiState>();
      localStore = context.read<LocalAppStore>();
    } catch (_) {}
    var activePersonality = chatState?.personality ?? AssistantPersonality.gentle;

    const presets = [
      ('温柔日常', '温柔舒缓的日常回忆，暖色调，加片头字幕'),
      ('旅行 Vlog', '轻快流畅的旅行 Vlog，每段约 2.5 秒，加简短氛围字幕'),
      ('复古胶片', '复古胶片质感，怀旧色调，保留电影感节奏'),
      ('轻快卡点', '节奏明快一点，每张 2 秒，提亮画面'),
      ('留白黑白', '极简黑白纪实风格，舒缓切换'),
    ];

    final confirmed = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => _EditorSheet(
          title: 'AI 一键成片',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '输入想法或选择风格，AI 自动挑片、配色、配字幕并生成成片。',
                style: TextStyle(color: AppTheme.muted, fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 12),
              const Text(
                '助手性格（影响剪辑节奏与色调）',
                style: TextStyle(
                  color: AppTheme.ink,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final p in AssistantPersonality.values)
                    _AiModeChip(
                      label: p.label,
                      selected: activePersonality == p,
                      onTap: () {
                        update(() => activePersonality = p);
                        chatState?.setPersonality(p, store: localStore);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                activePersonality.editStyleSummary,
                style: const TextStyle(color: AppTheme.accent, fontSize: 11.5),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: promptController,
                maxLines: 3,
                minLines: 2,
                style: const TextStyle(fontSize: 14, color: AppTheme.ink),
                decoration: InputDecoration(
                  hintText: '例如：挑选海边或风景照片，剪成温柔慢节奏 Vlog…',
                  hintStyle: const TextStyle(color: AppTheme.subtle, fontSize: 13),
                  filled: true,
                  fillColor: AppTheme.surfaceSoft,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.all(14),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final preset in presets)
                    GestureDetector(
                      onTap: () => update(() => promptController.text = preset.$2),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceSoft,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppTheme.line, width: 0.75),
                        ),
                        child: Text(
                          preset.$1,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.ink,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                '素材来源',
                style: TextStyle(
                  color: AppTheme.ink,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _AiModeChip(
                    label: 'AI 从图库选图',
                    selected: mode == 'auto',
                    onTap: () => update(() => mode = 'auto'),
                  ),
                  _AiModeChip(
                    label: chosenPhotoIds.isEmpty
                        ? '手动挑图库照片'
                        : '已选 ${chosenPhotoIds.length} 张图',
                    selected: mode == 'manual',
                    onTap: () async {
                      final picked = await _pickGalleryPhotoIdsSheet(
                        initial: chosenPhotoIds,
                      );
                      if (picked != null && picked.isNotEmpty) {
                        update(() {
                          chosenPhotoIds = picked;
                          mode = 'manual';
                        });
                      }
                    },
                  ),
                  if (_timeline.isNotEmpty)
                    _AiModeChip(
                      label: '当前时间轴 (${_timeline.length})',
                      selected: mode == 'timeline',
                      onTap: () => update(() => mode = 'timeline'),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              _WideEditorButton(
                icon: Icons.auto_awesome_rounded,
                label: '开始 AI 成片',
                onPressed: () {
                  Navigator.pop(sheet, {
                    'prompt': promptController.text.trim(),
                    'mode': mode,
                    'photoIds': chosenPhotoIds,
                    'personality': activePersonality.apiValue,
                  });
                },
              ),
            ],
          ),
        ),
      ),
    );
    promptController.dispose();
    if (confirmed == null || !mounted) return;

    final selectedMode = confirmed['mode'] as String;
    final prompt = (confirmed['prompt'] as String).isNotEmpty
        ? confirmed['prompt'] as String
        : '自然流畅的回忆短片';
    final selectedPhotos = confirmed['photoIds'] as List<int>;
    final selectedPersonality = confirmed['personality'] as String;
    final timelineVideoIds = selectedMode == 'timeline'
        ? _timeline.map((c) => c.video.id).toSet().toList()
        : <int>[];

    setState(() {
      _busy = true;
      _busyMessage = 'AI 正在挑选素材并成片…';
    });
    try {
      final api = context.read<ApiClient>();
      final result = await api.aiAutoEditVideo(
        prompt: prompt,
        photoIds: selectedMode == 'manual' ? selectedPhotos : const [],
        videoIds: timelineVideoIds,
        autoPickPhotos: selectedMode == 'auto',
        quality: _quality,
        personality: selectedPersonality,
      );
      await _loadLibrary();
      if (!mounted) return;

      _checkpoint();
      final nextClips = <_EditClip>[];
      for (final rawClip in result.clips) {
        final rawVideo = rawClip['video'];
        VideoItem? item;
        if (rawVideo is Map) {
          item = VideoItem.fromJson(Map<String, dynamic>.from(rawVideo));
        } else {
          final vid = int.tryParse(rawClip['video_id']?.toString() ?? '') ?? 0;
          item = _library.where((v) => v.id == vid).firstOrNull;
        }
        if (item == null) continue;
        final start = (rawClip['start'] as num?)?.toDouble() ?? 0.0;
        final end = (rawClip['end'] as num?)?.toDouble() ??
            (item.duration > 0 ? item.duration : 3.0);
        final clip = _EditClip(item, start: start, end: end)
          ..effect = _effectFromApi((rawClip['effect'] ?? result.effect).toString())
          ..mute = rawClip['mute'] == true;
        nextClips.add(clip);
      }

      final nextOverlays = <_EditorOverlay>[];
      for (final rawOverlay in result.overlays) {
        nextOverlays.add(
          _EditorOverlay(
            type: (rawOverlay['type'] ?? 'text').toString(),
            text: (rawOverlay['text'] ?? '').toString(),
            start: (rawOverlay['start'] as num?)?.toDouble() ?? 0.0,
            end: (rawOverlay['end'] as num?)?.toDouble() ?? 2.5,
            x: (rawOverlay['x'] as num?)?.toDouble() ?? 0.5,
            y: (rawOverlay['y'] as num?)?.toDouble() ?? 0.84,
            style: (rawOverlay['style'] ?? 'subtitle').toString(),
          ),
        );
      }

      if (nextClips.isNotEmpty) {
        setState(() {
          _timeline
            ..clear()
            ..addAll(nextClips);
          _overlays
            ..clear()
            ..addAll(nextOverlays);
          _playhead = 0;
        });
        for (final clip in nextClips) {
          unawaited(_loadFrames(clip.video));
        }
        await _activate(nextClips.first, seekSource: nextClips.first.start);
      }

      if (!mounted) return;
      await _showExportFinished(result.video, summary: result.summary);
    } catch (e) {
      if (mounted) _showMessage('AI 成片失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyMessage = '正在准备素材…';
        });
      }
    }
  }

  Future<void> _openTool(String tool) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => _EditorSheet(
        title: _toolTitle(tool),
        child: _toolContents(tool, sheet),
      ),
    );
  }

  String _toolTitle(String tool) => switch (tool) {
    'edit' => '片段剪辑',
    'audio' => '音频',
    'text' => '文字',
    'sticker' => '贴纸',
    'pip' => '画中画',
    'effect' => '特效',
    _ => '添加素材',
  };

  Widget _toolContents(String tool, BuildContext sheet) => switch (tool) {
    'edit' => _buildEditTools(),
    'audio' => _buildAudioTools(),
    'text' => _buildTextTools(),
    'sticker' => _buildStickerTools(),
    'pip' => _buildPipTools(),
    'effect' => _buildEffectTools(),
    _ => _buildMaterialTools(),
  };

  Widget _buildEditTools() {
    final clip = _activeClip;
    final player = _player;
    final maxDuration = player?.value.duration.inMilliseconds.toDouble() ?? 0;
    final start = clip?.start ?? 0;
    final end = clip?.end ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (clip != null && maxDuration > .15)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '修剪当前片段',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: _editorInk,
                ),
              ),
              RangeSlider(
                min: 0,
                max: maxDuration / 1000,
                values: RangeValues(
                  start.clamp(0, maxDuration / 1000 - .15),
                  end.clamp(start + .15, maxDuration / 1000),
                ),
                onChangeStart: (_) => _checkpoint(),
                onChangeEnd: (value) => _trimActive(value),
                onChanged: (value) => setState(() {
                  clip.start = value.start;
                  clip.end = value.end;
                }),
              ),
              Text(
                '${start.toStringAsFixed(2)}s — ${end.toStringAsFixed(2)}s',
                style: const TextStyle(color: _editorMuted),
              ),
              const SizedBox(height: 12),
            ],
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _ToolPill(
              icon: Icons.content_cut_rounded,
              label: '分割',
              onTap: _splitClip,
            ),
            _ToolPill(
              icon: Icons.copy_rounded,
              label: '复制',
              onTap: clip == null ? null : () => _duplicateClip(clip),
            ),
            _ToolPill(
              icon: Icons.delete_rounded,
              label: '删除',
              onTap: clip == null ? null : () => _deleteClip(clip),
            ),
            _ToolPill(
              icon: Icons.arrow_back_rounded,
              label: '前移',
              onTap: clip == null ? null : () => _moveClip(clip, -1),
            ),
            _ToolPill(
              icon: Icons.arrow_forward_rounded,
              label: '后移',
              onTap: clip == null ? null : () => _moveClip(clip, 1),
            ),
            _ToolPill(
              icon: Icons.undo_rounded,
              label: '撤销',
              onTap: _undo.isEmpty ? null : _undoEdit,
            ),
            _ToolPill(
              icon: Icons.redo_rounded,
              label: '重做',
              onTap: _redo.isEmpty ? null : _redoEdit,
            ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          '分割位置以白色播放头为准；修剪保留素材的起止范围。',
          style: TextStyle(color: _editorMuted, fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildAudioTools() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (_audio == null)
        Wrap(
          spacing: 8,
          children: [
            _ToolPill(
              icon: Icons.audio_file_rounded,
              label: '本地音频',
              onTap: _chooseAudio,
            ),
            _ToolPill(
              icon: Icons.library_music_rounded,
              label: '提取当前原声',
              onTap: _extractCurrentAudio,
            ),
          ],
        )
      else ...[
        Row(
          children: [
            const CircleAvatar(
              backgroundColor: Color(0xFFF0E9FF),
              child: Icon(Icons.music_note_rounded, color: Color(0xFF8D72D9)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _audio!.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              onPressed: () async {
                await _audioPlayer?.dispose();
                _audioPlayer = null;
                _checkpoint();
                setState(() => _audio = null);
              },
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
        _LabeledSlider(
          label: '音量',
          value: _audio!.volume,
          onChangeStart: _checkpoint,
          onChanged: (value) => setState(() => _audio!.volume = value),
        ),
        _LabeledSlider(
          label: '淡入',
          value: _audio!.fadeIn.clamp(0, 3) / 3,
          onChangeStart: _checkpoint,
          onChanged: (value) => setState(() => _audio!.fadeIn = value * 3),
        ),
        _LabeledSlider(
          label: '淡出',
          value: _audio!.fadeOut.clamp(0, 3) / 3,
          onChangeStart: _checkpoint,
          onChanged: (value) => setState(() => _audio!.fadeOut = value * 3),
        ),
        TextButton.icon(
          onPressed: _chooseAudio,
          icon: const Icon(Icons.swap_horiz_rounded),
          label: const Text('更换音频'),
        ),
      ],
      const SizedBox(height: 8),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('关闭视频原声'),
        value: _muteOriginal,
        onChanged: (_) => _toggleMuteOriginal(),
      ),
      const Text(
        '音乐会跟随时间轴播放，并与视频原声一起导出。',
        style: TextStyle(color: _editorMuted, fontSize: 12),
      ),
    ],
  );

  Future<void> _extractCurrentAudio() async {
    final clip = _activeClip;
    if (clip == null) return;
    final api = context.read<ApiClient>();
    setState(() => _busy = true);
    try {
      final data = await api.extractEditorAudio(
        clip.video.id,
        clip.start,
        clip.end,
      );
      _checkpoint();
      _audio = _EditorAudio(
        id: int.parse(data['id'].toString()),
        name: '提取音频 · ${clip.video.filename}',
        url: data['url'].toString(),
        start: _projectStartOf(clip),
        end: math.min(_totalDuration, _projectStartOf(clip) + clip.length),
      );
      await _audioPlayer?.dispose();
      _audioPlayer = null;
      await _prepareAuxPlayers();
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) _showMessage('提取原声失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _buildTextTools() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _WideEditorButton(
        icon: Icons.add_rounded,
        label: '添加文字',
        onPressed: _addText,
      ),
      const SizedBox(height: 8),
      if (_overlays.where((item) => item.type == 'text').isEmpty)
        const Text(
          '文字默认显示 3 秒，可拖动画面上的文字调整位置。',
          style: TextStyle(color: _editorMuted, fontSize: 12),
        )
      else
        ..._overlays
            .where((item) => item.type == 'text')
            .map((item) => _overlayRow(item)),
    ],
  );

  Widget _buildStickerTools() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final emoji in [
            '✨',
            '❤️',
            '🌈',
            '🌸',
            '🎉',
            '⭐',
            '☀️',
            '🧸',
            '🎈',
            '🍀',
            '📍',
            '🥰',
          ])
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _addSticker(emoji),
              child: Container(
                width: 54,
                height: 54,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF3F6),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(emoji, style: const TextStyle(fontSize: 27)),
              ),
            ),
        ],
      ),
      const SizedBox(height: 8),
      _WideEditorButton(
        icon: Icons.add_photo_alternate_rounded,
        label: '从图库添加图片贴纸',
        onPressed: _addPhotoSticker,
      ),
      const SizedBox(height: 8),
      ..._overlays
          .where((item) => item.type != 'text')
          .map((item) => _overlayRow(item)),
    ],
  );

  Widget _overlayRow(_EditorOverlay item) => ListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    leading: CircleAvatar(
      backgroundColor: const Color(0xFFEAF1FF),
      child: Text(
        item.type == 'sticker'
            ? item.text
            : item.type == 'photo'
            ? '🖼️'
            : 'T',
      ),
    ),
    title: Text(
      item.type == 'photo' ? '图库图片贴纸' : item.text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    subtitle: Text(
      '${item.start.toStringAsFixed(1)}s — ${item.end.toStringAsFixed(1)}s',
    ),
    trailing: IconButton(
      onPressed: () {
        _checkpoint();
        setState(() => _overlays.removeWhere((entry) => entry.key == item.key));
      },
      icon: const Icon(Icons.delete_outline_rounded),
    ),
  );

  Widget _buildPipTools() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (_pip == null)
        _WideEditorButton(
          icon: Icons.video_library_rounded,
          label: '从视频素材库添加画中画',
          onPressed: _choosePipVideo,
        )
      else ...[
        Row(
          children: [
            const CircleAvatar(
              backgroundColor: Color(0xFFEAF1FF),
              child: Icon(
                Icons.picture_in_picture_alt_rounded,
                color: _editorBlue,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _pip!.video.filename,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              onPressed: () async {
                await _pipPlayer?.dispose();
                _pipPlayer = null;
                _checkpoint();
                setState(() => _pip = null);
              },
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
        _LabeledSlider(
          label: '画面大小',
          value: ((_pip!.scale - .18) / .37).clamp(0, 1),
          onChangeStart: _checkpoint,
          onChanged: (value) => setState(() => _pip!.scale = .18 + value * .37),
        ),
        TextButton.icon(
          onPressed: _choosePipVideo,
          icon: const Icon(Icons.swap_horiz_rounded),
          label: const Text('更换画面'),
        ),
        const Text(
          '可拖动画面调整位置，画中画会与时间轴同步并写入成片。',
          style: TextStyle(color: _editorMuted, fontSize: 12),
        ),
      ],
    ],
  );

  Widget _buildEffectTools() => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final effect in _VideoEffect.values)
        InkWell(
          onTap: _activeClip == null
              ? null
              : () {
                  _checkpoint();
                  setState(() => _activeClip!.effect = effect);
                },
          borderRadius: BorderRadius.circular(18),
          child: Container(
            width: 88,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: _activeClip?.effect == effect
                  ? const Color(0xFFE8F0FF)
                  : const Color(0xFFF5F7FA),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: _activeClip?.effect == effect
                    ? _editorBlue
                    : Colors.transparent,
              ),
            ),
            child: Column(
              children: [
                Container(
                  width: 56,
                  height: 42,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(
                      colors: switch (effect) {
                        _VideoEffect.original => const [
                          Color(0xFF9CC4FF),
                          Color(0xFFFFC5D3),
                        ],
                        _VideoEffect.blackWhite => const [
                          Color(0xFF555B65),
                          Color(0xFFD8DDE5),
                        ],
                        _VideoEffect.warm => const [
                          Color(0xFFFFB65C),
                          Color(0xFFFFE4A2),
                        ],
                        _VideoEffect.cool => const [
                          Color(0xFF62A8F5),
                          Color(0xFFC5E8FF),
                        ],
                        _VideoEffect.retro => const [
                          Color(0xFFB77B4C),
                          Color(0xFFE7C79D),
                        ],
                        _VideoEffect.bright => const [
                          Color(0xFFFFD673),
                          Color(0xFFFFF2C6),
                        ],
                      },
                    ),
                  ),
                  child: Icon(
                    effect == _VideoEffect.original
                        ? Icons.movie_filter_rounded
                        : Icons.auto_awesome_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  effect.label,
                  style: const TextStyle(fontSize: 12, color: _editorInk),
                ),
              ],
            ),
          ),
        ),
    ],
  );

  Widget _buildMaterialTools() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _ToolPill(
            icon: Icons.video_library_rounded,
            label: '导入视频',
            onTap: _uploadVideo,
          ),
          _ToolPill(
            icon: Icons.photo_library_rounded,
            label: '图库照片',
            onTap: _choosePhotos,
          ),
          _ToolPill(
            icon: Icons.music_note_rounded,
            label: '音频',
            onTap: _chooseAudio,
          ),
          _ToolPill(icon: Icons.title_rounded, label: '文字', onTap: _addText),
          _ToolPill(
            icon: Icons.emoji_emotions_rounded,
            label: '贴纸',
            onTap: () => _openTool('sticker'),
          ),
        ],
      ),
      const SizedBox(height: 14),
      const Text(
        '视频素材 · AI 命名',
        style: TextStyle(color: _editorInk, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 5),
      if (_library.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Text(
            '导入视频后，可根据画面内容自动命名。',
            style: TextStyle(color: _editorMuted),
          ),
        )
      else
        ..._library.map(
          (video) => ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const CircleAvatar(
              backgroundColor: Color(0xFFEAF1FF),
              child: Icon(Icons.movie_rounded, color: _editorBlue),
            ),
            title: Text(
              video.filename,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(video.durationLabel),
            trailing: _renamingVideoId == video.id
                ? const SizedBox(
                    width: 30,
                    height: 30,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : TextButton.icon(
                    onPressed: _renamingVideoId == null
                        ? () => _renameVideoWithAi(video)
                        : null,
                    icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                    label: const Text('AI命名'),
                  ),
          ),
        ),
    ],
  );

  Future<void> _setTimelineOverlayRange(_EditorOverlay overlay) async {
    final range = await showDialog<RangeValues>(
      context: context,
      builder: (context) {
        var value = RangeValues(overlay.start, overlay.end);
        return StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: const Text('调整显示时间'),
            content: SizedBox(
              width: 320,
              child: RangeSlider(
                min: 0,
                max: math.max(.1, _totalDuration),
                values: RangeValues(
                  value.start.clamp(0, math.max(0, _totalDuration - .1)),
                  value.end.clamp(
                    value.start + .1,
                    math.max(.1, _totalDuration),
                  ),
                ),
                onChanged: (next) => update(() => value = next),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, value),
                child: const Text('完成'),
              ),
            ],
          ),
        );
      },
    );
    if (range == null || !mounted) return;
    _checkpoint();
    setState(() {
      overlay.start = range.start;
      overlay.end = range.end;
    });
  }

  Widget _buildTopBar() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
    child: Row(
      children: [
        _RoundButton(icon: Icons.close_rounded, onTap: _closeEditor),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            _timeline.isEmpty
                ? '视频剪辑'
                : '${_timeline.length} 段 · ${_fmt(_totalDuration)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _editorInk,
              fontWeight: FontWeight.w600,
              fontSize: 15,
            ),
          ),
        ),
        GestureDetector(
          onTap: _busy ? null : _openAiAutoEdit,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              color: AppTheme.accentSoft,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: AppTheme.accent.withValues(alpha: 0.22),
                width: 0.75,
              ),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 15,
                  color: AppTheme.accent,
                ),
                SizedBox(width: 4),
                Text(
                  'AI成片',
                  style: TextStyle(
                    color: AppTheme.accent,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        PopupMenuButton<String>(
          initialValue: _quality,
          onSelected: (value) {
            _checkpoint();
            setState(() => _quality = value);
          },
          itemBuilder: (_) => [
            for (final value in ['480p', '720p', '1080p', '2K', '4K'])
              PopupMenuItem(value: value.toLowerCase(), child: Text(value)),
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: AppTheme.line, width: 0.75),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _quality.toUpperCase(),
                  style: const TextStyle(
                    color: _editorInk,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Icons.expand_more_rounded,
                  size: 16,
                  color: _editorMuted,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppTheme.ink,
            foregroundColor: Colors.white,
            disabledBackgroundColor: AppTheme.line,
            disabledForegroundColor: AppTheme.muted,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            minimumSize: const Size(0, 34),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          onPressed: _busy || _timeline.isEmpty ? null : _exportProject,
          child: _busy
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  '导出',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                ),
        ),
      ],
    ),
  );

  Widget _buildPreview() {
    final player = _player;
    final active = _activeClip;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Container(
          color: const Color(0xFF10151E),
          width: double.infinity,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child:
                player != null && player.value.isInitialized && active != null
                ? _buildPreviewStage(player, active)
                : Stack(
                    alignment: Alignment.center,
                    children: [
                      const Icon(
                        Icons.movie_creation_outlined,
                        color: Colors.white30,
                        size: 44,
                      ),
                      Positioned(
                        bottom: 16,
                        child: Text(
                          _loading
                              ? '正在读取素材…'
                              : (_error ?? '点右上角「AI成片」或从下方添加素材'),
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewStage(VideoPlayerController player, _EditClip active) =>
      LayoutBuilder(
        builder: (context, bounds) {
          final visible = _overlays
              .where((item) => item.start <= _playhead && _playhead < item.end)
              .toList();
          final pipVisible =
              _pip != null &&
              _playhead >= _pip!.start &&
              _playhead < _pip!.end &&
              _pipPlayer?.value.isInitialized == true;
          return Stack(
            fit: StackFit.expand,
            children: [
              ColorFiltered(
                colorFilter:
                    active.effect.previewFilter ??
                    const ColorFilter.mode(Colors.transparent, BlendMode.dst),
                child: VideoPlayer(player),
              ),
              for (final item in visible)
                _positionOverlay(item, bounds.maxWidth, bounds.maxHeight),
              if (pipVisible) _positionPip(bounds.maxWidth, bounds.maxHeight),
              Positioned(
                right: 9,
                top: 9,
                child: InkWell(
                  onTap: () => _openFullscreen(player, active),
                  borderRadius: BorderRadius.circular(18),
                  child: const CircleAvatar(
                    radius: 17,
                    backgroundColor: Color(0x66000000),
                    child: Icon(
                      Icons.fullscreen_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      );

  Widget _positionOverlay(_EditorOverlay item, double width, double height) {
    final image = item.type == 'photo' && item.photoId != null;
    final widget = image
        ? ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.network(
              context.read<ApiClient>().photoUrl(item.photoId!),
              width: width * .28,
              height: height * .25,
              fit: BoxFit.cover,
            ),
          )
        : Container(
            padding: item.type == 'sticker'
                ? const EdgeInsets.all(4)
                : const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: item.type == 'sticker' || item.style == 'plain'
                ? null
                : BoxDecoration(
                    color: item.style == 'highlight'
                        ? const Color(0xDD1C2940)
                        : const Color(0xAA000000),
                    borderRadius: BorderRadius.circular(14),
                  ),
            child: Text(
              item.text,
              style: TextStyle(
                color: Colors.white,
                fontSize: item.type == 'sticker' ? 34 : 17,
                fontWeight: FontWeight.w800,
                shadows: const [Shadow(color: Colors.black54, blurRadius: 5)],
              ),
            ),
          );
    return Positioned(
      left: item.x * width - (image ? width * .14 : 65),
      top: item.y * height - (image ? height * .125 : 22),
      child: GestureDetector(
        onPanStart: (_) => _checkpoint(),
        onPanUpdate: (details) => setState(() {
          item.x = (item.x + details.delta.dx / width).clamp(.08, .92);
          item.y = (item.y + details.delta.dy / height).clamp(.08, .92);
        }),
        onLongPress: () => _setTimelineOverlayRange(item),
        child: widget,
      ),
    );
  }

  Widget _positionPip(double width, double height) {
    final pip = _pip!;
    final boxWidth = width * pip.scale;
    return Positioned(
      left: pip.x * width,
      top: pip.y * height,
      child: GestureDetector(
        onPanStart: (_) => _checkpoint(),
        onPanUpdate: (details) => setState(() {
          pip.x = (pip.x + details.delta.dx / width).clamp(0, 1 - pip.scale);
          pip.y = (pip.y + details.delta.dy / height).clamp(0, .76);
        }),
        onLongPress: () => _openTool('pip'),
        child: Container(
          width: boxWidth,
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white, width: 2),
            borderRadius: BorderRadius.circular(12),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
          ),
          clipBehavior: Clip.antiAlias,
          child: AspectRatio(
            aspectRatio: _pipPlayer!.value.aspectRatio,
            child: VideoPlayer(_pipPlayer!),
          ),
        ),
      ),
    );
  }

  Future<void> _openFullscreen(
    VideoPlayerController player,
    _EditClip active,
  ) async {
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: player.value.aspectRatio,
                child: _buildPreviewStage(player, active),
              ),
            ),
            Positioned(
              top: 18,
              right: 18,
              child: _RoundButton(
                icon: Icons.close_rounded,
                onTap: () => Navigator.pop(context),
                dark: true,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaybackBar() {
    final player = _player;
    final playing = player?.value.isPlaying ?? false;
    final clip = _activeClip;
    final sourcePosition =
        player?.value.position.inMilliseconds.toDouble() ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          Text(
            _fmt(_playhead),
            style: const TextStyle(
              color: _editorInk,
              fontWeight: FontWeight.w700,
              fontSize: 13,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const Text(
            ' / ',
            style: TextStyle(color: _editorMuted, fontSize: 12),
          ),
          Text(
            _fmt(_totalDuration),
            style: const TextStyle(
              color: _editorMuted,
              fontSize: 12,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const Spacer(),
          _SmallAction(
            icon: Icons.content_cut_rounded,
            label: '分割',
            enabled:
                clip != null &&
                sourcePosition / 1000 - clip.start >= .15 &&
                clip.end - sourcePosition / 1000 >= .15,
            onTap: _splitClip,
          ),
          _SmallAction(
            icon: Icons.undo_rounded,
            label: '撤销',
            enabled: _undo.isNotEmpty,
            onTap: _undoEdit,
          ),
          _SmallAction(
            icon: Icons.redo_rounded,
            label: '重做',
            enabled: _redo.isNotEmpty,
            onTap: _redoEdit,
          ),
          _SmallAction(
            icon: _muteOriginal
                ? Icons.volume_off_rounded
                : Icons.volume_up_rounded,
            label: _muteOriginal ? '原声关' : '原声开',
            enabled: clip != null,
            onTap: _toggleMuteOriginal,
          ),
          const SizedBox(width: 4),
          _SmallAction(
            icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            label: playing ? '暂停' : '播放',
            enabled: clip != null,
            onTap: _togglePlayback,
            emphasized: true,
          ),
        ],
      ),
    );
  }

  Widget _buildTimeline() {
    final clip = _activeClip;
    final player = _player;
    final sourcePosition = (player?.value.position.inMilliseconds ?? 0) / 1000;
    final trimMax = player?.value.duration.inMilliseconds.toDouble() ?? 0;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 2, 14, 0),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: AppTheme.surfaceCard(radius: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '时间轴',
                style: TextStyle(
                  color: _editorInk,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '${_timeline.length} 段',
                style: const TextStyle(color: _editorMuted, fontSize: 12),
              ),
              const Spacer(),
              _RoundButton(
                icon: Icons.photo_library_outlined,
                onTap: _choosePhotos,
                small: true,
              ),
              const SizedBox(width: 6),
              _RoundButton(
                icon: Icons.video_call_outlined,
                onTap: _uploadVideo,
                small: true,
              ),
              const SizedBox(width: 6),
              _RoundButton(
                icon: Icons.image_outlined,
                onTap: _setCover,
                small: true,
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 70,
            child: _timeline.isEmpty
                ? Center(
                    child: TextButton.icon(
                      onPressed: _choosePhotos,
                      icon: const Icon(
                        Icons.add_photo_alternate_outlined,
                        size: 18,
                      ),
                      label: const Text('从图库添加照片或导入视频'),
                    ),
                  )
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _timeline.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (context, index) {
                      final item = _timeline[index];
                      final selected = item.key == _activeKey;
                      final frameRows = _frames[item.video.id] ?? const [];
                      return InkWell(
                        onTap: () => _selectClip(item),
                        borderRadius: BorderRadius.circular(11),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          width: (item.length * 48).clamp(88, 180),
                          decoration: BoxDecoration(
                            color: AppTheme.surfaceSoft,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: selected
                                  ? AppTheme.accent
                                  : AppTheme.line,
                              width: selected ? 2 : 0.75,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (frameRows.isNotEmpty)
                                Row(
                                  children: [
                                    for (final frame in frameRows.take(5))
                                      Expanded(child: _frameImage(frame)),
                                  ],
                                )
                              else
                                const ColoredBox(
                                  color: AppTheme.surfaceSoft,
                                  child: Icon(
                                    Icons.movie_outlined,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: Container(
                                  height: 20,
                                  color: const Color(0xAA141C27),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.video.filename,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        '${item.length.toStringAsFixed(1)}s',
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 9,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (item.effect != _VideoEffect.original)
                                const Positioned(
                                  left: 5,
                                  top: 5,
                                  child: Icon(
                                    Icons.auto_awesome_rounded,
                                    color: Colors.white,
                                    size: 13,
                                  ),
                                ),
                              if (selected)
                                Positioned(
                                  right: 4,
                                  top: 4,
                                  child: GestureDetector(
                                    onTap: () => _deleteClip(item),
                                    child: Container(
                                      width: 22,
                                      height: 22,
                                      decoration: const BoxDecoration(
                                        color: Color(0x99141C27),
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(
                                        Icons.close_rounded,
                                        color: Colors.white,
                                        size: 14,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (clip != null && trimMax > 150)
            Row(
              children: [
                const Icon(Icons.tune_rounded, size: 15, color: _editorMuted),
                Expanded(
                  child: RangeSlider(
                    min: 0,
                    max: trimMax / 1000,
                    values: RangeValues(
                      clip.start.clamp(0, trimMax / 1000 - .15),
                      clip.end.clamp(clip.start + .15, trimMax / 1000),
                    ),
                    onChangeStart: (_) => _checkpoint(),
                    onChanged: (value) => setState(() {
                      clip.start = value.start;
                      clip.end = value.end;
                    }),
                    onChangeEnd: (value) => _trimActive(value),
                  ),
                ),
                Text(
                  '${sourcePosition.toStringAsFixed(1)}s',
                  style: const TextStyle(color: _editorMuted, fontSize: 11),
                ),
              ],
            ),
          if (_timeline.isNotEmpty) ...[
            _TrackLane(
              label: '音频',
              icon: Icons.music_note_rounded,
              color: AppTheme.accent,
              title: _audio?.name ?? '添加背景音频',
              onTap: () => _openTool('audio'),
              active: _audio != null,
            ),
            if (_overlays.isNotEmpty)
              _TrackLane(
                label: '文字/贴纸',
                icon: Icons.title_rounded,
                color: AppTheme.ink,
                title: '${_overlays.length} 个画面元素',
                onTap: () => _openTool(
                  _overlays.any((item) => item.type == 'text')
                      ? 'text'
                      : 'sticker',
                ),
                active: true,
              ),
            if (_pip != null)
              _TrackLane(
                label: '画中画',
                icon: Icons.picture_in_picture_alt_rounded,
                color: AppTheme.accent,
                title: _pip!.video.filename,
                onTap: () => _openTool('pip'),
                active: true,
              ),
          ],
          if (_coverUrl != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  const Icon(Icons.image_outlined, size: 14, color: AppTheme.accent),
                  const SizedBox(width: 5),
                  Text(
                    '封面 · ${_fmt(_coverTime)}',
                    style: const TextStyle(color: _editorMuted, fontSize: 11),
                  ),
                  const Spacer(),
                  TextButton(onPressed: _setCover, child: const Text('更换')),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _frameImage(Map<String, dynamic> frame) {
    final value = frame['thumbnail']?.toString() ?? '';
    if (value.startsWith('data:image')) {
      try {
        return Image.memory(
          base64Decode(value.split(',').last),
          fit: BoxFit.cover,
          gaplessPlayback: true,
        );
      } catch (_) {}
    }
    return const ColoredBox(color: Color(0xFFE7EDF6));
  }

  Widget _buildScrubber() => Padding(
    padding: const EdgeInsets.fromLTRB(18, 5, 18, 3),
    child: Row(
      children: [
        const Icon(Icons.graphic_eq_rounded, size: 17, color: _editorBlue),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            ),
            child: Slider(
              value: _playhead.clamp(0, math.max(.01, _totalDuration)),
              min: 0,
              max: math.max(.01, _totalDuration),
              onChanged: _timeline.isEmpty ? null : _seekProject,
            ),
          ),
        ),
        Text(
          _fmt(_playhead),
          style: const TextStyle(
            color: _editorMuted,
            fontSize: 11,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ),
  );

  Widget _buildToolBar() {
    const tools = [
      ('edit', '剪辑', Icons.content_cut_rounded),
      ('audio', '音频', Icons.music_note_rounded),
      ('text', '文本', Icons.title_rounded),
      ('sticker', '贴纸', Icons.emoji_emotions_outlined),
      ('pip', '画中画', Icons.picture_in_picture_alt_rounded),
      ('effect', '滤镜', Icons.auto_fix_high_rounded),
      ('material', '素材', Icons.grid_view_rounded),
    ];
    return SizedBox(
      height: 82,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        scrollDirection: Axis.horizontal,
        itemCount: tools.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final tool = tools[index];
          return InkWell(
            onTap: () => _openTool(tool.$1),
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              width: 52,
              child: Column(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppTheme.line, width: 0.75),
                    ),
                    child: Icon(tool.$3, color: _editorInk, size: 21),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    tool.$2,
                    style: const TextStyle(
                      color: _editorMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBusyOverlay() => Positioned.fill(
    child: ColoredBox(
      color: const Color(0x550D1930),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 22),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppTheme.line, width: 0.75),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(
                color: AppTheme.accent,
                strokeWidth: 2.5,
              ),
              const SizedBox(height: 14),
              Text(
                _busyMessage,
                style: const TextStyle(
                  color: _editorInk,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  String _fmt(double seconds) {
    final value = seconds.isFinite ? seconds.round() : 0;
    final minutes = (value ~/ 60).toString().padLeft(2, '0');
    final remainder = (value % 60).toString().padLeft(2, '0');
    return '$minutes:$remainder';
  }

  @override
  void dispose() {
    _player?.removeListener(_onPlayerTick);
    _player?.dispose();
    _audioPlayer?.dispose();
    _pipPlayer?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _editorCanvas,
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          children: [
            SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Column(
                  children: [
                    _buildTopBar(),
                    _buildPreview(),
                    _buildPlaybackBar(),
                    _buildTimeline(),
                    _buildScrubber(),
                    _buildToolBar(),
                  ],
                ),
              ),
            ),
            if (_busy) _buildBusyOverlay(),
          ],
        ),
      ),
    ),
  );
}

class _EditorSheet extends StatelessWidget {
  const _EditorSheet({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .78,
        ),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFD9E0EA),
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                style: const TextStyle(
                  color: _editorInk,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              child,
            ],
          ),
        ),
      ),
    ),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.onTap,
    this.small = false,
    this.dark = false,
  });
  final IconData icon;
  final VoidCallback? onTap;
  final bool small;
  final bool dark;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(999),
    child: Container(
      width: small ? 32 : 36,
      height: small ? 32 : 36,
      decoration: BoxDecoration(
        color: dark ? const Color(0x88000000) : AppTheme.surface,
        shape: BoxShape.circle,
        border: dark ? null : Border.all(color: AppTheme.line, width: 0.75),
      ),
      child: Icon(
        icon,
        color: dark ? Colors.white : _editorInk,
        size: small ? 17 : 20,
      ),
    ),
  );
}

class _SmallAction extends StatelessWidget {
  const _SmallAction({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
    this.emphasized = false,
  });
  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;
  final bool emphasized;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: Tooltip(
      message: label,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          width: emphasized ? 36 : 32,
          height: emphasized ? 36 : 32,
          decoration: BoxDecoration(
            color: emphasized && enabled
                ? AppTheme.ink
                : AppTheme.surface,
            shape: BoxShape.circle,
            border: emphasized && enabled
                ? null
                : Border.all(color: AppTheme.line, width: 0.75),
          ),
          child: Icon(
            icon,
            size: emphasized ? 20 : 17,
            color: emphasized && enabled
                ? Colors.white
                : enabled
                ? _editorInk
                : AppTheme.subtle,
          ),
        ),
      ),
    ),
  );
}

class _ToolPill extends StatelessWidget {
  const _ToolPill({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ActionChip(
    avatar: Icon(icon, color: AppTheme.accent, size: 17),
    label: Text(label, style: const TextStyle(color: AppTheme.ink, fontSize: 13)),
    onPressed: onTap,
    backgroundColor: AppTheme.surfaceSoft,
    side: const BorderSide(color: AppTheme.line, width: 0.75),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
  );
}

class _WideEditorButton extends StatelessWidget {
  const _WideEditorButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      style: FilledButton.styleFrom(
        backgroundColor: AppTheme.ink,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(vertical: 14),
      ),
    ),
  );
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.label,
    required this.value,
    required this.onChanged,
    this.onChangeStart,
  });
  final String label;
  final double value;
  final ValueChanged<double> onChanged;
  final VoidCallback? onChangeStart;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(
        width: 44,
        child: Text(
          label,
          style: const TextStyle(color: _editorMuted, fontSize: 12),
        ),
      ),
      Expanded(
        child: Slider(
          value: value.clamp(0, 1),
          onChangeStart: onChangeStart == null ? null : (_) => onChangeStart!(),
          onChanged: onChanged,
        ),
      ),
    ],
  );
}

class _TrackLane extends StatelessWidget {
  const _TrackLane({
    required this.label,
    required this.icon,
    required this.color,
    required this.title,
    required this.onTap,
    required this.active,
  });
  final String label;
  final IconData icon;
  final Color color;
  final String title;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Row(
        children: [
          SizedBox(
            width: 72,
            child: Row(
              children: [
                Icon(icon, size: 14, color: active ? color : AppTheme.muted),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    style: const TextStyle(color: _editorMuted, fontSize: 11),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              height: 24,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: active ? AppTheme.accentSoft : AppTheme.surfaceSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? AppTheme.accent : _editorMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _AiModeChip extends StatelessWidget {
  const _AiModeChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: selected ? AppTheme.ink : AppTheme.surfaceSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected ? AppTheme.ink : AppTheme.line,
          width: 0.75,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: selected ? Colors.white : AppTheme.ink,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    ),
  );
}
