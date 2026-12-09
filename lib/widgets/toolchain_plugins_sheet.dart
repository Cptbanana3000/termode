import 'package:flutter/material.dart';

import '../services/settings_service.dart';
import '../services/toolchain_plugin_service.dart';

/// Modal workspace displaying Termode's W^X kernel evaluation, built-in signed
/// `jniLibs` runtimes, and discovered `com.termode.PLUGIN` companion APKs.
class ToolchainPluginsSheet extends StatefulWidget {
  final ToolchainPluginService? pluginService;
  final int initialTabIndex;

  const ToolchainPluginsSheet({
    super.key,
    this.pluginService,
    this.initialTabIndex = 0,
  });

  static Future<void> show(
    BuildContext context, {
    ToolchainPluginService? pluginService,
    int initialTabIndex = 0,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => ToolchainPluginsSheet(
        pluginService: pluginService,
        initialTabIndex: initialTabIndex,
      ),
    );
  }

  @override
  State<ToolchainPluginsSheet> createState() => _ToolchainPluginsSheetState();
}

class _ToolchainPluginsSheetState extends State<ToolchainPluginsSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  late final ToolchainPluginService _service;

  ToolchainEvalReport? _report;
  bool _loading = true;
  bool _busy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _service = widget.pluginService ?? ToolchainPluginService();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 2),
    );
    _runEval();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _runEval() async {
    setState(() => _loading = true);
    try {
      final report = await _service.runFullEvaluation();
      if (!mounted) return;
      setState(() {
        _report = report;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _statusMessage = 'Evaluation error: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = SettingsService().primaryColor;

    return Dialog(
      backgroundColor: const Color(0xFF18181B),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740, maxHeight: 700),
        child: Column(
          children: [
            _buildHeader(accent),
            if (_statusMessage != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: accent.withValues(alpha: 0.12),
                child: Text(
                  _statusMessage!,
                  style: TextStyle(
                    color: accent,
                    fontFamily: 'monospace',
                    fontSize: 11,
                  ),
                ),
              ),
            TabBar(
              controller: _tabController,
              indicatorColor: accent,
              labelColor: accent,
              unselectedLabelColor: Colors.white60,
              labelStyle: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
              tabs: [
                const Tab(text: 'W^X & Eval'),
                const Tab(text: 'Runtimes'),
                Tab(text: 'Plugins (${_report?.plugins.length ?? 0})'),
              ],
            ),
            const Divider(height: 1, color: Color(0xFF27272A)),
            Expanded(
              child: _loading || _report == null
                  ? const Center(child: CircularProgressIndicator())
                  : TabBarView(
                      controller: _tabController,
                      children: [
                        _buildEvalTab(_report!, accent),
                        _buildRuntimesTab(_report!, accent),
                        _buildPluginsTab(_report!, accent),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(Color accent) {
    final abi = _report?.probe.abi ?? 'arm64-v8a';
    final targetSdk = _report?.probe.targetSdk ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Row(
        children: [
          Icon(Icons.extension_outlined, color: accent, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Toolchains & W^X Plugins',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  targetSdk > 0
                      ? 'ABI: $abi • targetSdk $targetSdk • SELinux W^X aware'
                      : 'ABI: $abi • Native Plugin & Toolchain Strategy',
                  style: const TextStyle(
                    color: Colors.white54,
                    fontFamily: 'monospace',
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Re-run Evaluation',
            onPressed: _busy ? null : _runEval,
            icon: const Icon(Icons.refresh, color: Colors.white70, size: 20),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close, color: Colors.white70, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildEvalTab(ToolchainEvalReport report, Color accent) {
    final p = report.probe;
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF0C0C0C),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: p.writableStorageExecBlocked
                  ? Colors.amber.withValues(alpha: 0.45)
                  : accent.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'ON-DEVICE W^X KERNEL PROBE',
                    style: TextStyle(
                      color: Colors.white70,
                      fontFamily: 'monospace',
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: (p.writableStorageExecBlocked ? Colors.amber : accent)
                          .withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      p.writableStorageExecBlocked ? 'SELINUX NOEXEC' : 'UNRESTRICTED',
                      style: TextStyle(
                        color: p.writableStorageExecBlocked ? Colors.amber : accent,
                        fontFamily: 'monospace',
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _kv('Target ABI / SDK', '${p.abi} (API ${p.targetSdk})'),
              _kv(
                'Core Signed ELFs',
                '${p.verifiedNativeBinaries}/${p.expectedNativeBinaries} verified in nativeLibraryDir',
              ),
              _kv(
                'Writable execve()',
                p.writableStorageExecBlocked
                    ? 'BLOCKED (${p.writableStorageProbeError})'
                    : p.writableStorageProbeError,
              ),
              _kv(
                'Compiler Tools',
                p.compilerInstalled
                    ? p.detectedCompilers.join(', ')
                    : 'Deferred to Plugin APK (keeps base APK lean)',
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const Text(
          'TOOLCHAIN & COMPILER STRATEGY MATRIX',
          style: TextStyle(
            color: Colors.white70,
            fontFamily: 'monospace',
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        for (final row in report.strategies)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0C0C),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        row.name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: (row.status.contains('BLOCKED')
                                ? Colors.redAccent
                                : row.status.contains('ACTIVE') ||
                                        row.status.contains('INSTALLED')
                                    ? accent
                                    : Colors.cyanAccent)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        row.status,
                        style: TextStyle(
                          color: row.status.contains('BLOCKED')
                              ? Colors.redAccent
                              : row.status.contains('ACTIVE') ||
                                      row.status.contains('INSTALLED')
                                  ? accent
                                  : Colors.cyanAccent,
                          fontFamily: 'monospace',
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  row.summary,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildRuntimesTab(ToolchainEvalReport report, Color accent) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        const Text(
          'TIER 1: BUILT-IN SIGNED NATIVE RUNTIMES',
          style: TextStyle(
            color: Colors.white70,
            fontFamily: 'monospace',
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        for (final entry in report.builtInRuntimes.entries)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0C0C),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Row(
              children: [
                Icon(
                  entry.value ? Icons.check_circle_outline : Icons.hourglass_empty,
                  color: entry.value ? accent : Colors.white54,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    entry.key,
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
                Text(
                  entry.value ? 'READY' : 'AVAILABLE',
                  style: TextStyle(
                    color: entry.value ? accent : Colors.white54,
                    fontFamily: 'monospace',
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 14),
        const Text(
          'TIER 2: DYNAMIC ON-DEMAND PACKAGES',
          style: TextStyle(
            color: Colors.white70,
            fontFamily: 'monospace',
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF0C0C0C),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: const Text(
            'Use `pip install <pkg>` or `npm install <pkg>` directly in any PTY session '
            'for dynamic JavaScript/TypeScript and pure-Python packages inside Termode\'s '
            'W^X-compliant sandbox.',
            style: TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _buildPluginsTab(ToolchainEvalReport report, Color accent) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'TIER 3: COMPANION W^X PLUGINS',
              style: TextStyle(
                color: Colors.white70,
                fontFamily: 'monospace',
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      await _service.syncPlugins();
                      await _runEval();
                      if (mounted) {
                        setState(() {
                          _busy = false;
                          _statusMessage = 'Rescanned installed com.termode.PLUGIN APKs.';
                        });
                      }
                    },
              icon: const Icon(Icons.radar, size: 16),
              label: const Text('Rescan Plugins', style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (report.plugins.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0C0C),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No external com.termode.PLUGIN APKs installed.',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                SizedBox(height: 6),
                Text(
                  'Heavy native toolchains (clang, make, cmake, go, ffmpeg) package cleanly '
                  'as standalone companion APKs using tools/plugin-template/ and expose '
                  'their arm64-v8a libtermode_plugin_*_exec.so payloads to Termode.',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          )
        else
          for (final plugin in report.plugins)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0C0C0C),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: plugin.isTrusted
                      ? accent.withValues(alpha: 0.4)
                      : Colors.amber.withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${plugin.displayName} (v${plugin.version})',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Switch(
                        value: plugin.enabled,
                        activeThumbColor: accent,
                        onChanged: plugin.isTrusted
                            ? (v) async {
                                await _service.setPluginEnabled(plugin.packageName, v);
                                await _runEval();
                              }
                            : null,
                      ),
                    ],
                  ),
                  Text(
                    plugin.packageName,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Commands: ${plugin.executables.map((e) => e.command).join(", ")}',
                    style: TextStyle(
                      color: accent,
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                  if (!plugin.isTrusted && plugin.signerSha256.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () async {
                        await _service.trustSigner(plugin.signerSha256);
                        await _runEval();
                      },
                      child: const Text('Pin Signer SHA-256 & Enable'),
                    ),
                  ],
                ],
              ),
            ),
      ],
    );
  }

  Widget _kv(String key, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 145,
            child: Text(
              key,
              style: const TextStyle(
                color: Colors.white54,
                fontFamily: 'monospace',
                fontSize: 11,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontFamily: 'monospace',
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
