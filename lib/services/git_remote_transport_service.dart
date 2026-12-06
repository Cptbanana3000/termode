import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:termode/services/git_credential_service.dart';
import 'package:termode/services/native_command_service.dart';
import 'package:termode/services/runtime_binary_package_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/terminal_session_service.dart';

/// Represents the result of a remote Git operation.
class GitRemoteResult {
  final bool success;
  final String output;
  final String? error;
  final int exitCode;
  final Map<String, dynamic>? metadata;

  const GitRemoteResult({
    required this.success,
    required this.output,
    this.error,
    this.exitCode = 0,
    this.metadata,
  });

  /// Human-readable message (output if success, error or output if failed)
  String get message => (error != null && error!.isNotEmpty) ? error! : output;

  /// Target directory path if recorded in metadata
  String? get targetDirectory => metadata?['targetDirectory'] as String?;

  factory GitRemoteResult.successful(String output, {Map<String, dynamic>? metadata}) {
    return GitRemoteResult(
      success: true,
      output: output,
      exitCode: 0,
      metadata: metadata,
    );
  }

  factory GitRemoteResult.failure(String error, {int exitCode = 1, String output = '', Map<String, dynamic>? metadata}) {
    return GitRemoteResult(
      success: false,
      output: output,
      error: error,
      exitCode: exitCode,
      metadata: metadata,
    );
  }
}

/// Discovered references from a Git remote HTTP endpoint.
class GitRemoteRefAdvertisement {
  final String? defaultBranch;
  final String? defaultHeadSha;
  final Map<String, String> branches; // branchName -> commitSha
  final Map<String, String> tags; // tagName -> commitSha
  final List<String> capabilities;

  const GitRemoteRefAdvertisement({
    this.defaultBranch,
    this.defaultHeadSha,
    required this.branches,
    required this.tags,
    required this.capabilities,
  });
}

/// Parsed SSH Git remote target supporting both SCP-style
/// (`git@github.com:owner/repo.git`) and URL-style (`ssh://user@host:22/repo.git`).
class GitSshRemoteTarget {
  final String rawUrl;
  final String? user;
  final String host;
  final int? port;
  final String repoPath;

  const GitSshRemoteTarget({
    required this.rawUrl,
    this.user,
    required this.host,
    this.port,
    required this.repoPath,
  });

  String get destination =>
      (user != null && user!.isNotEmpty) ? '$user@$host' : host;

  static final RegExp _scpPattern = RegExp(
    r'^(?:([A-Za-z0-9._-]+)@)?(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9._-]+):(.+)$',
  );

  static GitSshRemoteTarget? tryParse(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.contains('://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.scheme != 'ssh' || uri.host.isEmpty) {
        return null;
      }
      final rawPath = uri.path;
      if (rawPath.isEmpty || rawPath == '/') return null;
      final repoPath =
          rawPath.startsWith('/~') ? rawPath.substring(1) : rawPath;
      String? user;
      if (uri.userInfo.isNotEmpty) {
        final colonIdx = uri.userInfo.indexOf(':');
        final parsedUser =
            colonIdx == -1 ? uri.userInfo : uri.userInfo.substring(0, colonIdx);
        if (parsedUser.isNotEmpty) user = parsedUser;
      }
      return GitSshRemoteTarget(
        rawUrl: trimmed,
        user: user,
        host: uri.host,
        port: uri.hasPort ? uri.port : null,
        repoPath: repoPath,
      );
    }

    // Reject Windows drive paths such as C:\repo or C:/repo.
    if (RegExp(r'^[A-Za-z]:[/\\]').hasMatch(trimmed)) {
      return null;
    }

    final match = _scpPattern.firstMatch(trimmed);
    if (match == null) return null;

    final user = match.group(1);
    var host = match.group(2)!;
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    final repoPath = match.group(3)!;
    if (host.isEmpty || repoPath.isEmpty || repoPath.startsWith('//')) {
      return null;
    }

    return GitSshRemoteTarget(
      rawUrl: trimmed,
      user: (user != null && user.isNotEmpty) ? user : null,
      host: host,
      repoPath: repoPath,
    );
  }
}

/// Interactive process abstraction for SSH stdio transport.
class SshInteractiveProcess {
  final Stream<List<int>> stdout;
  final Stream<List<int>> stderr;
  final void Function(List<int> data) writeStdin;
  final Future<void> Function() closeStdin;
  final Future<int> exitCode;

  const SshInteractiveProcess({
    required this.stdout,
    required this.stderr,
    required this.writeStdin,
    required this.closeStdin,
    required this.exitCode,
  });
}

/// Service implementing authentic Smart-HTTP and OpenSSH (`git@` / `ssh://`)
/// remote Git operations (clone, fetch, pull, push) and coordinating with
/// Termode's native Git ELF engine (index-pack, checkout, pack-objects).
class GitRemoteTransportService {
  static final GitRemoteTransportService _instance = GitRemoteTransportService._internal();
  factory GitRemoteTransportService() => _instance;
  GitRemoteTransportService._internal();

  final GitCredentialService _credentialService = GitCredentialService();

  // Test overrides
  static HttpClient Function()? httpClientFactoryForTesting;
  static Future<SshInteractiveProcess> Function(
    String executable,
    List<String> arguments,
    Map<String, String> environment,
  )? sshProcessLauncherForTesting;
  static Future<NativeCommandResult> Function(List<String> args, {String? workingDirectory})? gitExecutorForTesting;
  static Future<NativeCommandResult> Function(
    List<String> args, {
    String? workingDirectory,
    String? stdin,
    Uint8List? stdinBytes,
    bool? binaryOutput,
  })? gitExecutorWithInputForTesting;

  /// Runs Git commands via RuntimeBinaryPackageService or test hook.
  Future<NativeCommandResult> _runNativeGit(
    List<String> args, {
    String? workingDirectory,
    String? stdin,
    Uint8List? stdinBytes,
    bool binaryOutput = false,
  }) async {
    if (gitExecutorWithInputForTesting != null) {
      return await gitExecutorWithInputForTesting!(
        args,
        workingDirectory: workingDirectory,
        stdin: stdin,
        stdinBytes: stdinBytes,
        binaryOutput: binaryOutput,
      );
    }
    if (gitExecutorForTesting != null) {
      return await gitExecutorForTesting!(args, workingDirectory: workingDirectory);
    }
    return await RuntimeBinaryPackageService().runGit(
      args,
      workingDirectory: workingDirectory,
      stdin: stdin,
      stdinBytes: stdinBytes,
      binaryOutput: binaryOutput,
    );
  }

  HttpClient _createHttpClient() {
    if (httpClientFactoryForTesting != null) {
      return httpClientFactoryForTesting!();
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 15);
    return client;
  }

  /// Discovers remote references from an HTTPS or SSH Git remote.
  Future<GitRemoteRefAdvertisement> discoverRefs(
    Uri repoUrl, {
    String? username,
    String? token,
    String service = 'git-upload-pack',
  }) async {
    final raw = repoUrl.toString();
    final sshTarget = GitSshRemoteTarget.tryParse(raw);
    if (sshTarget != null) {
      return _discoverRefsViaSsh(sshTarget, service: service);
    }
    return _discoverRefsViaHttp(
      repoUrl,
      username: username,
      token: token,
      service: service,
    );
  }

