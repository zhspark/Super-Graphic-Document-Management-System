import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../models/memory_book.dart';
import '../../services/api_client.dart';
import 'memory_book_editor_page.dart';
import 'memory_book_theme.dart';

/// 回忆书阅读器：封面 + 图文页（可生成配文）+ 视频页（直接播放），按顺序混排。
class MemoryBookReaderPage extends StatefulWidget {
  const MemoryBookReaderPage({super.key, required this.book});

  final MemoryBook book;

  @override
  State<MemoryBookReaderPage> createState() => _MemoryBookReaderPageState();
}

class _MemoryBookReaderPageState extends State<MemoryBookReaderPage> {
  final PageController _controller = PageController();
  final Map<int, VideoPlayerController> _videoControllers = {};
  int _page = 0;
  bool _videosReady = false;

  /// 照片元数据（宽高/描述），用于自动选版式。id -> 元数据。
  Map<int, Map<String, dynamic>> _photoMeta = {};

  @override
  void initState() {
    super.initState();
    _loadMeta();
    _initVideos();
  }

  Future<void> _loadMeta() async {
    try {
      final items = await context.read<ApiClient>().getJsonList(
        '/api/photos?limit=500',
      );
      final meta = <int, Map<String, dynamic>>{};
      for (final item in items) {
        final map = Map<String, dynamic>.from(item as Map);
        final id = int.tryParse(map['id']?.toString() ?? '');
        if (id != null) meta[id] = map;
      }
      if (mounted) setState(() => _photoMeta = meta);
    } catch (_) {
      // 拿不到元数据时按默认版式渲染，不影响阅读。
    }
  }

  Future<void> _initVideos() async {
    final api = context.read<ApiClient>();
    for (final item in widget.book.mediaItems) {
      final id = item.id;
      if (!item.isVideo || _videoControllers.containsKey(id)) continue;
      _videoControllers[id] = VideoPlayerController.networkUrl(
        Uri.parse(api.videoUrl(id)),
      );
    }
    if (_videoControllers.isEmpty) {
      _videosReady = true;
      return;
    }
    try {
      await Future.wait(_videoControllers.values.map((c) => c.initialize()));
    } catch (_) {
      // 某个视频加载失败时其余页面仍可阅读。
    }
    if (mounted) setState(() => _videosReady = true);
  }

