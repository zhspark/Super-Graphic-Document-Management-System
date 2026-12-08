import 'package:flutter/material.dart';

/// 回忆书统一视觉主题 —— 对齐网页版（记忆相册）的晴空蓝质感。
/// 三个页面（书墙 / 编辑 / 阅读）共用同一组色板与组件，保证观感一致。
class MBTheme {
  MBTheme._();

  static const Color ink = Color(0xFF1C2B3D);
  static const Color deep = Color(0xFF17365C);
  static const Color muted = Color(0xFF64768A);
  static const Color blue = Color(0xFF2563A8);
  static const Color blueDeep = Color(0xFF1F5491);
  static const Color blueLight = Color(0xFF3A7CC4);
  static const Color softBlue = Color(0xFFE6F0FB);
  static const Color line = Color(0xFFCAD7E5);
  static const Color paper = Color(0xFFF7FAFD);
  static const Color coverInk = Color(0xFFFBFCDF);

  /// 书墙/阅读页的渐变背景（网页版 body 的蓝色渐变）。
  static const LinearGradient pageGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF8FBFF), Color(0xFFE4EEF8), Color(0xFFD6E4F2)],
  );

  /// 焦点展示台的浅色玻璃背景。
  static const LinearGradient stageGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFFDFEFF), Color(0xFFE9F1FA)],
  );

  /// 书脊渐变。
  static const LinearGradient spineGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF3D6190), Color(0xFF162940)],
  );

  /// 衬线字体族（书页标题/配文用，带系统回退）。
  static const String serif = 'Noto Serif SC';
  static const List<String> serifFallback = ['Songti SC', 'STSong', 'Source Han Serif SC', 'serif'];

  static TextStyle serifStyle({
    double size = 18,
    FontWeight weight = FontWeight.w500,
    Color color = ink,
    double height = 1.5,
  }) {
    return TextStyle(
      fontFamily: serif,
      fontFamilyFallback: serifFallback,
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
    );
  }

  /// 统一阴影。
  static List<BoxShadow> get bookShadow => [
        BoxShadow(
          color: const Color(0xFF17365C).withValues(alpha: 0.20),
          blurRadius: 26,
          offset: const Offset(0, 12),
        ),
        BoxShadow(
          color: const Color(0xFF17365C).withValues(alpha: 0.10),
          blurRadius: 8,
          offset: const Offset(0, 3),
        ),
      ];
}
