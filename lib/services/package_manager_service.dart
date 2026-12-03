import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'runtime_bootstrap_service.dart';

typedef PackageHttpBytesFetcher = Future<List<int>> Function(Uri uri);

class PackageOperationResult {
  final String output;
  final bool isError;
  final bool changedHelpers;
  final String? executable;
  final String? example;

  const PackageOperationResult({
    required this.output,
    this.isError = false,
    this.changedHelpers = false,
    this.executable,
    this.example,
  });
}

class _MetadataReadResult {
  final Map<String, dynamic> data;
  final bool exists;
  final bool isCorrupt;
  final String? error;

  const _MetadataReadResult({
    required this.data,
    required this.exists,
    this.isCorrupt = false,
    this.error,
  });
}

class _RepoConfig {
  final String repoUrl;
  final String? lastUpdatedAt;
  final String lastUpdateSource;
  final bool remoteEnabled;
  final bool fallbackToLocal;
  final List<String> trustedRepoUrls;

  const _RepoConfig({
    required this.repoUrl,
    required this.lastUpdatedAt,
    required this.lastUpdateSource,
    required this.remoteEnabled,
    required this.fallbackToLocal,
    required this.trustedRepoUrls,
  });

  factory _RepoConfig.defaults() {
    return const _RepoConfig(
      repoUrl: '',
      lastUpdatedAt: null,
      lastUpdateSource: 'local',
      remoteEnabled: false,
      fallbackToLocal: true,
      trustedRepoUrls: <String>[],
    );
  }

  factory _RepoConfig.fromJson(Map<String, dynamic> json) {
    final trusted = json['trustedRepoUrls'] is List
        ? (json['trustedRepoUrls'] as List).map((v) => v.toString()).toList()
        : <String>[];
    return _RepoConfig(
      repoUrl: json['repoUrl']?.toString() ?? '',
      lastUpdatedAt: json['lastUpdatedAt']?.toString(),
      lastUpdateSource: json['lastUpdateSource']?.toString() == 'remote'
          ? 'remote'
          : 'local',
      remoteEnabled: json['remoteEnabled'] == true,
      fallbackToLocal: json['fallbackToLocal'] != false,
      trustedRepoUrls: trusted,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'repoUrl': repoUrl,
      'lastUpdatedAt': lastUpdatedAt,
      'lastUpdateSource': lastUpdateSource,
      'remoteEnabled': remoteEnabled,
      'fallbackToLocal': fallbackToLocal,
      'trustedRepoUrls': trustedRepoUrls,
    };
  }

  bool get isCurrentRepoTrusted =>
      repoUrl.isNotEmpty && trustedRepoUrls.contains(repoUrl);

  _RepoConfig copyWith({
    String? repoUrl,
    String? lastUpdatedAt,
    String? lastUpdateSource,
    bool? remoteEnabled,
    bool? fallbackToLocal,
    List<String>? trustedRepoUrls,
  }) {
    return _RepoConfig(
      repoUrl: repoUrl ?? this.repoUrl,
      lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
      lastUpdateSource: lastUpdateSource ?? this.lastUpdateSource,
      remoteEnabled: remoteEnabled ?? this.remoteEnabled,
      fallbackToLocal: fallbackToLocal ?? this.fallbackToLocal,
      trustedRepoUrls: trustedRepoUrls ?? this.trustedRepoUrls,
    );
  }
}

class _PackageIndex {
  final Map<String, Map<String, dynamic>> packages;
  final String source;
  final String? repoUrl;

  const _PackageIndex({
    required this.packages,
    required this.source,
    this.repoUrl,
  });
}

class PackageManagerService {
  static final PackageManagerService _instance =
      PackageManagerService._internal();
  factory PackageManagerService() => _instance;
  PackageManagerService._internal();

  static const int schemaVersion = 2;
  static const String managedBy = 'TermodePackageManager';
  static const String helperReloadCommand =
      '[ -f "\$TERMODE_USR/termode-shell-helpers.sh" ] && . "\$TERMODE_USR/termode-shell-helpers.sh"';
  static PackageHttpBytesFetcher? httpBytesFetcherForTesting;

  static const Map<String, Map<String, dynamic>> localIndex = {
    'hello': {
      'name': 'hello',
      'version': '1.0.0',
      'type': 'script',
      'description': 'Prints a hello message from Termode package manager.',
      'executable': 'hello',
      'category': 'fun',
      'tags': ['hello', 'demo', 'test'],
      'files': {
        'usr/bin/hello':
            '#!/system/bin/sh\necho "Hello from Termode package manager!"\n',
      },
    },
    'cowsay-lite': {
      'name': 'cowsay-lite',
      'version': '1.0.0',
      'type': 'script',
      'description': 'Prints text in a simple ASCII speech bubble.',
      'executable': 'cowsay-lite',
      'category': 'fun',
      'tags': ['ascii', 'fun', 'text'],
      'example': 'cowsay-lite "Termode is alive"',
      'files': {
        'usr/bin/cowsay-lite':
            '#!/system/bin/sh\n'
            'if [ \$# -eq 0 ]; then\n'
            '  msg="Moo"\n'
            'else\n'
            '  msg="\$*"\n'
            'fi\n'
            'echo " ____________________"\n'
            'echo "< \$msg >"\n'
            'echo " --------------------"\n'
            'echo \'        \\   ^__^\'\n'
            'echo \'         \\  (oo)\\_______\'\n'
            'echo \'            (__)\\       )\\/\\\'\n'
            'echo \'                ||----w |\'\n'
            'echo \'                ||     ||\'\n',
      },
    },
    'sysinfo-lite': {
      'name': 'sysinfo-lite',
      'version': '1.0.0',
      'type': 'script',
      'description':
          'Prints basic Android/system information using shell commands.',
      'executable': 'sysinfo-lite',
      'category': 'system',
      'tags': ['android', 'device', 'system'],
      'example': 'sysinfo-lite',
      'files': {
        'usr/bin/sysinfo-lite':
            '#!/system/bin/sh\n'
            'echo "=== Termode System Information ==="\n'
            'echo "OS: \$(uname -o 2>/dev/null || echo Android)"\n'
            'echo "Kernel: \$(uname -r)"\n'
            'echo "Uptime: \$(uptime)"\n'
            'echo "Device Model: \$(getprop ro.product.model 2>/dev/null || echo Unknown)"\n'
            'echo "Brand: \$(getprop ro.product.brand 2>/dev/null || echo Unknown)"\n'
            'echo "Android Version: \$(getprop ro.build.version.release 2>/dev/null || echo Unknown)"\n'
            'echo "CPU Architecture: \$(getprop ro.product.cpu.abi 2>/dev/null || echo Unknown)"\n',
      },
    },
    'note-lite': {
      'name': 'note-lite',
      'version': '1.0.0',
      'type': 'script',
      'description': 'Stores small notes in a Termode-local text file.',
      'executable': 'note-lite',
      'category': 'utility',
      'tags': ['notes', 'storage', 'utility'],
      'example': 'note-lite add "my first note"',
      'files': {
        'usr/bin/note-lite': r'''#!/system/bin/sh
notes_file="${TERMODE_USR:-$HOME}/note-lite.txt"
cmd="${1:-list}"
case "$cmd" in
  add)
    shift
    if [ $# -eq 0 ]; then echo "Usage: note-lite add \"text\""; exit 1; fi
    mkdir -p "$(dirname "$notes_file")" 2>/dev/null
    printf "%s\n" "$*" >> "$notes_file"
    echo "Note added."
    ;;
  list)
    if [ ! -s "$notes_file" ]; then echo "No notes."; exit 0; fi
    n=1
    while IFS= read -r line; do
      printf "%s. %s\n" "$n" "$line"
      n=$((n + 1))
    done < "$notes_file"
    ;;
  clear)
    : > "$notes_file"
    echo "Notes cleared."
    ;;
  *) echo "Usage: note-lite add|list|clear"; exit 1 ;;
esac
''',
      },
    },
    'timer-lite': {
      'name': 'timer-lite',
      'version': '1.0.0',
      'type': 'script',
      'description': 'Runs a compact countdown timer in seconds.',
      'executable': 'timer-lite',
      'category': 'utility',
      'tags': ['timer', 'countdown', 'utility'],
      'example': 'timer-lite 10',
      'files': {
        'usr/bin/timer-lite': r'''#!/system/bin/sh
seconds="${1:-}"
case "$seconds" in ""|*[!0-9]*) echo "Usage: timer-lite <seconds>"; exit 1 ;; esac
if [ "$seconds" -gt 3600 ]; then echo "Max timer is 3600 seconds."; exit 1; fi
echo "Timer: $seconds seconds"
remaining="$seconds"
while [ "$remaining" -gt 0 ]; do
  if [ "$remaining" -le 10 ] || [ $((remaining % 10)) -eq 0 ]; then echo "$remaining"; fi
  sleep 1
  remaining=$((remaining - 1))
done
echo "Done."
''',
      },
    },
    'calc-lite': {
      'name': 'calc-lite',
      'version': '1.0.0',
      'type': 'script',
      'description': 'Calculates basic arithmetic without shell eval.',
      'executable': 'calc-lite',
      'category': 'utility',
      'tags': ['calculator', 'math', 'utility'],
      'example': 'calc-lite 2 + 2',
      'files': {
        'usr/bin/calc-lite': r'''#!/system/bin/sh
if [ $# -ne 3 ]; then echo "Usage: calc-lite <number> <+|-|*|/> <number>"; exit 1; fi
a="$1"; op="$2"; b="$3"
case "$a" in *[!0-9.-]*|"") echo "Invalid number: $a"; exit 1 ;; esac
case "$b" in *[!0-9.-]*|"") echo "Invalid number: $b"; exit 1 ;; esac
case "$op" in +|-|"*"|/) ;; *) echo "Invalid operator: $op"; exit 1 ;; esac
case "$a$b" in *.*)
  if command -v awk >/dev/null 2>&1; then
    awk "BEGIN { if (\"$op\" == \"/\" && $b == 0) { print \"division by zero\"; exit 1 } print $a $op $b }"
  else
    echo "Decimal math needs awk on this device."; exit 1
  fi
  ;;
*)
  if [ "$op" = "/" ] && [ "$b" -eq 0 ]; then echo "division by zero"; exit 1; fi
  case "$op" in
    +) echo $((a + b)) ;;
    -) echo $((a - b)) ;;
    "*") echo $((a * b)) ;;
    /) echo $((a / b)) ;;
  esac
  ;;
esac
''',
      },
    },
    'path-lite': {
      'name': 'path-lite',
      'version': '1.0.0',
      'type': 'script',
      'description': 'Prints useful Termode runtime paths.',
      'executable': 'path-lite',
      'category': 'system',
      'tags': ['paths', 'environment', 'system'],
      'example': 'path-lite',
      'files': {
        'usr/bin/path-lite': r'''#!/system/bin/sh
echo "HOME=${HOME:-}"
echo "TERMODE_HOME=${TERMODE_HOME:-${HOME:-}}"
echo "TERMODE_USR=${TERMODE_USR:-}"
echo "TERMODE_BIN=${TERMODE_BIN:-}"
echo "TERMODE_PROJECTS=${TERMODE_PROJECTS:-${TERMODE_HOME:-$HOME}/projects}"
echo "TMPDIR=${TMPDIR:-}"
echo "PWD=$(pwd)"
echo "PREFERRED_CWD=${TERMODE_PREFERRED_CWD:-$(pwd)}"
projects="${TERMODE_PROJECTS:-${TERMODE_HOME:-$HOME}/projects}"
case "$(pwd)" in
  "$projects"/*) ws="$(pwd)"; ws="${ws#$projects/}"; ws="${ws%%/*}"; echo "WORKSPACE=$ws" ;;
  *) echo "WORKSPACE=(none)" ;;
esac
''',
      },
    },
    'text-lite': {
      'name': 'text-lite',
      'version': '1.0.0',
      'type': 'script',
      'description': 'Performs small text transformations.',
      'executable': 'text-lite',
      'category': 'text',
      'tags': ['text', 'strings', 'utility'],
      'example': 'text-lite upper "hello"',
      'files': {
        'usr/bin/text-lite': r'''#!/system/bin/sh
cmd="${1:-}"; shift 2>/dev/null || true
text="$*"
case "$cmd" in
  upper) printf "%s\n" "$text" | tr "[:lower:]" "[:upper:]" ;;
  lower) printf "%s\n" "$text" | tr "[:upper:]" "[:lower:]" ;;
  count) printf "chars: %s\nwords: %s\n" "${#text}" "$(set -- $text; echo $#)" ;;
  reverse)
    out=""
    while [ -n "$text" ]; do
      last="${text#"${text%?}"}"
      out="$out$last"
      text="${text%?}"
    done
    printf "%s\n" "$out"
    ;;
  *) echo "Usage: text-lite upper|lower|count|reverse \"text\""; exit 1 ;;
esac
''',
      },
    },
  };

