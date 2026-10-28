import 'dart:io';

import 'backup_zip_reader.dart';
import 'file_digest.dart';

class PlacementResult {
  final int placed;
  final int identicalSkipped;

  /// Different files that already had the same name; the old copy was kept as
  /// `<name>.replaced` rather than overwritten.
  final int oldCopiesKept;

  const PlacementResult({
    this.placed = 0,
    this.identicalSkipped = 0,
    this.oldCopiesKept = 0,
  });

  PlacementResult plus(PlacementResult o) => PlacementResult(
        placed: placed + o.placed,
        identicalSkipped: identicalSkipped + o.identicalSkipped,
        oldCopiesKept: oldCopiesKept + o.oldCopiesKept,
      );
}

/// The result of the first, purely additive pass.
class PlacementPlan {
  final PlacementResult done;

  /// Staged files whose name is taken by a DIFFERENT local file. They wait
  /// until the data swap has succeeded (see [MediaPlacer.placeClashes]).
  final List<({StagedFile staged, File dest})> clashes;

  const PlacementPlan(this.done, this.clashes);
}

/// Moves verified, staged files into the app's photo and recording folders.
///
/// Two passes, so that a failure before the data swap changes nothing:
///  1. [placeAdditive]: files that are new, or identical to what is already
///     there. Only adds files; safe to do before the swap.
///  2. [placeClashes], after the swap succeeded: a different local file with
///     the same name is renamed to `<name>.replaced` (never deleted) and the
///     zip's file takes its place, because the restored data refers to the zip's
///     file by that name. (Photos and recordings are named with a UUID or a
///     timestamp, so this should essentially never happen.)
///
/// Moves are renames inside the app's storage: no extra space, and a file is
/// either fully in place or not there.
class MediaPlacer {
  MediaPlacer._();

  static Future<PlacementPlan> placeAdditive(
    List<StagedFile> staged, {
    required Directory imagesDir,
    required Directory audioDir,
    void Function(String status)? onProgress,
  }) async {
    await imagesDir.create(recursive: true);
    await audioDir.create(recursive: true);

    var placed = 0, skipped = 0;
    final clashes = <({StagedFile staged, File dest})>[];
    for (var i = 0; i < staged.length; i++) {
      final s = staged[i];
      if (i % 25 == 0) {
        onProgress?.call('Restoring files ${i + 1} of ${staged.length}...');
      }
      final destDir = s.kind.name == 'image' ? imagesDir : audioDir;
      final dest = File('${destDir.path}/${s.name}');

      if (await dest.exists()) {
        final existing = await FileDigest.of(dest);
        if (existing.size == s.digest.size && existing.sha256 == s.digest.sha256) {
          skipped++;
          await _deleteQuietly(s.file);
        } else {
          clashes.add((staged: s, dest: dest));
        }
        continue;
      }
      await _move(s.file, dest);
      placed++;
    }
    return PlacementPlan(
        PlacementResult(placed: placed, identicalSkipped: skipped), clashes);
  }

  static Future<PlacementResult> placeClashes(PlacementPlan plan) async {
    var kept = 0, placed = 0;
    for (final c in plan.clashes) {
      final old = File('${c.dest.path}.replaced');
      if (await old.exists()) await old.delete();
      await c.dest.rename(old.path);
      kept++;
      await _move(c.staged.file, c.dest);
      placed++;
    }
    return PlacementResult(placed: placed, oldCopiesKept: kept);
  }

  static Future<void> _move(File from, File to) async {
    try {
      await from.rename(to.path);
    } on FileSystemException {
      // Different volume: copy then remove.
      await from.copy(to.path);
      await _deleteQuietly(from);
    }
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
