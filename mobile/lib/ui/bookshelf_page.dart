import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/memory_book.dart';
import '../services/api_client.dart';
import 'memory_book/memory_book_editor_page.dart';
import 'memory_book/memory_book_reader_page.dart';
import 'memory_book/memory_book_theme.dart';
import 'book_carousel.dart';

String _bookSummary(MemoryBook book) {
  final parts = <String>[
    if (book.photoIds.isNotEmpty) '${book.photoIds.length} 张照片',
    if (book.videoIds.isNotEmpty) '${book.videoIds.length} 段视频',
    MemoryBook.voiceLabels[book.voice] ?? '纪实白描',
  ];
  return parts.join(' · ');
}

/// 回忆书首页：iOS 大标题导航栏 + 3D 立体轮播书架 + 搜索 + 全部书墙。
class BookshelfPage extends StatefulWidget {
  const BookshelfPage({super.key, this.onOpenSettings, this.refreshNotifier});

  final VoidCallback? onOpenSettings;

  /// 其它页面生成回忆书后 +1，这里收到就重新拉取书架。
  final ValueNotifier<int>? refreshNotifier;

  @override
  State<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends State<BookshelfPage> {
  List<MemoryBook> _books = [];
  bool _loading = true;
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _search.addListener(() {
      final v = _search.text;
      if (v != _query && mounted) setState(() => _query = v);
    });
    widget.refreshNotifier?.addListener(_onRefresh);
    _load();
  }

  void _onRefresh() => _load();

  @override
  void dispose() {
    widget.refreshNotifier?.removeListener(_onRefresh);
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final books = await context.read<ApiClient>().getMemoryBooks();
      if (mounted) setState(() => _books = books);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('读取书架失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<MemoryBook> get _results {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _books;
    return _books.where((b) {
      final hay = <String>[
        b.title,
        b.subtitle,
        MemoryBook.voiceLabels[b.voice] ?? '',
        ...b.captions.values,
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  Future<void> _create() async {
    final created = await Navigator.of(context).push<MemoryBook>(
      CupertinoPageRoute(builder: (_) => const MemoryBookEditorPage()),
    );
    if (created != null) {
      await _load();
      if (created.mediaItems.isNotEmpty && mounted) {
        await Navigator.of(context).push(
          CupertinoPageRoute(
            builder: (_) => MemoryBookReaderPage(book: created),
          ),
        );
        if (mounted) await _load();
      }
    }
  }

  Future<void> _open(MemoryBook book) async {
    final updated = await Navigator.of(context).push<MemoryBook>(
      CupertinoPageRoute(builder: (_) => MemoryBookReaderPage(book: book)),
    );
    if (updated != null) await _load();
  }

  Future<void> _delete(MemoryBook book) async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (_) => CupertinoAlertDialog(
        title: const Text('删除回忆书'),
        content: Text('确定删除《${book.title}》吗？照片和视频素材不会被删除。'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || book.id == null || !mounted) return;
    try {
      await context.read<ApiClient>().deleteMemoryBook(book.id!);
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('删除失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = context.read<ApiClient>();
    final searching = _query.trim().isNotEmpty;

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(gradient: MBTheme.pageGradient),
        child: SafeArea(
          child: CustomScrollView(
            slivers: [
              // iOS 大标题导航栏：上滑后收起为小标题
              CupertinoSliverNavigationBar(
                largeTitle: const Text('我的书架'),
                middle: const Text('回忆书'),
                alwaysShowMiddle: false,
                previousPageTitle: '书架',
                leading: CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size.square(40),
                  onPressed: widget.onOpenSettings,
                  child: const Icon(
                    CupertinoIcons.gear,
                    size: 22,
                    color: MBTheme.deep,
                  ),
                ),
                trailing: CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size.square(40),
                  onPressed: _create,
                  child: const Icon(
                    CupertinoIcons.add,
                    size: 26,
                    color: MBTheme.blue,
                  ),
                ),
                backgroundColor: const Color(0xF8FBFFFF),
              ),
              // 搜索框（iOS 风格）
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 6),
                  child: Center(
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: CupertinoTextField(
                        controller: _search,
                        placeholder: '搜索书名、配文、语气…',
                        prefix: const Padding(
                          padding: EdgeInsets.only(left: 12),
                          child: Icon(
                            CupertinoIcons.search,
                            color: MBTheme.muted,
                            size: 19,
                          ),
                        ),
                        suffix: _query.isNotEmpty
                            ? CupertinoButton(
                                padding: const EdgeInsets.only(right: 8),
                                minimumSize: const Size.square(32),
                                onPressed: _search.clear,
                                child: const Icon(
                                  CupertinoIcons.xmark_circle_fill,
                                  color: MBTheme.muted,
                                  size: 20,
                                ),
                              )
                            : null,
                        clearButtonMode: OverlayVisibilityMode.never,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: MBTheme.line),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(
                                0xFF17365C,
                              ).withValues(alpha: 0.08),
                              blurRadius: 14,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        style: const TextStyle(
                          fontSize: 16,
                          color: MBTheme.ink,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // 主体
              if (_loading)
                const SliverFillRemaining(
                  child: Center(child: CupertinoActivityIndicator(radius: 14)),
                )
              else if (searching)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 76),
                    child: _searchResults(api),
                  ),
                )
              else ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: HomeBookCarousel(
                      api: api,
                      books: _books,
                      loading: false,
                      onChanged: _load,
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 76),
                    child: _bookGrid(api),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _bookGrid(ApiClient api) {
    if (_books.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 40),
        child: Column(
          children: [
            Icon(CupertinoIcons.book, size: 56, color: const Color(0xFF9DB2C9)),
            const SizedBox(height: 16),
            const Text(
              '还没有回忆书',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: MBTheme.deep,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              '去「图库」传几张照片，再排成一本书',
              style: TextStyle(fontSize: 13, color: MBTheme.muted),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              '全部回忆书',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: MBTheme.deep,
              ),
            ),
            Text(
              '${_books.length} 本',
              style: const TextStyle(fontSize: 13, color: MBTheme.muted),
            ),
          ],
        ),
        const SizedBox(height: 14),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 14,
            mainAxisSpacing: 16,
            childAspectRatio: 0.78,
          ),
          itemCount: _books.length,
          itemBuilder: (context, i) => _gridCard(_books[i], api),
        ),
      ],
    );
  }

  Widget _gridCard(MemoryBook book, ApiClient api) {
    final coverUrl = api.bookCoverUrl(book);
    return GestureDetector(
      onTap: () => _open(book),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: coverUrl == null
                        ? Container(
                            color: const Color(0xFFE3ECF6),
                            alignment: Alignment.center,
                            child: const Icon(
                              CupertinoIcons.book_fill,
                              size: 40,
                              color: Color(0xFF9DB2C9),
                            ),
                          )
                        : Image.network(
                            coverUrl,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Container(
                              color: const Color(0xFFE3ECF6),
                              alignment: Alignment.center,
                              child: const Icon(
                                CupertinoIcons.photo,
                                color: Color(0xFF9DB2C9),
                              ),
                            ),
                          ),
                  ),
                ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size.square(36),
                    color: Colors.white.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(12),
                    onPressed: () => _delete(book),
                    child: const Text(
                      '删除',
                      style: TextStyle(
                        fontSize: 12,
                        color: MBTheme.blue,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            book.title.isEmpty ? '未命名回忆书' : book.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: MBTheme.deep,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            _bookSummary(book),
            style: const TextStyle(fontSize: 11, color: MBTheme.muted),
          ),
        ],
      ),
    );
  }