  String _calculateFnv1a(String content) {
    final bytes = utf8.encode(content);
    int hash = 2166136261;
    for (final byte in bytes) {
      hash ^= byte;
      hash = (hash * 16777619) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  String _calculateSha256(List<int> input) {
    final bytes = List<int>.from(input);
    final bitLength = bytes.length * 8;
    bytes.add(0x80);
    while ((bytes.length % 64) != 56) {
      bytes.add(0);
    }
    for (var shift = 56; shift >= 0; shift -= 8) {
      bytes.add((bitLength >> shift) & 0xff);
    }

    final k = <int>[
      0x428a2f98,
      0x71374491,
      0xb5c0fbcf,
      0xe9b5dba5,
      0x3956c25b,
      0x59f111f1,
      0x923f82a4,
      0xab1c5ed5,
      0xd807aa98,
      0x12835b01,
      0x243185be,
      0x550c7dc3,
      0x72be5d74,
      0x80deb1fe,
      0x9bdc06a7,
      0xc19bf174,
      0xe49b69c1,
      0xefbe4786,
      0x0fc19dc6,
      0x240ca1cc,
      0x2de92c6f,
      0x4a7484aa,
      0x5cb0a9dc,
      0x76f988da,
      0x983e5152,
      0xa831c66d,
      0xb00327c8,
      0xbf597fc7,
      0xc6e00bf3,
      0xd5a79147,
      0x06ca6351,
      0x14292967,
      0x27b70a85,
      0x2e1b2138,
      0x4d2c6dfc,
      0x53380d13,
      0x650a7354,
      0x766a0abb,
      0x81c2c92e,
      0x92722c85,
      0xa2bfe8a1,
      0xa81a664b,
      0xc24b8b70,
      0xc76c51a3,
      0xd192e819,
      0xd6990624,
      0xf40e3585,
      0x106aa070,
      0x19a4c116,
      0x1e376c08,
      0x2748774c,
      0x34b0bcb5,
      0x391c0cb3,
      0x4ed8aa4a,
      0x5b9cca4f,
      0x682e6ff3,
      0x748f82ee,
      0x78a5636f,
      0x84c87814,
      0x8cc70208,
      0x90befffa,
      0xa4506ceb,
      0xbef9a3f7,
      0xc67178f2,
    ];
    var h0 = 0x6a09e667;
    var h1 = 0xbb67ae85;
    var h2 = 0x3c6ef372;
    var h3 = 0xa54ff53a;
    var h4 = 0x510e527f;
    var h5 = 0x9b05688c;
    var h6 = 0x1f83d9ab;
    var h7 = 0x5be0cd19;

    int rotr(int value, int shift) {
      return ((value >> shift) | (value << (32 - shift))) & 0xffffffff;
    }

    for (var offset = 0; offset < bytes.length; offset += 64) {
      final w = List<int>.filled(64, 0);
      for (var i = 0; i < 16; i++) {
        final j = offset + i * 4;
        w[i] =
            ((bytes[j] << 24) |
                (bytes[j + 1] << 16) |
                (bytes[j + 2] << 8) |
                bytes[j + 3]) &
            0xffffffff;
      }
      for (var i = 16; i < 64; i++) {
        final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
        final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e) & g);
        final temp1 = (h + s1 + ch + k[i] + w[i]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;
        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }

    return [
      h0,
      h1,
      h2,
      h3,
      h4,
      h5,
      h6,
      h7,
    ].map((part) => part.toRadixString(16).padLeft(8, '0')).join();
  }

  Map<String, dynamic> _emptyMetadata() {
    return {'schemaVersion': schemaVersion, 'packages': <String, dynamic>{}};
  }

  Future<Map<String, String>> _paths() async {
    final paths = await RuntimeBootstrapService().getPaths();
    final filesDir = '${paths['home']!}/..';
    return {'files': filesDir, 'usr': paths['usr']!, 'bin': paths['bin']!};
  }

  File _metadataFile(String usrDir) => File('$usrDir/termode-packages.json');
  File _repoConfigFile(String usrDir) => File('$usrDir/termode-repo.json');
  File _remoteIndexFile(String usrDir) =>
      File('$usrDir/termode-remote-index.json');

  Future<_RepoConfig> _readRepoConfig() async {
    final paths = await _paths();
    final file = _repoConfigFile(paths['usr']!);
    if (!await file.exists()) {
      return _RepoConfig.defaults();
    }
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return _RepoConfig.fromJson(data);
    } catch (_) {
      return _RepoConfig.defaults();
    }
  }

  Future<void> _writeRepoConfig(_RepoConfig config) async {
    final paths = await _paths();
    await _repoConfigFile(
      paths['usr']!,
    ).writeAsString(jsonEncode(config.toJson()));
  }

  bool _isHttpUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  String? _validateRepoUrl(String value) {
    if (value.trim().isEmpty) {
      return 'repo URL missing';
    }
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme) {
      return 'invalid URL';
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return 'unsupported URL scheme';
    }
    if (uri.host.isEmpty) {
      return 'invalid URL';
    }
    return null;
  }

