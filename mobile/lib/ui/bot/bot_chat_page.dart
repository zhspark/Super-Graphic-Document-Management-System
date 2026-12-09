import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../models/video.dart';
import '../../services/api_client.dart';
import '../../services/local_app_store.dart';
import '../app_theme.dart';
import '../chat_ui_state.dart';
import '../compo_wave_background.dart';
import '../video_editor_page.dart';
import '../video_preview_page.dart';

/// 拾光助手页：支持图库优先选材、按要求从图库抽图、以及一键 AI 成片。
class BotChatPage extends StatefulWidget {
  const BotChatPage({super.key, this.personContext});

  final String? personContext;

  @override
  State<BotChatPage> createState() => _BotChatPageState();
}

class _BotChatPageState extends State<BotChatPage> {
  final List<_ChatMessage> _messages = <_ChatMessage>[
    const _ChatMessage(
      role: ChatRole.assistant,
      content: '你好，我是拾光。你可以让我从图库按要求抽取照片，也可以直接挑选素材让我按你的想法一键剪成视频。',
    ),
  ];
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  final List<BotChatPhoto> _pendingPhotos = <BotChatPhoto>[];
  final List<VideoItem> _pendingVideos = <VideoItem>[];

  bool _loading = false;
  bool _uploadingPhotos = false;
  bool _hasFocus = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChange);
    _controller.addListener(_handleTextChange);
  }

  void _handleTextChange() {
    if (mounted) setState(() {});
  }

  void _handleFocusChange() {
    if (!mounted) return;
    final focused = _focusNode.hasFocus;
    if (_hasFocus != focused) {
      setState(() => _hasFocus = focused);
      context.read<ChatUiState>().setBotInputExpanded(focused);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _controller.removeListener(_handleTextChange);
    if (_hasFocus) {
      context.read<ChatUiState>().setBotInputExpanded(false);
    }
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send({String? overrideText}) async {
    final enteredText = (overrideText ?? _controller.text).trim();
    if ((enteredText.isEmpty &&
            _pendingPhotos.isEmpty &&
            _pendingVideos.isEmpty) ||
        _loading) {
      return;
    }

    final text = enteredText.isNotEmpty
        ? enteredText
        : '请根据我选择的素材，按流畅自然的风格一键剪辑成视频。';
    final attachedPhotos = List<BotChatPhoto>.from(_pendingPhotos);
    final attachedVideos = List<VideoItem>.from(_pendingVideos);

    _focusNode.unfocus();
    setState(() {
      _messages.add(
        _ChatMessage(
          role: ChatRole.user,
          content: text,
          photos: attachedPhotos,
          attachedVideos: attachedVideos,
        ),
      );
      _pendingPhotos.clear();
      _pendingVideos.clear();
      if (overrideText == null) _controller.clear();
      _loading = true;
      _messages.add(
        const _ChatMessage(
          role: ChatRole.assistant,
          content: '正在处理中…',
          isPending: true,
        ),
      );
    });
    _scrollToBottom();

    try {
      final api = context.read<ApiClient>();
      final toSend = _messages.sublist(0, _messages.length - 1);
      final list = toSend
          .map(
            (m) => {
              'role': m.role == ChatRole.user ? 'user' : 'assistant',
              'content': m.content,
            },
          )
          .toList();
      final personality = context.read<ChatUiState>().personality.apiValue;
      final result = await api.botChat(
        list,
        personContext: widget.personContext,
        photoIds: attachedPhotos.map((p) => p.id).toList(),
        videoIds: attachedVideos.map((v) => v.id).toList(),
        personality: personality,
      );

      if (!mounted) return;
      setState(() {
        _messages.removeLast();
        _messages.add(
          _ChatMessage(
            role: ChatRole.assistant,
            content: _cleanDisplayText(result.content),
            photos: result.photos,
            video: result.video,
          ),
        );
        _loading = false;
      });
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _messages.removeLast();
        _messages.add(
          _ChatMessage(role: ChatRole.assistant, content: '请求失败：$e'),
        );
        _loading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  /// 优先从 MemoirScore 图库中挑选照片或视频素材，同时保留“从手机相册上传”入口。
  Future<void> _openMaterialPicker() async {
    if (_uploadingPhotos || _loading) return;
    final api = context.read<ApiClient>();

    List<Map<String, dynamic>> galleryPhotos = [];
    List<VideoItem> galleryVideos = [];
    String? loadError;

    try {
      final results = await Future.wait([
        api.getJsonList('/api/photos?offset=0&limit=200'),
        api.listVideos(),
      ]);
      galleryPhotos = results[0]
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      galleryVideos = results[1] as List<VideoItem>;
    } catch (e) {
      loadError = e.toString();
    }

    if (!mounted) return;

    final selectedPhotoIds = _pendingPhotos.map((p) => p.id).toSet();
    final selectedVideoIds = _pendingVideos.map((v) => v.id).toSet();
    var tabIndex = 0; // 0 = 图库照片, 1 = 视频素材

    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.78,
            ),
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
            decoration: const BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(AppTheme.sheetRadius),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppTheme.line,
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Text(
                      '选择素材',
                      style: TextStyle(
                        color: AppTheme.ink,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => Navigator.pop(sheet, 'upload_device'),
                      icon: const Icon(
                        Icons.add_photo_alternate_outlined,
                        size: 17,
                      ),
                      label: const Text(
                        '从手机相册上传',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                CupertinoSlidingSegmentedControl<int>(
                  groupValue: tabIndex,
                  backgroundColor: AppTheme.surfaceSoft,
                  children: {
                    0: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        '图库照片 (${galleryPhotos.length})',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    1: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        '视频素材 (${galleryVideos.length})',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  },
                  onValueChanged: (v) {
                    if (v != null) update(() => tabIndex = v);
                  },
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: loadError != null
                      ? Center(
                          child: Text(
                            '读取图库失败：$loadError',
                            style: const TextStyle(color: AppTheme.muted),
                          ),
                        )
                      : tabIndex == 0
                          ? (galleryPhotos.isEmpty
                              ? const Center(
                                  child: Text(
                                    '图库暂无照片，可点右上角从手机相册上传',
                                    style: TextStyle(color: AppTheme.muted),
                                  ),
                                )
                              : GridView.builder(
                                  gridDelegate:
                                      const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 3,
                                    crossAxisSpacing: 8,
                                    mainAxisSpacing: 8,
                                  ),
                                  itemCount: galleryPhotos.length,
                                  itemBuilder: (_, i) {
                                    final photo = galleryPhotos[i];
                                    final id = int.tryParse(
                                            photo['id']?.toString() ?? '') ??
                                        0;
                                    final checked =
                                        selectedPhotoIds.contains(id);
                                    return GestureDetector(
                                      onTap: () => update(() {
                                        if (checked) {
                                          selectedPhotoIds.remove(id);
                                        } else if (selectedPhotoIds.length <
                                            15) {
                                          selectedPhotoIds.add(id);
                                        }
                                      }),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(10),
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            Image.network(
                                              api.photoUrl(id),
                                              fit: BoxFit.cover,
                                            ),
                                            if (checked)
                                              ColoredBox(
                                                color: AppTheme.accent
                                                    .withValues(alpha: 0.25),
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
                                ))
                          : (galleryVideos.isEmpty
                              ? const Center(
                                  child: Text(
                                    '视频库暂无素材',
                                    style: TextStyle(color: AppTheme.muted),
                                  ),
                                )
                              : ListView.separated(
                                  itemCount: galleryVideos.length,
                                  separatorBuilder: (_, _) =>
                                      const Divider(height: 1, color: AppTheme.line),
                                  itemBuilder: (_, i) {
                                    final video = galleryVideos[i];
                                    final checked =
                                        selectedVideoIds.contains(video.id);
                                    return ListTile(
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 2,
                                      ),
                                      leading: Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: AppTheme.surfaceSoft,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: const Icon(
                                          Icons.movie_outlined,
                                          color: AppTheme.ink,
                                          size: 20,
                                        ),
                                      ),
                                      title: Text(
                                        video.filename,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          color: AppTheme.ink,
                                        ),
                                      ),
                                      subtitle: Text(
                                        video.durationLabel,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: AppTheme.muted,
                                        ),
                                      ),
                                      trailing: Icon(
                                        checked
                                            ? Icons.check_circle_rounded
                                            : Icons.circle_outlined,
                                        color: checked
                                            ? AppTheme.accent
                                            : AppTheme.subtle,
                                      ),
                                      onTap: () => update(() {
                                        if (checked) {
                                          selectedVideoIds.remove(video.id);
                                        } else if (selectedVideoIds.length < 8) {
                                          selectedVideoIds.add(video.id);
                                        }
                                      }),
                                    );
                                  },
                                )),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.ink,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: () => Navigator.pop(sheet, 'confirm'),
                  child: Text(
                    '确认添加（${selectedPhotoIds.length} 图 · ${selectedVideoIds.length} 视频）',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (!mounted || action == null) return;

    if (action == 'upload_device') {
      await _pickAndUploadFromDevice();
      return;
    }

    if (action == 'confirm') {
      setState(() {
        _pendingPhotos
          ..clear()
          ..addAll(
            selectedPhotoIds.map(
              (id) => BotChatPhoto(id: id, url: '/api/photos/$id/file'),
            ),
          );
        _pendingVideos
          ..clear()
          ..addAll(
            galleryVideos.where((v) => selectedVideoIds.contains(v.id)),
          );
      });
    }
  }

  Future<void> _pickAndUploadFromDevice() async {
    if (_uploadingPhotos || _loading) return;
    final api = context.read<ApiClient>();
    final picked = await ImagePicker().pickMultiImage(imageQuality: 88);
    if (picked.isEmpty || !mounted) return;
    setState(() => _uploadingPhotos = true);
    try {
      final bytes = <Uint8List>[];
      final names = <String>[];
      for (final file in picked) {
        bytes.add(await file.readAsBytes());
        names.add(file.name.isNotEmpty ? file.name : file.path.split('/').last);
      }
      final result = await api.uploadPhotosBatchFromBytes(bytes, names);
      final uploaded = <BotChatPhoto>[];
      for (final key in ['added', 'duplicates']) {
        final rows = result[key];
        if (rows is! List) continue;
        for (final row in rows.whereType<Map>()) {
          final id = int.tryParse(row['id']?.toString() ?? '') ?? 0;
          if (id <= 0) continue;
          uploaded.add(BotChatPhoto(id: id, url: '/api/photos/$id/file'));
        }
      }
      if (!mounted) return;
      setState(() {
        for (final photo in uploaded) {
          if (!_pendingPhotos.any((existing) => existing.id == photo.id)) {
            _pendingPhotos.add(photo);
          }
        }
        _uploadingPhotos = false;
      });
      if (uploaded.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已上传并附加 ${uploaded.length} 张照片')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _uploadingPhotos = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('照片上传失败：$e')),
      );
    }
  }

  void _attachPhotosToInput(List<BotChatPhoto> photos) {
    setState(() {
      for (final p in photos) {
        if (!_pendingPhotos.any((e) => e.id == p.id)) {
          _pendingPhotos.add(p);
        }
      }
    });
    _focusNode.requestFocus();
  }

  Future<void> _quickGenerateVideoFromPhotos(List<BotChatPhoto> photos) async {
    if (_loading || photos.isEmpty) return;
    final promptController = TextEditingController(
      text: '温柔流畅的回忆短片，暖色调并加简短字幕',
    );
    final requirement = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
            decoration: const BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(AppTheme.sheetRadius),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '用这 ${photos.length} 张照片一键生片',
                  style: const TextStyle(
                    color: AppTheme.ink,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: promptController,
                  maxLines: 2,
                  decoration: InputDecoration(
                    hintText: '输入剪辑风格、节奏或字幕要求…',
                    filled: true,
                    fillColor: AppTheme.surfaceSoft,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.ink,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: () =>
                      Navigator.pop(sheet, promptController.text.trim()),
                  child: const Text('一键生成视频'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    promptController.dispose();
    if (requirement == null || !mounted) return;

    setState(() {
      _pendingPhotos
        ..clear()
        ..addAll(photos);
    });
    await _send(
      overrideText: requirement.isNotEmpty
          ? '请用我选的照片一键剪辑成视频：$requirement'
          : '请用我选的照片一键剪辑成视频',
    );
  }

  static String _cleanDisplayText(String raw) {
    final lines = <String>[];
    for (final rawLine in raw.replaceAll('\r\n', '\n').split('\n')) {
      var line = rawLine.trim();
      if (RegExp(r'^(?:\*\*|__|#{1,6})[^*#]{1,20}(?:\*\*|__)?$').hasMatch(line)) {
        continue;
      }
      line = line.replaceAll(RegExp(r'^\s*#{1,6}\s+'), '');
      line = line.replaceAll(RegExp(r'^\s*[\*\-•]\s+'), '');
      line = line.replaceAll('**', '').replaceAll('*', '').replaceAll('`', '');
      if (line.isNotEmpty) lines.add(line);
    }
    return lines.join('\n').trim();
  }

  Future<void> _openPersonalityPicker() async {
    final chatState = context.read<ChatUiState>();
    final store = context.read<LocalAppStore>();
    final selected = await showModalBottomSheet<AssistantPersonality>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheet) => SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
          decoration: const BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetRadius),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppTheme.line,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                '助手性格',
                style: TextStyle(
                  color: AppTheme.ink,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '将同步影响拾光的回答语气、文案风格与 AI 剪辑成片审美',
                style: TextStyle(color: AppTheme.muted, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              for (final item in AssistantPersonality.values)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => Navigator.pop(sheet, item),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: chatState.personality == item
                            ? AppTheme.accentSoft
                            : AppTheme.surfaceSoft,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: chatState.personality == item
                              ? AppTheme.accent.withValues(alpha: 0.35)
                              : AppTheme.line,
                          width: 0.75,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.label,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: chatState.personality == item
                                        ? AppTheme.accent
                                        : AppTheme.ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${item.description} · ${item.editStyleSummary}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (chatState.personality == item)
                            const Icon(
                              Icons.check_circle_rounded,
                              color: AppTheme.accent,
                              size: 20,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (selected != null && mounted) {
      await chatState.setPersonality(selected, store: store);
    }
  }

  @override
  Widget build(BuildContext context) {
    final personality = context.watch<ChatUiState>().personality;
    final bottomReserve = _hasFocus
        ? 86.0
        : AppTheme.floatingAboveNavBottom(context) + 84.0;
    return Scaffold(
      backgroundColor: AppTheme.canvas,
      extendBody: false,
      appBar: AppBar(
        backgroundColor: kCompoWavePageBase,
        foregroundColor: AppTheme.ink,
        elevation: 0,
        centerTitle: true,
        title: GestureDetector(
          onTap: _openPersonalityPicker,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.personContext != null && widget.personContext!.isNotEmpty
                    ? '拾光 · ${widget.personContext}'
                    : '拾光',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.ink,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: AppTheme.accentSoft,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: AppTheme.accent.withValues(alpha: 0.2),
                    width: 0.75,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      personality.label,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Icon(
                      Icons.expand_more_rounded,
                      size: 14,
                      color: AppTheme.accent,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      body: CompoWaveBackground(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => FocusScope.of(context).unfocus(),
                child: ListView(
                  controller: _scrollController,
                  padding: EdgeInsets.fromLTRB(16, 12, 16, bottomReserve),
                  children: [
                    for (final msg in _messages)
                      _buildChatBubble(msg, msg.role == ChatRole.user, context),
                    if (_messages.length == 1) _buildQuickPrompts(),
                  ],
                ),
              ),
            ),
            AnimatedPositioned(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              left: 0,
              right: 0,
              bottom: _hasFocus ? 10 : AppTheme.floatingAboveNavBottom(context),
              child: _buildBottomArea(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickPrompts() {
    const prompts = [
      '从图库抽取 4 张风景照片',
      '挑选图库最近的照片一键剪成温柔 Vlog',
      '帮我选 5 张适合回忆录的照片',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final text in prompts)
            GestureDetector(
              onTap: _loading ? null : () => _send(overrideText: text),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceFrosted,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: AppTheme.line, width: 0.75),
                ),
                child: Text(
                  text,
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
    );
  }

  Widget _buildChatBubble(_ChatMessage msg, bool isUser, BuildContext context) {
    final api = context.read<ApiClient>();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        mainAxisAlignment:
            isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isUser) ...[
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: AppTheme.surface,
                shape: BoxShape.circle,
                border: Border.all(color: AppTheme.line, width: 0.75),
              ),
              child: const Icon(
                Icons.auto_awesome_rounded,
                size: 16,
                color: AppTheme.accent,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Container(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.78,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
              decoration: BoxDecoration(
                color: isUser ? AppTheme.ink : AppTheme.surface,
                border: isUser
                    ? null
                    : Border.all(color: AppTheme.line, width: 0.75),
                boxShadow: isUser ? null : AppTheme.softShadow,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(18),
                  topRight: const Radius.circular(18),
                  bottomLeft: Radius.circular(isUser ? 18 : 6),
                  bottomRight: Radius.circular(isUser ? 6 : 18),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (msg.isPending) ...[
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppTheme.accent,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: Text(
                          isUser
                              ? msg.content
                              : _cleanDisplayText(msg.content),
                          style: TextStyle(
                            fontSize: 14.5,
                            height: 1.45,
                            color: isUser ? Colors.white : AppTheme.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (msg.attachedVideos.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: msg.attachedVideos
                          .map(
                            (v) => Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: isUser
                                    ? Colors.white.withValues(alpha: 0.14)
                                    : AppTheme.surfaceSoft,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.movie_outlined,
                                    size: 14,
                                    color: isUser ? Colors.white : AppTheme.ink,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    v.filename,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color:
                                          isUser ? Colors.white : AppTheme.ink,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  if (msg.photos.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: msg.photos
                          .where((p) => p.url.trim().isNotEmpty)
                          .map((p) {
                            final u = api.buildUri(p.url).toString();
                            return ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.network(
                                u,
                                width: 96,
                                height: 96,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => Container(
                                  width: 96,
                                  height: 96,
                                  color: AppTheme.surfaceSoft,
                                  alignment: Alignment.center,
                                  child: const Icon(
                                    Icons.broken_image_outlined,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              ),
                            );
                          })
                          .toList(),
                    ),
                    if (!isUser && msg.video == null) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          _BubbleActionPill(
                            icon: Icons.add_to_photos_outlined,
                            label: '选为素材',
                            onTap: () => _attachPhotosToInput(msg.photos),
                          ),
                          _BubbleActionPill(
                            icon: Icons.auto_awesome_rounded,
                            label: '一键生片',
                            highlighted: true,
                            onTap: () =>
                                _quickGenerateVideoFromPhotos(msg.photos),
                          ),
                        ],
                      ),
                    ],
                  ],
                  if (msg.video != null) ...[
                    const SizedBox(height: 10),
                    _VideoResultCard(
                      video: msg.video!,
                      onPreview: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                VideoPreviewPage(video: msg.video!),
                          ),
                        );
                      },
                      onEdit: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (ctx) => VideoEditorPage(
                              initialVideo: msg.video!,
                              onClose: () => Navigator.of(ctx).pop(),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomArea(BuildContext context) {
    final canSend =
        _controller.text.trim().isNotEmpty ||
        _pendingPhotos.isNotEmpty ||
        _pendingVideos.isNotEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 4, 14, _hasFocus ? 10 : 0),
      child: SafeArea(
        top: false,
        bottom: _hasFocus,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: BoxDecoration(
                color: AppTheme.surfaceFrosted,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: AppTheme.line, width: 0.75),
                boxShadow: AppTheme.softShadow,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_pendingPhotos.isNotEmpty || _pendingVideos.isNotEmpty)
                    Container(
                      height: 60,
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (var i = 0; i < _pendingPhotos.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Stack(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: Image.network(
                                      context
                                          .read<ApiClient>()
                                          .buildUri(_pendingPhotos[i].url)
                                          .toString(),
                                      width: 56,
                                      height: 56,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                  Positioned(
                                    right: 2,
                                    top: 2,
                                    child: GestureDetector(
                                      onTap: () => setState(
                                        () => _pendingPhotos.removeAt(i),
                                      ),
                                      child: Container(
                                        width: 18,
                                        height: 18,
                                        decoration: const BoxDecoration(
                                          color: Color(0xAA182230),
                                          shape: BoxShape.circle,
                                        ),
                                        child: const Icon(
                                          Icons.close,
                                          size: 12,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          for (var i = 0; i < _pendingVideos.length; i++)
                            Container(
                              margin: const EdgeInsets.only(right: 8),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              decoration: BoxDecoration(
                                color: AppTheme.surfaceSoft,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: AppTheme.line,
                                  width: 0.75,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.movie_outlined,
                                    size: 16,
                                    color: AppTheme.accent,
                                  ),
                                  const SizedBox(width: 6),
                                  ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 96),
                                    child: Text(
                                      _pendingVideos[i].filename,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: AppTheme.ink,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  GestureDetector(
                                    onTap: () => setState(
                                      () => _pendingVideos.removeAt(i),
                                    ),
                                    child: const Icon(
                                      Icons.close_rounded,
                                      size: 15,
                                      color: AppTheme.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      IconButton(
                        tooltip: '从图库选择素材',
                        icon: _uploadingPhotos
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(
                                Icons.add_photo_alternate_outlined,
                                size: 22,
                                color: AppTheme.ink,
                              ),
                        onPressed:
                            _uploadingPhotos ? null : _openMaterialPicker,
                      ),
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          focusNode: _focusNode,
                          minLines: 1,
                          maxLines: 4,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _send(),
                          style: const TextStyle(
                            fontSize: 14.5,
                            color: AppTheme.ink,
                          ),
                          decoration: const InputDecoration(
                            hintText: '找图库照片，或选素材按要求一键生片…',
                            hintStyle: TextStyle(
                              fontSize: 13.5,
                              color: AppTheme.subtle,
                            ),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 10,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: (_loading || !canSend) ? null : () => _send(),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: (canSend && !_loading)
                                ? AppTheme.ink
                                : AppTheme.surfaceSoft,
                          ),
                          child: _loading
                              ? const Padding(
                                  padding: EdgeInsets.all(9),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppTheme.accent,
                                  ),
                                )
                              : Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 18,
                                  color: canSend ? Colors.white : AppTheme.subtle,
                                ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BubbleActionPill extends StatelessWidget {
  const _BubbleActionPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: highlighted ? AppTheme.accentSoft : AppTheme.surfaceSoft,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: highlighted
                ? AppTheme.accent.withValues(alpha: 0.25)
                : AppTheme.line,
            width: 0.75,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: highlighted ? AppTheme.accent : AppTheme.ink,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: highlighted ? AppTheme.accent : AppTheme.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VideoResultCard extends StatelessWidget {
  const _VideoResultCard({
    required this.video,
    required this.onPreview,
    required this.onEdit,
  });

  final VideoItem video;
  final VoidCallback onPreview;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.line, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.line, width: 0.75),
                ),
                child: const Icon(
                  Icons.movie_rounded,
                  color: AppTheme.accent,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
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
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '时长 ${video.durationLabel}',
                      style: const TextStyle(
                        color: AppTheme.muted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.ink,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: onPreview,
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('播放成片', style: TextStyle(fontSize: 12)),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.ink,
                  side: const BorderSide(color: AppTheme.line, width: 0.75),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: onEdit,
                icon: const Icon(Icons.tune_rounded, size: 16),
                label: const Text('微调', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum ChatRole { user, assistant }

class _ChatMessage {
  const _ChatMessage({
    required this.role,
    required this.content,
    this.photos = const [],
    this.attachedVideos = const [],
    this.video,
    this.isPending = false,
  });

  final ChatRole role;
  final String content;
  final List<BotChatPhoto> photos;
  final List<VideoItem> attachedVideos;
  final VideoItem? video;
  final bool isPending;
}
