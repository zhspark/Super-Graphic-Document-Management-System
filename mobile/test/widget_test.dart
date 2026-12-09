// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:mobile/main.dart';
import 'package:mobile/services/api_client.dart';
import 'package:mobile/services/local_app_store.dart';
import 'package:mobile/ui/app_theme.dart';
import 'package:mobile/ui/bot/bot_chat_page.dart';
import 'package:mobile/ui/chat_ui_state.dart';
import 'package:mobile/ui/video_editor_page.dart';

void main() {
  testWidgets('App builds smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const MemoirsCoreApp());
    expect(find.byType(MemoirsCoreApp), findsOneWidget);
  });

  testWidgets('VideoEditorPage replaces guide with AI成片', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ApiClient>(
            create: (_) => ApiClient(baseUrl: 'http://127.0.0.1:8000'),
          ),
          Provider<LocalAppStore>(create: (_) => LocalAppStore()),
          ChangeNotifierProvider<ChatUiState>(create: (_) => ChatUiState()),
        ],
        child: const MaterialApp(home: VideoEditorPage()),
      ),
    );
    expect(find.text('AI成片'), findsOneWidget);
    expect(find.text('引导'), findsNothing);
  });

  testWidgets('BotChatPage renders input bar, personality pill, and prompts', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ApiClient>(
            create: (_) => ApiClient(baseUrl: 'http://127.0.0.1:8000'),
          ),
          Provider<LocalAppStore>(create: (_) => LocalAppStore()),
          ChangeNotifierProvider<ChatUiState>(create: (_) => ChatUiState()),
        ],
        child: const MaterialApp(home: BotChatPage()),
      ),
    );
    expect(find.byIcon(Icons.add_photo_alternate_outlined), findsOneWidget);
    expect(find.text('温柔治愈'), findsOneWidget);
    expect(find.text('从图库抽取 4 张风景照片'), findsOneWidget);
  });

  testWidgets('Floating UI elements clear bottom nav bar', (
    WidgetTester tester,
  ) async {
    late double navBottom;
    late double floatBottom;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(padding: EdgeInsets.only(bottom: 34)),
        child: Builder(
          builder: (context) {
            navBottom = AppTheme.navBarBottom(context);
            floatBottom = AppTheme.floatingAboveNavBottom(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(floatBottom - navBottom, greaterThanOrEqualTo(68));
  });
}
