import 'package:flutter/material.dart';
import 'screens/terminal_screen.dart';
import 'services/background_execution_service.dart';
import 'services/terminal_session_service.dart';
import 'services/settings_service.dart';
import 'services/package_manager_service.dart';
import 'services/runtime_binary_package_service.dart';
import 'services/runtime_bootstrap_service.dart';
import 'services/toolchain_plugin_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  // Asynchronously load the persisted terminal sessions, folders, and settings
  await TerminalSessionService().loadPersistedState();

  // Apply persisted foreground-service and screen-awake preferences on Android
  final settings = SettingsService();
  await BackgroundExecutionService().setAutoForegroundService(
    settings.backgroundForegroundEnabled,
  );
  await BackgroundExecutionService().setKeepScreenOn(settings.keepScreenOn);

  // Bootstrap the runtime folders inside the sandbox
  await RuntimeBootstrapService().init();

  // Ensure bundled GNU Bash + Core CLI, OpenSSH, and Editor/Multiplexer runtime libs & native symlinks are ready
  await RuntimeBinaryPackageService().ensureCoreCliInstalled();
  await RuntimeBinaryPackageService().ensureOpenSshInstalled();
  await RuntimeBinaryPackageService().ensureEditorMuxInstalled();

  // Reconcile native library symlinks (python3, node, git, bash, curl, jq, rg, sqlite3, ssh*, nano, vim, tmux)
  await RuntimeBinaryPackageService().reconcileNativeSymlinks();

  // Generate / refresh shell helpers with any installed CLI tools
  await PackageManagerService.updateShellHelpers();

  // Discover and mount any trusted W^X companion plugin APKs
  await ToolchainPluginService().syncPlugins();
  
  runApp(const TermodeApp());
}

class TermodeApp extends StatelessWidget {
  const TermodeApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = SettingsService();

    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return MaterialApp(
          title: 'Termode',
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.dark,
          theme: ThemeData(
            brightness: Brightness.dark,
            scaffoldBackgroundColor: settings.backgroundColor,
            colorScheme: ColorScheme.dark(
              primary: settings.primaryColor,
              surface: const Color(0xFF1E1E1E),
            ),
            useMaterial3: true,
          ),
          home: const TerminalScreen(),
        );
      },
    );
  }
}
