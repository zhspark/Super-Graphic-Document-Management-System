import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../models/memory_book.dart';
import '../../services/api_client.dart';
import 'memory_book/memory_book_editor_page.dart';
import 'memory_book/memory_book_reader_page.dart';
import 'memory_book/memory_book_theme.dart';

/// 首页顶部「我的书架」3D 立体轮播：
/// 中间一本大书、两侧渐隐缩小并向内旋转，自动轮播 + 手动滑动 + 指示点。
class HomeBookCarousel extends StatefulWidget {
  const HomeBookCarousel({
    super.key,
    required this.api,
    required this.books,
    required this.loading,
    required this.onChanged,
  });

  final ApiClient api;
  final List<MemoryBook> books;
  final bool loading;
  final VoidCallback onChanged;

  @override
  State<HomeBookCarousel> createState() => _HomeBookCarouselState();
}

class _HomeBookCarouselState extends State<HomeBookCarousel> {
  final PageController _controller = PageController(viewportFraction: 0.44);
  int _current = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // 手动监听页面滚动来刷新 3D 变换，避免 AnimatedBuilder(animation: PageController)
    // 在 controller 尚未 attach 时读取内部 .single 抛 "Bad state: No element"。
    _controller.addListener(_onPageScrolled);
    _startTimer();
  }

  void _onPageScrolled() {
    if (!mounted) return;
    // 仅在页码发生变化时重建，避免每帧 setState
    final page = _controller.hasClients ? (_controller.page ?? 0.0) : 0.0;
    if ((page - _lastBuiltPage).abs() > 0.001) {
      _lastBuiltPage = page;
      setState(() {});
    }
  }

  double _lastBuiltPage = 0.0;

  // 手动拖动状态（统一处理鼠标与触摸，避免依赖 PageView 在 Web 桌面的手势识别）
  double? _dragStartX;
  double _dragStartPage = 0;

  void _onPointerDown(PointerDownEvent e) {
    _timer?.cancel(); // 按下即暂停自动轮播
    _dragStartX = e.localPosition.dx;
    _dragStartPage = _controller.page ?? _current.toDouble();
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (_dragStartX == null || !_controller.hasClients) return;
    final delta = e.localPosition.dx - _dragStartX!;
    final pageWidth = _controller.position.viewportDimension * 0.44;
    if (pageWidth <= 0) return;
    final page = (_dragStartPage - delta / pageWidth).clamp(
      0.0,
      (widget.books.length - 1).toDouble(),
    );
    _controller.jumpTo(page * pageWidth);
  }

  void _onPointerCancel(PointerCancelEvent _) => _onPointerUp(null);

  void _onPointerUp(PointerUpEvent? _) {
    if (_dragStartX == null) return;
    final moved = (_controller.page ?? _current.toDouble()) - _dragStartPage;
    _dragStartX = null;
    if (moved.abs() < 0.06) {
      _startTimer(); // 只是点击，恢复自动轮播
      return;
    }
    final target = (_controller.page ?? _current.toDouble()).round().clamp(
      0,
      widget.books.length - 1,
    );
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
    );
    _startTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.removeListener(_onPageScrolled);
    _controller.dispose();
    super.dispose();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (widget.books.length < 2 || !_controller.hasClients) return;
      // 以 controller 当前页为准推进，避免手动滑动后 _current 不同步
      final currentPage = _controller.page?.round() ?? _current;
      final next = (currentPage + 1) % widget.books.length;
      _controller.animateToPage(
        next,
        duration: const Duration(milliseconds: 520),
        curve: Curves.easeInOut,
      );
    });
  }

  Future<void> _open(MemoryBook book) async {
    final updated = await Navigator.of(context).push<MemoryBook>(
      CupertinoPageRoute(builder: (_) => MemoryBookReaderPage(book: book)),
    );
    if (updated != null) widget.onChanged();
  }

  Future<void> _create() async {
    final created = await Navigator.of(context).push<MemoryBook>(
      CupertinoPageRoute(builder: (_) => const MemoryBookEditorPage()),
    );
    if (created != null) widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    final books = widget.books;

    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      decoration: BoxDecoration(
        gradient: MBTheme.stageGradient,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0xFFE1EAF4)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF17365C).withValues(alpha: 0.10),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 区块标题
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    gradient: MBTheme.spineGradient,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: const Icon(
                    CupertinoIcons.book_fill,
                    color: Colors.white,
                    size: 17,
                  ),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    '3D 书架',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: MBTheme.deep,
                    ),
                  ),
                ),
                Text(
                  books.isEmpty ? '' : '${books.length} 本 · 拖动翻阅',
                  style: const TextStyle(fontSize: 12, color: MBTheme.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          if (widget.loading)
            const SizedBox(
              height: 250,
              child: Center(child: CupertinoActivityIndicator(radius: 13)),
            )
          else if (books.isEmpty)
            SizedBox(
              height: 250,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.book,
                      size: 54,
                      color: const Color(0xFF9DB2C9),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '还没有回忆书',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: MBTheme.deep,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      '选几张照片，把它们排成一本书',
                      style: TextStyle(fontSize: 12, color: MBTheme.muted),
                    ),
                    const SizedBox(height: 16),
                    CupertinoButton.filled(
                      onPressed: _create,
                      borderRadius: BorderRadius.circular(14),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 8,
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(CupertinoIcons.add, size: 16),
                          SizedBox(width: 8),
                          Text('新建回忆书'),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            // 用 Listener 直接接管拖动（鼠标 + 触摸统一），避免依赖 PageView
            // 在 Web 桌面端不可靠的手势识别。按下暂停自动轮播，松手后恢复。
            Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerCancel,
              child: SizedBox(
                height: 258,
                child: PageView.builder(
                  controller: _controller,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: books.length,
                  clipBehavior: Clip.none,
                  onPageChanged: (i) {
                    setState(() => _current = i);
                    // 兜底：任何换页（含惯性滚动结束）后重置倒计时
                    _startTimer();
                  },
                  itemBuilder: (context, index) {
                    final offset = (index - _lastBuiltPage)
                        .clamp(-2.0, 2.0)
                        .toDouble();
                    final abs = offset.abs();
                    final scale = (1 - abs * 0.16).clamp(0.62, 1.0).toDouble();
                    final opacity = (1 - abs * 0.30).clamp(0.4, 1.0).toDouble();
                    final rotY = -offset * 0.42;
                    final book = books[index];
                    return Center(
                      child: GestureDetector(
                        onTap: () {
                          if (index == _current) {
                            _open(book);
                          } else {
                            _controller.animateToPage(
                              index,
                              duration: const Duration(milliseconds: 420),
                              curve: Curves.easeInOut,
                            );
                            _startTimer();
                          }
                        },
                        child: Transform(
                          transform: Matrix4.identity()
                            ..setEntry(3, 2, 0.0019)
                            ..rotateY(rotY),
                          alignment: Alignment.center,
                          child: Transform.scale(
                            scale: scale,
                            child: Opacity(
                              opacity: opacity,
                              child: _CarouselBook(book: book, api: api),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 8),
            // 指示点
            SizedBox(
              height: 8,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(books.length, (i) {
                  final active = i == _current;
                  return GestureDetector(
                    onTap: () {
                      _controller.animateToPage(
                        i,
                        duration: const Duration(milliseconds: 420),
                        curve: Curves.easeInOut,
                      );
                      _startTimer();
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: active ? 18 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: active ? MBTheme.blue : const Color(0xFFB9C8D9),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  );
                }),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 轮播中的立体书封：书脊 + 封面图 + 下方书名。
class _CarouselBook extends StatelessWidget {
  const _CarouselBook({required this.book, required this.api});

  final MemoryBook book;
  final ApiClient api;

  @override
  Widget build(BuildContext context) {
    // 小屏手机（如 iPhone SE）等比缩小书封，避免轮播被挤压。
    final screenWidth = MediaQuery.sizeOf(context).width;
    final bookW = screenWidth < 360 ? 124.0 : 148.0;
    final bookH = bookW * (198 / 148);
    final coverUrl = api.bookCoverUrl(book);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: bookW,
          height: bookH,
          decoration: BoxDecoration(
            borderRadius: const BorderRadius.only(
              topRight: Radius.circular(8),
              bottomRight: Radius.circular(8),
              topLeft: Radius.circular(3),
              bottomLeft: Radius.circular(3),
            ),
            boxShadow: MBTheme.bookShadow,
            color: const Color(0xFFF6FAFF),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              Container(
                width: bookW * 0.09,
                decoration: const BoxDecoration(
                  gradient: MBTheme.spineGradient,
                ),
                child: Align(
                  alignment: Alignment.center,
                  child: RotatedBox(
                    quarterTurns: 1,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Text(
                        book.title.isEmpty ? '回忆书' : book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 9,
                          color: Color(0xFFD8E3F0),
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: coverUrl == null
                    ? Container(
                        color: const Color(0xFFE3ECF6),
                        alignment: Alignment.center,
                        child: Icon(
                          CupertinoIcons.book_fill,
                          size: bookW * 0.34,
                          color: const Color(0xFF9DB2C9),
                        ),
                      )
                    : Image.network(
                        coverUrl,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: const Color(0xFFE3ECF6),
                          alignment: Alignment.center,
                          child: Icon(
                            CupertinoIcons.photo,
                            color: const Color(0xFF9DB2C9),
                            size: bookW * 0.3,
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: bookW,
          child: Text(
            book.title.isEmpty ? '未命名回忆书' : book.title,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: MBTheme.deep,
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          [
            if (book.photoIds.isNotEmpty) '${book.photoIds.length} 张照片',
            if (book.videoIds.isNotEmpty) '${book.videoIds.length} 段视频',
          ].join(' · '),
          style: const TextStyle(fontSize: 11, color: MBTheme.muted),
        ),
      ],
    );
  }
}
