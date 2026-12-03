import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/terminal_session_service.dart';
import '../services/pty_input_helper.dart';
import '../services/settings_service.dart';
import '../services/dev_server_service.dart';
import '../services/port_monitor_service.dart';
import '../services/command_catalog.dart';
import '../widgets/terminal_view.dart';
import '../widgets/extra_keyboard_row.dart';
import '../widgets/file_explorer_drawer.dart';
import '../widgets/dev_preview_sheet.dart';
import '../widgets/git_credentials_dialog.dart';
import 'settings_screen.dart';
import 'help_screen.dart';
import 'quick_editor_screen.dart';

class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key});

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TerminalSessionService _sessionService = TerminalSessionService();
  final PtyInputHelper _ptyInputHelper = PtyInputHelper();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _textController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _isCtrlActive = false;
  bool _isAltActive = false;
  Offset? _pointerDownPosition;

  @override
  void initState() {
    super.initState();
    _sessionService.addListener(_onSessionChanged);
    _textController.addListener(_onTextChanged);
    _setupFocusNodeKeyListener();
    DevServerService().listServers();
    PortMonitorService().startAutoScan();
  }

  void _onSessionChanged() {
    if (_sessionService.sessions.isNotEmpty) {
      _ptyInputHelper.syncControllerForMode(
        _textController,
        isRawActive: _sessionService.activeSession.effectiveRawInput,
      );
    }
    _scrollToBottom();
  }

  void _showDevServersModal(BuildContext context, List<DevServerInfo> servers) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'ACTIVE DEV SERVERS',
                      style: TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        letterSpacing: 1.1,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white54, size: 20),
                      onPressed: () => Navigator.pop(ctx),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                for (final srv in servers) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.black38,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFF2D2D2D)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: const BoxDecoration(
                                color: Color(0xFF5AF78E),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Port: ${srv.detectedPort ?? "detecting..."}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              'PID ${srv.pid} • ${srv.formattedUptime}',
                              style: const TextStyle(
                                color: Colors.white54,
                                fontFamily: 'monospace',
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          srv.fullCommand,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            ElevatedButton.icon(
                              onPressed: () {
                                Navigator.pop(ctx);
                                DevPreviewSheet.show(
                                  context,
                                  port: srv.detectedPort ?? 3000,
                                );
                              },
                              icon: const Icon(Icons.preview, size: 16),
                              label: const Text(
                                'In-App Preview',
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF5AF78E),
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () {
                                Navigator.pop(ctx);
                                DevServerService().openInBrowser(port: srv.detectedPort);
                              },
                              icon: const Icon(
                                Icons.open_in_browser,
                                size: 16,
                                color: Color(0xFF5AF78E),
                              ),
                              label: const Text(
                                'Open Browser',
                                style: TextStyle(
                                  color: Color(0xFF5AF78E),
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: Color(0xFF5AF78E)),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () async {
                                Navigator.pop(ctx);
                                await DevServerService().stopServer(id: srv.id);
                              },
                              icon: const Icon(
                                Icons.stop_circle_outlined,
                                size: 16,
                                color: Colors.redAccent,
                              ),
                              label: const Text(
                                'Stop',
                                style: TextStyle(
                                  color: Colors.redAccent,
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: Colors.redAccent),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    PortMonitorService().stopAutoScan();
    _sessionService.removeListener(_onSessionChanged);
    _textController.removeListener(_onTextChanged);
    _sessionService.dispose();
    _scrollController.dispose();
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _clearLatchedModifiers() {
    if (_isCtrlActive || _isAltActive) {
      setState(() {
        _isCtrlActive = false;
        _isAltActive = false;
      });
    }
  }

  void _onTextChanged() {
    _ptyInputHelper.handleTextChanged(
      controller: _textController,
      sessionService: _sessionService,
      isCtrlActive: _isCtrlActive,
      isAltActive: _isAltActive,
      clearModifiers: _clearLatchedModifiers,
    );
  }

  void _setupFocusNodeKeyListener() {
    _focusNode.onKeyEvent = (FocusNode node, KeyEvent event) {
      return _ptyInputHelper.handleKeyEvent(
        event: event,
        sessionService: _sessionService,
        isCtrlActive: _isCtrlActive,
        isAltActive: _isAltActive,
        clearModifiers: _clearLatchedModifiers,
      );
    };
  }

  void _scrollToBottom() {
    if (_sessionService.activeSession.ansiBuffer.isAlternateScreen) return;
    if (_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        final position = _scrollController.position;
        final isNearBottom =
            position.maxScrollExtent - position.pixels < 80 ||
            _sessionService.activeSession.isPtyInteractionActive;
        if (!isNearBottom) return;
        _scrollController.animateTo(
          position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      });
    }
  }

  void _onHistoryUp() {
    if (_sessionService.activeSession.isPtyInteractionActive) return;
    final command = _sessionService.navigateHistoryUp();
    if (command != null) {
      _textController.text = command;
      _textController.selection = TextSelection.collapsed(
        offset: command.length,
      );
    }
  }

  void _onHistoryDown() {
    if (_sessionService.activeSession.isPtyInteractionActive) return;
    final command = _sessionService.navigateHistoryDown();
    if (command != null) {
      _textController.text = command;
      _textController.selection = TextSelection.collapsed(
        offset: command.length,
      );
    }
  }

  void _onTabComplete() {
    if (_sessionService.activeSession.isPtyInteractionActive) return;
    final text = _textController.text.trim();
    if (text.isEmpty) return;

    final parts = text.split(RegExp(r'\s+'));
    final lastWord = parts.last.toLowerCase();

    final matches = kTermodeCommands
        .where((cmd) => cmd.startsWith(lastWord))
        .toList();

    if (matches.length == 1) {
      parts[parts.length - 1] = matches[0];
      final newText = parts.join(' ');
      _textController.text = '$newText ';
      _textController.selection = TextSelection.collapsed(
        offset: _textController.text.length,
      );
    }
  }

  void _pageUp() {
    if (_scrollController.hasClients) {
      final viewportHeight = _scrollController.position.viewportDimension;
      final newOffset = (_scrollController.offset - viewportHeight).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.animateTo(
        newOffset,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  void _pageDown() {
    if (_scrollController.hasClients) {
      final viewportHeight = _scrollController.position.viewportDimension;
      final newOffset = (_scrollController.offset + viewportHeight).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.animateTo(
        newOffset,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  Widget _buildTabBar(BuildContext context, SettingsService settings) {
    return Container(
      color: const Color(0xFF1E1E1E),
      height: 42,
      child: Row(
        children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _sessionService.sessions.length,
              itemBuilder: (context, index) {
                final session = _sessionService.sessions[index];
                final isActive = index == _sessionService.activeSessionIndex;
                final badgeText = session.isPtyInteractionActive
                    ? 'REAL PTY'
                    : (session.isRealPtyActive ? 'PTY RUNNING' : 'NORMAL');
                final badgeColor = session.isPtyInteractionActive
                    ? const Color(0xFF5AF78E)
                    : (session.isRealPtyActive
                          ? const Color(0xFFFFB000)
                          : Colors.white30);
                final badgeBgColor = session.isPtyInteractionActive
                    ? const Color(0xFF5AF78E).withValues(alpha: 0.2)
                    : (session.isRealPtyActive
                          ? const Color(0xFFFFB000).withValues(alpha: 0.2)
                          : Colors.white10);
                final badgeBorderColor = session.isPtyInteractionActive
                    ? const Color(0xFF5AF78E)
                    : (session.isRealPtyActive
                          ? const Color(0xFFFFB000)
                          : Colors.transparent);

                return GestureDetector(
                  onTap: () {
                    _sessionService.setActiveSession(index);
                    _scrollToBottom();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isActive
                          ? settings.backgroundColor
                          : const Color(0xFF1E1E1E),
                      border: Border(
                        bottom: BorderSide(
                          color: isActive
                              ? settings.primaryColor
                              : Colors.transparent,
                          width: 2.5,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  session.name,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isActive
                                        ? Colors.white
                                        : Colors.white54,
                                    fontFamily: 'monospace',
                                    fontSize: 11,
                                    fontWeight: isActive
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                  ),
                                ),
                              ),
                              if ((session.ptyTitle ?? session.cwdBasename) !=
                                  null) ...[
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    '· ${session.ptyTitle ?? session.cwdBasename}',
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: isActive
                                          ? Colors.white54
                                          : Colors.white30,
                                      fontFamily: 'monospace',
                                      fontSize: 10,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: badgeBgColor,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: badgeBorderColor,
                              width: 1,
                            ),
                          ),
                          child: Text(
                            badgeText,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.clip,
                            style: TextStyle(
                              color: badgeColor,
                              fontSize: 8,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (_sessionService.sessions.length > 1) ...[
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: () {
                              _sessionService.removeSession(index);
                            },
                            child: Icon(
                              Icons.close,
                              size: 12,
                              color: isActive ? Colors.white70 : Colors.white38,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(
            icon: const Icon(Icons.add, color: Colors.white, size: 20),
            onPressed: () {
              _sessionService.addSession();
              _scrollToBottom();
            },
            tooltip: 'New Tab',
          ),
        ],
      ),
    );
  }

  void _openQuickEditor(File file) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (ctx) => QuickEditorScreen(
          file: file,
          onRunInTerminal: _handleRunInTerminal,
        ),
      ),
    );
  }

  void _handleOpenTerminalHere(Directory dir) {
    _scaffoldKey.currentState?.closeDrawer();
    _sessionService.setPreferredWorkingDirectory(dir.path);
    if (_sessionService.activeSession.isPtyInteractionActive) {
      _sessionService.sendCdToRealPty(dir.path);
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Terminal cwd: ${dir.path.split(RegExp(r'[\\/]')).last}',
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
        ),
        duration: const Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _handleRunInTerminal(String command, String workingDirectory) {
    _scaffoldKey.currentState?.closeDrawer();
    _sessionService.setPreferredWorkingDirectory(workingDirectory);
    if (_sessionService.activeSession.isPtyInteractionActive) {
      _sessionService.sendCdToRealPty(workingDirectory);
      Future.delayed(const Duration(milliseconds: 150), () {
        _sessionService.sendRawRealPtyInput('$command\n');
      });
    } else {
      _sessionService.executeCommand(command);
    }
    _scrollToBottom();
    _focusNode.requestFocus();
    Future.delayed(const Duration(milliseconds: 600), () => PortMonitorService().triggerScan());
    Future.delayed(const Duration(milliseconds: 1800), () => PortMonitorService().triggerScan());
  }

  Widget _buildLiveServerIndicator(BuildContext context) {
    return StreamBuilder<List<int>>(
      stream: PortMonitorService().activePortsStream,
      initialData: PortMonitorService().activePorts,
      builder: (context, portSnap) {
        final activePorts = portSnap.data ?? [];
        final devServers = DevServerService().lastKnownServers;
        final hasPorts = activePorts.isNotEmpty;
        final hasServers = devServers.isNotEmpty;

        if (!hasPorts && !hasServers) return const SizedBox.shrink();

        final primaryPort = hasPorts
            ? activePorts.first
            : (devServers.first.detectedPort ?? 3000);
        final count = activePorts.length;

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: InkWell(
            onTap: () {
              if (activePorts.isEmpty && devServers.isNotEmpty) {
                _showDevServersModal(context, devServers);
              } else if (activePorts.length > 1) {
                _showActivePortsMenu(context, activePorts);
              } else {
                DevPreviewSheet.show(context, port: primaryPort);
              }
            },
            onLongPress: () {
              if (devServers.isNotEmpty) {
                _showDevServersModal(context, devServers);
              } else if (activePorts.isNotEmpty) {
                _showActivePortsMenu(context, activePorts);
              }
            },
            borderRadius: BorderRadius.circular(4),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 2,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFF5AF78E).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: const Color(0xFF5AF78E),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: Color(0xFF5AF78E),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    ':$primaryPort${count > 1 ? " ($count)" : ""} LIVE',
                    style: const TextStyle(
                      color: Color(0xFF5AF78E),
                      fontFamily: 'monospace',
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showActivePortsMenu(BuildContext context, List<int> ports) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'ACTIVE LOCAL SERVERS',
                      style: TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        letterSpacing: 1.1,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white54, size: 20),
                      onPressed: () => Navigator.pop(ctx),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                for (final port in ports)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF5AF78E).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Icon(
                        Icons.language,
                        color: Color(0xFF5AF78E),
                        size: 20,
                      ),
                    ),
                    title: Text(
                      'http://127.0.0.1:$port',
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(
                      'Port $port listening',
                      style: const TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                    trailing: ElevatedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        DevPreviewSheet.show(context, port: port);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF5AF78E),
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                      ),
                      child: const Text(
                        'Preview',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                if (DevServerService().lastKnownServers.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  const Divider(color: Color(0xFF27272A)),
                  Center(
                    child: TextButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _showDevServersModal(
                          context,
                          DevServerService().lastKnownServers,
                        );
                      },
                      icon: const Icon(
                        Icons.tune,
                        size: 16,
                        color: Color(0xFF5AF78E),
                      ),
                      label: const Text(
                        'Manage Dev Server Daemons',
                        style: TextStyle(
                          color: Color(0xFF5AF78E),
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsService();

    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return Scaffold(
          key: _scaffoldKey,
          backgroundColor: settings.backgroundColor,
          drawer: FileExplorerDrawer(
            onOpenFile: _openQuickEditor,
            onOpenTerminalHere: _handleOpenTerminalHere,
            onRunInTerminal: _handleRunInTerminal,
          ),
          appBar: settings.immersiveMode
              ? null
              : AppBar(
                  leading: IconButton(
                    icon: const Icon(Icons.folder_outlined, color: Colors.white),
                    tooltip: 'Files & Projects',
                    onPressed: () {
                      if (_sessionService.sessions.isNotEmpty) {
                        _sessionService.syncPtyCwd(_sessionService.activeSession);
                      }
                      _scaffoldKey.currentState?.openDrawer();
                    },
                  ),
                  title: ListenableBuilder(
                    listenable: _sessionService,
                    builder: (context, _) {
                      final cwdLabel = _sessionService.sessions.isNotEmpty
                          ? _sessionService.activeSession.cwdBasename
                          : null;
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Termode',
                            style: TextStyle(
                              color: Colors.white,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (cwdLabel != null) ...[
                            const SizedBox(width: 8),
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.06),
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.12),
                                  ),
                                ),
                                child: Text(
                                  cwdLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white60,
                                    fontFamily: 'monospace',
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                  backgroundColor: const Color(0xFF1E1E1E),
                  elevation: 0,
                  actions: [
                    _buildLiveServerIndicator(context),
                    IconButton(
                      icon: const Icon(Icons.language, color: Colors.white),
                      tooltip: 'In-App Web Preview',
                      onPressed: () {
                        final active = PortMonitorService().activePorts;
                        final target = active.isNotEmpty ? active.first : 3000;
                        DevPreviewSheet.show(context, port: target);
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.vpn_key_outlined, color: Colors.white),
                      tooltip: 'Git Credentials & SSH Keys',
                      onPressed: () => GitCredentialsDialog.show(context),
                    ),

                    IconButton(
                      icon: const Icon(Icons.help_outline, color: Colors.white),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => const HelpScreen(),
                          ),
                        );
                      },
                      tooltip: 'Help',
                    ),
                    IconButton(
                      icon: const Icon(Icons.settings, color: Colors.white),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => const SettingsScreen(),
                          ),
                        );
                      },
                      tooltip: 'Settings',
                    ),
                  ],
                ),
          body: SafeArea(
            child: Stack(
              children: [
                ListenableBuilder(
                  listenable: _sessionService,
                  builder: (context, _) {
                    return Column(
                      children: [
                        if (!settings.immersiveMode) ...[
                          _buildTabBar(context, settings),
                          const Divider(height: 1, color: Color(0xFF2D2D2D)),
                        ],
                        Expanded(
                          child: Listener(
                            behavior: HitTestBehavior.translucent,
                            onPointerDown: (event) {
                              _pointerDownPosition = event.position;
                            },
                            onPointerMove: (event) {
                              if (_pointerDownPosition != null) {
                                final distance =
                                    (event.position - _pointerDownPosition!)
                                        .distance;
                                if (distance > 10.0) {
                                  _pointerDownPosition = null;
                                }
                              }
                            },
                            onPointerUp: (event) {
                              if (_pointerDownPosition != null) {
                                final difference =
                                    (event.position - _pointerDownPosition!)
                                        .distance;
                                if (difference < 10.0) {
                                  Future.delayed(
                                    const Duration(milliseconds: 50),
                                    () {
                                      _focusNode.requestFocus();
                                      SystemChannels.textInput.invokeMethod(
                                        'TextInput.show',
                                      );
                                    },
                                  );
                                }
                              }
                              _pointerDownPosition = null;
                            },
                            child: TerminalView(
                              lines: _sessionService.lines,
                              scrollController: _scrollController,
                              showInput: !_sessionService
                                  .activeSession
                                  .isExecutingNativeCommand,
                              textController: _textController,
                              focusNode: _focusNode,
                              prompt: _sessionService.currentPrompt,
                              onSubmit: (val) {
                                _ptyInputHelper.handleSubmit(
                                  value: val,
                                  controller: _textController,
                                  focusNode: _focusNode,
                                  sessionService: _sessionService,
                                  onLineSubmit: (line) {
                                    _sessionService.executeCommand(line);
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                        if (_sessionService
                            .activeSession
                            .isExecutingNativeCommand) ...[
                          const Divider(height: 1, color: Color(0xFF2D2D2D)),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            color: Colors.black26,
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      settings.primaryColor,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    'Executing native command...',
                                    style: TextStyle(
                                      color: Colors.grey[400],
                                      fontFamily: 'monospace',
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: () {
                                    _sessionService.cancelActiveNativeCommand();
                                  },
                                  style: TextButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: const Text(
                                    'KILL',
                                    style: TextStyle(
                                      color: Colors.redAccent,
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const Divider(height: 1, color: Color(0xFF2D2D2D)),
                        ExtraKeyboardRow(
                          controller: _textController,
                          focusNode: _focusNode,
                          history: _sessionService.commandHistory,
                          onHistoryUp: _onHistoryUp,
                          onHistoryDown: _onHistoryDown,
                          onTabComplete: _onTabComplete,
                          onPageUp: _pageUp,
                          onPageDown: _pageDown,
                          isPtyInteractionActive: _sessionService
                              .activeSession
                              .isPtyInteractionActive,
                          isCtrlActive: _isCtrlActive,
                          onCtrlToggle: () {
                            setState(() {
                              _isCtrlActive = !_isCtrlActive;
                              if (_isCtrlActive) _isAltActive = false;
                            });
                          },
                          isAltActive: _isAltActive,
                          onAltToggle: () {
                            setState(() {
                              _isAltActive = !_isAltActive;
                              if (_isAltActive) _isCtrlActive = false;
                            });
                          },
                          isRawModeActive:
                              _sessionService.activeSession.isRawInputMode,
                          isAlternateScreen: _sessionService
                              .activeSession
                              .ansiBuffer
                              .isAlternateScreen,
                          onRawToggle: () {
                            _sessionService.toggleActiveRawInputMode();
                          },
                          onSendRawPtyInput: (val) {
                            _sessionService.sendRawRealPtyInput(val);
                          },
                        ),
                      ],
                    );
                  },
                ),
                if (settings.immersiveMode) ...[
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color:
                            _sessionService.activeSession.isPtyInteractionActive
                            ? const Color(0xFF5AF78E).withValues(alpha: 0.2)
                            : Colors.black54,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color:
                              _sessionService
                                  .activeSession
                                  .isPtyInteractionActive
                              ? const Color(0xFF5AF78E)
                              : Colors.white24,
                          width: 1,
                        ),
                      ),
                      child: Text(
                        _sessionService.activeSession.isPtyInteractionActive
                            ? 'REAL PTY MODE'
                            : (_sessionService.activeSession.isRealPtyActive
                                  ? 'PTY RUNNING'
                                  : 'NORMAL MODE'),
                        style: TextStyle(
                          color:
                              _sessionService
                                  .activeSession
                                  .isPtyInteractionActive
                              ? const Color(0xFF5AF78E)
                              : (_sessionService.activeSession.isRealPtyActive
                                    ? const Color(0xFFFFB000)
                                    : Colors.white54),
                          fontSize: 10,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Opacity(
                      opacity: 0.5,
                      child: CircleAvatar(
                        backgroundColor: Colors.black54,
                        radius: 18,
                        child: IconButton(
                          icon: const Icon(
                            Icons.fullscreen_exit,
                            color: Colors.white,
                            size: 18,
                          ),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: () {
                            settings.setImmersiveMode(false);
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
