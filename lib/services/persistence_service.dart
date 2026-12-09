import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Persists Termode session, tab, and settings state using serialized atomic
/// temp-file writes and automatic `.bak` recovery if the primary state file is
/// ever truncated.
class PersistenceService {
  final File? overrideFile;
  Future<void> _writeQueue = Future<void>.value();

  PersistenceService({this.overrideFile});

  Future<File> _getLocalFile() async {
    final localFile = overrideFile;
    if (localFile != null) {
      return localFile;
    }
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/termode_state.json');
  }

  /// Atomically writes [state] to disk, serializing overlapping writes and
  /// maintaining a `.bak` recovery snapshot.
  Future<void> saveState(Map<String, dynamic> state) {
    final next = _writeQueue.then((_) => _performAtomicSave(state));
    _writeQueue = next.catchError((_) {});
    return next;
  }

  Future<void> _performAtomicSave(Map<String, dynamic> state) async {
    try {
      final file = await _getLocalFile();
      final parent = file.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      final jsonString = jsonEncode(state);

      if (await file.exists()) {
        try {
          final existing = await file.readAsString();
          if (existing.isNotEmpty) {
            await File('${file.path}.bak').writeAsString(existing, flush: true);
          }
        } catch (_) {}
      }

      final tempFile = File('${file.path}.tmp');
      await tempFile.writeAsString(jsonString, flush: true);
      if (await file.exists()) {
        await file.delete();
      }
      await tempFile.rename(file.path);
    } catch (e) {
      debugPrint('PersistenceService save error: $e');
    }
  }

  /// Loads state from the primary JSON file, falling back to `.bak` if corrupt.
  Future<Map<String, dynamic>?> loadState() async {
    try {
      final file = await _getLocalFile();
      if (await file.exists()) {
        try {
          final jsonString = await file.readAsString();
          final decoded = jsonDecode(jsonString);
          if (decoded is Map<String, dynamic>) {
            return decoded;
          }
        } catch (e) {
          debugPrint('PersistenceService primary load corrupt, checking backup: $e');
        }
      }

      final backupFile = File('${file.path}.bak');
      if (await backupFile.exists()) {
        final backupJson = await backupFile.readAsString();
        final decoded = jsonDecode(backupJson);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      }
      return null;
    } catch (e) {
      debugPrint('PersistenceService load error: $e');
      return null;
    }
  }

  Future<void> clearState() async {
    try {
      final file = await _getLocalFile();
      if (await file.exists()) {
        await file.delete();
      }
      final tmpFile = File('${file.path}.tmp');
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
      final bakFile = File('${file.path}.bak');
      if (await bakFile.exists()) {
        await bakFile.delete();
      }
    } catch (e) {
      debugPrint('PersistenceService clear error: $e');
    }
  }
}