  @override
  void dispose() {
    _controller.dispose();
    for (final controller in _videoControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _edit() async {
    final updated = await Navigator.of(context).push<MemoryBook>(
      CupertinoPageRoute(
        builder: (_) => MemoryBookEditorPage(initialBook: widget.book),
      ),
    );
    if (updated != null && mounted) {
      Navigator.of(context).pop(updated);
    }
  }

  Future<void> _deleteBook() async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: const Text('删除回忆书'),
        content: Text('确定删除《${widget.book.title}》吗？照片和视频素材不会被删除。'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || widget.book.id == null || !mounted) return;
    try {
      await context.read<ApiClient>().deleteMemoryBook(widget.book.id!);
      if (mounted) Navigator.of(context).pop(widget.book);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('删除回忆书失败：$error')));
    }
  }

  /// 判断照片方向：landscape / portrait / square。
  String _orientation(int id) {
    final meta = _photoMeta[id];
    final w = int.tryParse(meta?['width']?.toString() ?? '') ?? 0;
    final h = int.tryParse(meta?['height']?.toString() ?? '') ?? 0;
    if (w == 0 || h == 0) return 'square';
    final ratio = w / h;
    if (ratio > 1.18) return 'landscape';
    if (ratio < 0.85) return 'portrait';
    return 'square';
  }

  Widget _image(int id, {BoxFit fit = BoxFit.cover}) {
    final api = context.read<ApiClient>();
    return Image.network(
      api.photoUrl(id),
      fit: fit,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return Container(
          color: const Color(0xFFE8EDF3),
          alignment: Alignment.center,
          child: const CupertinoActivityIndicator(),
        );
      },
      errorBuilder: (_, __, ___) => Container(
        color: const Color(0xFFE8EDF3),
        alignment: Alignment.center,
        child: const Icon(
          CupertinoIcons.photo,
          size: 48,
          color: Color(0xFF9AA5B1),
        ),
      ),
    );
  }

  /// 沉浸式封面：照片/视频帧封面用大图铺满，没有封面时用渐变底。
  Widget _coverPage(BuildContext context, ApiClient api, String? coverUrl) {
    final photoCount = widget.book.photoIds.length;
    final videoCount = widget.book.videoIds.length;
    final countText = [
      if (photoCount > 0) '$photoCount 张照片',
      if (videoCount > 0) '$videoCount 段视频',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (coverUrl != null)
              Image.network(
                api.resolveUrl(coverUrl),
                fit: BoxFit.cover,
                loadingBuilder: (context, child, progress) {
                  if (progress == null) return child;
                  return Container(
                    color: const Color(0xFFE8EDF3),
                    alignment: Alignment.center,
                    child: const CupertinoActivityIndicator(),
                  );
                },
                errorBuilder: (_, __, ___) => Container(
                  color: const Color(0xFFE3ECF6),
                  alignment: Alignment.center,
                  child: const Icon(
                    CupertinoIcons.photo,
                    size: 48,
                    color: Color(0xFF9AA5B1),
                  ),
                ),
              )
            else
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF264768), Color(0xFF0D1A2B)],
                  ),
                ),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x330B1A2E),
                    Color(0x000B1A2E),
                    Color(0xE60B1A2E),
                  ],
                  stops: [0.0, 0.35, 1.0],
                ),
              ),
            ),
            Positioned(
              left: 32,
              right: 32,
              bottom: 42,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'MEMORY BOOK',
                    style: TextStyle(
                      fontSize: 12,
                      letterSpacing: 4,
                      color: Color(0xFFB9D4EF),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    widget.book.title.isEmpty ? '未命名回忆书' : widget.book.title,
                    style: MBTheme.serifStyle(
                      size: 38,
                      weight: FontWeight.w600,
                      color: Colors.white,
                      height: 1.15,
                    ),
                  ),
                  if (widget.book.subtitle.trim().isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      widget.book.subtitle,
                      style: const TextStyle(
                        fontSize: 15,
                        color: Color(0xFFDCEAF7),
                        height: 1.6,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Container(
                    width: 48,
                    height: 2,
                    color: const Color(0xFF9CC4EA),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '$countText · ${MemoryBook.voiceLabels[widget.book.voice] ?? '纪实白描'}',
                    style: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFFC6DAEE),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 配文卡片（网页版 figcaption + meta）。
  Widget _captionCard(String caption, int pageNo, {bool onDark = false}) {
    if (caption.trim().isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'PAGE ${pageNo.toString().padLeft(2, '0')}',
          style: TextStyle(
            fontSize: 11,
            letterSpacing: 2.5,
            color: onDark ? const Color(0xFFA9C8E8) : MBTheme.blue,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          caption,
          style: MBTheme.serifStyle(
            size: 18,
            weight: FontWeight.w500,
            color: onDark ? Colors.white : MBTheme.ink,
            height: 1.7,
          ),
        ),
      ],
    );
  }

  /// 内容页：单图（hero 大图 / frame 居中画框）。
  Widget _singlePage(int photoId, int pageNo) {
    final shape = _orientation(photoId);
    final caption = widget.book.captionFor(photoId);
    final hero = shape == 'landscape';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: hero
            ? Stack(
                fit: StackFit.expand,
                children: [
                  _image(photoId, fit: BoxFit.cover),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x000B1A2E), Color(0xCC0B1A2E)],
                        stops: [0.5, 1.0],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 26,
                    right: 26,
                    bottom: 30,
                    child: _captionCard(caption, pageNo, onDark: true),
                  ),
                ],
              )
            : Container(
                color: const Color(0xFFF4F8FC),
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                child: Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: _image(photoId, fit: BoxFit.contain),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    _captionCard(caption, pageNo),
                  ],
                ),
              ),
      ),
    );
  }

  /// 内容页：双图并排。
  Widget _pairPage(int leftId, int rightId, int pageNo) {
    final caption = widget.book.captionFor(leftId);
    final rightCaption = widget.book.captionFor(rightId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Container(
          color: const Color(0xFFF4F8FC),
          padding: const EdgeInsets.all(18),
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: _image(leftId, fit: BoxFit.cover),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: _image(rightId, fit: BoxFit.cover),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: _captionCard(
                  [
                    caption,
                    rightCaption,
                  ].where((s) => s.trim().isNotEmpty).join('  '),
                  pageNo,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 视频页：直接播放原视频，不生成配文。
  Widget _videoPage(int videoId, int pageNo) {
    final controller = _videoControllers[videoId];
    final ready = controller != null && controller.value.isInitialized;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Container(
          color: const Color(0xFF0D1A2B),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Text(
                      'VIDEO ${pageNo.toString().padLeft(2, '0')}',
                      style: const TextStyle(
                        fontSize: 11,
                        letterSpacing: 2.5,
                        color: Color(0xFFA9C8E8),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    const Icon(
                      CupertinoIcons.play_circle,
                      size: 16,
                      color: Color(0xFFA9C8E8),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Center(
                  child: ready
                      ? AspectRatio(
                          aspectRatio: controller.value.aspectRatio,
                          child: VideoPlayer(controller),
                        )
                      : _videosReady
                      ? const Icon(
                          CupertinoIcons.video_camera,
                          size: 56,
                          color: Color(0xFF6C8199),
                        )
                      : const CupertinoActivityIndicator(color: Colors.white),
                ),
              ),
              const SizedBox(height: 14),
              if (ready) ...[
                VideoProgressIndicator(
                  controller,
                  allowScrubbing: true,
                  colors: VideoProgressColors(
                    playedColor: const Color(0xFF7FB6E8),
                    bufferedColor: const Color(0xFF3B5876),
                    backgroundColor: const Color(0xFF243C54),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size.square(44),
                    onPressed: ready
                        ? () {
                            setState(() {
                              if (controller.value.isPlaying) {
                                controller.pause();
                              } else {
                                if (controller.value.position >=
                                    controller.value.duration) {
                                  controller.seekTo(Duration.zero);
                                }
                                controller.play();
                              }
                            });
                          }
                        : null,
                    child: Icon(
                      ready && controller.value.isPlaying
                          ? CupertinoIcons.pause_circle_fill
                          : CupertinoIcons.play_circle_fill,
                      size: 34,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 24),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size.square(44),
                    onPressed: ready
                        ? () => setState(
                            () => controller.setVolume(
                              controller.value.volume > 0 ? 0 : 1,
                            ),
                          )
                        : null,
                    child: Icon(
                      ready && controller.value.volume > 0
                          ? CupertinoIcons.speaker_2_fill
                          : CupertinoIcons.speaker_slash_fill,
                      size: 26,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 结尾页。
  Widget _endPage() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF152A42), Color(0xFF0D1A2B)],
            ),
          ),
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'THE END',
                style: TextStyle(
                  fontSize: 13,
                  letterSpacing: 5,
                  color: Color(0xFFA9C8E8),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                widget.book.title.isEmpty ? '未命名回忆书' : widget.book.title,
                style: MBTheme.serifStyle(
                  size: 34,
                  weight: FontWeight.w600,
                  color: Colors.white,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              const Text(
                '谢谢你陪我翻完这一本',
                style: TextStyle(fontSize: 14, color: Color(0xFFC4D5E7)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = widget.book.mediaItems;

    // 组装页序列：封面 + 内容页（照片可配对、视频单页）+ 结尾。
    final contentPages = <Widget>[];
    for (var i = 0; i < media.length; i++) {
      final current = media[i];
      if (current.isVideo) {
        contentPages.add(_videoPage(current.id, i + 2));
        continue;
      }
      final next = i + 1 < media.length ? media[i + 1] : null;
      final pairable =
          next != null &&
          !next.isVideo &&
          _orientation(current.id) == _orientation(next.id);
      if (pairable) {
        contentPages.add(_pairPage(current.id, next.id, i + 2));
        i++;
      } else {
        contentPages.add(_singlePage(current.id, i + 2));
      }
    }
    final pages = <Widget>[
      _coverPage(
        context,
        context.read<ApiClient>(),
        context.read<ApiClient>().bookCoverUrl(widget.book),
      ),
      ...contentPages,
      _endPage(),
    ];
    final total = pages.length;

    return Scaffold(
      appBar: CupertinoNavigationBar(
        middle: Text(
          widget.book.title.isEmpty ? '回忆书' : widget.book.title,
          overflow: TextOverflow.ellipsis,
        ),
        previousPageTitle: '书架',
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size.square(40),
          onPressed: () => Navigator.of(context).pop(),
          child: const Icon(
            CupertinoIcons.left_chevron,
            size: 24,
            color: MBTheme.deep,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoButton(
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(40),
              onPressed: _deleteBook,
              child: const Icon(
                CupertinoIcons.delete,
                size: 20,
                color: CupertinoColors.systemRed,
              ),
            ),
            CupertinoButton(
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(40),
              onPressed: _edit,
              child: const Icon(
                CupertinoIcons.pencil,
                size: 20,
                color: MBTheme.deep,
              ),
            ),
          ],
        ),
      ),
      body: Container(
        decoration: const BoxDecoration(gradient: MBTheme.pageGradient),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: PageView.builder(
                  controller: _controller,
                  itemCount: total,
                  onPageChanged: (index) {
                    setState(() => _page = index);
                    // 翻页时暂停所有视频，避免离开页面后仍在后台播放。
                    for (final controller in _videoControllers.values) {
                      if (controller.value.isInitialized) controller.pause();
                    }
                  },
                  itemBuilder: (context, index) => pages[index],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _turnButton(CupertinoIcons.left_chevron, _page > 0, () {
                      _controller.previousPage(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOut,
                      );
                    }),
                    const SizedBox(width: 18),
                    Text(
                      '${_page + 1} / $total',
                      style: const TextStyle(
                        fontSize: 14,
                        color: MBTheme.deep,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 18),
                    _turnButton(
                      CupertinoIcons.right_chevron,
                      _page < total - 1,
                      () {
                        _controller.nextPage(
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOut,
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _turnButton(IconData icon, bool enabled, VoidCallback onTap) {
    return SizedBox(
      width: 44,
      height: 44,
      child: Material(
        color: enabled ? Colors.white : const Color(0xFFE8EEF5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: enabled ? MBTheme.line : const Color(0xFFDDE5EE),
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: enabled ? onTap : null,
          child: Icon(
            icon,
            size: 20,
            color: enabled ? MBTheme.deep : const Color(0xFFA9B6C4),
          ),
        ),
      ),
    );
  }
}
