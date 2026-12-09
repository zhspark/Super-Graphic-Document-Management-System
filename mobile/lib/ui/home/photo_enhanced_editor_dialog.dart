import 'dart:async';

import 'package:coordtransform/coordtransform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../../services/api_client.dart';
import '../app_theme.dart';

class PickedPhotoLocation {
  const PickedPhotoLocation({
    required this.name,
    required this.latitude,
    required this.longitude,
  });

  final String name;
  final double latitude;
  final double longitude;
}

/// 极简地图选点面板：支持搜索地点、点击地图点选、以及当前位置定位。
Future<PickedPhotoLocation?> showPhotoLocationPickerSheet(
  BuildContext context, {
  String initialLocation = '',
  double? initialLat,
  double? initialLng,
}) {
  return showModalBottomSheet<PickedPhotoLocation>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _PhotoLocationPickerSheet(
      initialLocation: initialLocation,
      initialLat: initialLat,
      initialLng: initialLng,
    ),
  );
}

class _PhotoLocationPickerSheet extends StatefulWidget {
  const _PhotoLocationPickerSheet({
    required this.initialLocation,
    this.initialLat,
    this.initialLng,
  });

  final String initialLocation;
  final double? initialLat;
  final double? initialLng;

  @override
  State<_PhotoLocationPickerSheet> createState() =>
      _PhotoLocationPickerSheetState();
}

class _PhotoLocationPickerSheetState extends State<_PhotoLocationPickerSheet> {
  final MapController _mapController = MapController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();

  late LatLng _selected;
  List<Map<String, dynamic>> _pois = [];
  Timer? _debounce;
  bool _locating = false;
  bool _resolving = false;
  bool _searching = false;
  bool _hasSearched = false;
  int _searchSeq = 0;

  static final RegExp _coordOnlyPattern = RegExp(
    r'^\s*-?\d+(?:\.\d+)?\s*,\s*-?\d+(?:\.\d+)?\s*$',
  );

