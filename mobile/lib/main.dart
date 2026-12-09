import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'services/api_client.dart';
import 'services/local_app_store.dart';
import 'ui/app_theme.dart';
import 'ui/compo_root_scaffold.dart';
import 'ui/chat_ui_state.dart';

const String kDefaultApiBaseUrl = 'http://127.0.0.1:8000';
const String _apiBaseUrlOverride = String.fromEnvironment('API_BASE_URL');

String _defaultApiUrl() {
  if (_apiBaseUrlOverride.isNotEmpty) return _apiBaseUrlOverride;
  if (defaultTargetPlatform == TargetPlatform.android && !kIsWeb) {
    return 'http://10.0.2.2:8000';
  }
  return kDefaultApiBaseUrl;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  final localStore = LocalAppStore();
  String apiBaseUrl = _defaultApiUrl();
  String? savedPersonality;

  if (!kIsWeb) {
    try {
      await localStore.initialize().timeout(const Duration(seconds: 3));
      apiBaseUrl = await localStore.readApiBaseUrl().timeout(
            const Duration(seconds: 2),
          ) ??
          apiBaseUrl;
      savedPersonality = await localStore
          .readAssistantPersonality()
          .timeout(const Duration(seconds: 2));
    } catch (error) {
      debugPrint('Local settings unavailable; starting with defaults: $error');
    }

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    ));
  }

  runApp(
    MemoirsCoreApp(
      localStore: localStore,
      apiBaseUrl: apiBaseUrl,
      initialPersonality: AssistantPersonality.fromApi(savedPersonality),
    ),
  );
}

class MemoirsCoreApp extends StatelessWidget {
  const MemoirsCoreApp({
    super.key,
    this.localStore,
    this.apiBaseUrl = kDefaultApiBaseUrl,
    this.initialPersonality = AssistantPersonality.gentle,
  });

  final LocalAppStore? localStore;
  final String apiBaseUrl;
  final AssistantPersonality initialPersonality;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<ApiClient>(
          create: (_) => ApiClient(baseUrl: apiBaseUrl),
        ),
        Provider<LocalAppStore>(
          create: (_) => localStore ?? LocalAppStore(),
        ),
        ChangeNotifierProvider<ChatUiState>(
          create: (_) => ChatUiState(initialPersonality: initialPersonality),
        ),
      ],
      child: MaterialApp(
        title: '映迹',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          platform: defaultTargetPlatform,
          colorScheme: ColorScheme.fromSeed(
            seedColor: AppTheme.accent,
            brightness: Brightness.light,
          ).copyWith(
            primary: AppTheme.accent,
            surface: AppTheme.surface,
            onSurface: AppTheme.ink,
          ),
          useMaterial3: true,
          // 🚨 核心修复：强制使用系统内置字体，阻止去 Google 下载
          fontFamily: 'sans-serif',
          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {
              TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
            },
          ),
          appBarTheme: const AppBarTheme(
            centerTitle: true,
            backgroundColor: AppTheme.canvas,
            foregroundColor: AppTheme.ink,
            elevation: 0,
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            // 强制覆盖 AppBar 的默认字体
            titleTextStyle: TextStyle(
              fontFamily: 'sans-serif',
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: AppTheme.ink,
            ),
          ),
          snackBarTheme: SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
            backgroundColor: AppTheme.ink.withValues(alpha: 0.92),
            contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          scaffoldBackgroundColor: Colors.transparent,
        ),
        // 🚨 核心修复：全局包裹文字样式，拦截所有组件（包括底部导航栏）的字体请求
        builder: (context, child) {
          return DefaultTextStyle(
            style: const TextStyle(
              fontFamily: 'sans-serif',
              color: Colors.black87,
            ),
            child: child!,
          );
        },
        home: const CompoRootScaffold(),
      ),
    );
  }
}