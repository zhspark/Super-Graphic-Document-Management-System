import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/memory_book.dart';
import '../../models/video.dart';
import '../../services/api_client.dart';
import '../chat_ui_state.dart';
import 'memory_book_theme.dart';

/// 新建 / 编辑回忆书：照片与视频混排，只有照片生成配文。
class MemoryBookEditorPage extends StatefulWidget {
  const MemoryBookEditorPage({
    super.key,
    this.initialBook,
    this.presetVideoIds,
  });

  final MemoryBook? initialBook;

  /// 从视频卡片进入时，预先选中这些视频。
  final List<int>? presetVideoIds;

  @override
  State<MemoryBookEditorPage> createState() => _MemoryBookEditorPageState();
}

class _MemoryBookEditorPageState extends State<MemoryBookEditorPage> {
  final _titleController = TextEditingController();
  final _subtitleController = TextEditingController();
  final Map<int, TextEditingController> _captionControllers = {};

  List<Map<String, dynamic>> _allPhotos = [];
  List<VideoItem> _videos = [];
  final List<MediaItem> _media = [];
  int? _coverId;

  /// 纯视频书的封面：来自某个视频里的一帧。
  String? _coverUrl;
  String _voice = 'documentary';
  bool _loading = true;
  bool _busy = false;

  List<int> get _selectedPhotoIds =>
      _media.where((m) => !m.isVideo).map((m) => m.id).toList();
  List<int> get _selectedVideoIds =>
      _media.where((m) => m.isVideo).map((m) => m.id).toList();

