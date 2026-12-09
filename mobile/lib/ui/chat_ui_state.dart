import 'package:flutter/foundation.dart';

import '../services/local_app_store.dart';

/// 助手性格：同时影响对话问答、文案生成与 AI 剪辑成片风格。
enum AssistantPersonality {
  gentle('gentle', '温柔治愈', '细腻温暖、注重情绪共鸣', '暖阳色调 · 舒缓节奏 · 温柔字幕'),
  humorous('humorous', '幽默风趣', '轻松俏皮、接地气带生活梗', '明快提亮 · 轻快节奏 · 俏皮字幕'),
  literary('literary', '文艺电影', '克制诗意、富有留白与镜头感', '复古胶片 · 从容留白 · 电影独白'),
  concise('concise', '干练极简', '直奔重点、条理清晰不废话', '原片质感 · 利落卡点 · 极简标题');

  const AssistantPersonality(
    this.apiValue,
    this.label,
    this.description,
    this.editStyleSummary,
  );

  final String apiValue;
  final String label;
  final String description;
  final String editStyleSummary;

  static AssistantPersonality fromApi(String? raw) {
    for (final item in AssistantPersonality.values) {
      if (item.apiValue == raw) return item;
    }
    return AssistantPersonality.gentle;
  }
}

/// Global UI state shared across pages.
class ChatUiState extends ChangeNotifier {
  ChatUiState({AssistantPersonality initialPersonality = AssistantPersonality.gentle})
    : _personality = initialPersonality;

  bool _isBotInputExpanded = false;
  AssistantPersonality _personality;

  bool get isBotInputExpanded => _isBotInputExpanded;
  AssistantPersonality get personality => _personality;

  void setBotInputExpanded(bool value) {
    if (_isBotInputExpanded == value) return;
    _isBotInputExpanded = value;
    notifyListeners();
  }

  Future<void> setPersonality(
    AssistantPersonality next, {
    LocalAppStore? store,
  }) async {
    if (_personality != next) {
      _personality = next;
      notifyListeners();
    }
    if (store != null) {
      await store.saveAssistantPersonality(next.apiValue);
    }
  }
}