  Future<List<int>> _fetchBytes(Uri uri) async {
    if (httpBytesFetcherForTesting != null) {
      return httpBytesFetcherForTesting!(uri);
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 10));
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        bytes.addAll(chunk);
      }
      return bytes;
    } finally {
      client.close(force: true);
    }
  }

  String _friendlyRemoteError(Object error) {
    final text = error.toString();
    final lower = text.toLowerCase();
    final httpMatch = RegExp(
      r'http\s+(\d{3})',
      caseSensitive: false,
    ).firstMatch(text);
    if (httpMatch != null) {
      return 'Error: Repo returned HTTP ${httpMatch.group(1)}.\nCheck the URL or run: pkg repo status';
    }
    if (lower.contains('timeout') || lower.contains('timed out')) {
      return 'Error: Repo request timed out.\nCheck your connection or URL.';
    }
    if (lower.contains('format') ||
        lower.contains('json') ||
        lower.contains('unexpected character')) {
      return 'Error: Repo index is not valid JSON.';
    }
    if (lower.contains('unsupported schema')) {
      return 'Error: Unsupported repo schema.';
    }
    if (lower.contains('missing schemaversion')) {
      return 'Error: Repo index missing schemaVersion.';
    }
    if (lower.contains('missing checksum')) {
      return 'Error: Remote package missing checksum.';
    }
    if (lower.contains('unsafe package path')) {
      return 'Error: Remote package path is unsafe.\nOnly usr/bin scripts are allowed.';
    }
    if (lower.contains('only script packages')) {
      return 'Error: Remote package type is unsupported.\nOnly script packages are allowed.';
    }
    if (lower.contains('unsupported url scheme')) {
      return 'Error: Unsupported package file URL scheme.\nUse http or https.';
    }
    return 'Error: Remote repo check failed.\nRun: pkg repo status';
  }

  String _normalizePath(String path) {
    final parts = path.replaceAll('\\', '/').split('/');
    final result = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') {
        continue;
      }
      if (part == '..') {
        if (result.isNotEmpty) {
          result.removeLast();
        }
      } else {
        result.add(part);
      }
    }
    final prefix = path.startsWith('/') || path.contains(':') ? '' : '/';
    return '$prefix${result.join('/')}';
  }

  bool _isSafePackageName(String name) {
    return name.isNotEmpty &&
        !name.contains('/') &&
        !name.contains('\\') &&
        !name.contains('..');
  }

  bool _isSafeManagedRelPath(String relPath) {
    if (relPath.isEmpty ||
        relPath.contains('..') ||
        relPath.startsWith('/') ||
        relPath.contains('\\') ||
        !relPath.startsWith('usr/bin/')) {
      return false;
    }
    final segments = relPath.split('/');
    return segments.every((segment) => segment.isNotEmpty && segment != '.');
  }

  File? _resolveManagedFile(String filesDir, String relPath) {
    if (!_isSafeManagedRelPath(relPath)) {
      return null;
    }

    final target = File('$filesDir/$relPath');
    final normalizedTarget = _normalizePath(target.path);
    final normalizedBin = _normalizePath('$filesDir/usr/bin');
    if (normalizedTarget == normalizedBin ||
        normalizedTarget.startsWith('$normalizedBin/')) {
      return target;
    }
    return null;
  }

  Future<Map<String, dynamic>?> _readCachedRemoteIndexData() async {
    final paths = await _paths();
    final file = _remoteIndexFile(paths['usr']!);
    if (!await file.exists()) {
      return null;
    }
    try {
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Map<String, Map<String, dynamic>> _packagesFromRemoteIndex(
    Map<String, dynamic> data,
    String repoUrl,
  ) {
    final packages = <String, Map<String, dynamic>>{};
    final list = data['packages'] as List<dynamic>? ?? [];
    for (final item in list) {
      if (item is Map) {
        final pkg = Map<String, dynamic>.from(item);
        final name = pkg['name']?.toString();
        if (name != null && name.isNotEmpty) {
          pkg['source'] = 'remote';
          pkg['repoUrl'] = repoUrl;
          packages[name] = pkg;
        }
      }
    }
    return packages;
  }

  Future<_PackageIndex> _activePackageIndex() async {
    final config = await _readRepoConfig();
    if (config.lastUpdateSource == 'remote' && config.repoUrl.isNotEmpty) {
      final cached = await _readCachedRemoteIndexData();
      if (cached != null) {
        return _PackageIndex(
          packages: _packagesFromRemoteIndex(cached, config.repoUrl),
          source: 'remote',
          repoUrl: config.repoUrl,
        );
      }
    }
    return _PackageIndex(packages: localIndex, source: 'local');
  }

  Future<Map<String, dynamic>?> _cachedRemotePackage(String pkgName) async {
    final config = await _readRepoConfig();
    if (config.repoUrl.isEmpty) {
      return null;
    }
    final cached = await _readCachedRemoteIndexData();
    if (cached == null) {
      return null;
    }
    return _packagesFromRemoteIndex(cached, config.repoUrl)[pkgName];
  }

  Future<String?> _remoteOperationPreflightError(
    Map<dynamic, dynamic> installed, {
    required bool allowSourceChange,
  }) async {
    final source = installed['source']?.toString() ?? 'local';
    if (source != 'remote') {
      return null;
    }
    final config = await _readRepoConfig();
    final installedRepo = installed['repoUrl']?.toString() ?? '';
    final currentRepo = config.repoUrl;
    if (installedRepo.isNotEmpty &&
        currentRepo.isNotEmpty &&
        installedRepo != currentRepo &&
        !allowSourceChange) {
      return 'Warning: package was installed from a different repo.\n'
          'Installed repo: $installedRepo\n'
          'Current repo: $currentRepo\n'
          'Run with --allow-source-change to continue.';
    }
    if (config.repoUrl.isEmpty) {
      return 'Error: remote repo URL missing. Run: pkg repo set <url>';
    }
    if (!config.remoteEnabled) {
      return 'Error: Remote repo is disabled. Run: pkg repo enable';
    }
    if (!config.isCurrentRepoTrusted) {
      return 'Error: Remote repo is not trusted yet.\nRun: pkg repo trust';
    }
    return null;
  }

  Future<Map<String, dynamic>> _validateRemoteIndex(
    String content,
    String repoUrl,
  ) async {
    final decoded = jsonDecode(content);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('invalid index JSON');
    }
    if (!decoded.containsKey('schemaVersion')) {
      throw const FormatException('missing schemaVersion');
    }
    if (decoded['schemaVersion'] != 1) {
      throw const FormatException('unsupported schema');
    }
    final packages = decoded['packages'];
    if (packages is! List) {
      throw const FormatException('invalid index JSON');
    }

    for (final item in packages) {
      if (item is! Map) {
        throw const FormatException('invalid package entry');
      }
      final pkg = Map<String, dynamic>.from(item);
      final name = pkg['name']?.toString() ?? '';
      final executable = pkg['executable']?.toString() ?? '';
      if (!_isSafePackageName(name) || !_isSafePackageName(executable)) {
        throw const FormatException('invalid package name');
      }
      if (pkg['type']?.toString() != 'script') {
        throw const FormatException('only script packages are supported');
      }
      final files = pkg['files'];
      if (files is! List || files.isEmpty) {
        throw const FormatException('invalid package files');
      }
      for (final f in files) {
        if (f is! Map) {
          throw const FormatException('invalid package file');
        }
        final file = Map<String, dynamic>.from(f);
        final path = file['path']?.toString() ?? '';
        final url = file['url']?.toString() ?? '';
        final sha256 = file['sha256']?.toString() ?? '';
        if (!_isSafeManagedRelPath(path)) {
          throw const FormatException('unsafe package path');
        }
        if (sha256.isEmpty) {
          throw const FormatException('Remote package missing checksum.');
        }
        if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(sha256)) {
          throw const FormatException('invalid checksum');
        }
        final resolved = Uri.parse(repoUrl).resolve(url);
        if (!_isHttpUrl(resolved.toString())) {
          throw const FormatException('unsupported URL scheme');
        }
      }
    }

    return decoded;
  }

  Future<_MetadataReadResult> _readMetadata({bool missingOk = true}) async {
    final paths = await _paths();
    final file = _metadataFile(paths['usr']!);
    if (!await file.exists()) {
      if (missingOk) {
        return _MetadataReadResult(data: _emptyMetadata(), exists: false);
      }
      return _MetadataReadResult(
        data: _emptyMetadata(),
        exists: false,
        isCorrupt: true,
        error: 'metadata missing',
      );
    }

    try {
      final content = await file.readAsString();
      final data = jsonDecode(content) as Map<String, dynamic>;
      data['schemaVersion'] = data['schemaVersion'] ?? 1;
      data['packages'] ??= <String, dynamic>{};
      if (data['packages'] is! Map) {
        return _MetadataReadResult(
          data: _emptyMetadata(),
          exists: true,
          isCorrupt: true,
          error: 'packages field is not an object',
        );
      }
      return _MetadataReadResult(data: data, exists: true);
    } catch (e) {
      return _MetadataReadResult(
        data: _emptyMetadata(),
        exists: true,
        isCorrupt: true,
        error: e.toString(),
      );
    }
  }

  Future<void> _writeMetadata(Map<String, dynamic> data) async {
    final paths = await _paths();
    final file = _metadataFile(paths['usr']!);
    data['schemaVersion'] = schemaVersion;
    data['packages'] ??= <String, dynamic>{};
    await file.writeAsString(jsonEncode(data));
  }

  Map<String, dynamic> _packageMetadata(
    String pkgName,
    Map<String, dynamic> pkg,
    List<String> installedFiles,
    Map<String, String> checksums, {
    String? installedAt,
  }) {
    final now = DateTime.now().toIso8601String();
    final metadata = {
      'name': pkg['name'] ?? pkgName,
      'version': pkg['version'],
      'type': pkg['type'],
      'description': pkg['description'],
      'executable': pkg['executable'],
      'installedAt': installedAt ?? now,
      'updatedAt': now,
      'source': 'local',
      'files': installedFiles,
      'checksums': checksums,
      'managedBy': managedBy,
    };
    for (final field in [
      'category',
      'tags',
      'example',
      'homepage',
      'minTermodeVersion',
    ]) {
      if (pkg.containsKey(field)) {
        metadata[field] = pkg[field];
      }
    }
    return metadata;
  }

  Future<String?> _writePackageFiles(
    String filesDir,
    Map<String, dynamic> pkg,
    List<String> installedFiles,
    Map<String, String> checksums,
  ) async {
    final filesMap = pkg['files'] as Map;
    for (final entry in filesMap.entries) {
      final relPath = entry.key.toString();
      final fileContent = entry.value.toString();
      final file = _resolveManagedFile(filesDir, relPath);
      if (file == null) {
        return 'Error: path traversal detected';
      }

      await file.parent.create(recursive: true);
      await file.writeAsString(fileContent);
      if (!Platform.isWindows) {
        try {
          await Process.run('chmod', ['+x', file.path]);
        } catch (e) {
          debugPrint('Chmod failed: $e');
        }
      }
      installedFiles.add(relPath);
      checksums[relPath] = _calculateFnv1a(fileContent);
    }
    return null;
  }

  Future<PackageOperationResult> _installPackageIntoMetadata(
    String pkgName,
    Map<String, dynamic> data, {
    String? installedAt,
    required String successVerb,
  }) async {
    if (!_isSafePackageName(pkgName)) {
      return const PackageOperationResult(
        output: 'Error: invalid package name',
        isError: true,
      );
    }

    final paths = await _paths();
    final pkg = localIndex[pkgName];
    if (pkg == null) {
      return PackageOperationResult(
        output: 'Error: package not found: $pkgName',
        isError: true,
      );
    }

    final installedFiles = <String>[];
    final checksums = <String, String>{};
    final writeError = await _writePackageFiles(
      paths['files']!,
      pkg,
      installedFiles,
      checksums,
    );
    if (writeError != null) {
      return PackageOperationResult(output: writeError, isError: true);
    }

    final packages = data['packages'] as Map;
    packages[pkgName] = _packageMetadata(
      pkgName,
      pkg,
      installedFiles,
      checksums,
      installedAt: installedAt,
    );

    await _writeMetadata(data);
    await updateShellHelpers();

    return PackageOperationResult(
      output: '$successVerb package $pkgName',
      changedHelpers: true,
      executable: pkg['executable'] as String? ?? pkgName,
      example: pkg['example'] as String?,
    );
  }

  Uri _resolvePackageFileUri(String repoUrl, String fileUrl) {
    return Uri.parse(repoUrl).resolve(fileUrl);
  }

  Future<PackageOperationResult> _installRemotePackageIntoMetadata(
    String pkgName,
    Map<String, dynamic> data,
    Map<String, dynamic> pkg, {
    String? installedAt,
    required String successVerb,
  }) async {
    if (!_isSafePackageName(pkgName)) {
      return const PackageOperationResult(
        output: 'Error: invalid package name',
        isError: true,
      );
    }
    final repoUrl = pkg['repoUrl']?.toString() ?? '';
    if (!_isHttpUrl(repoUrl)) {
      return const PackageOperationResult(
        output: 'Error: invalid remote repository URL',
        isError: true,
      );
    }
    final files = pkg['files'] as List<dynamic>? ?? [];
    final paths = await _paths();
    final packages = data['packages'] as Map;
    final writtenFiles = <File>[];
    final installedFiles = <String>[];
    final checksums = <String, String>{};
    final fileUrls = <String, String>{};

    Future<PackageOperationResult> failInstall(String output) async {
      for (final file in writtenFiles) {
        if (await file.exists()) {
          await file.delete();
        }
      }
      return PackageOperationResult(output: output, isError: true);
    }

    try {
      for (final item in files) {
        final fileMeta = Map<String, dynamic>.from(item as Map);
        final relPath = fileMeta['path']?.toString() ?? '';
        final sha256 = fileMeta['sha256']?.toString() ?? '';
        final url = fileMeta['url']?.toString() ?? '';
        if (!_isSafeManagedRelPath(relPath)) {
          return failInstall(
            'Error: Remote package path is unsafe.\nOnly usr/bin scripts are allowed.',
          );
        }
        if (sha256.isEmpty) {
          return failInstall('Error: Remote package missing checksum.');
        }
        final file = _resolveManagedFile(paths['files']!, relPath);
        if (file == null) {
          return failInstall(
            'Error: Remote package path is unsafe.\nOnly usr/bin scripts are allowed.',
          );
        }
        if (await file.exists()) {
          final alreadyManaged = packages.values.any((value) {
            final info = Map<dynamic, dynamic>.from(value as Map);
            final managedFiles = info['files'] as List? ?? [];
            return managedFiles.map((f) => f.toString()).contains(relPath);
          });
          if (!alreadyManaged) {
            return failInstall(
              'Error: Unmanaged file already exists: $relPath\nInstall cancelled.',
            );
          }
        }

        final fileUri = _resolvePackageFileUri(repoUrl, url);
        if (!_isHttpUrl(fileUri.toString())) {
          return failInstall(
            'Error: Unsupported package file URL scheme.\nUse http or https.',
          );
        }
        final bytes = await _fetchBytes(fileUri);
        final actualSha = _calculateSha256(bytes);
        if (actualSha.toLowerCase() != sha256.toLowerCase()) {
          return failInstall(
            'Error: Checksum mismatch for $pkgName.\nInstall cancelled.',
          );
        }

        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes);
        writtenFiles.add(file);
        if (!Platform.isWindows) {
          try {
            await Process.run('chmod', ['+x', file.path]);
          } catch (e) {
            debugPrint('Chmod failed: $e');
          }
        }
        installedFiles.add(relPath);
        checksums[relPath] = sha256.toLowerCase();
        fileUrls[relPath] = fileUri.toString();
      }

      final now = DateTime.now().toIso8601String();
      packages[pkgName] = {
        'name': pkg['name'] ?? pkgName,
        'version': pkg['version'],
        'type': pkg['type'],
        'description': pkg['description'],
        'executable': pkg['executable'],
        'installedAt': installedAt ?? now,
        'updatedAt': now,
        'source': 'remote',
        'repoUrl': repoUrl,
        'files': installedFiles,
        'checksums': checksums,
        'sha256': checksums,
        'fileUrls': fileUrls,
        'packageUrl': repoUrl,
        'managedBy': managedBy,
      };
      for (final field in [
        'category',
        'tags',
        'example',
        'homepage',
        'minTermodeVersion',
      ]) {
        if (pkg.containsKey(field)) {
          packages[pkgName][field] = pkg[field];
        }
      }

      await _writeMetadata(data);
      await updateShellHelpers();
      return PackageOperationResult(
        output: '$successVerb package $pkgName',
        changedHelpers: true,
        executable: pkg['executable'] as String? ?? pkgName,
        example: pkg['example'] as String?,
      );
    } catch (e) {
      return failInstall('Error: package file download failed: $e');
    }
  }

  Future<void> _deleteManagedFiles(
    String filesDir,
    Map<dynamic, dynamic> pkgInfo,
  ) async {
    final filesList = pkgInfo['files'] as List? ?? [];
    for (final fileObj in filesList) {
      final relPath = fileObj.toString();
      final file = _resolveManagedFile(filesDir, relPath);
      if (file != null && await file.exists()) {
        await file.delete();
      }
    }
  }

  int _compareVersions(String a, String b) {
    final left = a.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final right = b.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final len = left.length > right.length ? left.length : right.length;
    for (int i = 0; i < len; i++) {
      final lv = i < left.length ? left[i] : 0;
      final rv = i < right.length ? right[i] : 0;
      if (lv != rv) {
        return lv.compareTo(rv);
      }
    }
    return 0;
  }

  bool _isExecutableMode(FileStat stat) {
    if (Platform.isWindows) {
      return true;
    }
    return (stat.mode & 0x49) != 0;
  }

  Future<bool> _helperHasExecutable(String executable) async {
    final paths = await _paths();
    final helpersFile = File('${paths['usr']}/termode-shell-helpers.sh');
    if (!await helpersFile.exists()) {
      return false;
    }
    final content = await helpersFile.readAsString();
    return content.contains('$executable() {') ||
        content.contains('alias $executable=');
  }

  Future<Map<String, dynamic>> updateIndex() async {
    final config = await _readRepoConfig();
    if (config.remoteEnabled) {
      if (config.repoUrl.isEmpty) {
        return {
          'success': false,
          'message': 'Error: repo URL missing',
          'count': 0,
        };
      }
      if (!config.isCurrentRepoTrusted) {
        return {
          'success': false,
          'message':
              'Error: Remote repo is not trusted yet.\nRun: pkg repo trust',
          'count': 0,
        };
      }
      try {
        final scheme = Uri.tryParse(config.repoUrl)?.scheme;
        final uri = Uri.parse(config.repoUrl);
        final bytes = await _fetchBytes(uri);
        final content = utf8.decode(bytes);
        final index = await _validateRemoteIndex(content, config.repoUrl);
        final paths = await _paths();
        await _remoteIndexFile(paths['usr']!).writeAsString(jsonEncode(index));
        await _writeRepoConfig(
          config.copyWith(
            lastUpdatedAt: DateTime.now().toIso8601String(),
            lastUpdateSource: 'remote',
          ),
        );
        final packages = index['packages'] as List<dynamic>;
        return {
          'success': true,
          'message':
              '${scheme == 'http' ? 'Warning: repo is not HTTPS.\n' : ''}Fetched remote Termode package index.',
          'count': packages.length,
          'source': 'remote',
        };
      } catch (e) {
        if (config.fallbackToLocal) {
          await _writeRepoConfig(
            config.copyWith(
              lastUpdatedAt: DateTime.now().toIso8601String(),
              lastUpdateSource: 'local',
            ),
          );
          return {
            'success': true,
            'message':
                'Warning: Remote update failed. Falling back to local package index.',
            'count': localIndex.length,
            'source': 'local',
            'warning': _friendlyRemoteError(e),
          };
        }
        return {
          'success': false,
          'message': _friendlyRemoteError(e),
          'count': 0,
        };
      }
    }

    await _writeRepoConfig(
      config.copyWith(
        lastUpdatedAt: DateTime.now().toIso8601String(),
        lastUpdateSource: 'local',
      ),
    );
    return {
      'success': true,
      'message': 'Loaded local Termode package index.',
      'count': localIndex.length,
      'source': 'local',
    };
  }

  Future<PackageOperationResult> repoStatus() async {
    final config = await _readRepoConfig();
    final cachedRemote = await _readCachedRemoteIndexData();
    final remoteCount = (cachedRemote?['packages'] as List<dynamic>?)?.length;
    final sb = StringBuffer();
    sb.writeln('Remote enabled: ${config.remoteEnabled ? "yes" : "no"}');
    sb.writeln('Repo trusted: ${config.isCurrentRepoTrusted ? "yes" : "no"}');
    sb.writeln(
      'Repo URL: ${config.repoUrl.isEmpty ? "missing" : "configured"}',
    );
    sb.writeln('Cached packages: ${remoteCount ?? 0}');
    sb.writeln('Last update: ${config.lastUpdatedAt ?? "never"}');
    sb.write('Fallback: ${config.fallbackToLocal ? "yes" : "no"}');
    return PackageOperationResult(output: sb.toString());
  }

  Future<PackageOperationResult> repoStatusVerbose() async {
    final config = await _readRepoConfig();
    final active = await _activePackageIndex();
    final cachedRemote = await _readCachedRemoteIndexData();
    final remoteCount = (cachedRemote?['packages'] as List<dynamic>?)?.length;
    final sb = StringBuffer();
    sb.writeln('=== Termode Package Repository Config ===');
    sb.writeln('Remote Enabled:     ${config.remoteEnabled ? "YES" : "NO"}');
    sb.writeln(
      'Repo Trusted:       ${config.isCurrentRepoTrusted ? "YES" : "NO"}',
    );
    sb.writeln(
      'Repo URL:           ${config.repoUrl.isEmpty ? "(none)" : config.repoUrl}',
    );
    sb.writeln('Fallback To Local:  ${config.fallbackToLocal ? "YES" : "NO"}');
    sb.writeln('Last Updated:       ${config.lastUpdatedAt ?? "Never"}');
    sb.writeln('Active Index Source: ${active.source}');
    sb.writeln('Package Count:      ${active.packages.length}');
    sb.write('Cached Remote Count: ${remoteCount ?? 0}');
    return PackageOperationResult(output: sb.toString());
  }

  Future<PackageOperationResult> repoSet(String url) async {
    final trimmed = url.trim();
    final error = _validateRepoUrl(trimmed);
    if (error != null) {
      final output = error == 'unsupported URL scheme'
          ? 'Error: Unsupported repo URL scheme. Use http or https.'
          : 'Error: Invalid repo URL. Run: pkg repo set <url>';
      return PackageOperationResult(output: output, isError: true);
    }
    final config = await _readRepoConfig();
    await _writeRepoConfig(
      config.copyWith(
        repoUrl: trimmed,
        remoteEnabled: false,
        lastUpdateSource: 'local',
      ),
    );
    return PackageOperationResult(
      output:
          'Repository URL saved. Run pkg repo trust.\n'
                  '${Uri.parse(trimmed).scheme == 'http' ? 'Warning: HTTP repos are not encrypted. HTTPS is recommended.' : ''}'
              .trimRight(),
    );
  }

  Future<PackageOperationResult> repoClear() async {
    final config = await _readRepoConfig();
    await _writeRepoConfig(
      config.copyWith(
        repoUrl: '',
        remoteEnabled: false,
        lastUpdateSource: 'local',
      ),
    );
    return const PackageOperationResult(
      output: 'Repository URL cleared. Remote disabled. Using local index.',
    );
  }

  Future<PackageOperationResult> repoEnable() async {
    final config = await _readRepoConfig();
    if (config.repoUrl.isEmpty) {
      return const PackageOperationResult(
        output: 'Error: repo URL missing. Run pkg repo set <url> first.',
        isError: true,
      );
    }
    if (!config.isCurrentRepoTrusted) {
      return const PackageOperationResult(
        output: 'Error: Remote repo is not trusted yet.\nRun: pkg repo trust',
        isError: true,
      );
    }
    await _writeRepoConfig(config.copyWith(remoteEnabled: true));
    return const PackageOperationResult(
      output: 'Remote package repository enabled. Run pkg update.',
    );
  }

  Future<PackageOperationResult> repoTrust() async {
    final config = await _readRepoConfig();
    if (config.repoUrl.isEmpty) {
      return const PackageOperationResult(
        output: 'No repo URL configured. Run: pkg repo set <url>',
        isError: true,
      );
    }
    final trusted = {...config.trustedRepoUrls, config.repoUrl}.toList();
    await _writeRepoConfig(config.copyWith(trustedRepoUrls: trusted));
    return const PackageOperationResult(output: 'Repository trusted.');
  }

  Future<PackageOperationResult> repoDisable() async {
    final config = await _readRepoConfig();
    await _writeRepoConfig(config.copyWith(remoteEnabled: false));
    return const PackageOperationResult(
      output:
          'Remote package repository disabled. pkg update will use local index.',
    );
  }

  Future<PackageOperationResult> sources() async {
    final config = await _readRepoConfig();
    final active = await _activePackageIndex();
    final cached = await _readCachedRemoteIndexData();
    final remoteCount = (cached?['packages'] as List<dynamic>?)?.length ?? 0;
    final sb = StringBuffer();
    sb.writeln('Local packages: ${localIndex.length}');
    sb.writeln('Remote cached: $remoteCount');
    sb.writeln('Active source: ${active.source}');
    sb.writeln('Remote enabled: ${config.remoteEnabled ? "yes" : "no"}');
    sb.write('Fallback: ${config.fallbackToLocal ? "yes" : "no"}');
    return PackageOperationResult(output: sb.toString());
  }

  Future<PackageOperationResult> repoTest() async {
    final config = await _readRepoConfig();
    if (config.repoUrl.isEmpty) {
      return const PackageOperationResult(
        output: 'No repo URL configured. Run: pkg repo set <url>',
        isError: true,
      );
    }
    if (!config.remoteEnabled) {
      return const PackageOperationResult(
        output: 'Remote repo is disabled. Run: pkg repo enable',
        isError: true,
      );
    }
    try {
      final bytes = await _fetchBytes(Uri.parse(config.repoUrl));
      final index = await _validateRemoteIndex(
        utf8.decode(bytes),
        config.repoUrl,
      );
      final packages = index['packages'] as List<dynamic>;
      return PackageOperationResult(
        output:
            'Repo reachable.\n'
            'Packages: ${packages.length}\n'
            'Schema: OK',
      );
    } catch (e) {
      return PackageOperationResult(
        output: _friendlyRemoteError(e),
        isError: true,
      );
    }
  }

  Future<PackageOperationResult> cleanCache() async {
    final paths = await _paths();
    final file = _remoteIndexFile(paths['usr']!);
    var cleaned = false;
    if (await file.exists()) {
      await file.delete();
      cleaned = true;
    }
    return PackageOperationResult(
      output: cleaned
          ? 'Cleaned cached remote package index.'
          : 'No cached remote package index to clean.',
    );
  }

  Future<Map<String, Map<String, dynamic>>> availablePackages() async {
    return (await _activePackageIndex()).packages;
  }

  Future<String> activeIndexSource() async {
    return (await _activePackageIndex()).source;
  }

  Future<PackageOperationResult> installPackage(String pkgName) async {
    try {
      final meta = await _readMetadata();
      if (meta.isCorrupt) {
        return const PackageOperationResult(
          output: 'Error: metadata corrupted',
          isError: true,
        );
      }
      final packages = meta.data['packages'] as Map;
      if (packages.containsKey(pkgName)) {
        return PackageOperationResult(
          output: 'Error: package already installed: $pkgName',
          isError: true,
        );
      }
      final active = await _activePackageIndex();
      final remotePkg = active.packages[pkgName];
      if (remotePkg != null && remotePkg['source'] == 'remote') {
        return _installRemotePackageIntoMetadata(
          pkgName,
          meta.data,
          remotePkg,
          successVerb: 'Success: Installed',
        );
      }
      if (localIndex.containsKey(pkgName)) {
        return _installPackageIntoMetadata(
          pkgName,
          meta.data,
          successVerb: 'Success: Installed',
        );
      }
      return PackageOperationResult(
        output: 'Error: package not found: $pkgName',
        isError: true,
      );
    } catch (e) {
      return PackageOperationResult(
        output: 'Error: install failed: $e',
        isError: true,
      );
    }
  }

  Future<PackageOperationResult> removePackage(String pkgName) async {
    try {
      final meta = await _readMetadata();
      if (meta.isCorrupt) {
        return const PackageOperationResult(
          output: 'Error: metadata corrupted',
          isError: true,
        );
      }
      final packages = meta.data['packages'] as Map;
      if (!packages.containsKey(pkgName)) {
        return PackageOperationResult(
          output: 'Error: package not installed: $pkgName',
          isError: true,
        );
      }

      final paths = await _paths();
      final pkgInfo = Map<dynamic, dynamic>.from(packages[pkgName] as Map);
      await _deleteManagedFiles(paths['files']!, pkgInfo);
      packages.remove(pkgName);
      await _writeMetadata(meta.data);
      await updateShellHelpers();

      final executable =
          pkgInfo['executable'] as String? ??
          localIndex[pkgName]?['executable'] as String? ??
          pkgName;
      return PackageOperationResult(
        output: 'Success: Removed package $pkgName',
        changedHelpers: true,
        executable: executable,
      );
    } catch (e) {
      return PackageOperationResult(
        output: 'Error: remove failed: $e',
        isError: true,
      );
    }
  }

  Future<PackageOperationResult> reinstallPackage(
    String pkgName, {
    bool allowSourceChange = false,
  }) async {
    try {
      final meta = await _readMetadata();
      if (meta.isCorrupt) {
        return const PackageOperationResult(
          output: 'Error: metadata corrupted',
          isError: true,
        );
      }
      final packages = meta.data['packages'] as Map;
      final existing = packages[pkgName];
      if (existing != null) {
        final pkgInfo = Map<dynamic, dynamic>.from(existing as Map);
        final sourceLock = await _remoteOperationPreflightError(
          pkgInfo,
          allowSourceChange: allowSourceChange,
        );
        if (sourceLock != null) {
          return PackageOperationResult(output: sourceLock, isError: true);
        }
        if (pkgInfo['source'] == 'remote') {
          final remotePkg = await _cachedRemotePackage(pkgName);
          if (remotePkg == null) {
            return const PackageOperationResult(
              output: 'Remote package not found in cache. Run: pkg update',
              isError: true,
            );
          }
          return _installRemotePackageIntoMetadata(
            pkgName,
            meta.data,
            remotePkg,
            installedAt: pkgInfo['installedAt'] as String?,
            successVerb: 'Reinstalled',
          );
        }
        final paths = await _paths();
        await _deleteManagedFiles(paths['files']!, pkgInfo);
        packages.remove(pkgName);
        return _installPackageIntoMetadata(
          pkgName,
          meta.data,
          installedAt: pkgInfo['installedAt'] as String?,
          successVerb: 'Reinstalled',
        );
      }
      return installPackage(pkgName);
    } catch (e) {
      return PackageOperationResult(
        output: 'Error: reinstall failed: $e',
        isError: true,
      );
    }
  }

  Future<PackageOperationResult> upgradePackages({
    String? onlyPackage,
    bool allowSourceChange = false,
  }) async {
    try {
      final meta = await _readMetadata();
      if (meta.isCorrupt) {
        return const PackageOperationResult(
          output: 'Error: metadata corrupted',
          isError: true,
        );
      }

      final packages = meta.data['packages'] as Map;
      final upgraded = <String>[];
      final skipped = <String>[];
      final available = await _activePackageIndex();
      final buf = StringBuffer('Checking packages...\n');

      for (final entry in packages.entries.toList()) {
        final pkgName = entry.key.toString();
        if (onlyPackage != null && pkgName != onlyPackage) {
          continue;
        }
        final installed = Map<dynamic, dynamic>.from(entry.value as Map);
        if (installed['source'] == 'remote') {
          final sourceLock = await _remoteOperationPreflightError(
            installed,
            allowSourceChange: allowSourceChange,
          );
          if (sourceLock != null) {
            return PackageOperationResult(output: sourceLock, isError: true);
          }
          final remotePkg = available.packages[pkgName];
          if (remotePkg == null || remotePkg['source'] != 'remote') {
            skipped.add(pkgName);
            continue;
          }
          final installedVersion = installed['version']?.toString() ?? '0.0.0';
          final remoteVersion = remotePkg['version']?.toString() ?? '0.0.0';
          if (_compareVersions(installedVersion, remoteVersion) < 0) {
            buf.writeln(
              'Upgrade available: $pkgName $installedVersion -> $remoteVersion',
            );
            final result = await _installRemotePackageIntoMetadata(
              pkgName,
              meta.data,
              remotePkg,
              installedAt: installed['installedAt'] as String?,
              successVerb: 'Upgraded',
            );
            if (result.isError) {
              return result;
            }
            upgraded.add(pkgName);
          }
          continue;
        }
        final local = localIndex[pkgName];
        if (local == null) {
          skipped.add(pkgName);
          continue;
        }
        final installedVersion = installed['version']?.toString() ?? '0.0.0';
        final localVersion = local['version']?.toString() ?? '0.0.0';
        if (_compareVersions(installedVersion, localVersion) < 0) {
          buf.writeln(
            'Upgrade available: $pkgName $installedVersion -> $localVersion',
          );
          final result = await _installPackageIntoMetadata(
            pkgName,
            meta.data,
            installedAt: installed['installedAt'] as String?,
            successVerb: 'Upgraded',
          );
          if (result.isError) {
            return result;
          }
          upgraded.add(pkgName);
        }
      }

      if (upgraded.isEmpty) {
        if (onlyPackage != null) {
          return PackageOperationResult(
            output: '$onlyPackage is already up to date.',
          );
        }
        final suffix = skipped.isEmpty
            ? ''
            : '\nSkipped packages missing from current index: ${skipped.join(", ")}';
        return PackageOperationResult(
          output: 'All packages are up to date.$suffix',
        );
      }

      await updateShellHelpers();
      for (final pkgName in upgraded) {
        buf.writeln('Upgraded: $pkgName');
      }
      buf.write('Done.');
      return PackageOperationResult(
        output: buf.toString(),
        changedHelpers: true,
      );
    } catch (e) {
      return PackageOperationResult(
        output: 'Error: upgrade failed: $e',
        isError: true,
      );
    }
  }

  Future<PackageOperationResult> repairPackages({
    String? onlyPackage,
    bool allowSourceChange = false,
  }) async {
    try {
      final meta = await _readMetadata();
      if (meta.isCorrupt) {
        return PackageOperationResult(
          output:
              'Error: metadata corrupted. Cannot repair safely: ${meta.error}',
          isError: true,
        );
      }

      final packages = meta.data['packages'] as Map;
      final paths = await _paths();
      final fixedFiles = <String>[];
      final missingPackages = <String>[];
      final remoteNeedsCache = <String>[];

      for (final entry in packages.entries.toList()) {
        final pkgName = entry.key.toString();
        if (onlyPackage != null && pkgName != onlyPackage) {
          continue;
        }
        final installed = Map<dynamic, dynamic>.from(entry.value as Map);
        if (installed['source'] == 'remote') {
          final sourceLock = await _remoteOperationPreflightError(
            installed,
            allowSourceChange: allowSourceChange,
          );
          if (sourceLock != null) {
            return PackageOperationResult(output: sourceLock, isError: true);
          }
          final remotePkg = await _cachedRemotePackage(pkgName);
          if (remotePkg == null) {
            remoteNeedsCache.add(pkgName);
            continue;
          }
          var needsRepair = false;
          final files = installed['files'] as List? ?? [];
          final checksums = Map<dynamic, dynamic>.from(
            installed['checksums'] as Map? ?? {},
          );
          for (final relObj in files) {
            final relPath = relObj.toString();
            final file = _resolveManagedFile(paths['files']!, relPath);
            if (file == null || !await file.exists()) {
              needsRepair = true;
              break;
            }
            final expected = checksums[relPath]?.toString();
            final actual = _calculateSha256(await file.readAsBytes());
            if (expected == null || expected != actual) {
              needsRepair = true;
              break;
            }
          }
          if (needsRepair) {
            final result = await _installRemotePackageIntoMetadata(
              pkgName,
              meta.data,
              remotePkg,
              installedAt: installed['installedAt'] as String?,
              successVerb: 'Repaired',
            );
            if (result.isError) {
              return result;
            }
            fixedFiles.addAll(
              (remotePkg['files'] as List<dynamic>).map((f) {
                return Map<dynamic, dynamic>.from(f as Map)['path'].toString();
              }),
            );
          }
          continue;
        }
        final local = localIndex[pkgName];
        if (local == null) {
          packages.remove(pkgName);
          missingPackages.add(pkgName);
          continue;
        }

        final filesMap = local['files'] as Map;
        final installedFiles = <String>[];
        final checksums = <String, String>{};
        for (final fileEntry in filesMap.entries) {
          final relPath = fileEntry.key.toString();
          final expectedContent = fileEntry.value.toString();
          final file = _resolveManagedFile(paths['files']!, relPath);
          if (file == null) {
            continue;
          }
          final expectedChecksum = _calculateFnv1a(expectedContent);
          final exists = await file.exists();
          String? actualChecksum;
          if (exists) {
            actualChecksum = _calculateFnv1a(await file.readAsString());
          }
          if (!exists || actualChecksum != expectedChecksum) {
            await file.parent.create(recursive: true);
            await file.writeAsString(expectedContent);
            if (!Platform.isWindows) {
              try {
                await Process.run('chmod', ['+x', file.path]);
              } catch (e) {
                debugPrint('Chmod failed: $e');
              }
            }
            fixedFiles.add(relPath);
          }
          installedFiles.add(relPath);
          checksums[relPath] = expectedChecksum;
        }

        packages[pkgName] = _packageMetadata(
          pkgName,
          local,
          installedFiles,
          checksums,
          installedAt: installed['installedAt'] as String?,
        );
      }

      await _writeMetadata(meta.data);
      await updateShellHelpers();

      final doctor = await checkDoctor();
      final isHealthy = doctor['repairRecommended'] != true;
      final buf = StringBuffer();
      buf.writeln('=== Package Repair ===');
      buf.writeln(
        'Fixed Files: ${fixedFiles.isEmpty ? "None" : fixedFiles.join(", ")}',
      );
      buf.writeln(
        'Missing Packages Removed From Metadata: ${missingPackages.isEmpty ? "None" : missingPackages.join(", ")}',
      );
      if (remoteNeedsCache.isNotEmpty) {
        buf.writeln(
          'Remote Packages Need Cache: ${remoteNeedsCache.join(", ")}',
        );
        buf.writeln(
          'Some remote packages need cached repo data. Run: pkg update then pkg repair.',
        );
      }
      buf.writeln('Helper Regeneration: OK');
      buf.write(
        'Final Health: ${isHealthy ? "HEALTHY" : "REPAIR RECOMMENDED"}',
      );

      return PackageOperationResult(
        output: buf.toString(),
        changedHelpers: remoteNeedsCache.isEmpty,
        isError: remoteNeedsCache.isNotEmpty || !isHealthy,
      );
    } catch (e) {
      return PackageOperationResult(
        output: 'Error: repair failed: $e',
        isError: true,
      );
    }
  }

  Future<PackageOperationResult> cleanPackages() async {
    try {
      final meta = await _readMetadata();
      if (meta.isCorrupt) {
        return const PackageOperationResult(
          output:
              'Error: metadata corrupted. Run pkg repair after fixing metadata.',
          isError: true,
        );
      }

      final paths = await _paths();
      final usrDir = paths['usr']!;
      final cleaned = <String>[];
      final controlledFiles = [
        File('$usrDir/termode-packages.json.tmp'),
        File('$usrDir/termode-packages.json.bak'),
        File('$usrDir/termode-shell-helpers.sh.tmp'),
        File('$usrDir/termode-shell-helpers.sh.bak'),
      ];

      for (final file in controlledFiles) {
        if (await file.exists()) {
          await file.delete();
          cleaned.add(file.path.split(Platform.pathSeparator).last);
        }
      }

      await updateShellHelpers();
      final buf = StringBuffer();
      buf.writeln('=== Package Clean ===');
      buf.writeln(
        'Cleaned: ${cleaned.isEmpty ? "Nothing to clean" : cleaned.join(", ")}',
      );
      buf.writeln('Unmanaged files: preserved');
      buf.write('Scope: files/usr package metadata and helper backups only');
      return PackageOperationResult(
        output: buf.toString(),
        changedHelpers: cleaned.isNotEmpty,
      );
    } catch (e) {
      return PackageOperationResult(
        output: 'Error: clean failed: $e',
        isError: true,
      );
    }
  }

  Future<PackageOperationResult> packageFiles(String pkgName) async {
    final meta = await _readMetadata();
    if (meta.isCorrupt) {
      return const PackageOperationResult(
        output: 'Error: metadata corrupted',
        isError: true,
      );
    }
    final packages = meta.data['packages'] as Map;
    if (!packages.containsKey(pkgName)) {
      return PackageOperationResult(
        output: 'Error: package not installed: $pkgName',
        isError: true,
      );
    }

    final paths = await _paths();
    final pkgInfo = Map<dynamic, dynamic>.from(packages[pkgName] as Map);
    final files = pkgInfo['files'] as List? ?? [];
    final checksums = Map<dynamic, dynamic>.from(
      pkgInfo['checksums'] as Map? ?? {},
    );
    final fileUrls = Map<dynamic, dynamic>.from(
      pkgInfo['fileUrls'] as Map? ?? {},
    );
    final sb = StringBuffer();
    sb.writeln('=== Package Files: $pkgName ===');
    sb.writeln('Source: ${pkgInfo['source'] ?? "local"}');
    if (pkgInfo['repoUrl'] != null) {
      sb.writeln('Repo URL: ${pkgInfo['repoUrl']}');
    }
    for (final fileObj in files) {
      final relPath = fileObj.toString();
      final file = _resolveManagedFile(paths['files']!, relPath);
      final exists = file != null && await file.exists();
      final executable = exists ? _isExecutableMode(await file.stat()) : false;
      sb.writeln(relPath);
      sb.writeln('  checksum: ${checksums[relPath] ?? "missing"}');
      if (fileUrls[relPath] != null) {
        sb.writeln('  file URL: ${fileUrls[relPath]}');
      }
      sb.writeln('  exists: ${exists ? "YES" : "NO"}');
      sb.writeln('  managed: ${file != null ? "YES" : "NO"}');
      sb.writeln('  chmod executable: ${executable ? "YES" : "NO"}');
      sb.writeln(
        '  direct Android exec may be blocked: ${Platform.isAndroid ? "YES" : "UNKNOWN"}',
      );
    }
    return PackageOperationResult(output: sb.toString().trimRight());
  }

  Future<PackageOperationResult> verifyPackage(String pkgName) async {
    final meta = await _readMetadata();
    if (meta.isCorrupt) {
      return const PackageOperationResult(
        output: 'Error: metadata corrupted',
        isError: true,
      );
    }
    final packages = meta.data['packages'] as Map;
    if (!packages.containsKey(pkgName)) {
      return PackageOperationResult(
        output: 'FAIL: package not installed: $pkgName',
        isError: true,
      );
    }

    final paths = await _paths();
    final pkgInfo = Map<dynamic, dynamic>.from(packages[pkgName] as Map);
    final files = pkgInfo['files'] as List? ?? [];
    final checksums = Map<dynamic, dynamic>.from(
      pkgInfo['checksums'] as Map? ?? {},
    );
    final source = pkgInfo['source']?.toString() ?? 'local';
    final executable = pkgInfo['executable'] as String? ?? pkgName;
    final issues = <String>[];

    for (final fileObj in files) {
      final relPath = fileObj.toString();
      final file = _resolveManagedFile(paths['files']!, relPath);
      if (file == null) {
        issues.add('$relPath is not a safe managed path');
        continue;
      }
      if (!await file.exists()) {
        issues.add('$relPath is missing');
        continue;
      }
      final expected = checksums[relPath]?.toString();
      final actual = source == 'remote'
          ? _calculateSha256(await file.readAsBytes())
          : _calculateFnv1a(await file.readAsString());
      if (expected == null || expected != actual) {
        issues.add('$relPath checksum mismatch');
      }
    }

    if (!await _helperHasExecutable(executable)) {
      issues.add('helper function missing for $executable');
    }

    final sb = StringBuffer();
    sb.writeln('=== Package Verify: $pkgName ===');
    sb.writeln('Source: $source');
    if (pkgInfo['repoUrl'] != null) {
      sb.writeln('Repo URL: ${pkgInfo['repoUrl']}');
    }
    if (issues.isEmpty) {
      sb.write('Result: PASS');
      return PackageOperationResult(output: sb.toString());
    }

    sb.writeln('Result: FAIL');
    for (final issue in issues) {
      sb.writeln('  - $issue');
    }
    return PackageOperationResult(
      output: sb.toString().trimRight(),
      isError: true,
    );
  }

  Future<Map<String, dynamic>> checkDoctor() async {
    final paths = await _paths();
    final binDir = paths['bin']!;
    final usrDir = paths['usr']!;
    final filesDir = paths['files']!;

    final pkgsMetaFile = _metadataFile(usrDir);
    final helpersFile = File('$usrDir/termode-shell-helpers.sh');

    int installedCount = 0;
    int brokenPackageCount = 0;
    int remoteInstalledCount = 0;
    int remotePackagesNeedingCache = 0;
    int sourceMismatchCount = 0;
    final List<String> missingFiles = [];
    bool hasHelpers = await helpersFile.exists();
    bool hasMeta = await pkgsMetaFile.exists();
    bool helpersGenerated = false;
    int helperFunctionCount = 0;
    String? metadataError;

    final meta = await _readMetadata();
    final config = await _readRepoConfig();
    final cachedRemote = await _readCachedRemoteIndexData();
    if (meta.isCorrupt) {
      metadataError = meta.error ?? 'metadata corrupted';
    } else {
      final packages = meta.data['packages'] as Map;
      installedCount = packages.length;
      for (final pkgEntry in packages.entries) {
        bool packageBroken = false;
        final pkg = Map<dynamic, dynamic>.from(pkgEntry.value as Map);
        final source = pkg['source']?.toString() ?? 'local';
        if (source == 'remote') {
          remoteInstalledCount++;
          if (cachedRemote == null) {
            remotePackagesNeedingCache++;
            packageBroken = true;
          }
          final installedRepo = pkg['repoUrl']?.toString() ?? '';
          if (installedRepo.isNotEmpty &&
              config.repoUrl.isNotEmpty &&
              installedRepo != config.repoUrl) {
            sourceMismatchCount++;
            packageBroken = true;
          }
        }
        final files = pkg['files'] as List? ?? [];
        for (final f in files) {
          final relPath = f.toString();
          final file = _resolveManagedFile(filesDir, relPath);
          if (file == null || !await file.exists()) {
            missingFiles.add(relPath);
            packageBroken = true;
          }
        }
        if (source != 'remote' &&
            !localIndex.containsKey(pkgEntry.key.toString())) {
          packageBroken = true;
        }
        if (packageBroken) {
          brokenPackageCount++;
        }
      }
    }

    if (hasHelpers) {
      try {
        final content = await helpersFile.readAsString();
        helperFunctionCount = RegExp(r'\(\)\s*\{').allMatches(content).length;
        helpersGenerated =
            helperFunctionCount > 0 ||
            content.contains('unalias ') ||
            content.contains('unset -f ');
      } catch (_) {}
    }

    final repairRecommended =
        metadataError != null ||
        brokenPackageCount > 0 ||
        missingFiles.isNotEmpty ||
        (installedCount > 0 && !hasHelpers);

    return {
      'metadataPath': pkgsMetaFile.path,
      'binPath': binDir,
      'helperPath': helpersFile.path,
      'installedCount': installedCount,
      'remoteInstalledCount': remoteInstalledCount,
      'remotePackagesNeedingCache': remotePackagesNeedingCache,
      'sourceMismatchCount': sourceMismatchCount,
      'brokenPackageCount': brokenPackageCount,
      'missingFileCount': missingFiles.length,
      'helperExists': hasHelpers,
      'metadataExists': hasMeta,
      'metadataError': metadataError,
      'missingFiles': missingFiles,
      'helpersGenerated': helpersGenerated,
      'helperFunctionCount': helperFunctionCount,
      'helperReloadCommand': helperReloadCommand,
      'mayNeedReload': hasHelpers,
      'repairRecommended':
          repairRecommended ||
          remotePackagesNeedingCache > 0 ||
          sourceMismatchCount > 0,
      'repoConfig': config.toJson(),
      'remoteIndexCached': cachedRemote != null,
    };
  }

  static Future<void> updateShellHelpers() async {
    final service = PackageManagerService();
    final paths = await service._paths();
    final usrDir = paths['usr']!;
    final bootstrapPaths = await RuntimeBootstrapService().getPaths();
    final homeDir = bootstrapPaths['home']!;

    // Scan for Python user-site CLI entry-points in ~/.local/bin
    final localBinDir = Directory('$homeDir/.local/bin');
    final pyTools = <String>{};
    if (localBinDir.existsSync()) {
      try {
        for (final entity in localBinDir.listSync()) {
          if (entity is File) {
            final name = entity.uri.pathSegments.last;
            if (name.isNotEmpty &&
                !name.startsWith('.') &&
                !name.endsWith('.tmp') &&
                !name.endsWith('.bak')) {
              pyTools.add(name);
            }
          }
        }
      } catch (_) {}
    }

    // Scan for npm global CLI entry-points in ~/.npm-global/bin
    final npmBinDir = Directory('$homeDir/.npm-global/bin');
    final nodeTools = <String>{};
    if (npmBinDir.existsSync()) {
      try {
        for (final entity in npmBinDir.listSync()) {
          final name = entity.uri.pathSegments.last;
          if (name.isNotEmpty &&
              !name.startsWith('.') &&
              !name.endsWith('.tmp') &&
              !name.endsWith('.bak')) {
            nodeTools.add(name);
          }
        }
      } catch (_) {}
    }

    final sb = StringBuffer();
    sb.writeln('# Termode runtime shell helpers and aliases');
    sb.writeln('# Generated automatically. Do not edit manually.');
    sb.writeln();
    sb.writeln('# Global package PATH and module resolution');
    sb.writeln('if [ -n "\$TERMODE_HOME" ]; then');
    sb.writeln('  [ -d "\$TERMODE_HOME/.npm-global/bin" ] || mkdir -p "\$TERMODE_HOME/.npm-global/bin" 2>/dev/null');
    sb.writeln('  case ":\$PATH:" in');
    sb.writeln('    *":\$TERMODE_HOME/.npm-global/bin:"*) ;;');
    sb.writeln('    *) export PATH="\$TERMODE_HOME/.npm-global/bin:\$PATH" ;;');
    sb.writeln('  esac');
    sb.writeln('  [ -d "\$TERMODE_HOME/.local/bin" ] || mkdir -p "\$TERMODE_HOME/.local/bin" 2>/dev/null');
    sb.writeln('  case ":\$PATH:" in');
    sb.writeln('    *":\$TERMODE_HOME/.local/bin:"*) ;;');
    sb.writeln('    *) export PATH="\$TERMODE_HOME/.local/bin:\$PATH" ;;');
    sb.writeln('  esac');
    sb.writeln('  export PYTHONUSERBASE="\$TERMODE_HOME/.local"');
    sb.writeln('fi');
    sb.writeln();
    sb.writeln('if [ -n "\$TERMODE_USR" ]; then');
    sb.writeln('  export PYTHONHOME="\$TERMODE_USR"');
    sb.writeln('  export PYTHONPATH="\$TERMODE_USR/lib/python3.14:\$TERMODE_USR/lib/python3.14/lib-dynload:\$TERMODE_HOME/.local/lib/python3.14/site-packages\${PYTHONPATH:+:\$PYTHONPATH}"');
    sb.writeln('fi');
    sb.writeln();
    sb.writeln(
      '# Clear stale helpers before defining the currently installed set.',
    );
    sb.writeln('unalias hello-termode 2>/dev/null');
    sb.writeln('unset -f npm npx pip pip3 sherlock maigret 2>/dev/null');
    for (final pkg in localIndex.values) {
      final execName = pkg['executable'] as String?;
      if (execName != null && execName.isNotEmpty) {
        sb.writeln('unset -f $execName 2>/dev/null');
      }
    }
    for (final tool in pyTools) {
      sb.writeln('unset -f $tool 2>/dev/null');
    }
    for (final tool in nodeTools) {
      sb.writeln('unset -f $tool 2>/dev/null');
    }
    sb.writeln('hash -r 2>/dev/null');
    sb.writeln();

    final toolsMetaFile = File('$usrDir/termode-tools.json');
    if (await toolsMetaFile.exists()) {
      try {
        final content = await toolsMetaFile.readAsString();
        final data = jsonDecode(content) as Map<String, dynamic>;
        final List<dynamic>? tools = data['installedTools'] as List<dynamic>?;
        if (tools != null && tools.contains('hello-termode')) {
          sb.writeln(
            'alias hello-termode=\'sh "\$TERMODE_BIN/hello-termode"\'',
          );
        }
      } catch (_) {}
    }

    final meta = await service._readMetadata();
    if (!meta.isCorrupt) {
      final packages = meta.data['packages'] as Map;
      if (packages.isNotEmpty) {
        for (final pkgEntry in packages.values) {
          final pkg = Map<dynamic, dynamic>.from(pkgEntry as Map);
          final execName = pkg['executable'] as String?;
          if (execName != null && execName.isNotEmpty) {
            sb.writeln();
            sb.writeln('$execName() {');
            sb.writeln('  /system/bin/sh "\$TERMODE_BIN/$execName" "\$@"');
            sb.writeln('}');
          }
        }
      }
    }

    sb.writeln();
    sb.writeln('pip() {');
    sb.writeln('  python3 -m pip "\$@"');
    sb.writeln('  _ret=\$?');
    sb.writeln('  if [ \$_ret -eq 0 ] && [ "\$1" = "install" -o "\$1" = "uninstall" ]; then');
    sb.writeln('    if [ -d "\$TERMODE_HOME/.local/bin" ]; then');
    sb.writeln('      for _bin in "\$TERMODE_HOME/.local/bin"/*; do');
    sb.writeln('        if [ -f "\$_bin" ]; then');
    sb.writeln('          _tool=\$(basename "\$_bin")');
    sb.writeln('          case "\$_tool" in');
    sb.writeln('            pip|pip3|sherlock|maigret|*.*) ;;');
    sb.writeln('            *)');
    sb.writeln(
      r'              eval "$_tool() { python3 \"$TERMODE_HOME/.local/bin/$_tool\" \"\$@\"; }"',
    );
    sb.writeln('              ;;');
    sb.writeln('          esac');
    sb.writeln('        fi');
    sb.writeln('      done');
    sb.writeln('    fi');
    sb.writeln('  fi');
    sb.writeln('  return \$_ret');
    sb.writeln('}');
    sb.writeln('pip3() {');
    sb.writeln('  python3 -m pip "\$@"');
    sb.writeln('  _ret=\$?');
    sb.writeln('  if [ \$_ret -eq 0 ] && [ "\$1" = "install" -o "\$1" = "uninstall" ]; then');
    sb.writeln('    if [ -d "\$TERMODE_HOME/.local/bin" ]; then');
    sb.writeln('      for _bin in "\$TERMODE_HOME/.local/bin"/*; do');
    sb.writeln('        if [ -f "\$_bin" ]; then');
    sb.writeln('          _tool=\$(basename "\$_bin")');
    sb.writeln('          case "\$_tool" in');
    sb.writeln('            pip|pip3|sherlock|maigret|*.*) ;;');
    sb.writeln('            *)');
    sb.writeln(
      r'              eval "$_tool() { python3 \"$TERMODE_HOME/.local/bin/$_tool\" \"\$@\"; }"',
    );
    sb.writeln('              ;;');
    sb.writeln('          esac');
    sb.writeln('        fi');
    sb.writeln('      done');
    sb.writeln('    fi');
    sb.writeln('  fi');
    sb.writeln('  return \$_ret');
    sb.writeln('}');
    sb.writeln();
    sb.writeln('sherlock() {');
    sb.writeln('  python3 -m sherlock_project "\$@" 2>/dev/null || python3 -m sherlock "\$@" 2>/dev/null || python3 "\$TERMODE_HOME/.local/bin/sherlock" "\$@"');
    sb.writeln('}');
    sb.writeln('maigret() {');
    sb.writeln('  python3 -m maigret "\$@" 2>/dev/null || python3 "\$TERMODE_HOME/.local/bin/maigret" "\$@"');
    sb.writeln('}');
    final hasNodeOrNpm = File('$usrDir/bin/node').existsSync() ||
        File('$usrDir/lib/node_modules/npm/bin/npm-cli.js').existsSync();
    if (hasNodeOrNpm) {
      sb.writeln();
      sb.writeln('npm() {');
      sb.writeln('  node "\$TERMODE_USR/lib/node_modules/npm/bin/npm-cli.js" "\$@"');
      sb.writeln('  _ret=\$?');
      sb.writeln('  if [ \$_ret -eq 0 ] && [ "\$1" = "install" -o "\$1" = "i" -o "\$1" = "uninstall" -o "\$1" = "remove" -o "\$1" = "rm" -o "\$1" = "link" ]; then');
      sb.writeln('    if [ -d "\$TERMODE_HOME/.npm-global/bin" ]; then');
      sb.writeln('      for _bin in "\$TERMODE_HOME/.npm-global/bin"/*; do');
      sb.writeln('        if [ -f "\$_bin" ]; then');
      sb.writeln('          _tool=\$(basename "\$_bin")');
      sb.writeln('          case "\$_tool" in');
      sb.writeln('            npm|npx|node|*.*) ;;');
      sb.writeln('            *)');
      sb.writeln(
        r'              eval "$_tool() { node \"$TERMODE_HOME/.npm-global/bin/$_tool\" \"\$@\"; }"',
      );
      sb.writeln('              ;;');
      sb.writeln('          esac');
      sb.writeln('        fi');
      sb.writeln('      done');
      sb.writeln('    fi');
      sb.writeln('  fi');
      sb.writeln('  return \$_ret');
      sb.writeln('}');
      sb.writeln('npx() {');
      sb.writeln('  node "\$TERMODE_USR/lib/node_modules/npm/bin/npx-cli.js" "\$@"');
      sb.writeln('}');
    }

    final validIdent = RegExp(r'^[a-zA-Z0-9_\-]+$');
    if (pyTools.isNotEmpty) {
      sb.writeln();
      sb.writeln('# Pip and Python CLI Tool Wrappers');
      for (final tool in pyTools) {
        if (tool == 'pip' || tool == 'pip3' || tool == 'sherlock' || tool == 'maigret') {
          continue;
        }
        if (!validIdent.hasMatch(tool)) {
          continue;
        }
        sb.writeln();
        sb.writeln('$tool() {');
        sb.writeln('  python3 "\$TERMODE_HOME/.local/bin/$tool" "\$@"');
        sb.writeln('}');
      }
    }

    if (nodeTools.isNotEmpty) {
      sb.writeln();
      sb.writeln('# npm Global CLI Tool Wrappers');
      for (final tool in nodeTools) {
        if (!validIdent.hasMatch(tool)) {
          continue;
        }
        sb.writeln();
        sb.writeln('$tool() {');
        sb.writeln('  node "\$TERMODE_HOME/.npm-global/bin/$tool" "\$@"');
        sb.writeln('}');
      }
    }

    final helpersFile = File('$usrDir/termode-shell-helpers.sh');
    await helpersFile.writeAsString(sb.toString());
  }
}