  Widget _searchResults(ApiClient api) {
    final results = _results;
    if (results.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 48),
        child: Center(
          child: Column(
            children: [
              Icon(
                CupertinoIcons.search_circle,
                size: 52,
                color: const Color(0xFF9DB2C9),
              ),
              const SizedBox(height: 14),
              Text(
                '没有找到与「$_query」相关的回忆书',
                style: const TextStyle(fontSize: 14, color: MBTheme.muted),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '找到 ${results.length} 本',
          style: const TextStyle(fontSize: 13, color: MBTheme.muted),
        ),
        const SizedBox(height: 12),
        ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: results.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (context, i) {
            final b = results[i];
            final coverUrl = api.bookCoverUrl(b);
            return GestureDetector(
              onTap: () => _open(b),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE3ECF6)),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: coverUrl == null
                          ? Container(
                              width: 58,
                              height: 58,
                              color: const Color(0xFFE3ECF6),
                              child: const Icon(
                                CupertinoIcons.book_fill,
                                color: Color(0xFF9DB2C9),
                              ),
                            )
                          : Image.network(
                              coverUrl,
                              width: 58,
                              height: 58,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                width: 58,
                                height: 58,
                                color: const Color(0xFFE3ECF6),
                                child: const Icon(
                                  CupertinoIcons.photo,
                                  color: Color(0xFF9DB2C9),
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            b.title.isEmpty ? '未命名回忆书' : b.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: MBTheme.deep,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _bookSummary(b),
                            style: const TextStyle(
                              fontSize: 12,
                              color: MBTheme.muted,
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
        ),
      ],
    );
  }
}
