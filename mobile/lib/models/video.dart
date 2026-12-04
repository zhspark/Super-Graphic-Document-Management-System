/// 视频素材：以视频本身保存，不转成图片。
class VideoItem {
  const VideoItem({
    required this.id,
    required this.filename,
    required this.url,
    this.duration = 0,
    this.width = 0,
    this.height = 0,
  });

  final int id;
  final String filename;
  final String url;
  final double duration;
  final int width;
  final int height;

  String get durationLabel {
    final total = duration.round();
    final minutes = total ~/ 60;
    final seconds = total % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  factory VideoItem.fromJson(Map<String, dynamic> json) {
    return VideoItem(
      id: int.tryParse(json['id']?.toString() ?? '') ?? 0,
      filename: (json['filename'] ?? '视频').toString(),
      url: (json['url'] ?? '').toString(),
      duration: double.tryParse(json['duration']?.toString() ?? '') ?? 0,
      width: int.tryParse(json['width']?.toString() ?? '') ?? 0,
      height: int.tryParse(json['height']?.toString() ?? '') ?? 0,
    );
  }
}
