import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../models/video.dart';
import '../services/api_client.dart';

/// 图库视频预览：点视频缩略图进入，直接播放原视频。
class VideoPreviewPage extends StatefulWidget {
  const VideoPreviewPage({super.key, required this.video});

  final VideoItem video;

  @override
  State<VideoPreviewPage> createState() => _VideoPreviewPageState();
}

class _VideoPreviewPageState extends State<VideoPreviewPage> {
  VideoPlayerController? _controller;
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final api = context.read<ApiClient>();
    final controller = VideoPlayerController.networkUrl(
      Uri.parse(api.videoUrl(widget.video.id)),
    );
    _controller = controller;
    controller
        .initialize()
        .then((_) {
          if (!mounted) return;
          setState(() => _ready = true);
          controller.play();
        })
        .catchError((Object error) {
          if (mounted) setState(() => _error = error.toString());
        });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  String _format(Duration value) {
    final minutes = value.inMinutes.toString().padLeft(2, '0');
    final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _togglePlay() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    setState(() {
      if (controller.value.isPlaying) {
        controller.pause();
      } else {
        if (controller.value.position >= controller.value.duration) {
          controller.seekTo(Duration.zero);
        }
        controller.play();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final ready =
        _ready && controller != null && controller.value.isInitialized;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: CupertinoNavigationBar(
        backgroundColor: const Color(0xE6000000),
        middle: Text(
          widget.video.filename,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 15),
        ),
        previousPageTitle: '图库',
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size.square(40),
          onPressed: () => Navigator.of(context).pop(),
          child: const Icon(
            CupertinoIcons.xmark,
            size: 22,
            color: Colors.white,
          ),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: _error != null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      CupertinoIcons.video_camera,
                      size: 56,
                      color: Color(0xFF7E8EA0),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '视频无法播放',
                      style: TextStyle(fontSize: 16, color: Colors.white),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Text(
                        _error!,
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF9FB0C2),
                        ),
                      ),
                    ),
                  ],
                )
              : !ready
              ? const CupertinoActivityIndicator(color: Colors.white)
              : GestureDetector(
                  onTap: _togglePlay,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AspectRatio(
                        aspectRatio: controller.value.aspectRatio,
                        child: VideoPlayer(controller),
                      ),
                      if (!controller.value.isPlaying)
                        const IgnorePointer(
                          child: Icon(
                            CupertinoIcons.play_circle_fill,
                            size: 64,
                            color: Color(0xCCFFFFFF),
                          ),
                        ),
                    ],
                  ),
                ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          color: const Color(0xE6000000),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: ready
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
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
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size.square(40),
                          onPressed: _togglePlay,
                          child: Icon(
                            controller.value.isPlaying
                                ? CupertinoIcons.pause_circle_fill
                                : CupertinoIcons.play_circle_fill,
                            size: 30,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          '${_format(controller.value.position)} / ${_format(controller.value.duration)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFFB9CDE2),
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size.square(40),
                          onPressed: () => setState(
                            () => controller.setVolume(
                              controller.value.volume > 0 ? 0 : 1,
                            ),
                          ),
                          child: Icon(
                            controller.value.volume > 0
                                ? CupertinoIcons.speaker_2_fill
                                : CupertinoIcons.speaker_slash_fill,
                            size: 26,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              : const SizedBox(height: 44),
        ),
      ),
    );
  }
}
