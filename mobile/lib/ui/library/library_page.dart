import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../services/api_client.dart';
import '../compo_wave_background.dart';
import 'all_photos_view.dart';
import 'library_sort_mode.dart';
import '../video_preview_page.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  int _refreshTick = 0;
  bool _uploading = false;
  double _uploadProgress = 0;

  // 当图库进入多选模式时隐藏右下角的 + 号按钮。
  bool _inSelectionMode = false;

  void _handleSelectionModeChanged(bool value) {
    if (_inSelectionMode == value) return;
    setState(() {
      _inSelectionMode = value;
    });
  }

  Future<void> _pickAndUpload() async {
    if (_uploading) return;

    final navigator = Navigator.of(context, rootNavigator: true);
    final picker = ImagePicker();
    final pickedList = await picker.pickMultiImage(imageQuality: 92);
    if (pickedList.isEmpty) return;

    setState(() {
      _uploading = true;
      _uploadProgress = 0;
    });

    if (mounted) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Row(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(width: 16),
                  Expanded(child: Text('正在上传...')),
                ],
              ),
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: _uploadProgress == 0 ? null : _uploadProgress,
              ),
            ],
          ),
        ),
      );
    }

    try {
      final api = context.read<ApiClient>();
      final files = pickedList.map((x) => File(x.path)).toList();
      final result = await api.uploadPhotosBatch(
        files,
        onSendProgress: (sent, total) {
          if (!mounted || total == 0) return;
          setState(() {
            _uploadProgress = sent / total;
          });
        },
      );

      if (!mounted) return;
      if (navigator.canPop()) {
        navigator.pop();
      }

      setState(() {
        _refreshTick++;
      });

      final tabController = DefaultTabController.maybeOf(context);
      tabController?.animateTo(0);

      final added = result['added'] as List<dynamic>? ?? [];
      final duplicates = result['duplicates'] as List<dynamic>? ?? [];
      final addedCount = added.length;
      final dupCount = duplicates.length;

      if (dupCount == 0) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已添加 $addedCount 张照片')));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已添加 $addedCount 张；$dupCount 张与图库重复未添加'),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      if (navigator.canPop()) {
        navigator.pop();
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('上传失败：$e')));
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabIndicator = Theme.of(context).colorScheme.primary;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        extendBody: true,
        appBar: AppBar(
          backgroundColor: kCompoWavePageBase,
          foregroundColor: Colors.black87,
          elevation: 0,
          shadowColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          title: const Text('图库'),
          bottom: TabBar(
            labelColor: Colors.black87,
            unselectedLabelColor: Colors.black45,
            indicatorColor: tabIndicator,
            tabs: const [
              Tab(text: '时间'),
              Tab(text: '地点'),
              Tab(text: '人物'),
              Tab(text: '视频'),
            ],
          ),
        ),
        body: CompoWaveBackground(
          child: TabBarView(
            children: [
              AllPhotosView(
                refreshTick: _refreshTick,
                sortMode: LibrarySortMode.time,
                onSelectionModeChanged: _handleSelectionModeChanged,
              ),
              AllPhotosView(
                refreshTick: _refreshTick,
                sortMode: LibrarySortMode.location,
                onSelectionModeChanged: _handleSelectionModeChanged,
              ),
              AllPhotosView(
                refreshTick: _refreshTick,
                sortMode: LibrarySortMode.people,
                onSelectionModeChanged: _handleSelectionModeChanged,
              ),
              _SharedVideoGallery(refreshTick: _refreshTick),
            ],
          ),
        ),
        floatingActionButton: _inSelectionMode
            ? null
            : FloatingActionButton(
                onPressed: _pickAndUpload,
                child: _uploading
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add),
              ),
      ),
    );
  }
}

class _SharedVideoGallery extends StatefulWidget {
  const _SharedVideoGallery({required this.refreshTick});
  final int refreshTick;
  @override
  State<_SharedVideoGallery> createState() => _SharedVideoGalleryState();
}

class _SharedVideoGalleryState extends State<_SharedVideoGallery> {
  List<dynamic> _videos = [];
  bool _loading = true;
  int? _deletingVideoId;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _SharedVideoGallery old) {
    super.didUpdateWidget(old);
    if (old.refreshTick != widget.refreshTick) _load();
  }

  Future<void> _load() async {
    try {
      final v = await context.read<ApiClient>().listVideos();
      if (mounted) setState(() => _videos = v);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteVideo(int id, String filename) async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('删除视频'),
            content: Text('确定从图库中删除“$filename”吗？此操作不可恢复。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              FilledButton.tonal(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _deletingVideoId = id);
    try {
      await context.read<ApiClient>().delete('/api/videos/$id');
      if (!mounted) return;
      setState(() => _videos.removeWhere((video) => video.id == id));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('视频已删除')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('删除视频失败：$error')));
    } finally {
      if (mounted) setState(() => _deletingVideoId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_videos.isEmpty)
      return const Center(child: Text('图库还没有视频。请到剪辑页导入视频素材。'));
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 100),
      itemCount: _videos.length,
      itemBuilder: (c, i) {
        final v = _videos[i];
        return ListTile(
          leading: const Icon(Icons.movie_outlined),
          title: Text(v.filename),
          subtitle: Text(v.durationLabel),
          trailing: _deletingVideoId == v.id
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  tooltip: '删除视频',
                  onPressed: () => _deleteVideo(v.id, v.filename),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
          onTap: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => VideoPreviewPage(video: v))),
        );
      },
    );
  }
}
