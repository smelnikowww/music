import 'package:material_ui/material_ui.dart';

import '../app/app_controller.dart';
import 'credentials_screen.dart';
import 'file_actions.dart';
import 'home_screen.dart';
import 'setup_screen.dart';

class MusicApp extends StatefulWidget {
  const MusicApp({
    super.key,
    required this.controller,
    this.fileActions = const PlatformFileActions(),
  });
  final AppController controller;
  final FileActions fileActions;

  @override
  State<MusicApp> createState() => _MusicAppState();
}

class _MusicAppState extends State<MusicApp> {
  @override
  void initState() {
    super.initState();
    widget.controller.bootstrap();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Музыка',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFD94F3D),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFFFFFFF),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFFFFFFF),
          foregroundColor: Color(0xFF1F1F1F),
          elevation: 0,
          scrolledUnderElevation: 1,
        ),
        useMaterial3: true,
      ),
      locale: const Locale('ru'),
      supportedLocales: const [Locale('ru')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          switch (widget.controller.phase) {
            case AppPhase.loading:
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            case AppPhase.setup:
              return SetupScreen(controller: widget.controller);
            case AppPhase.credentials:
              return CredentialsScreen(controller: widget.controller);
            case AppPhase.ready:
              return HomeScreen(
                controller: widget.controller,
                fileActions: widget.fileActions,
              );
          }
        },
      ),
    );
  }
}
