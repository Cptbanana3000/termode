import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/git_remote_transport_service.dart';
import 'package:termode/services/git_ssh_service.dart';
import 'package:termode/services/native_command_service.dart';
import 'package:termode/services/runtime_artifact_registry_service.dart';
import 'package:termode/services/runtime_binary_package_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const openSshJniLibs = <String, String>{
    'ssh': 'android/app/src/main/jniLibs/arm64-v8a/libtermode_ssh_exec.so',
    'scp': 'android/app/src/main/jniLibs/arm64-v8a/libtermode_scp_exec.so',
    'sftp': 'android/app/src/main/jniLibs/arm64-v8a/libtermode_sftp_exec.so',
    'ssh-keygen':
        'android/app/src/main/jniLibs/arm64-v8a/libtermode_ssh_keygen_exec.so',
    'ssh-keyscan':
        'android/app/src/main/jniLibs/arm64-v8a/libtermode_ssh_keyscan_exec.so',
    'ssh-agent':
        'android/app/src/main/jniLibs/arm64-v8a/libtermode_ssh_agent_exec.so',
    'ssh-add':
        'android/app/src/main/jniLibs/arm64-v8a/libtermode_ssh_add_exec.so',
  };

  group('v0.92 OpenSSH native bundle & wiring', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('termode_v092_openssh_');
      RuntimeBootstrapService().overrideBaseDir = tempRoot;
      await RuntimeBootstrapService().init();
    });

    tearDown(() async {
      GitRemoteTransportService.sshProcessLauncherForTesting = null;
      GitRemoteTransportService.gitExecutorWithInputForTesting = null;
      RuntimeArtifactRegistryService.abiOverrideForTesting = null;
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('all 7 OpenSSH arm64-v8a ELF binaries exist in jniLibs and are AArch64', () {
      for (final entry in openSshJniLibs.entries) {
        final file = File(entry.value);
        expect(file.existsSync(), isTrue, reason: 'Missing ${entry.value}');
        final bytes = file.readAsBytesSync();
        expect(bytes.length, greaterThan(10000));
        // ELF magic + 64-bit class (2) + little-endian AArch64 machine (0xB7)
        expect(bytes[0], equals(0x7F), reason: '${entry.key} ELF magic[0]');
        expect(bytes[1], equals(0x45), reason: '${entry.key} ELF magic[1]');
        expect(bytes[2], equals(0x4C), reason: '${entry.key} ELF magic[2]');
        expect(bytes[3], equals(0x46), reason: '${entry.key} ELF magic[3]');
        expect(bytes[4], equals(2), reason: '${entry.key} must be 64-bit ELF');
        expect(bytes[18], equals(0xB7), reason: '${entry.key} must be AArch64');
        expect(bytes[19], equals(0x00), reason: '${entry.key} AArch64 high byte');
      }
    });

    test('OpenSSH manifest and archive exist and verify cleanly for arm64-v8a', () async {
      RuntimeArtifactRegistryService.abiOverrideForTesting = 'arm64-v8a';
      final registry = RuntimeArtifactRegistryService();

      final manifest = await registry.bundledOpenSshManifest();
      expect(manifest, isNotNull);
      expect(registry.validateOpenSshManifest(manifest!), isEmpty);
      expect(manifest['name'], equals('openssh'));
      expect(manifest['version'], equals('10.6p2'));
      expect((manifest['binaries'] as List).length, equals(7));

      final status = await registry.openSshArtifactStatus();
      expect(status.available, isTrue);
      expect(status.installable, isTrue);
      expect(status.status, equals('AVAILABLE'));

      final archiveBytes = await registry.readBundledOpenSshArchive();
      expect(archiveBytes, isNotNull);
      expect(archiveBytes!.length, equals(manifest['archive_bytes']));
    });

    test('ensureOpenSshInstalled extracts libs, ssh_config, creates .ssh, and reconciles symlinks', () async {
      RuntimeArtifactRegistryService.abiOverrideForTesting = 'arm64-v8a';
      final jniOverride = Directory('${tempRoot.path}/mock_jni');
      await jniOverride.create(recursive: true);
      for (final fileName in RuntimeBinaryPackageService.openSshExecutables.values) {
        await File('${jniOverride.path}/$fileName').writeAsString('ELF');
      }

      final pkgService = RuntimeBinaryPackageService();
      expect(await pkgService.openSshInstalled(), isFalse);

      final res1 = await pkgService.ensureOpenSshInstalled(
        nativeLibraryDirOverride: jniOverride.path,
      );
      expect(res1.isError, isFalse);
      expect(await pkgService.openSshInstalled(), isTrue);

      final paths = await RuntimeBootstrapService().getPaths();
      final usrPath = paths['usr']!;
      final binPath = paths['bin']!;
      final homePath = paths['home']!;

      expect(File('$usrPath/lib/libkrb5.so.3').existsSync(), isTrue);
      expect(File('$usrPath/lib/libgssapi_krb5.so.2').existsSync(), isTrue);
      expect(File('$usrPath/lib/libldns.so').existsSync(), isTrue);
      expect(File('$usrPath/lib/libedit.so').existsSync(), isTrue);
      expect(File('$usrPath/lib/libandroid-glob.so').existsSync(), isTrue);
      expect(File('$usrPath/lib/libresolv_wrapper.so').existsSync(), isTrue);
      expect(File('$usrPath/etc/ssh/ssh_config').existsSync(), isTrue);
      final termodeSshConfig = File('$usrPath/etc/ssh/termode_ssh_config');
      expect(termodeSshConfig.existsSync(), isTrue);
      final sshCfgText = termodeSshConfig.readAsStringSync();
      expect(sshCfgText, contains('UserKnownHostsFile $homePath/.ssh/known_hosts'));
      expect(sshCfgText, contains('IdentityFile $homePath/.ssh/id_ed25519'));
      expect(Directory('$homePath/.ssh').existsSync(), isTrue);

      for (final cmd in openSshJniLibs.keys) {
        final linkPath = '$binPath/$cmd';
        final type = FileSystemEntity.typeSync(linkPath, followLinks: false);
        expect(
          type,
          equals(FileSystemEntityType.link),
          reason: 'Expected symlink for $cmd at $linkPath',
        );
      }

      final verifyRes = await pkgService.verify(
        'openssh',
        nativeLibraryDirOverride: jniOverride.path,
      );
      expect(verifyRes.isError, isFalse);
      expect(verifyRes.output, contains('HEALTHY'));

      // Idempotent second call
      final res2 = await pkgService.ensureOpenSshInstalled(
        nativeLibraryDirOverride: jniOverride.path,
      );
      expect(res2.isError, isFalse);
      expect(res2.output, contains('already installed'));
    });

    test('MainActivity, build.gradle.kts, pubspec.yaml, and bashrc expose OpenSSH wiring', () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      for (final soName in RuntimeBinaryPackageService.openSshExecutables.values) {
        expect(gradle, contains(soName));
      }

      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('tools/runtime-artifacts/openssh/arm64-v8a/manifest.json'));
      expect(pubspec, contains('tools/runtime-artifacts/openssh/arm64-v8a/openssh.tar.gz'));

      final mainKt = File(
        'android/app/src/main/kotlin/com/termode/termode/MainActivity.kt',
      ).readAsStringSync();
      expect(mainKt, contains('"sshExecutable"'));
      expect(mainKt, contains('"sshKeygenExecutable"'));
      expect(mainKt, contains('"GIT_SSH_COMMAND"'));
      expect(mainKt, contains('command ssh -F'));
      expect(mainKt, contains('command scp'));
      expect(mainKt, contains('command sftp'));
    });
  });

  group('v0.92 Git over SSH URL parsing & smart protocol', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('termode_v092_git_ssh_');
      RuntimeBootstrapService().overrideBaseDir = tempRoot;
      await RuntimeBootstrapService().init();
    });

    tearDown(() async {
      GitRemoteTransportService.sshProcessLauncherForTesting = null;
      GitRemoteTransportService.gitExecutorWithInputForTesting = null;
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('GitSshRemoteTarget parses SCP and ssh:// URLs and rejects HTTP / Windows paths', () {
      final scp = GitSshRemoteTarget.tryParse('git@github.com:Cptbanana3000/termode.git');
      expect(scp, isNotNull);
      expect(scp!.user, equals('git'));
      expect(scp.host, equals('github.com'));
      expect(scp.port, isNull);
      expect(scp.repoPath, equals('Cptbanana3000/termode.git'));
      expect(scp.destination, equals('git@github.com'));

      final urlPort = GitSshRemoteTarget.tryParse('ssh://alice@git.example.com:2222/srv/repo.git');
      expect(urlPort, isNotNull);
      expect(urlPort!.user, equals('alice'));
      expect(urlPort.host, equals('git.example.com'));
      expect(urlPort.port, equals(2222));
      expect(urlPort.repoPath, equals('/srv/repo.git'));
      expect(urlPort.destination, equals('alice@git.example.com'));

      final alias = GitSshRemoteTarget.tryParse('myhost:project');
      expect(alias, isNotNull);
      expect(alias!.user, isNull);
      expect(alias.host, equals('myhost'));
      expect(alias.repoPath, equals('project'));

      expect(GitSshRemoteTarget.tryParse('https://github.com/a/b.git'), isNull);
      expect(GitSshRemoteTarget.tryParse('http://localhost:3000/a/b.git'), isNull);
      expect(GitSshRemoteTarget.tryParse(r'C:\Users\dev\repo'), isNull);

      final transport = GitRemoteTransportService();
      expect(transport.deriveRepoName('git@github.com:user/my-repo.git'), equals('my-repo'));
      expect(transport.deriveRepoName('git@host:solo.git'), equals('solo'));
      expect(transport.deriveRepoName('ssh://git@host:2222/org/app.git'), equals('app'));
    });

    test('clone over SSH executes pkt-line exchange, indexes packfile, and checks out files', () async {
      const headSha = '1111111111111111111111111111111111111111';
      final capturedArgs = <List<String>>[];
      final capturedStdin = <int>[];
      final dummyPack = <int>[0x50, 0x41, 0x43, 0x4B, 0x00, 0x00, 0x00, 0x02, ...List.filled(24, 0xAB)];

      GitRemoteTransportService.sshProcessLauncherForTesting =
          (executable, arguments, environment) async {
        capturedArgs.add(arguments);
        final stdoutController = StreamController<List<int>>();
        final stderrController = StreamController<List<int>>();
        final exitCompleter = Completer<int>();

        // Emit ref advertisement in split chunks to test streaming pkt-line boundary detection
        final refAdvStr =
            '${GitRemoteTransportService.encodePktLine('$headSha HEAD\x00multi_ack_detailed side-band-64k ofs-delta symref=HEAD:refs/heads/main\n')}'
            '${GitRemoteTransportService.encodePktLine('$headSha refs/heads/main\n')}'
            '0000';
        final refAdv = utf8.encode(refAdvStr);
        scheduleMicrotask(() {
          stdoutController.add(refAdv.sublist(0, 12));
          stdoutController.add(refAdv.sublist(12));
        });

        return SshInteractiveProcess(
          stdout: stdoutController.stream,
          stderr: stderrController.stream,
          writeStdin: (data) => capturedStdin.addAll(data),
          closeStdin: () async {
            // Respond to `want` + `done` with NAK + side-band-64k PACK
            final nak = utf8.encode(GitRemoteTransportService.encodePktLine('NAK\n'));
            final sbPacket = BytesBuilder()
              ..addByte(1) // side-band channel 1 (pack data)
              ..add(dummyPack);
            final sbBytes = sbPacket.toBytes();
            final pktLenHex = (sbBytes.length + 4).toRadixString(16).padLeft(4, '0');
            stdoutController.add(nak);
            stdoutController.add(utf8.encode(pktLenHex));
            stdoutController.add(sbBytes);
            stdoutController.add(utf8.encode('0000'));
            await stdoutController.close();
            await stderrController.close();
            if (!exitCompleter.isCompleted) exitCompleter.complete(0);
          },
          exitCode: exitCompleter.future,
        );
      };

      final gitCommands = <List<String>>[];
      GitRemoteTransportService.gitExecutorWithInputForTesting = (
        args, {
        String? workingDirectory,
        String? stdin,
        Uint8List? stdinBytes,
        bool? binaryOutput,
      }) async {
        gitCommands.add(args);
        if (args.isNotEmpty && args[0] == 'init' && workingDirectory != null) {
          await Directory('$workingDirectory/.git/objects/pack').create(recursive: true);
        }
        return NativeCommandResult(exitCode: 0, stdout: headSha, stderr: '');
      };

      final cloneDir = '${tempRoot.path}/cloned_ssh_repo';
      final result = await GitRemoteTransportService().clone(
        'ssh://git@github.com:2222/Cptbanana3000/termode.git',
        targetDirectory: cloneDir,
      );

      expect(result.success, isTrue, reason: result.message);
      expect(result.metadata?['headSha'], equals(headSha));
      expect(result.metadata?['branch'], equals('main'));
      expect(capturedArgs.single, containsAllInOrder(['-p', '2222', '--', 'git@github.com']));
      expect(capturedArgs.single.last, equals("git-upload-pack '/Cptbanana3000/termode.git'"));

      final sentStr = utf8.decode(capturedStdin);
      expect(sentStr, contains('want $headSha'));
      expect(sentStr, contains('done\n'));

      expect(
        File('$cloneDir/.git/config').readAsStringSync(),
        contains('url = ssh://git@github.com:2222/Cptbanana3000/termode.git'),
      );
      expect(
        File('$cloneDir/.git/refs/heads/main').readAsStringSync().trim(),
        equals(headSha),
      );
      expect(gitCommands.any((c) => c[0] == 'index-pack'), isTrue);
      expect(gitCommands.any((c) => c[0] == 'read-tree'), isTrue);
      expect(gitCommands.any((c) => c[0] == 'checkout-index'), isTrue);
    });

    test('push over SSH negotiates git-receive-pack, transmits packfile, and updates tracking ref', () async {
      const oldSha = '2222222222222222222222222222222222222222';
      const newSha = '3333333333333333333333333333333333333333';
      final repoDir = Directory('${tempRoot.path}/push_repo');
      await Directory('${repoDir.path}/.git/refs/heads').create(recursive: true);
      await File('${repoDir.path}/.git/HEAD').writeAsString('ref: refs/heads/main\n');
      await File('${repoDir.path}/.git/refs/heads/main').writeAsString('$newSha\n');
      await File('${repoDir.path}/.git/config').writeAsString(
        '[remote "origin"]\n\turl = git@github.com:owner/repo.git\n',
      );

      final capturedStdin = <int>[];
      final capturedArgs = <List<String>>[];

      GitRemoteTransportService.gitExecutorWithInputForTesting = (
        args, {
        String? workingDirectory,
        String? stdin,
        Uint8List? stdinBytes,
        bool? binaryOutput,
      }) async {
        if (args[0] == 'rev-parse') {
          return NativeCommandResult(exitCode: 0, stdout: '$newSha\n', stderr: '');
        }
        if (args[0] == 'rev-list') {
          return NativeCommandResult(exitCode: 0, stdout: '$newSha\n', stderr: '');
        }
        if (args[0] == 'pack-objects') {
          return NativeCommandResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            stdoutBytes: Uint8List.fromList([0x50, 0x41, 0x43, 0x4B, 1, 2, 3, 4]),
          );
        }
        return NativeCommandResult(exitCode: 0, stdout: '', stderr: '');
      };

      GitRemoteTransportService.sshProcessLauncherForTesting =
          (executable, arguments, environment) async {
        capturedArgs.add(arguments);
        final stdoutController = StreamController<List<int>>();
        final stderrController = StreamController<List<int>>();
        final exitCompleter = Completer<int>();

        scheduleMicrotask(() {
          stdoutController.add(
            utf8.encode(
              '${GitRemoteTransportService.encodePktLine('$oldSha refs/heads/main\x00report-status ofs-delta\n')}0000',
            ),
          );
        });

        return SshInteractiveProcess(
          stdout: stdoutController.stream,
          stderr: stderrController.stream,
          writeStdin: capturedStdin.addAll,
          closeStdin: () async {
            stdoutController.add(
              utf8.encode(
                '${GitRemoteTransportService.encodePktLine('unpack ok\n')}'
                '${GitRemoteTransportService.encodePktLine('ok refs/heads/main\n')}'
                '0000',
              ),
            );
            await stdoutController.close();
            await stderrController.close();
            if (!exitCompleter.isCompleted) exitCompleter.complete(0);
          },
          exitCode: exitCompleter.future,
        );
      };

      final pushRes = await GitRemoteTransportService().push(
        'origin',
        workingDirectory: repoDir.path,
      );

      expect(pushRes.success, isTrue, reason: pushRes.message);
      expect(pushRes.output, contains('Remote status: unpack ok.'));
      expect(capturedArgs.single.last, equals("git-receive-pack 'owner/repo.git'"));

      final sentPrefix = utf8.decode(capturedStdin.take(120).toList(), allowMalformed: true);
      expect(sentPrefix, contains('$oldSha $newSha refs/heads/main\x00report-status'));
      expect(
        File('${repoDir.path}/.git/refs/remotes/origin/main').readAsStringSync().trim(),
        equals(newSha),
      );
    });

    test('discoverRefsForRemote, fetch, and pull work over SSH remotes', () async {
      const localSha = '4444444444444444444444444444444444444444';
      const remoteSha = '5555555555555555555555555555555555555555';
      final repoDir = Directory('${tempRoot.path}/pull_repo');
      await Directory('${repoDir.path}/.git/refs/heads').create(recursive: true);
      await Directory('${repoDir.path}/.git/refs/remotes/origin').create(recursive: true);
      await Directory('${repoDir.path}/.git/objects/pack').create(recursive: true);
      await File('${repoDir.path}/.git/HEAD').writeAsString('ref: refs/heads/main\n');
      await File('${repoDir.path}/.git/refs/heads/main').writeAsString('$localSha\n');
      await File('${repoDir.path}/.git/refs/remotes/origin/main').writeAsString('$localSha\n');
      await File('${repoDir.path}/.git/config').writeAsString(
        '[remote "origin"]\n\turl = git@github.com:Cptbanana3000/termode.git\n',
      );

      final dummyPack = <int>[0x50, 0x41, 0x43, 0x4B, 0x00, 0x00, 0x00, 0x02, ...List.filled(20, 0xCD)];
      int sshCalls = 0;

      GitRemoteTransportService.sshProcessLauncherForTesting =
          (executable, arguments, environment) async {
        sshCalls++;
        final stdoutController = StreamController<List<int>>();
        final stderrController = StreamController<List<int>>();
        final exitCompleter = Completer<int>();
        final stdinBuf = <int>[];

        scheduleMicrotask(() {
          stdoutController.add(
            utf8.encode(
              '${GitRemoteTransportService.encodePktLine('$remoteSha refs/heads/main\x00multi_ack_detailed side-band-64k ofs-delta\n')}0000',
            ),
          );
        });

        return SshInteractiveProcess(
          stdout: stdoutController.stream,
          stderr: stderrController.stream,
          writeStdin: stdinBuf.addAll,
          closeStdin: () async {
            final sent = utf8.decode(stdinBuf, allowMalformed: true);
            if (sent.contains('want $remoteSha')) {
              stdoutController.add(utf8.encode(GitRemoteTransportService.encodePktLine('NAK\n')));
              stdoutController.add(dummyPack);
            }
            await stdoutController.close();
            await stderrController.close();
            if (!exitCompleter.isCompleted) exitCompleter.complete(0);
          },
          exitCode: exitCompleter.future,
        );
      };

      final gitCommands = <List<String>>[];
      GitRemoteTransportService.gitExecutorWithInputForTesting = (
        args, {
        String? workingDirectory,
        String? stdin,
        Uint8List? stdinBytes,
        bool? binaryOutput,
      }) async {
        gitCommands.add(args);
        return NativeCommandResult(exitCode: 0, stdout: 'Fast-forward', stderr: '');
      };

      final refs = await GitRemoteTransportService().discoverRefsForRemote(
        'git@github.com:Cptbanana3000/termode.git',
      );
      expect(refs.branches['main'], equals(remoteSha));

      final pullRes = await GitRemoteTransportService().pull(
        'origin',
        workingDirectory: repoDir.path,
      );
      expect(pullRes.success, isTrue, reason: pullRes.message);
      expect(pullRes.output, contains('Fast-forwarded to origin/main.'));
      expect(sshCalls, equals(2));
      expect(
        File('${repoDir.path}/.git/refs/remotes/origin/main').readAsStringSync().trim(),
        equals(remoteSha),
      );
      expect(gitCommands.any((c) => c[0] == 'index-pack'), isTrue);
      expect(gitCommands.any((c) => c[0] == 'merge' && c.contains('origin/main')), isTrue);
    });
  });

  group('v0.92 RFC 8032 Ed25519 SSH key generation', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('termode_v092_ed25519_');
    });

    tearDown(() async {
      GitSshService().overrideHomeDir = null;
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    Uint8List hexToBytes(String hex) {
      final out = Uint8List(hex.length ~/ 2);
      for (int i = 0; i < out.length; i++) {
        out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return out;
    }

    String bytesToHex(List<int> bytes) =>
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    test('deriveEd25519PublicKeyFromSeed matches RFC 8032 Section 7.1 test vectors', () {
      // RFC 8032 Section 7.1 TEST 1
      final seed1 = hexToBytes(
        '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60',
      );
      expect(
        bytesToHex(GitSshService.deriveEd25519PublicKeyFromSeed(seed1)),
        equals('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'),
      );

      // RFC 8032 Section 7.1 TEST 2
      final seed2 = hexToBytes(
        '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb',
      );
      expect(
        bytesToHex(GitSshService.deriveEd25519PublicKeyFromSeed(seed2)),
        equals('3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c'),
      );
    });

    test('generateKeyPair writes an OpenSSH keypair whose private seed derives the public key and passes OpenSSH signing', () async {
      final sshService = GitSshService();
      sshService.overrideHomeDir = tempRoot.path;

      final pair = await sshService.generateKeyPair(
        comment: 'verify@termode.dev',
        overwrite: true,
      );

      final pubLine = File(pair.publicKeyPath).readAsStringSync().trim();
      final pubParts = pubLine.split(' ');
      expect(pubParts.length, greaterThanOrEqualTo(2));
      expect(pubParts[0], equals('ssh-ed25519'));
      final pubBlob = base64.decode(pubParts[1]);
      // OpenSSH public key blob: uint32(11) + "ssh-ed25519" + uint32(32) + 32-byte pubkey
      expect(pubBlob.length, equals(4 + 11 + 4 + 32));
      final pubFromPubFile = Uint8List.fromList(pubBlob.sublist(19, 51));

      // Parse OpenSSH private key PEM body
      final privText = File(pair.privateKeyPath).readAsStringSync();
      final pemLines = privText
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty && !l.startsWith('-----'))
          .join();
      final privBlob = base64.decode(pemLines);
      final magic = utf8.encode('openssh-key-v1\x00');
      expect(privBlob.sublist(0, magic.length), equals(magic));

      // Locate 64-byte priv64 (32-byte seed + 32-byte pub) inside private key body:
      // pubFromPubFile appears in outer pubBlob, inner pubkey, and second half of priv64.
      int lastPubIdx = -1;
      for (int i = privBlob.length - 32; i >= 0; i--) {
        bool match = true;
        for (int j = 0; j < 32; j++) {
          if (privBlob[i + j] != pubFromPubFile[j]) {
            match = false;
            break;
          }
        }
        if (match) {
          lastPubIdx = i;
          break;
        }
      }
      expect(lastPubIdx, greaterThanOrEqualTo(32));
      final seedFromPrivFile = Uint8List.fromList(
        privBlob.sublist(lastPubIdx - 32, lastPubIdx),
      );
      expect(
        GitSshService.deriveEd25519PublicKeyFromSeed(seedFromPrivFile),
        equals(pubFromPubFile),
      );

      // If OpenSSH ssh-keygen is present on the test host, verify real signature round-trip.
      final sshKeygenExe = Platform.isWindows
          ? r'C:\Windows\System32\OpenSSH\ssh-keygen.exe'
          : 'ssh-keygen';
      final hasSshKeygen = Platform.isWindows
          ? File(sshKeygenExe).existsSync()
          : (await Process.run('which', [sshKeygenExe])).exitCode == 0;
      if (hasSshKeygen) {
        if (Platform.isWindows) {
          final winPath = pair.privateKeyPath.replaceAll('/', '\\');
          final username = Platform.environment['USERNAME'] ?? '';
          if (username.isNotEmpty) {
            await Process.run('icacls', [
              winPath,
              '/inheritance:r',
              '/grant:r',
              '$username:F',
            ]);
            await Process.run('icacls', [winPath, '/remove', 'CodexSandboxUsers']);
          }
        }
        final msgFile = File('${tempRoot.path}/msg.txt');
        await msgFile.writeAsString('termode-ed25519-verify');
        final allowedSigners = File('${tempRoot.path}/allowed_signers');
        await allowedSigners.writeAsString('verify@termode.dev $pubLine\n');

        final signRes = await Process.run(sshKeygenExe, [
          '-Y',
          'sign',
          '-f',
          pair.privateKeyPath,
          '-n',
          'file',
          msgFile.path,
        ]);
        expect(signRes.exitCode, equals(0), reason: '${signRes.stdout}\n${signRes.stderr}');

        // Feed msgFile bytes to stdin for ssh-keygen -Y verify
        final verifyProc = await Process.start(sshKeygenExe, [
          '-Y',
          'verify',
          '-f',
          allowedSigners.path,
          '-I',
          'verify@termode.dev',
          '-n',
          'file',
          '-s',
          '${msgFile.path}.sig',
        ]);
        verifyProc.stdin.add(await msgFile.readAsBytes());
        await verifyProc.stdin.close();
        final vOut = await utf8.decodeStream(verifyProc.stdout);
        final vErr = await utf8.decodeStream(verifyProc.stderr);
        final vCode = await verifyProc.exitCode;
        expect(vCode, equals(0), reason: 'OpenSSH verify failed: $vOut\n$vErr');
      }
    });
  });
}
