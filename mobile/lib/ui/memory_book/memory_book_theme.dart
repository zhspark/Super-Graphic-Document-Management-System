import 'package:flutter/material.dart';

import '../app_theme.dart';

/// 回忆书统一视觉主题 —— 对齐全局极简留白与低饱和 slate-blue 质感。
class MBTheme {
  MBTheme._();

  static const Color ink = AppTheme.ink;
  static const Color deep = AppTheme.ink;
  static const Color muted = AppTheme.muted;
  static const Color blue = AppTheme.accent;
  static const Color blueDeep = Color(0xFF1F4E8F);
  static const Color blueLight = Color(0xFF4276BD);
  static const Color softBlue = AppTheme.accentSoft;
  static const Color line = AppTheme.line;
  static const Color paper = AppTheme.canvas;
  static const Color coverInk = Color(0xFFFBFCDF);

  /// 书墙/阅读页的柔和背景渐变。
  static const LinearGradient pageGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [AppTheme.canvas, Color(0xFFF1F5FA), Color(0xFFEAF0F7)],
  );

  /// 焦点展示台的浅色背景。
  static const LinearGradient stageGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFFFFFFF), Color(0xFFF5F8FC)],
  );

  /// 书脊渐变。
  static const LinearGradient spineGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF39567C), Color(0xFF1A2A3F)],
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

  /// 统一柔和阴影。
  static List<BoxShadow> get bookShadow => [
        BoxShadow(
          color: AppTheme.ink.withValues(alpha: 0.14),
          blurRadius: 20,
          offset: const Offset(0, 10),
        ),
        BoxShadow(
          color: AppTheme.ink.withValues(alpha: 0.06),
          blurRadius: 6,
          offset: const Offset(0, 2),
        ),
      ];
}