  @override
  void initState() {
    super.initState();
    final initial = widget.initialBook;
    if (initial != null) {
      _titleController.text = initial.title;
      _subtitleController.text = initial.subtitle;
      _voice = MemoryBook.voiceLabels.containsKey(initial.voice)
          ? initial.voice
          : 'documentary';
      _media.addAll(initial.mediaItems);
      _coverId =
          initial.coverPhotoId ??
          (_selectedPhotoIds.isEmpty ? null : _selectedPhotoIds.first);
      _coverUrl = initial.coverUrl;
      for (final id in _selectedPhotoIds) {
        _captionControllers[id] = TextEditingController(
          text: initial.captionFor(id),
        );
      }
    } else if (widget.presetVideoIds != null &&
        widget.presetVideoIds!.isNotEmpty) {
      for (final id in widget.presetVideoIds!) {
        _media.add(MediaItem(type: 'video', id: id));
      }
    }
    _loadLibrary();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _subtitleController.dispose();
    for (final controller in _captionControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _loadLibrary() async {
    try {
      final api = context.read<ApiClient>();
      final results = await Future.wait([
        api.getJsonList('/api/photos?limit=200'),
        api.listVideos(),
      ]);
      final photos = results[0]
          .map((item) => Map<String, dynamic>.from(item as Map))
          .where((item) => int.tryParse(item['id']?.toString() ?? '') != null)
          .toList();
      if (mounted) {
        setState(() {
          _allPhotos = photos;
          _videos = results[1] as List<VideoItem>;
        });
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('读取图库失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, dynamic>? _photoById(int id) {
    for (final photo in _allPhotos) {
      if (int.tryParse(photo['id']?.toString() ?? '') == id) return photo;
    }
    return null;
  }

  VideoItem? _videoById(int id) {
    for (final video in _videos) {
      if (video.id == id) return video;
    }
    return null;
  }

  int _indexOf({required bool isVideo, required int id}) =>
      _media.indexWhere((m) => m.isVideo == isVideo && m.id == id);

  void _togglePhoto(int id) {
    final idx = _indexOf(isVideo: false, id: id);
    setState(() {
      if (idx >= 0) {
        _media.removeAt(idx);
        _captionControllers.remove(id)?.dispose();
        if (_coverId == id) {
          final rest = _selectedPhotoIds;
          _coverId = rest.isEmpty ? null : rest.first;
        }
      } else {
        _media.add(MediaItem(type: 'photo', id: id));
        _captionControllers.putIfAbsent(id, () => TextEditingController());
        _coverId ??= id;
      }
    });
  }

  void _toggleVideo(int id) {
    final idx = _indexOf(isVideo: true, id: id);
    setState(() {
      if (idx >= 0) {
        _media.removeAt(idx);
        if (_selectedVideoIds.isEmpty) _coverUrl = null;
      } else {
        _media.add(MediaItem(type: 'video', id: id));
      }
    });
  }

  void _moveMedia(int index, int delta) {
    final target = index + delta;
    if (index < 0 || target < 0 || target >= _media.length) return;
    setState(() {
      final item = _media.removeAt(index);
      _media.insert(target, item);
    });
  }

  Future<void> _showVoicePicker() async {
    final keys = MemoryBook.voiceLabels.keys.toList();
    int selected = keys.indexOf(_voice);
    if (selected < 0) selected = 0;
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (_) => SafeArea(
        child: Container(
          height: 280,
          color: CupertinoColors.systemBackground.resolveFrom(context),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  CupertinoButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  CupertinoButton(
                    onPressed: () {
                      setState(() => _voice = keys[selected]);
                      Navigator.of(context).pop();
                    },
                    child: const Text('完成'),
                  ),
                ],
              ),
              Expanded(
                child: CupertinoPicker(
                  itemExtent: 40,
                  scrollController: FixedExtentScrollController(
                    initialItem: selected,
                  ),
                  onSelectedItemChanged: (index) => selected = index,
                  children: keys
                      .map(
                        (key) => Center(
                          child: Text(MemoryBook.voiceLabels[key] ?? key),
                        ),
                      )
                      .toList(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _generateCaptions() async {
    final photoIds = _selectedPhotoIds;
    if (photoIds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('请先在图库选中照片；视频不需要生成文案。')));
      }
      return;
    }
    setState(() => _busy = true);
    try {
      String personality = 'gentle';
      try {
        personality = context.read<ChatUiState>().personality.apiValue;
      } catch (_) {}
      // 只把照片交给视觉模型；视频不生成文案。
      final lines = await context.read<ApiClient>().generateBookCaptions(
        photoIds,
        voice: _voice,
        title: _titleController.text,
        context: _subtitleController.text,
        personality: personality,
      );
      if (lines.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('后端没有返回配文，可以手动填写。')));
        }
        return;
      }
      setState(() {
        for (var i = 0; i < lines.length && i < photoIds.length; i++) {
          _captionControllers[photoIds[i]]?.text = lines[i];
        }
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('生成配文失败（可手动填写）：$error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    if (_media.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('至少选一张照片或一个视频。')));
      return;
    }
    setState(() => _busy = true);
    final photoIds = _selectedPhotoIds;
    final book = MemoryBook(
      id: widget.initialBook?.id,
      title: _titleController.text.trim(),
      subtitle: _subtitleController.text.trim(),
      voice: _voice,
      coverPhotoId: _coverId,
      coverUrl: _coverUrl,
      photoIds: photoIds,
      videoIds: _selectedVideoIds,
      items: List<MediaItem>.from(_media),
      captions: {
        for (final id in photoIds)
          id.toString(): _captionControllers[id]?.text.trim() ?? '',
      },
    );
    try {
      final api = context.read<ApiClient>();
      final saved = widget.initialBook?.id == null
          ? await api.createMemoryBook(book)
          : await api.updateMemoryBook(widget.initialBook!.id!, book);
      if (mounted) Navigator.of(context).pop(saved);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 纯视频书：从视频画面里挑一帧作为封面（视频本身不生成文案）。
  Future<void> _pickVideoCover(ApiClient api, VideoItem video) async {
    if (_busy) return;
    setState(() => _busy = true);
    List<Map<String, dynamic>> frames = [];
    String? failure;
    try {
      frames = await api.videoFrames(video.id);
    } catch (error) {
      failure = error.toString();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (failure != null || frames.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('读取视频画面失败：$failure')));
      return;
    }
    final picked = await showCupertinoModalPopup<Map<String, dynamic>>(
      context: context,
      builder: (_) => SafeArea(
        child: Container(
          height: MediaQuery.sizeOf(context).height * 0.68,
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  CupertinoButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const Text(
                    '选一张画面做封面',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  CupertinoButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('完成'),
                  ),
                ],
              ),
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemCount: frames.length,
                  itemBuilder: (context, index) {
                    final thumb = (frames[index]['thumbnail'] ?? '').toString();
                    return GestureDetector(
                      onTap: () => Navigator.of(context).pop(frames[index]),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: thumb.startsWith('data:image')
                            ? Image.memory(
                                Uint8List.fromList(
                                  base64.decode(thumb.split(',').last),
                                ),
                                fit: BoxFit.cover,
                              )
                            : Container(color: const Color(0xFFE4EBF3)),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final time = (picked['time'] as num?)?.toDouble() ?? 0.0;
    setState(() => _busy = true);
    try {
      final url = await api.createVideoCover(video.id, time);
      if (mounted) {
        setState(() {
          _coverUrl = url;
          _coverId = null;
        });
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('保存封面失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _videoCoverSection(ApiClient api) {
    final videoIds = _selectedVideoIds;
    if (_selectedPhotoIds.isNotEmpty || videoIds.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('封面（从视频里选一张画面）'),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFD7E1EC)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 64,
                        height: 64,
                        child: _coverUrl == null
                            ? Container(
                                color: const Color(0xFFE4EBF3),
                                alignment: Alignment.center,
                                child: const Icon(
                                  CupertinoIcons.photo,
                                  color: Color(0xFF91A4B8),
                                ),
                              )
                            : Image.network(
                                api.resolveUrl(_coverUrl!),
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                  color: const Color(0xFFE4EBF3),
                                  alignment: Alignment.center,
                                  child: const Icon(
                                    CupertinoIcons.photo,
                                    color: Color(0xFF91A4B8),
                                  ),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _coverUrl == null
                            ? '还没选封面，点下面的视频挑一帧。'
                            : '已选好封面，可以重新挑一帧替换。',
                        style: const TextStyle(
                          fontSize: 13,
                          color: Color(0xFF607086),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: videoIds.map((id) {
                    final video = _videoById(id);
                    return CupertinoButton(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      borderRadius: BorderRadius.circular(8),
                      color: const Color(0xFFEAF1FA),
                      onPressed: _busy || video == null
                          ? null
                          : () => _pickVideoCover(api, video),
                      child: Text(
                        video?.filename ?? '视频 $id',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF2E6FB7),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Color(0xFF607086),
        ),
      ),
    );
  }

  Widget _field(String label, TextEditingController controller, String hint) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(label),
          CupertinoTextField(
            controller: controller,
            placeholder: hint,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFD7E1EC)),
            ),
            style: const TextStyle(fontSize: 15),
          ),
        ],
      ),
    );
  }

  Widget _reorderButtons(int index) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 30,
          height: 26,
          child: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: index > 0 ? () => _moveMedia(index, -1) : null,
            child: const Icon(
              CupertinoIcons.chevron_up,
              size: 16,
              color: Color(0xFF7C8CA0),
            ),
          ),
        ),
        SizedBox(
          width: 30,
          height: 26,
          child: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: index < _media.length - 1
                ? () => _moveMedia(index, 1)
                : null,
            child: const Icon(
              CupertinoIcons.chevron_down,
              size: 16,
              color: Color(0xFF7C8CA0),
            ),
          ),
        ),
      ],
    );
  }

  Widget _selectedTile(int index, MediaItem media, ApiClient api) {
    if (media.isVideo) return _selectedVideoTile(index, media.id);
    final id = media.id;
    final photo = _photoById(id);
    final isCover = _coverId == id;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isCover ? const Color(0xFF2E6FB7) : const Color(0xFFDDE6F0),
          width: isCover ? 1.5 : 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _reorderButtons(index),
          const SizedBox(width: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Image.network(
              api.photoUrl(id),
              width: 58,
              height: 58,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(
                width: 58,
                height: 58,
                color: const Color(0xFFE4EBF3),
                child: const Icon(
                  CupertinoIcons.photo,
                  color: Color(0xFF91A4B8),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        (photo?['filename'] ?? '照片 $id').toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF2B4058),
                        ),
                      ),
                    ),
                    CupertinoButton(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size.square(40),
                      onPressed: () => setState(() => _coverId = id),
                      child: Icon(
                        isCover
                            ? CupertinoIcons.star_fill
                            : CupertinoIcons.star,
                        size: 20,
                        color: isCover
                            ? const Color(0xFFE0A438)
                            : const Color(0xFF9DAEBC),
                      ),
                    ),
                    CupertinoButton(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size.square(40),
                      onPressed: () => _togglePhoto(id),
                      child: const Icon(
                        CupertinoIcons.minus_circle,
                        size: 20,
                        color: Color(0xFFB36A6A),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                CupertinoTextField(
                  controller: _captionControllers[id],
                  maxLines: 2,
                  placeholder: '写一句这张照片的配文',
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFAFCFE),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFE0E7EF)),
                  ),
                  style: const TextStyle(fontSize: 13, height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _selectedVideoTile(int index, int id) {
    final video = _videoById(id);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF1D344C),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          _reorderButtons(index),
          const SizedBox(width: 4),
          const Icon(
            CupertinoIcons.play_circle_fill,
            size: 40,
            color: Color(0xBFFFFFFF),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  video?.filename ?? '视频 $id',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '视频 ${video?.durationLabel ?? ''} · 不需要配文',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFFB9CDE2),
                  ),
                ),
              ],
            ),
          ),
          CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size.square(40),
            onPressed: () => _toggleVideo(id),
            child: const Icon(
              CupertinoIcons.minus_circle,
              size: 20,
              color: Color(0xFFF0B8B8),
            ),
          ),
        ],
      ),
    );
  }

  Widget _videoPicker() {
    if (_loading || _videos.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
          childAspectRatio: 0.85,
        ),
        itemCount: _videos.length,
        itemBuilder: (context, index) {
          final video = _videos[index];
          final selected = _indexOf(isVideo: true, id: video.id) >= 0;
          return GestureDetector(
            onTap: () => _toggleVideo(video.id),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF203A57), Color(0xFF102234)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Center(
                    child: Icon(
                      CupertinoIcons.play_circle_fill,
                      size: 34,
                      color: const Color(0xBFFFFFFF),
                    ),
                  ),
                ),
                Positioned(
                  left: 4,
                  bottom: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      video.durationLabel,
                      style: const TextStyle(fontSize: 10, color: Colors.white),
                    ),
                  ),
                ),
                if (selected)
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF2E6FB7).withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: const Color(0xFF2E6FB7),
                        width: 2,
                      ),
                    ),
                    child: const Align(
                      alignment: Alignment.topRight,
                      child: Icon(
                        CupertinoIcons.check_mark_circled_solid,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _photoPicker(ApiClient api) {
    if (_loading) {
      return const Center(child: CupertinoActivityIndicator());
    }
    if (_allPhotos.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
        ),
        child: const Center(
          child: Text(
            '图库里还没有照片，先在「图库」里导入吧。',
            style: TextStyle(fontSize: 13, color: Color(0xFF8A98A8)),
          ),
        ),
      );
    }
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: _allPhotos.length,
      itemBuilder: (context, index) {
        final photo = _allPhotos[index];
        final id = int.parse(photo['id'].toString());
        final selected = _indexOf(isVideo: false, id: id) >= 0;
        return GestureDetector(
          onTap: () => _togglePhoto(id),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: Image.network(
                  api.resolveUrl((photo['url'] ?? api.photoUrl(id)).toString()),
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    color: const Color(0xFFE4EBF3),
                    child: const Icon(
                      CupertinoIcons.photo,
                      color: Color(0xFF91A4B8),
                    ),
                  ),
                ),
              ),
              if (selected)
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF2E6FB7).withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: const Color(0xFF2E6FB7),
                      width: 2,
                    ),
                  ),
                  child: const Align(
                    alignment: Alignment.topRight,
                    child: Icon(
                      CupertinoIcons.check_mark_circled_solid,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final api = context.read<ApiClient>();

    return Scaffold(
      backgroundColor: const Color(0xFFF2F5F9),
      appBar: CupertinoNavigationBar(
        middle: Text(widget.initialBook == null ? '新建回忆书' : '编辑回忆书'),
        previousPageTitle: '书架',
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: _busy ? null : _save,
          child: Text(
            widget.initialBook == null ? '生成回忆书' : '保存',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
          children: [
            _field('书名', _titleController, '给这本书起个名字'),
            _field('副标题 / 背景', _subtitleController, '例如：周末和朋友一起喝咖啡'),
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle('文案语气（仅用于照片配文）'),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFD7E1EC)),
                    ),
                    child: CupertinoButton(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      onPressed: _showVoicePicker,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              MemoryBook.voiceLabels[_voice] ?? '纪实白描',
                              textAlign: TextAlign.left,
                              style: const TextStyle(
                                fontSize: 15,
                                color: Color(0xFF1C2B3D),
                              ),
                            ),
                          ),
                          const Icon(
                            CupertinoIcons.chevron_down,
                            size: 16,
                            color: MBTheme.muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: CupertinoButton.filled(
                      onPressed: _busy ? null : _generateCaptions,
                      borderRadius: BorderRadius.circular(12),
                      child: _busy
                          ? const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                CupertinoActivityIndicator(color: Colors.white),
                                SizedBox(width: 8),
                                Text('正在生成配文…'),
                              ],
                            )
                          : const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(CupertinoIcons.sparkles, size: 18),
                                SizedBox(width: 8),
                                Text('为照片生成配文'),
                              ],
                            ),
                    ),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _sectionTitle(
                  '入选内容（${_selectedPhotoIds.length} 张照片 · ${_selectedVideoIds.length} 个视频）',
                ),
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  onPressed: _selectedPhotoIds.isEmpty || _busy
                      ? null
                      : _generateCaptions,
                  child: _busy
                      ? const CupertinoActivityIndicator(radius: 9)
                      : const Text(
                          '生成配文',
                          style: TextStyle(
                            fontSize: 13,
                            color: Color(0xFF2E6FB7),
                          ),
                        ),
                ),
              ],
            ),
            if (_media.isNotEmpty) ...[
              for (var i = 0; i < _media.length; i++)
                _selectedTile(i, _media[i], api),
              const SizedBox(height: 10),
            ] else
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  '还没有选中内容，从下方视频或图库挑选吧。',
                  style: TextStyle(fontSize: 12, color: Color(0xFF8A98A8)),
                ),
              ),
            if (_videos.isNotEmpty) ...[
              _sectionTitle('从视频挑选（点按加入/移出）'),
              _videoPicker(),
            ],
            _videoCoverSection(api),
            _sectionTitle('从图库挑选照片（星标为封面，可写配文）'),
            _photoPicker(api),
          ],
        ),
      ),
    );
  }
}
