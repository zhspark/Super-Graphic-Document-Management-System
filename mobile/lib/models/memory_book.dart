/// 回忆书的一页：照片（有配文）或视频（无配文）。
class MediaItem {
  const MediaItem({required this.type, required this.id});

  /// photo | video
  final String type;
  final int id;

  bool get isVideo => type == 'video';

  Map<String, dynamic> toJson() => {'type': type, 'id': id};

  factory MediaItem.fromJson(Map<String, dynamic> json) {
    return MediaItem(
      type: json['type']?.toString() == 'video' ? 'video' : 'photo',
      id: int.tryParse(json['id']?.toString() ?? '') ?? 0,
    );
  }
}

/// 回忆书：照片与视频按页顺序混排；只有照片生成配文。
class MemoryBook {
  final int? id;
  final String title;
  final String subtitle;
  final String voice;
  final int? coverPhotoId;

  /// 纯视频书从视频画面里选出的封面地址（优先于默认照片封面）。
  final String? coverUrl;
  final List<int> photoIds;
  final List<int> videoIds;
  final List<MediaItem> items;
  final Map<String, String> captions;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const MemoryBook({
    this.id,
    this.title = '',
    this.subtitle = '',
    this.voice = 'documentary',
    this.coverPhotoId,
    this.coverUrl,
    this.photoIds = const [],
    this.videoIds = const [],
    this.items = const [],
    this.captions = const {},
    this.createdAt,
    this.updatedAt,
  });

  static const voiceLabels = <String, String>{
    'documentary': '纪实白描',
    'notes': '私人手记',
    'essay': '散文随笔',
    'playful': '轻松俏皮',
    'cinema': '电影镜头',
  };

  /// 实际页面顺序；旧书没有 items 时兼容为照片在前、视频在后。
  List<MediaItem> get mediaItems {
    if (items.isNotEmpty) return items;
    return [
      ...photoIds.map((id) => MediaItem(type: 'photo', id: id)),
      ...videoIds.map((id) => MediaItem(type: 'video', id: id)),
    ];
  }

  factory MemoryBook.fromJson(Map<String, dynamic> json) {
    List<int> parseIds(String key) {
      final ids = <int>[];
      for (final item in json[key] ?? const []) {
        final id = int.tryParse(item.toString());
        if (id != null && id > 0) ids.add(id);
      }
      return ids;
    }

    final photos = parseIds('photo_ids');
    final videos = parseIds('video_ids');
    final coverUrl = (json['cover_url'] ?? '').toString().trim();
    final items = <MediaItem>[];
    for (final item in json['items'] ?? const []) {
      if (item is! Map) continue;
      final media = MediaItem.fromJson(Map<String, dynamic>.from(item));
      if (media.id > 0) items.add(media);
    }
    final captions = <String, String>{};
    (json['captions'] as Map? ?? const {}).forEach((key, value) {
      captions[key.toString()] = value?.toString() ?? '';
    });
    return MemoryBook(
      id: int.tryParse((json['id'] ?? '').toString()),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      voice: (json['voice'] ?? 'documentary').toString(),
      coverPhotoId: int.tryParse((json['cover_photo_id'] ?? '').toString()),
      coverUrl: coverUrl.isEmpty ? null : coverUrl,
      photoIds: photos,
      videoIds: videos,
      items: items,
      captions: captions,
      createdAt: DateTime.tryParse((json['created_at'] ?? '').toString()),
      updatedAt: DateTime.tryParse((json['updated_at'] ?? '').toString()),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'subtitle': subtitle,
    'voice': voice,
    'cover_photo_id': coverPhotoId,
    'cover_url': coverUrl,
    'photo_ids': photoIds,
    'video_ids': videoIds,
    'items': mediaItems.map((m) => m.toJson()).toList(),
    'captions': captions,
  };

  String captionFor(int photoId) => captions[photoId.toString()] ?? '';

  MemoryBook copyWith({
    String? title,
    String? subtitle,
    String? voice,
    int? coverPhotoId,
    String? coverUrl,
    List<int>? photoIds,
    List<int>? videoIds,
    List<MediaItem>? items,
    Map<String, String>? captions,
  }) {
    return MemoryBook(
      id: id,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      voice: voice ?? this.voice,
      coverPhotoId: coverPhotoId ?? this.coverPhotoId,
      coverUrl: coverUrl ?? this.coverUrl,
      photoIds: photoIds ?? this.photoIds,
      videoIds: videoIds ?? this.videoIds,
      items: items ?? this.items,
      captions: captions ?? this.captions,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}