  @override
  void initState() {
    super.initState();
    _selected = LatLng(
      widget.initialLat ?? 32.0603,
      widget.initialLng ?? 118.7969,
    );
    _nameController.text = widget.initialLocation;
    if (widget.initialLocation.isEmpty ||
        _coordOnlyPattern.hasMatch(widget.initialLocation)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _resolvePointName(_selected);
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _nameController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _resolvePointName(LatLng point) async {
    setState(() => _resolving = true);
    try {
      final name = await context.read<ApiClient>().getAmapLocationName(
        point.latitude,
        point.longitude,
      );
      if (mounted &&
          name.isNotEmpty &&
          name != '定位解析失败' &&
          name != '未知地点') {
        _nameController.text = name;
      }
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<void> _runSearch(String q, {bool autoSelectFirst = false}) async {
    _debounce?.cancel();
    final trimmed = q.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _pois = [];
        _searching = false;
        _hasSearched = false;
      });
      return;
    }
    final seq = ++_searchSeq;
    setState(() {
      _searching = true;
      _hasSearched = false;
    });
    try {
      final api = context.read<ApiClient>();
      final pois = await api.searchAmapPois(trimmed);
      if (!mounted || seq != _searchSeq) return;
      final sliced = pois.take(6).toList();
      setState(() {
        _pois = sliced;
        _searching = false;
        _hasSearched = true;
      });
      if (autoSelectFirst && sliced.isNotEmpty) {
        final first = sliced.first;
        final parts = (first['location'] ?? '').toString().split(',');
        if (parts.length == 2) {
          final lng = double.tryParse(parts[0]);
          final lat = double.tryParse(parts[1]);
          if (lat != null && lng != null) {
            await _selectPoint(
              LatLng(lat, lng),
              presetName: (first['name'] ?? '').toString(),
            );
          }
        }
      }
    } catch (_) {
      if (mounted && seq == _searchSeq) {
        setState(() {
          _searching = false;
          _hasSearched = true;
        });
      }
    }
  }

  void _onSearchChanged(String q) {
    _debounce?.cancel();
    final trimmed = q.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _pois = [];
        _searching = false;
        _hasSearched = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 320), () {
      _runSearch(trimmed);
    });
  }

  Future<void> _selectPoint(LatLng point, {String? presetName}) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _selected = point;
      _pois = [];
      _hasSearched = false;
    });
    _mapController.move(point, 14.0);
    if (presetName != null && presetName.isNotEmpty) {
      _nameController.text = presetName;
      return;
    }
    await _resolvePointName(point);
  }

  Future<void> _locateMe() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('请授予位置权限以获取当前位置')));
        }
        return;
      }
      final pos = await Geolocator.getCurrentPosition();
      final gcj = CoordTransform.transformWGS84toGCJ02(
        pos.longitude,
        pos.latitude,
      );
      await _selectPoint(LatLng(gcj.lat, gcj.lon));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('获取定位失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.86,
          ),
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          decoration: const BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetRadius),
            ),
          ),
          child: SingleChildScrollView(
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
                Row(
                  children: [
                    const Text(
                      '为照片添加位置',
                      style: TextStyle(
                        color: AppTheme.ink,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _locating ? null : _locateMe,
                      icon: _locating
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.my_location_rounded, size: 16),
                      label: const Text('当前位置', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  onChanged: (v) {
                    setState(() {});
                    _onSearchChanged(v);
                  },
                  onSubmitted: (v) => _runSearch(v, autoSelectFirst: true),
                  style: const TextStyle(fontSize: 14, color: AppTheme.ink),
                  decoration: InputDecoration(
                    hintText: '搜索城市、景点或街道名称…',
                    hintStyle: const TextStyle(
                      fontSize: 13,
                      color: AppTheme.subtle,
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      size: 19,
                      color: AppTheme.muted,
                    ),
                    suffixIcon: _searching
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : (_searchController.text.isNotEmpty
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: '搜索',
                                      icon: const Icon(
                                        Icons.arrow_forward_rounded,
                                        size: 18,
                                        color: AppTheme.accent,
                                      ),
                                      onPressed: () => _runSearch(
                                        _searchController.text,
                                        autoSelectFirst: true,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '清除',
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                        color: AppTheme.muted,
                                      ),
                                      onPressed: () {
                                        _searchController.clear();
                                        _onSearchChanged('');
                                        setState(() {});
                                      },
                                    ),
                                  ],
                                )
                              : null),
                    filled: true,
                    fillColor: AppTheme.surfaceSoft,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                ),
                if (_hasSearched && !_searching && _pois.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 4),
                    child: Text(
                      '未找到“${_searchController.text.trim()}”，可换个关键词或直接点击地图标注',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.muted,
                      ),
                    ),
                  ),
                if (_pois.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 6),
                    constraints: const BoxConstraints(maxHeight: 160),
                    decoration: AppTheme.surfaceCard(radius: 12),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _pois.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, color: AppTheme.line),
                      itemBuilder: (_, i) {
                        final poi = _pois[i];
                        final name = (poi['name'] ?? '').toString();
                        final addr = (poi['address'] ?? '').toString();
                        final locStr = (poi['location'] ?? '').toString();
                        return ListTile(
                          dense: true,
                          title: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5),
                          ),
                          subtitle: addr.isEmpty
                              ? null
                              : Text(
                                  addr,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: AppTheme.muted,
                                  ),
                                ),
                          onTap: () {
                            final parts = locStr.split(',');
                            if (parts.length == 2) {
                              final lng = double.tryParse(parts[0]);
                              final lat = double.tryParse(parts[1]);
                              if (lat != null && lng != null) {
                                _selectPoint(
                                  LatLng(lat, lng),
                                  presetName: name,
                                );
                              }
                            }
                          },
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox(
                    height: 220,
                    child: Stack(
                      children: [
                        FlutterMap(
                          mapController: _mapController,
                          options: MapOptions(
                            initialCenter: _selected,
                            initialZoom: widget.initialLat != null ? 13.0 : 5.0,
                            onTap: (_, point) => _selectPoint(point),
                          ),
                          children: [
                            TileLayer(
                              urlTemplate:
                                  'https://webrd0{s}.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x={x}&y={y}&z={z}',
                              subdomains: const ['1', '2', '3', '4'],
                              userAgentPackageName: 'com.example.mobile',
                            ),
                            MarkerLayer(
                              markers: [
                                Marker(
                                  point: _selected,
                                  width: 34,
                                  height: 34,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: AppTheme.accent,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 3,
                                      ),
                                      boxShadow: AppTheme.softShadow,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        Positioned(
                          left: 10,
                          bottom: 10,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceFrosted,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: AppTheme.line,
                                width: 0.75,
                              ),
                            ),
                            child: Text(
                              _resolving
                                  ? '解析地名中…'
                                  : '点击地图任意位置标注 (${_selected.latitude.toStringAsFixed(3)}, ${_selected.longitude.toStringAsFixed(3)})',
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppTheme.ink,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _nameController,
                  style: const TextStyle(fontSize: 14, color: AppTheme.ink),
                  decoration: InputDecoration(
                    labelText: '地区 / 地点名称',
                    hintText: '例如：杭州西湖、北京水立方',
                    labelStyle: const TextStyle(
                      fontSize: 13,
                      color: AppTheme.muted,
                    ),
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
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: () {
                    final name = _nameController.text.trim();
                    final label = name.isNotEmpty
                        ? name
                        : '${_selected.latitude.toStringAsFixed(3)}, ${_selected.longitude.toStringAsFixed(3)}';
                    Navigator.pop(
                      context,
                      PickedPhotoLocation(
                        name: label,
                        latitude: _selected.latitude,
                        longitude: _selected.longitude,
                      ),
                    );
                  },
                  child: const Text(
                    '确认位置',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PhotoEnhancedEditorDialog extends StatefulWidget {
  const PhotoEnhancedEditorDialog({
    super.key,
    required this.photoId,
    required this.imageProvider,
  });

  final int photoId;
  final ImageProvider<Object> imageProvider;

  @override
  State<PhotoEnhancedEditorDialog> createState() =>
      _PhotoEnhancedEditorDialogState();
}

class _PhotoEnhancedEditorDialogState extends State<PhotoEnhancedEditorDialog> {
  bool _isLoading = true;
  bool _isSaving = false;
  String? _errorText;
  double? _latitude;
  double? _longitude;

  late final TextEditingController _descriptionController;
  late final TextEditingController _peopleController;
  late final TextEditingController _locationController;
  late final TextEditingController _takenAtController;

  @override
  void initState() {
    super.initState();
    _descriptionController = TextEditingController();
    _peopleController = TextEditingController();
    _locationController = TextEditingController();
    _takenAtController = TextEditingController();

    _loadEnhancedWithRetry();
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    _peopleController.dispose();
    _locationController.dispose();
    _takenAtController.dispose();
    super.dispose();
  }

  Future<void> _loadEnhancedWithRetry() async {
    setState(() {
      _isLoading = true;
      _errorText = null;
    });

    final api = context.read<ApiClient>();
    const maxAttempts = 6;
    const interval = Duration(milliseconds: 500);

    Map<String, dynamic>? lastData;
    for (int i = 0; i < maxAttempts; i++) {
      try {
        final data = await api.getPhotoEnhanced(widget.photoId);
        lastData = data;

        final desc = (data['description'] as String?)?.trim();
        if ((desc != null && desc.isNotEmpty) || i == maxAttempts - 1) {
          _applyLoadedData(data);
          return;
        }
      } catch (e) {
        _errorText = e.toString();
        if (i == maxAttempts - 1) break;
      }
      await Future.delayed(interval);
    }

    if (lastData != null) {
      _applyLoadedData(lastData);
    }
    if (mounted) setState(() => _isLoading = false);
  }

  void _applyLoadedData(Map<String, dynamic> data) {
    final peopleRaw = data['person_names'];
    final people = peopleRaw is List
        ? peopleRaw.map((e) => e.toString()).toList()
        : const <String>[];

    final location = data['location'] as String?;
    final lat = (data['latitude'] as num?)?.toDouble();
    final lng = (data['longitude'] as num?)?.toDouble();

    final takenRaw = data['taken_at'];
    DateTime? taken;
    if (takenRaw is String) {
      taken = DateTime.tryParse(takenRaw);
    } else if (takenRaw is num) {
      taken = DateTime.fromMillisecondsSinceEpoch(takenRaw.toInt());
    }

    final desc = data['description'] as String?;

    setState(() {
      _descriptionController.text = desc ?? '';
      _peopleController.text = people.join(', ');
      _locationController.text = location ?? '';
      _latitude = lat;
      _longitude = lng;
      _takenAtController.text = taken?.toIso8601String() ?? '';
      _isLoading = false;
      _errorText = null;
    });
  }

  Future<void> _pickLocationOnMap() async {
    final picked = await showPhotoLocationPickerSheet(
      context,
      initialLocation: _locationController.text.trim(),
      initialLat: _latitude,
      initialLng: _longitude,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _locationController.text = picked.name;
      _latitude = picked.latitude;
      _longitude = picked.longitude;
    });
  }

  Future<void> _onSave() async {
    if (_isSaving) return;
    setState(() {
      _isSaving = true;
      _errorText = null;
    });

    final api = context.read<ApiClient>();
    final peopleText = _peopleController.text.trim();
    final personNames = peopleText.isEmpty
        ? <String>[]
        : peopleText
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();

    final location = _locationController.text.trim();
    final description = _descriptionController.text.trim();

    DateTime? takenAt;
    final takenText = _takenAtController.text.trim();
    if (takenText.isNotEmpty) {
      takenAt = DateTime.tryParse(takenText);
    }

    try {
      await api.patchPhotoEnhanced(
        widget.photoId,
        personNames: personNames,
        takenAt: takenAt,
        location: location,
        latitude: _latitude,
        longitude: _longitude,
        description: description,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('照片信息已保存')));
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _errorText = e.toString());
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      insetPadding: const EdgeInsets.all(14),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '照片详情（#${widget.photoId}）',
                        style: const TextStyle(
                          color: AppTheme.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _isSaving
                          ? null
                          : () => Navigator.of(context).maybePop(false),
                      icon: const Icon(Icons.close_rounded, color: AppTheme.ink),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: AspectRatio(
                    aspectRatio: 16 / 10,
                    child: Image(
                      image: widget.imageProvider,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        color: AppTheme.surfaceSoft,
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.broken_image_outlined,
                          color: AppTheme.muted,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (_errorText != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      _errorText!,
                      style: const TextStyle(
                        color: AppTheme.danger,
                        fontSize: 12,
                      ),
                    ),
                  ),
                if (_isLoading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      children: [
                        SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: AppTheme.accent,
                          ),
                        ),
                        SizedBox(height: 10),
                        Text(
                          '读取照片信息…',
                          style: TextStyle(color: AppTheme.muted, fontSize: 13),
                        ),
                      ],
                    ),
                  )
                else ...[
                  TextField(
                    controller: _descriptionController,
                    maxLines: 3,
                    style: const TextStyle(fontSize: 14, color: AppTheme.ink),
                    decoration: InputDecoration(
                      labelText: '图片描述',
                      filled: true,
                      fillColor: AppTheme.surfaceSoft,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _locationController,
                          style: const TextStyle(
                            fontSize: 14,
                            color: AppTheme.ink,
                          ),
                          decoration: InputDecoration(
                            labelText: '地点',
                            hintText: '输入地名或点右侧地图标注',
                            filled: true,
                            fillColor: AppTheme.surfaceSoft,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.accent,
                          side: const BorderSide(
                            color: AppTheme.line,
                            width: 0.75,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 14,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _pickLocationOnMap,
                        icon: const Icon(Icons.place_outlined, size: 18),
                        label: const Text('地图选点', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  if (_latitude != null && _longitude != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 5, left: 4),
                      child: Text(
                        '已绑定坐标：${_latitude!.toStringAsFixed(4)}, ${_longitude!.toStringAsFixed(4)}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppTheme.accent,
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _peopleController,
                    style: const TextStyle(fontSize: 14, color: AppTheme.ink),
                    decoration: InputDecoration(
                      labelText: '人物（逗号分隔）',
                      filled: true,
                      fillColor: AppTheme.surfaceSoft,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _takenAtController,
                    style: const TextStyle(fontSize: 14, color: AppTheme.ink),
                    decoration: InputDecoration(
                      labelText: '拍摄时间（ISO 格式）',
                      filled: true,
                      fillColor: AppTheme.surfaceSoft,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _isSaving ? null : _onSave,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.ink,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: _isSaving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text(
                            '保存',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