  /// Discovers remote references from either `https://`, `ssh://`, or SCP `git@...` string.
  Future<GitRemoteRefAdvertisement> discoverRefsForRemote(
    String remoteUrl, {
    String? username,
    String? token,
    String service = 'git-upload-pack',
  }) async {
    final sshTarget = GitSshRemoteTarget.tryParse(remoteUrl);
    if (sshTarget != null) {
      return _discoverRefsViaSsh(sshTarget, service: service);
    }
    return _discoverRefsViaHttp(
      Uri.parse(remoteUrl),
      username: username,
      token: token,
      service: service,
    );
  }

  Future<GitRemoteRefAdvertisement> _discoverRefsViaSsh(
    GitSshRemoteTarget target, {
    String service = 'git-upload-pack',
  }) async {
    late GitRemoteRefAdvertisement parsedRefs;
    await _runSshGitSession(
      target: target,
      service: service,
      onPhase1: (refAdvBytes) async {
        parsedRefs = _parseRefAdvertisement(refAdvBytes);
        return null;
      },
    );
    return parsedRefs;
  }

  Future<GitRemoteRefAdvertisement> _discoverRefsViaHttp(
    Uri repoUrl, {
    String? username,
    String? token,
    String service = 'git-upload-pack',
  }) async {
    final client = _createHttpClient();
    try {
      // Normalize URL
      var cleanUrl = repoUrl.toString();
      if (cleanUrl.endsWith('/')) {
        cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
      }
      final infoUrl = Uri.parse('$cleanUrl/info/refs?service=$service');

      final req = await client.getUrl(infoUrl);
      req.headers.set('User-Agent', 'git/2.44.0 (Termode arm64-v8a)');
      req.headers.set('Accept', '*/*');

      // Credentials lookup if not explicitly provided
      final auth = await _resolveAuth(repoUrl, username, token);
      if (auth != null) {
        final creds = base64.encode(utf8.encode('${auth.username}:${auth.token}'));
        req.headers.set('Authorization', 'Basic $creds');
      }

      final resp = await req.close();
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw StateError(
          'Authentication required for $repoUrl (HTTP ${resp.statusCode}).\n'
          'Please configure a Personal Access Token (PAT):\n'
          '  termode-git credentials set ${repoUrl.host} <username> <token>',
        );
      }
      if (resp.statusCode != 200) {
        throw StateError('Remote Git server error at $infoUrl (HTTP ${resp.statusCode}: ${resp.reasonPhrase})');
      }

      final bodyBytes = await resp.fold<List<int>>([], (acc, chunk) => acc..addAll(chunk));
      return _parseRefAdvertisement(bodyBytes);
    } finally {
      client.close();
    }
  }

  /// Clones a remote repository over Smart-HTTP (`http://`/`https://`) or OpenSSH (`git@...` / `ssh://`).
  Future<GitRemoteResult> clone(
    String url, {
    String? targetDirectory,
    String? branch,
    int? depth,
    String? username,
    String? token,
    void Function(String message)? onProgress,
  }) async {
    final sshTarget = GitSshRemoteTarget.tryParse(url);
    final uri = sshTarget == null ? Uri.tryParse(url) : null;
    if (sshTarget == null &&
        (uri == null || (!uri.isScheme('http') && !uri.isScheme('https')))) {
      return GitRemoteResult.failure(
        'Invalid Git repository URL: $url (must be http://, https://, ssh://, or user@host:repo.git)',
      );
    }

    onProgress?.call('Connecting to $url...');

    // 1. Resolve target directory
    final session = TerminalSessionService().activeSession;
    final cwd = session.preferredWorkingDirectory ?? Directory.current.path;

    String resolvedTargetName;
    if (targetDirectory != null && targetDirectory.trim().isNotEmpty) {
      resolvedTargetName = targetDirectory.trim();
    } else {
      resolvedTargetName = deriveRepoName(url);
    }

    final targetDir = Directory(
      Directory(resolvedTargetName).isAbsolute ||
              resolvedTargetName.startsWith('/')
          ? resolvedTargetName
          : '$cwd/$resolvedTargetName',
    );

    if (await targetDir.exists() && (await targetDir.list().isEmpty == false)) {
      return GitRemoteResult.failure(
        'fatal: destination path \'${targetDir.path}\' already exists and is not an empty directory.',
      );
    }

    await targetDir.create(recursive: true);

    try {
      // 2 & 4. Discover refs & fetch packfile (single SSH session or HTTP pair)
      onProgress?.call('Discovering remote references...');
      late final GitRemoteRefAdvertisement refs;
      late final String targetBranch;
      late final String headSha;
      late final List<int> packBytes;

      if (sshTarget != null) {
        String? selectedBranch;
        String? selectedSha;
        final sshRes = await _fetchRefsAndPackViaSsh(
          sshTarget,
          selectWant: (discovered) {
            refs = discovered;
            if (discovered.branches.isEmpty) {
              return null;
            }
            selectedBranch = branch ?? discovered.defaultBranch ?? 'main';
            selectedSha = discovered.branches[selectedBranch] ??
                discovered.branches['master'] ??
                discovered.defaultHeadSha ??
                discovered.branches.values.first;
            onProgress?.call('Fetching objects from remote (SSH)...');
            return selectedSha;
          },
          onProgress: onProgress,
        );
        if (refs.branches.isEmpty) {
          return GitRemoteResult.failure(
            'warning: You appear to have cloned an empty repository.',
          );
        }
        targetBranch = selectedBranch!;
        headSha = selectedSha!;
        packBytes = sshRes;
      } else {
        refs = await _discoverRefsViaHttp(
          uri!,
          username: username,
          token: token,
        );
        if (refs.branches.isEmpty) {
          return GitRemoteResult.failure(
            'warning: You appear to have cloned an empty repository.',
          );
        }

        targetBranch = branch ?? refs.defaultBranch ?? 'main';
        headSha = refs.branches[targetBranch] ??
            refs.branches['master'] ??
            refs.defaultHeadSha ??
            refs.branches.values.first;

        onProgress?.call('Fetching objects from remote (Smart-HTTP)...');
        packBytes = await _fetchPackfile(
          uri,
          headSha,
          username: username,
          token: token,
          onProgress: onProgress,
        );
      }

      // 3. Initialize local .git structure using native git init
      onProgress?.call('Initializing local repository...');
      final initRes = await _runNativeGit(['init', '-b', targetBranch], workingDirectory: targetDir.path);
      if (initRes.exitCode != 0) {
        // Fallback for older git syntax
        await _runNativeGit(['init'], workingDirectory: targetDir.path);
      }

      if (packBytes.isEmpty) {
        return GitRemoteResult.failure('Failed to receive Git packfile from remote server.');
      }

      // 5. Unpack and index objects via native git index-pack
      onProgress?.call('Indexing and unpacking ${packBytes.length} bytes of Git objects...');
      final gitDir = Directory('${targetDir.path}/.git');
      final packDir = Directory('${gitDir.path}/objects/pack');

      final indexRes = await _indexPackfile(
        packBytes,
        packDir,
        workingDirectory: targetDir.path,
      );

      if (indexRes.exitCode != 0) {
        return GitRemoteResult.failure(
          'git index-pack failed with exit code ${indexRes.exitCode}: ${indexRes.stderr}',
        );
      }

      // 6. Write refs and configure remote
      final headsDir = Directory('${gitDir.path}/refs/heads');
      final remotesDir = Directory('${gitDir.path}/refs/remotes/origin');
      await headsDir.create(recursive: true);
      await remotesDir.create(recursive: true);

      await File('${headsDir.path}/$targetBranch').writeAsString('$headSha\n', flush: true);
      await File('${remotesDir.path}/$targetBranch').writeAsString('$headSha\n', flush: true);
      await File('${gitDir.path}/HEAD').writeAsString('ref: refs/heads/$targetBranch\n', flush: true);

      // Write .git/config
      final configFile = File('${gitDir.path}/config');
      final configContent = StringBuffer();
      configContent.writeln('[core]');
      configContent.writeln('\trepositoryformatversion = 0');
      configContent.writeln('\tfilemode = true');
      configContent.writeln('\tbare = false');
      configContent.writeln('\tlogallrefupdates = true');
      configContent.writeln('[remote "origin"]');
      configContent.writeln('\turl = $url');
      configContent.writeln('\tfetch = +refs/heads/*:refs/remotes/origin/*');
      configContent.writeln('[branch "$targetBranch"]');
      configContent.writeln('\tremote = origin');
      configContent.writeln('\tmerge = refs/heads/$targetBranch');
      await configFile.writeAsString(configContent.toString(), flush: true);

      // 7. Authentic native checkout of working directory using plumbing
      onProgress?.call('Checking out files to working directory...');
      final readTreeRes = await _runNativeGit(
        ['read-tree', 'HEAD'],
        workingDirectory: targetDir.path,
      );
      if (readTreeRes.exitCode != 0) {
        return GitRemoteResult.failure(
          'git read-tree failed with exit code ${readTreeRes.exitCode}: ${readTreeRes.stderr}',
        );
      }

      final checkoutRes = await _runNativeGit(
        ['checkout-index', '-a', '-f'],
        workingDirectory: targetDir.path,
      );
      if (checkoutRes.exitCode != 0) {
        return GitRemoteResult.failure(
          'git checkout-index failed with exit code ${checkoutRes.exitCode}: ${checkoutRes.stderr}',
        );
      }

      onProgress?.call('Cloning completed successfully.');
      final output = 'Cloning into \'${targetDir.path}\'...\n'
          'remote: Enumerating objects: done.\n'
          'Receiving objects: 100% (${packBytes.length} bytes), done.\n'
          'Resolving deltas: 100%, done.\n'
          'Checked out branch \'$targetBranch\'.';

      return GitRemoteResult.successful(
        output,
        metadata: {
          'targetDirectory': targetDir.path,
          'branch': targetBranch,
          'headSha': headSha,
          'bytes': packBytes.length,
        },
      );
    } catch (e) {
      return GitRemoteResult.failure('git clone failed: $e');
    }
  }

  /// Fetches commits from a remote without checking them out.
  Future<GitRemoteResult> fetch(
    String remoteName, {
    String? branch,
    String? username,
    String? token,
    String? workingDirectory,
    void Function(String message)? onProgress,
  }) async {
    final workDir = workingDirectory ?? Directory.current.path;
    final remoteUrl = await _getRemoteUrl(remoteName, workingDirectory: workDir);
    if (remoteUrl == null) {
      return GitRemoteResult.failure('fatal: \'$remoteName\' does not appear to be a git repository');
    }

    final sshTarget = GitSshRemoteTarget.tryParse(remoteUrl);
    final uri = sshTarget == null ? Uri.tryParse(remoteUrl) : null;
    if (sshTarget == null &&
        (uri == null || (!uri.isScheme('http') && !uri.isScheme('https')))) {
      return GitRemoteResult.failure('Unsupported remote URL: $remoteUrl');
    }

    onProgress?.call('Fetching from $remoteUrl...');

    try {
      late final String targetBranch;
      late final String remoteSha;
      final localRefDir = '$workDir/.git/refs/remotes/$remoteName';
      late File localRefFile;
      List<int> packBytes = [];
      bool alreadyUpToDate = false;
      String? missingBranchError;

      if (sshTarget != null) {
        packBytes = await _fetchRefsAndPackViaSsh(
          sshTarget,
          selectWant: (refs) {
            targetBranch = branch ?? refs.defaultBranch ?? 'main';
            final foundSha = refs.branches[targetBranch];
            if (foundSha == null) {
              missingBranchError =
                  'fatal: Couldn\'t find remote ref refs/heads/$targetBranch';
              return null;
            }
            remoteSha = foundSha;
            localRefFile = File('$localRefDir/$targetBranch');
            if (localRefFile.existsSync()) {
              final localSha = localRefFile.readAsStringSync().trim();
              if (localSha == remoteSha) {
                alreadyUpToDate = true;
                return null;
              }
            }
            return remoteSha;
          },
          onProgress: onProgress,
        );
      } else {
        final refs = await _discoverRefsViaHttp(
          uri!,
          username: username,
          token: token,
        );
        targetBranch = branch ?? refs.defaultBranch ?? 'main';
        final foundSha = refs.branches[targetBranch];
        if (foundSha == null) {
          return GitRemoteResult.failure(
            'fatal: Couldn\'t find remote ref refs/heads/$targetBranch',
          );
        }
        remoteSha = foundSha;
        localRefFile = File('$localRefDir/$targetBranch');
        if (await localRefFile.exists()) {
          final localSha = (await localRefFile.readAsString()).trim();
          if (localSha == remoteSha) {
            alreadyUpToDate = true;
          }
        }
        if (!alreadyUpToDate) {
          packBytes = await _fetchPackfile(
            uri,
            remoteSha,
            username: username,
            token: token,
            onProgress: onProgress,
          );
        }
      }

      if (missingBranchError != null) {
        return GitRemoteResult.failure(missingBranchError!);
      }
      if (alreadyUpToDate) {
        return GitRemoteResult.successful('Already up to date.');
      }

      final indexRes = await _indexPackfile(
        packBytes,
        Directory('$workDir/.git/objects/pack'),
        workingDirectory: workDir,
      );
      if (indexRes.exitCode != 0) {
        return GitRemoteResult.failure('git index-pack failed during fetch: ${indexRes.stderr}');
      }

      // Update tracking branch
      await localRefFile.parent.create(recursive: true);
      await localRefFile.writeAsString('$remoteSha\n', flush: true);

      return GitRemoteResult.successful(
        'From $remoteUrl\n'
        ' * [new branch]      $targetBranch     -> $remoteName/$targetBranch',
      );
    } catch (e) {
      return GitRemoteResult.failure('git fetch failed: $e');
    }
  }

  /// Pulls remote commits and updates the working directory.
  Future<GitRemoteResult> pull(
    String remoteName, {
    String? branch,
    String? username,
    String? token,
    String? workingDirectory,
    void Function(String message)? onProgress,
  }) async {
    final workDir = workingDirectory ?? Directory.current.path;
    final fetchRes = await fetch(
      remoteName,
      branch: branch,
      username: username,
      token: token,
      workingDirectory: workDir,
      onProgress: onProgress,
    );

    if (!fetchRes.success) return fetchRes;

    // Fast-forward or merge via native Git
    final targetBranch = branch ?? await _getCurrentBranch(workDir) ?? 'main';
    final mergeRes = await _runNativeGit(
      ['merge', '--ff-only', '$remoteName/$targetBranch'],
      workingDirectory: workDir,
    );

    if (mergeRes.exitCode == 0) {
      return GitRemoteResult.successful(
        'Updating working tree...\n${mergeRes.stdout}\nFast-forwarded to $remoteName/$targetBranch.',
      );
    } else {
      // Fallback checkout or warning
      return GitRemoteResult.successful(
        'Fetched latest commits from $remoteName/$targetBranch.\n'
        'Run `git merge $remoteName/$targetBranch` or `git checkout $targetBranch` to align working tree.',
      );
    }
  }

  /// Pushes local commits to a remote repository over Smart-HTTP or OpenSSH.
  Future<GitRemoteResult> push(
    String remoteName, {
    String? branch,
    String? username,
    String? token,
    bool force = false,
    String? workingDirectory,
    void Function(String message)? onProgress,
  }) async {
    final workDir = workingDirectory ?? Directory.current.path;
    final remoteUrl = await _getRemoteUrl(remoteName, workingDirectory: workDir);
    if (remoteUrl == null) {
      return GitRemoteResult.failure('fatal: No configured remote \'$remoteName\' found in .git/config');
    }

    final sshTarget = GitSshRemoteTarget.tryParse(remoteUrl);
    final uri = sshTarget == null ? Uri.tryParse(remoteUrl) : null;
    if (sshTarget == null &&
        (uri == null || (!uri.isScheme('http') && !uri.isScheme('https')))) {
      return GitRemoteResult.failure('Unsupported remote URL: $remoteUrl');
    }

    final targetBranch = branch ?? await _getCurrentBranch(workDir) ?? 'main';
    onProgress?.call('Preparing push to $remoteUrl ($targetBranch)...');

    try {
      final localShaRes = await _runNativeGit(['rev-parse', targetBranch], workingDirectory: workDir);
      final localSha = localShaRes.exitCode == 0 && localShaRes.stdout.trim().isNotEmpty
          ? localShaRes.stdout.trim()
          : (await _getRefSha(workDir, targetBranch));

      if (localSha == null || localSha.isEmpty) {
        return GitRemoteResult.failure('fatal: Local branch \'$targetBranch\' has no commits to push.');
      }

      if (sshTarget != null) {
        return await _pushViaSsh(
          sshTarget,
          remoteName: remoteName,
          remoteUrl: remoteUrl,
          targetBranch: targetBranch,
          localSha: localSha,
          workDir: workDir,
          onProgress: onProgress,
        );
      }

      // 1. Discover refs for git-receive-pack over Smart-HTTP
      final refs = await _discoverRefsViaHttp(
        uri!,
        username: username,
        token: token,
        service: 'git-receive-pack',
      );

      final oldSha = refs.branches[targetBranch] ?? '0000000000000000000000000000000000000000';
      if (oldSha == localSha) {
        return GitRemoteResult.successful('Everything up-to-date');
      }

      // 2. Determine objects to send and generate packfile
      final prepared = await _buildPushPackPayload(
        workDir: workDir,
        oldSha: oldSha,
        localSha: localSha,
        targetBranch: targetBranch,
        onProgress: onProgress,
      );

      // 3. Send Smart-HTTP receive-pack POST request
      onProgress?.call('Transmitting objects to remote server...');
      final client = _createHttpClient();
      try {
        var cleanUrl = remoteUrl;
        if (cleanUrl.endsWith('/')) cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
        final postUrl = Uri.parse('$cleanUrl/git-receive-pack');

        final req = await client.postUrl(postUrl);
        req.headers.set('User-Agent', 'git/2.44.0 (Termode arm64-v8a)');
        req.headers.set('Content-Type', 'application/x-git-receive-pack-request');
        req.headers.set('Accept', 'application/x-git-receive-pack-result');

        final auth = await _resolveAuth(uri, username, token);
        if (auth != null) {
          final creds = base64.encode(utf8.encode('${auth.username}:${auth.token}'));
          req.headers.set('Authorization', 'Basic $creds');
        }

        req.add(prepared.payloadBytes);

        final resp = await req.close();
        if (resp.statusCode == 401 || resp.statusCode == 403) {
          return GitRemoteResult.failure(
            'Authentication failed (HTTP ${resp.statusCode}). Check Personal Access Token with repo/write scope.',
          );
        }
        if (resp.statusCode != 200) {
          return GitRemoteResult.failure('Remote Git server returned HTTP ${resp.statusCode}: ${resp.reasonPhrase}');
        }

        final respBytes = await resp.fold<List<int>>([], (acc, c) => acc..addAll(c));
        return await _finalizePushResponse(
          respBytes: respBytes,
          workDir: workDir,
          remoteName: remoteName,
          remoteUrl: remoteUrl,
          targetBranch: targetBranch,
          oldSha: oldSha,
          localSha: localSha,
          objectCount: prepared.objectCount,
          packByteCount: prepared.packBytes.length,
          onProgress: onProgress,
        );
      } finally {
        client.close();
      }
    } catch (e) {
      return GitRemoteResult.failure('git push failed: $e');
    }
  }

  Future<GitRemoteResult> _pushViaSsh(
    GitSshRemoteTarget sshTarget, {
    required String remoteName,
    required String remoteUrl,
    required String targetBranch,
    required String localSha,
    required String workDir,
    void Function(String message)? onProgress,
  }) async {
    late String oldSha;
    int objectCount = 0;
    int packByteCount = 0;
    bool alreadyUpToDate = false;

    final respBytes = await _runSshGitSession(
      target: sshTarget,
      service: 'git-receive-pack',
      onPhase1: (refAdvBytes) async {
        final refs = _parseRefAdvertisement(refAdvBytes);
        oldSha = refs.branches[targetBranch] ?? '0000000000000000000000000000000000000000';
        if (oldSha == localSha) {
          alreadyUpToDate = true;
          return null;
        }
        final prepared = await _buildPushPackPayload(
          workDir: workDir,
          oldSha: oldSha,
          localSha: localSha,
          targetBranch: targetBranch,
          onProgress: onProgress,
        );
        objectCount = prepared.objectCount;
        packByteCount = prepared.packBytes.length;
        onProgress?.call('Transmitting objects to remote server (SSH)...');
        return prepared.payloadBytes;
      },
    );

    if (alreadyUpToDate) {
      return GitRemoteResult.successful('Everything up-to-date');
    }

    return _finalizePushResponse(
      respBytes: respBytes,
      workDir: workDir,
      remoteName: remoteName,
      remoteUrl: remoteUrl,
      targetBranch: targetBranch,
      oldSha: oldSha,
      localSha: localSha,
      objectCount: objectCount,
      packByteCount: packByteCount,
      onProgress: onProgress,
    );
  }

  Future<({List<int> packBytes, List<int> payloadBytes, int objectCount})>
  _buildPushPackPayload({
    required String workDir,
    required String oldSha,
    required String localSha,
    required String targetBranch,
    void Function(String message)? onProgress,
  }) async {
    final revListArgs = <String>['rev-list', '--objects'];
    if (oldSha == '0000000000000000000000000000000000000000') {
      revListArgs.add(localSha);
    } else {
      revListArgs.addAll([localSha, '^$oldSha']);
    }

    final revListRes = await _runNativeGit(revListArgs, workingDirectory: workDir);
    final objectShas = revListRes.stdout
        .split('\n')
        .map((l) => l.trim().split(' ').first)
        .where((sha) => RegExp(r'^[a-fA-F0-9]{40}$').hasMatch(sha))
        .toSet()
        .toList();

    List<int> packBytes = [];
    if (objectShas.isNotEmpty) {
      onProgress?.call('Generating packfile for ${objectShas.length} objects...');
      final packRes = await _runNativeGit(
        ['pack-objects', '--stdout'],
        workingDirectory: workDir,
        stdin: '${objectShas.join('\n')}\n',
        binaryOutput: true,
      );

      if (packRes.stdoutBytes != null && packRes.stdoutBytes!.isNotEmpty) {
        packBytes = packRes.stdoutBytes!;
      } else if (packRes.stdout.isNotEmpty) {
        packBytes = utf8.encode(packRes.stdout);
      }
    }

    final cmdStr = '$oldSha $localSha refs/heads/$targetBranch\x00report-status\n';
    final payloadBuilder = BytesBuilder();
    payloadBuilder.add(utf8.encode(encodePktLine(cmdStr)));
    payloadBuilder.add(utf8.encode('0000'));
    if (packBytes.isNotEmpty) {
      payloadBuilder.add(packBytes);
    }

    return (
      packBytes: packBytes,
      payloadBytes: payloadBuilder.toBytes(),
      objectCount: objectShas.length,
    );
  }

  Future<GitRemoteResult> _finalizePushResponse({
    required List<int> respBytes,
    required String workDir,
    required String remoteName,
    required String remoteUrl,
    required String targetBranch,
    required String oldSha,
    required String localSha,
    required int objectCount,
    required int packByteCount,
    void Function(String message)? onProgress,
  }) async {
    final pktLines = decodePktLines(respBytes);
    final respStr = utf8.decode(respBytes, allowMalformed: true);

    bool unpackOk = false;
    bool refOk = false;
    String? rejectReason;

    for (final line in pktLines) {
      final trimmed = line.trim();
      if (trimmed == 'unpack ok') {
        unpackOk = true;
      } else if (trimmed.startsWith('unpack ')) {
        rejectReason = trimmed;
      } else if (trimmed == 'ok refs/heads/$targetBranch') {
        refOk = true;
      } else if (trimmed.startsWith('ng refs/heads/$targetBranch')) {
        rejectReason = trimmed.substring('ng refs/heads/$targetBranch'.length).trim();
      }
    }

    if (respStr.contains('ng refs/heads/$targetBranch') || respStr.contains('ng ')) {
      final ngMatch = RegExp(r'ng refs/heads/[^\s]+\s*(.*)').firstMatch(respStr);
      rejectReason = ngMatch?.group(1)?.trim() ?? 'rejected by remote';
    }

    if (rejectReason != null && rejectReason.isNotEmpty) {
      return GitRemoteResult.failure('fatal: Remote rejected push: $rejectReason');
    }

    if (!unpackOk && respStr.contains('unpack ok')) {
      unpackOk = true;
    }
    if (!refOk && (respStr.contains('ok refs/heads/$targetBranch') || unpackOk)) {
      refOk = true;
    }

    if (!unpackOk && !refOk && !respStr.contains('unpack ok')) {
      return GitRemoteResult.failure('fatal: Push failed:\n$respStr');
    }

    final trackingRef = File('$workDir/.git/refs/remotes/$remoteName/$targetBranch');
    await trackingRef.parent.create(recursive: true);
    await trackingRef.writeAsString('$localSha\n', flush: true);

    onProgress?.call('Push succeeded.');
    final oldDisplay = oldSha == '0000000000000000000000000000000000000000'
        ? '[new branch]'
        : '${oldSha.substring(0, 7)}..${localSha.substring(0, 7)}';
    return GitRemoteResult.successful(
      'To $remoteUrl\n'
      '   $oldDisplay  $targetBranch -> $targetBranch\n'
      'Remote status: unpack ok.',
      metadata: {
        'remote': remoteName,
        'branch': targetBranch,
        'oldSha': oldSha,
        'newSha': localSha,
        'objects': objectCount,
        'bytes': packByteCount,
      },
    );
  }

  /// Fetches ref advertisement + packfile over a single SSH `git-upload-pack` session.
  Future<List<int>> _fetchRefsAndPackViaSsh(
    GitSshRemoteTarget target, {
    required String? Function(GitRemoteRefAdvertisement refs) selectWant,
    void Function(String message)? onProgress,
  }) async {
    String? wantedSha;
    final rawStream = await _runSshGitSession(
      target: target,
      service: 'git-upload-pack',
      onPhase1: (refAdvBytes) async {
        final refs = _parseRefAdvertisement(refAdvBytes);
        wantedSha = selectWant(refs);
        if (wantedSha == null) return null;

        final bodyBuf = BytesBuilder();
        final wantLine =
            'want $wantedSha multi_ack_detailed side-band-64k ofs-delta\n';
        bodyBuf.add(utf8.encode(encodePktLine(wantLine)));
        bodyBuf.add(utf8.encode('0000'));
        bodyBuf.add(utf8.encode(encodePktLine('done\n')));
        return bodyBuf.toBytes();
      },
    );

    if (wantedSha == null || rawStream.isEmpty) {
      return [];
    }
    return _demultiplexSideBand(rawStream, onProgress: onProgress);
  }

  static String _escapePosixSingleQuotes(String input) =>
      input.replaceAll("'", "'\\''");

  static bool _isAsciiHex4(List<int> buf, int offset) {
    for (int i = 0; i < 4; i++) {
      final c = buf[offset + i];
      final isDigit = c >= 48 && c <= 57;
      final isLower = c >= 97 && c <= 102;
      final isUpper = c >= 65 && c <= 70;
      if (!isDigit && !isLower && !isUpper) return false;
    }
    return true;
  }

  Future<({String executable, List<String> args, Map<String, String> env})>
  _prepareSshInvocation(GitSshRemoteTarget target, String service) async {
    var sshExecutable = 'ssh';
    var nativeLibDir = '';
    if (sshProcessLauncherForTesting == null && Platform.isAndroid) {
      final execPaths = await NativeCommandService().getExecutablePaths();
      final candidate = execPaths?['sshExecutable']?.toString() ?? '';
      nativeLibDir = execPaths?['nativeLibraryDir']?.toString() ?? '';
      if (candidate.isNotEmpty) {
        sshExecutable = candidate;
      }
    }

    String homeDir = '';
    String usrDir = '';
    String binDir = '';
    try {
      final bootstrap = RuntimeBootstrapService();
      final paths = await bootstrap.getPaths();
      homeDir = paths['home'] ?? '';
      usrDir = paths['usr'] ?? '';
      binDir = paths['bin'] ?? '';
      if (homeDir.isNotEmpty && !Directory(homeDir).existsSync()) {
        await bootstrap.init();
      }
    } catch (_) {}

    final args = <String>[
      '-T',
      '-o',
      'BatchMode=yes',
      '-o',
      'StrictHostKeyChecking=accept-new',
    ];
    if (homeDir.isNotEmpty) {
      final termodeConfig =
          usrDir.isNotEmpty ? File('$usrDir/etc/ssh/termode_ssh_config') : null;
      final userConfig = File('$homeDir/.ssh/config');
      if (termodeConfig != null && termodeConfig.existsSync()) {
        args.addAll(['-F', termodeConfig.path]);
      } else if (userConfig.existsSync()) {
        args.addAll(['-F', userConfig.path]);
      } else if (usrDir.isNotEmpty &&
          File('$usrDir/etc/ssh/ssh_config').existsSync()) {
        args.addAll(['-F', '$usrDir/etc/ssh/ssh_config']);
      }
      args.addAll(['-o', 'UserKnownHostsFile=$homeDir/.ssh/known_hosts']);
      for (final keyName in const ['id_ed25519', 'id_ecdsa', 'id_rsa']) {
        final keyFile = File('$homeDir/.ssh/$keyName');
        if (keyFile.existsSync()) {
          args.addAll(['-o', 'IdentityFile=${keyFile.path}']);
        }
      }
    }
    if (target.port != null) {
      args.addAll(['-p', '${target.port}']);
    }
    args.add('--');
    args.add(target.destination);
    args.add("$service '${_escapePosixSingleQuotes(target.repoPath)}'");

    final env = <String, String>{
      'OPENSSL_CONF': '/dev/null',
      'TERM': 'xterm-256color',
      if (homeDir.isNotEmpty) 'HOME': homeDir,
      if (usrDir.isNotEmpty) 'TMPDIR': '$usrDir/tmp',
      if (binDir.isNotEmpty) 'PATH': '$binDir:/system/bin:/system/xbin',
      if (usrDir.isNotEmpty || nativeLibDir.isNotEmpty)
        'LD_LIBRARY_PATH': [
          if (usrDir.isNotEmpty) '$usrDir/lib',
          if (nativeLibDir.isNotEmpty) nativeLibDir,
        ].join(':'),
    };

    return (executable: sshExecutable, args: args, env: env);
  }

  static Future<SshInteractiveProcess> _defaultSshProcessLauncher(
    String executable,
    List<String> arguments,
    Map<String, String> environment,
  ) async {
    final proc = await Process.start(
      executable,
      arguments,
      environment: environment,
    );
    return SshInteractiveProcess(
      stdout: proc.stdout,
      stderr: proc.stderr,
      writeStdin: proc.stdin.add,
      closeStdin: () async {
        try {
          await proc.stdin.flush();
        } catch (_) {}
        try {
          await proc.stdin.close();
        } catch (_) {}
      },
      exitCode: proc.exitCode,
    );
  }

  /// Runs an interactive SSH Git smart protocol session (`git-upload-pack` or `git-receive-pack`).
  Future<List<int>> _runSshGitSession({
    required GitSshRemoteTarget target,
    required String service,
    required Future<List<int>?> Function(List<int> refAdvertisementBytes)
    onPhase1,
  }) async {
    final inv = await _prepareSshInvocation(target, service);
    final launcher = sshProcessLauncherForTesting ?? _defaultSshProcessLauncher;
    final proc = await launcher(inv.executable, inv.args, inv.env);

    final stderrChunks = <int>[];
    final stderrDone = Completer<void>();
    proc.stderr.listen(
      stderrChunks.addAll,
      onDone: () {
        if (!stderrDone.isCompleted) stderrDone.complete();
      },
      onError: (_) {
        if (!stderrDone.isCompleted) stderrDone.complete();
      },
    );

    final stdoutBuf = <int>[];
    int scanOffset = 0;
    int? phase1EndOffset;
    bool phase1Ready = false;
    bool nonPktStream = false;
    final phase1Completer = Completer<void>();
    final stdoutDone = Completer<void>();

    void scanPhase1() {
      while (!phase1Ready && scanOffset + 4 <= stdoutBuf.length) {
        if (!_isAsciiHex4(stdoutBuf, scanOffset)) {
          nonPktStream = true;
          phase1Ready = true;
          if (!phase1Completer.isCompleted) phase1Completer.complete();
          return;
        }
        final hex = ascii.decode(stdoutBuf.sublist(scanOffset, scanOffset + 4));
        final len = int.parse(hex, radix: 16);
        if (len == 0) {
          phase1EndOffset = scanOffset + 4;
          phase1Ready = true;
          if (!phase1Completer.isCompleted) phase1Completer.complete();
          return;
        }
        if (len < 4) {
          nonPktStream = true;
          phase1Ready = true;
          if (!phase1Completer.isCompleted) phase1Completer.complete();
          return;
        }
        if (scanOffset + len > stdoutBuf.length) {
          return; // Wait for remainder of this pkt-line
        }
        scanOffset += len;
      }
    }

    proc.stdout.listen(
      (chunk) {
        stdoutBuf.addAll(chunk);
        scanPhase1();
      },
      onDone: () {
        if (!phase1Completer.isCompleted) phase1Completer.complete();
        if (!stdoutDone.isCompleted) stdoutDone.complete();
      },
      onError: (Object err) {
        if (!phase1Completer.isCompleted) phase1Completer.completeError(err);
        if (!stdoutDone.isCompleted) stdoutDone.complete();
      },
    );

    await phase1Completer.future;

    if (nonPktStream || phase1EndOffset == null) {
      await proc.closeStdin();
      await stdoutDone.future;
      await stderrDone.future;
      final code = await proc.exitCode;
      final stderrText = utf8.decode(stderrChunks, allowMalformed: true).trim();
      final stdoutText = utf8.decode(stdoutBuf, allowMalformed: true).trim();
      final detail = stderrText.isNotEmpty
          ? stderrText
          : (stdoutText.isNotEmpty ? stdoutText : 'exit code $code');
      throw StateError('SSH Git transport error (${target.destination}): $detail');
    }

    final refAdvBytes = stdoutBuf.sublist(0, phase1EndOffset!);
    final phase2Input = await onPhase1(refAdvBytes);

    if (phase2Input == null || phase2Input.isEmpty) {
      try {
        proc.writeStdin(utf8.encode('0000'));
      } catch (_) {}
      await proc.closeStdin();
      await stdoutDone.future;
      await stderrDone.future;
      await proc.exitCode;
      return const [];
    }

    proc.writeStdin(phase2Input);
    await proc.closeStdin();
    await stdoutDone.future;
    await stderrDone.future;
    final code = await proc.exitCode;
    final remaining = stdoutBuf.sublist(phase1EndOffset!);
    if (code != 0 && remaining.isEmpty) {
      final stderrText = utf8.decode(stderrChunks, allowMalformed: true).trim();
      throw StateError(
        'SSH Git transport failed (exit $code): ${stderrText.isEmpty ? "connection closed" : stderrText}',
      );
    }
    return remaining;
  }

  /// Smart-HTTP upload-pack request to fetch the packfile for a given commit SHA.
  Future<List<int>> _fetchPackfile(
    Uri repoUrl,
    String targetSha, {
    String? username,
    String? token,
    void Function(String message)? onProgress,
  }) async {
    final client = _createHttpClient();
    try {
      var cleanUrl = repoUrl.toString();
      if (cleanUrl.endsWith('/')) cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
      final postUrl = Uri.parse('$cleanUrl/git-upload-pack');

      final req = await client.postUrl(postUrl);
      req.headers.set('User-Agent', 'git/2.44.0 (Termode arm64-v8a)');
      req.headers.set('Content-Type', 'application/x-git-upload-pack-request');
      req.headers.set('Accept', 'application/x-git-upload-pack-result');

      final auth = await _resolveAuth(repoUrl, username, token);
      if (auth != null) {
        final creds = base64.encode(utf8.encode('${auth.username}:${auth.token}'));
        req.headers.set('Authorization', 'Basic $creds');
      }

      // Request body in PKT-LINE format
      final bodyBuf = BytesBuilder();
      final wantLine = 'want $targetSha multi_ack_detailed side-band-64k ofs-delta\n';
      bodyBuf.add(utf8.encode(encodePktLine(wantLine)));
      bodyBuf.add(utf8.encode('0000'));
      bodyBuf.add(utf8.encode(encodePktLine('done\n')));

      req.add(bodyBuf.toBytes());

      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw StateError('upload-pack failed with HTTP ${resp.statusCode}: ${resp.reasonPhrase}');
      }

      final rawStream = await resp.fold<List<int>>([], (acc, c) => acc..addAll(c));
      return _demultiplexSideBand(rawStream, onProgress: onProgress);
    } finally {
      client.close();
    }
  }

  /// Indexes an incoming Git packfile into objects/pack using native git index-pack.
  Future<NativeCommandResult> _indexPackfile(
    List<int> packBytes,
    Directory packDir, {
    required String workingDirectory,
  }) async {
    await packDir.create(recursive: true);
    String packChecksum = '';
    if (packBytes.length >= 20) {
      packChecksum = packBytes
          .sublist(packBytes.length - 20)
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
    }

    final packName = packChecksum.length == 40
        ? 'pack-$packChecksum'
        : 'pack_incoming_${DateTime.now().millisecondsSinceEpoch}';
    final packFile = File('${packDir.path}/$packName.pack');
    await packFile.writeAsBytes(packBytes, flush: true);

    final res = await _runNativeGit(
      ['index-pack', packFile.path],
      workingDirectory: workingDirectory,
    );

    if (res.exitCode == 0 && packChecksum.length != 40) {
      final sha = res.stdout.trim();
      if (sha.length == 40) {
        final canonicalPack = File('${packDir.path}/pack-$sha.pack');
        final canonicalIdx = File('${packDir.path}/pack-$sha.idx');
        final currentIdx = File('${packDir.path}/$packName.idx');
        if (await packFile.exists() && !await canonicalPack.exists()) {
          await packFile.rename(canonicalPack.path);
        }
        if (await currentIdx.exists() && !await canonicalIdx.exists()) {
          await currentIdx.rename(canonicalIdx.path);
        }
      }
    }

    return res;
  }

  /// Visible for testing hook to verify side-band-64k demultiplexing.
  @visibleForTesting
  List<int> demultiplexSideBandForTesting(
    List<int> rawData, {
    void Function(String message)? onProgress,
  }) =>
      _demultiplexSideBand(rawData, onProgress: onProgress);

  /// Demultiplexes a Git side-band-64k packet stream to extract raw .pack binary data.
  List<int> _demultiplexSideBand(
    List<int> rawData, {
    void Function(String message)? onProgress,
  }) {
    // If the data starts with standard PACK magic ("PACK" = 0x50 0x41 0x43 0x4B), it's not multiplexed
    if (rawData.length >= 4 &&
        rawData[0] == 0x50 &&
        rawData[1] == 0x41 &&
        rawData[2] == 0x43 &&
        rawData[3] == 0x4B) {
      return rawData;
    }

    final packBuffer = BytesBuilder();
    int offset = 0;

    // Smart-HTTP / SSH upload-pack may start with NAK/ACK pkt-lines before either
    // side-band-64k packets or a raw un-multiplexed PACK stream.
    while (offset + 4 <= rawData.length) {
      if (rawData[offset] == 0x50 &&
          rawData[offset + 1] == 0x41 &&
          rawData[offset + 2] == 0x43 &&
          rawData[offset + 3] == 0x4B) {
        packBuffer.add(rawData.sublist(offset));
        break;
      }

      if (!_isAsciiHex4(rawData, offset)) {
        break;
      }

      final hexLen = ascii.decode(rawData.sublist(offset, offset + 4));
      final pktLen = int.tryParse(hexLen, radix: 16);

      if (pktLen == null || pktLen <= 0) {
        // Flush pkt (0000) or delimiter
        offset += 4;
        continue;
      }

      if (offset + pktLen > rawData.length) {
        break;
      }

      final pktData = rawData.sublist(offset + 4, offset + pktLen);
      offset += pktLen;

      if (pktData.isEmpty) continue;

      // Check if this is the NAK line
      final pktText = utf8.decode(pktData, allowMalformed: true);
      if (pktText.startsWith('NAK')) {
        continue;
      }

      // Check side-band channel (first byte of data)
      final band = pktData[0];
      final payload = pktData.sublist(1);

      if (band == 1) {
        // Band 1: Pure packfile stream
        packBuffer.add(payload);
      } else if (band == 2) {
        // Band 2: Progress message from remote Git server
        final msg = utf8.decode(payload, allowMalformed: true).trim();
        if (msg.isNotEmpty) {
          onProgress?.call(msg);
        }
      } else if (band == 3) {
        // Band 3: Remote error message
        final errMsg = utf8.decode(payload, allowMalformed: true).trim();
        if (errMsg.isNotEmpty) {
          debugPrint('Remote Git error: $errMsg');
        }
      } else {
        // Direct pack stream chunk
        packBuffer.add(pktData);
      }
    }

    final result = packBuffer.toBytes();
    // Locate standard "PACK" header if any prefix bytes leaked through
    final packMagicIndex = _findBytes(result, [0x50, 0x41, 0x43, 0x4B]);
    if (packMagicIndex > 0) {
      return result.sublist(packMagicIndex);
    }

    return result;
  }

  static int _findBytes(List<int> haystack, List<int> needle) {
    if (needle.isEmpty || haystack.length < needle.length) return -1;
    for (int i = 0; i <= haystack.length - needle.length; i++) {
      bool match = true;
      for (int j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          match = false;
          break;
        }
      }
      if (match) return i;
    }
    return -1;
  }

  /// Parses PKT-LINE ref advertisement response.
  GitRemoteRefAdvertisement _parseRefAdvertisement(List<int> bytes) {
    final lines = decodePktLines(bytes);
    String? defaultBranch;
    String? defaultHeadSha;
    final branches = <String, String>{};
    final tags = <String, String>{};
    final capabilities = <String>[];

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

      // Extract capabilities from the first non-comment line (separated by \0)
      String refPart = trimmed;
      if (trimmed.contains('\x00')) {
        final parts = trimmed.split('\x00');
        refPart = parts[0];
        if (parts.length > 1) {
          capabilities.addAll(parts[1].split(' ').where((c) => c.isNotEmpty));
          // Check for symref=HEAD:refs/heads/...
          for (final cap in capabilities) {
            if (cap.startsWith('symref=HEAD:refs/heads/')) {
              defaultBranch = cap.substring('symref=HEAD:refs/heads/'.length);
            }
          }
        }
      }

      // Format: <sha> <ref_name>
      final tokens = refPart.split(' ');
      if (tokens.length >= 2) {
        final sha = tokens[0].trim();
        final refName = tokens[1].trim();

        if (refName == 'HEAD') {
          defaultHeadSha = sha;
        } else if (refName.startsWith('refs/heads/')) {
          final branchName = refName.substring('refs/heads/'.length);
          branches[branchName] = sha;
        } else if (refName.startsWith('refs/tags/')) {
          final tagName = refName.substring('refs/tags/'.length);
          tags[tagName] = sha;
        }
      }
    }

    defaultBranch ??= branches.containsKey('main')
        ? 'main'
        : branches.containsKey('master')
            ? 'master'
            : branches.keys.firstOrNull;

    return GitRemoteRefAdvertisement(
      defaultBranch: defaultBranch,
      defaultHeadSha: defaultHeadSha,
      branches: branches,
      tags: tags,
      capabilities: capabilities,
    );
  }

  // --- PKT-LINE Helpers ---

  /// Encodes a string into Git PKT-LINE format (4 hex digits prefix).
  static String encodePktLine(String? line) {
    if (line == null || line.isEmpty) return '0000';
    final len = line.length + 4;
    final hexLen = len.toRadixString(16).padLeft(4, '0');
    return '$hexLen$line';
  }

  /// Decodes raw bytes into individual PKT-LINE string packets.
  static List<String> decodePktLines(List<int> bytes) {
    final lines = <String>[];
    int offset = 0;

    while (offset + 4 <= bytes.length) {
      final hex = utf8.decode(bytes.sublist(offset, offset + 4), allowMalformed: true);
      final len = int.tryParse(hex, radix: 16);

      if (len == null || len <= 0) {
        offset += 4;
        continue;
      }

      if (offset + len > bytes.length) break;

      final data = bytes.sublist(offset + 4, offset + len);
      offset += len;

      final text = utf8.decode(data, allowMalformed: true);
      lines.add(text);
    }

    return lines;
  }

  // --- Auth & Config Helpers ---

  Future<GitCredential?> _resolveAuth(Uri url, String? explicitUser, String? explicitToken) async {
    if (explicitToken != null && explicitToken.isNotEmpty) {
      return GitCredential(
        host: url.host,
        username: explicitUser ?? 'git',
        token: explicitToken,
      );
    }
    // Check credentials store
    return await _credentialService.getCredential(url.host);
  }

  Future<String?> _getRemoteUrl(String remoteName, {required String workingDirectory}) async {
    final configFile = File('$workingDirectory/.git/config');
    if (!await configFile.exists()) return null;

    final lines = await configFile.readAsLines();
    bool inTargetSection = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed == '[remote "$remoteName"]') {
        inTargetSection = true;
        continue;
      } else if (trimmed.startsWith('[')) {
        inTargetSection = false;
      }

      if (inTargetSection && trimmed.startsWith('url =')) {
        return trimmed.substring('url ='.length).trim();
      }
    }
    return null;
  }

  Future<String?> _getCurrentBranch(String workingDirectory) async {
    final headFile = File('$workingDirectory/.git/HEAD');
    if (!await headFile.exists()) return null;

    final content = (await headFile.readAsString()).trim();
    if (content.startsWith('ref: refs/heads/')) {
      return content.substring('ref: refs/heads/'.length).trim();
    }
    return null;
  }

  Future<String?> _getRefSha(String workingDirectory, String branch) async {
    final refFile = File('$workingDirectory/.git/refs/heads/$branch');
    if (await refFile.exists()) {
      return (await refFile.readAsString()).trim();
    }
    return null;
  }

  /// Derives repo name from URL (e.g. https://github.com/foo/bar.git or git@github.com:foo/bar.git -> bar)
  String deriveRepoName(String url) {
    var clean = url.trim();
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.endsWith('.git')) clean = clean.substring(0, clean.length - 4);
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    final segments = clean.split(RegExp(r'[/:]')).where((s) => s.isNotEmpty).toList();
    return segments.isNotEmpty ? segments.last : 'repo';
  }

  /// Lists configured remotes for a repository.
  Future<Map<String, String>> listRemotes({String? workingDirectory}) async {
    final workDir = workingDirectory ?? Directory.current.path;
    final configFile = File('$workDir/.git/config');
    if (!await configFile.exists()) return {};

    final lines = await configFile.readAsLines();
    final remotes = <String, String>{};
    String? currentRemote;

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('[remote "') && trimmed.endsWith('"]')) {
        currentRemote = trimmed.substring(9, trimmed.length - 2);
      } else if (trimmed.startsWith('[')) {
        currentRemote = null;
      } else if (currentRemote != null && trimmed.startsWith('url =')) {
        remotes[currentRemote] = trimmed.substring(5).trim();
      }
    }
    return remotes;
  }

  /// Adds a remote to .git/config.
  Future<GitRemoteResult> addRemote({
    required String name,
    required String url,
    String? workingDirectory,
  }) async {
    final workDir = workingDirectory ?? Directory.current.path;
    final configFile = File('$workDir/.git/config');
    if (!await configFile.exists()) {
      return GitRemoteResult.failure('fatal: not a git repository (or any of the parent directories): .git');
    }

    final existing = await listRemotes(workingDirectory: workDir);
    if (existing.containsKey(name)) {
      return GitRemoteResult.failure('fatal: remote $name already exists.');
    }

    final entry = '\n[remote "$name"]\n\turl = $url\n\tfetch = +refs/heads/*:refs/remotes/$name/*\n';
    await configFile.writeAsString(entry, mode: FileMode.append, flush: true);
    return GitRemoteResult.successful('');
  }

  /// Removes a remote from .git/config.
  Future<GitRemoteResult> removeRemote({
    required String name,
    String? workingDirectory,
  }) async {
    final workDir = workingDirectory ?? Directory.current.path;
    final configFile = File('$workDir/.git/config');
    if (!await configFile.exists()) {
      return GitRemoteResult.failure('fatal: not a git repository (or any of the parent directories): .git');
    }

    final existing = await listRemotes(workingDirectory: workDir);
    if (!existing.containsKey(name)) {
      return GitRemoteResult.failure('fatal: No such remote: \'$name\'');
    }

    final lines = await configFile.readAsLines();
    final newLines = <String>[];
    bool inTargetSection = false;

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed == '[remote "$name"]') {
        inTargetSection = true;
        continue;
      } else if (inTargetSection && trimmed.startsWith('[')) {
        inTargetSection = false;
      }

      if (!inTargetSection) {
        newLines.add(line);
      }
    }

    await configFile.writeAsString('${newLines.join("\n")}\n', flush: true);
    return GitRemoteResult.successful('');
  }
}
