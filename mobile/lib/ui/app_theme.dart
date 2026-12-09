import 'package:flutter/material.dart';

/// 应用全局极简视觉规范：克制留白、精细描边、柔和磨砂，去除塑料感与高饱和撞色。
class AppTheme {
  AppTheme._();

  static const Color canvas = Color(0xFFF7F8FA);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceSoft = Color(0xFFF1F4F8);
  static const Color surfaceFrosted = Color(0xEBFFFFFF);

  static const Color ink = Color(0xFF182230);
  static const Color muted = Color(0xFF6B7788);
  static const Color subtle = Color(0xFF9AA5B4);
  static const Color line = Color(0xFFE5EAF0);

  static const Color accent = Color(0xFF285EA8);
  static const Color accentSoft = Color(0xFFEEF3FA);
  static const Color danger = Color(0xFFD14B61);

  static const double glassBlur = 18.0;
  static const double cardRadius = 16.0;
  static const double sheetRadius = 24.0;

  /// 底部悬浮导航栏距屏幕底部的基准偏移。
  static double navBarBottom(BuildContext context) =>
      MediaQuery.paddingOf(context).bottom + 12.0;

  /// 悬浮按钮、助手输入栏等位于导航栏正上方组件的安全底部偏移（与导航栏保持 16px 间距）。
  static double floatingAboveNavBottom(BuildContext context) =>
      MediaQuery.paddingOf(context).bottom + 82.0;

  static const List<BoxShadow> softShadow = [
    BoxShadow(
      color: Color(0x0A182230),
      blurRadius: 16,
      offset: Offset(0, 6),
    ),
  ];

  static BoxDecoration surfaceCard({
    Color color = surface,
    double radius = cardRadius,
    bool withShadow = true,
  }) {
    return BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: line, width: 0.75),
      boxShadow: withShadow ? softShadow : null,
    );
  }
}
