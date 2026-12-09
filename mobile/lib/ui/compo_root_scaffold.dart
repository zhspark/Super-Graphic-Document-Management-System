import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app_theme.dart';
import 'bot/bot_chat_page.dart';
import 'chat_ui_state.dart';
import 'home/home_page.dart';
import 'library/library_page.dart';
import 'bookshelf_page.dart';
import 'settings_page.dart';
import 'video_editor_page.dart';

const double _kNavGlassBlur = AppTheme.glassBlur;

class CompoRootScaffold extends StatefulWidget {
  const CompoRootScaffold({super.key});

  @override
  State<CompoRootScaffold> createState() => _CompoRootScaffoldState();
}

class _CompoRootScaffoldState extends State<CompoRootScaffold> {
  int _currentIndex = 2;

  void _openSettings() {
    Navigator.of(context).push<bool>(
      CupertinoPageRoute<bool>(builder: (_) => const SettingsPage()),
    );
  }

  late final List<Widget> _pages = [
    BookshelfPage(onOpenSettings: _openSettings),
    VideoEditorPage(onClose: () => _onTabSelected(2)),
    const HomePage(),
    const LibraryPage(),
    const BotChatPage(),
  ];

  void _onTabSelected(int index) {
    if (index == _currentIndex) return;
    setState(() {
      _currentIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final hideNav =
        _currentIndex == 1 ||
        (context.select<ChatUiState, bool>((s) => s.isBotInputExpanded) &&
            _currentIndex == 4);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          IndexedStack(index: _currentIndex, children: _pages),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            left: 0,
            right: 0,
            bottom: hideNav ? -140 : AppTheme.navBarBottom(context),
            child: IgnorePointer(
              ignoring: hideNav,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 220),
                opacity: hideNav ? 0 : 1,
                child: _CompoRootGlassNavBar(
                  currentIndex: _currentIndex,
                  onChanged: _onTabSelected,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompoRootGlassNavBar extends StatelessWidget {
  const _CompoRootGlassNavBar({
    required this.currentIndex,
    required this.onChanged,
  });

  final int currentIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final items = const [
      _NavItem(icon: CupertinoIcons.book_fill, label: '电子书'),
      _NavItem(icon: CupertinoIcons.scissors, label: '剪辑'),
      _NavItem(icon: CupertinoIcons.house_fill, label: '首页'),
      _NavItem(icon: CupertinoIcons.photo_on_rectangle, label: '图库'),
      _NavItem(icon: CupertinoIcons.chat_bubble_2_fill, label: '助手'),
    ];

    return Center(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(32),
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: _kNavGlassBlur,
            sigmaY: _kNavGlassBlur,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            decoration: BoxDecoration(
              color: AppTheme.surfaceFrosted,
              borderRadius: BorderRadius.circular(28),
              border: Border.all(
                color: AppTheme.line,
                width: 0.75,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x14182230),
                  blurRadius: 20,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(items.length, (index) {
                final selected = index == currentIndex;
                final item = items[index];

                final color = selected ? AppTheme.accent : AppTheme.muted;
                return Semantics(
                  button: true,
                  selected: selected,
                  label: item.label,
                  child: GestureDetector(
                    onTap: () => onChanged(index),
                    behavior: HitTestBehavior.opaque,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: 56,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? AppTheme.accentSoft
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(item.icon, color: color, size: 19),
                          const SizedBox(height: 2),
                          Text(
                            item.label,
                            style: TextStyle(
                              color: color,
                              fontSize: 10,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  final IconData icon;
  final String label;

  const _NavItem({required this.icon, required this.label});
}
