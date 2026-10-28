# Zip export / import: design

The zip is the user's last-resort copy of everything on the phone: the data
(customers, orders, measurements, settings) plus every photo and recording. It
is what rescues her if Google Drive, the phone and the account all fail, so it
has to be correct, bounded in memory and impossible to use to damage the app.

## Problems found in the first version

| # | Problem | Consequence |
|---|---|---|
| 1 | Export built the whole archive in memory, encoded it (second copy), then copied it again for the save dialog; import read the whole zip and unpacked every file at once | ~3x the zip size in memory. A 270 MB zip needs ~800 MB: an out-of-memory kill is plausible, on the exact path used to rescue data |
| 2 | Import took file names from inside the zip | A crafted zip (`images/../../x`) could write outside the app's folders ("zip slip") |
| 3 | No integrity data | A damaged photo in the zip was accepted silently |
| 4 | Export included audio linked to *measurements* only | Recordings linked to *orders*, and the transcript files next to every recording, were missing from "everything" |
| 5 | Import wrote media straight into the live folders before swapping the data | A bad zip could overwrite good local photos |
| 6 | Export reported success without re-reading what it wrote | A truncated or empty file could be reported as a good backup |
| 7 | Android's save dialog needs the whole zip as bytes | Another full copy in memory |

## Invariants

1. **No change without proof.** Nothing on the phone changes until the whole zip
   has been verified: structure, entry names, sizes, checksums, and the data
   read the way a restore would read it.
2. **Local files are never destroyed.** A file that already exists is skipped
   if identical, or kept as `<name>.replaced` if it differs.
3. **Memory is bounded by one file**, never the zip. Everything streams to or
   from disk. (Exception: the Android save dialog, so zips over 100 MB are
   handed to the share sheet instead.)
4. **Writes stay inside the app.** Only the two media folders and a staging
   folder, and only under a plain file name (no folders, no `..`).
5. **Safe to interrupt at any moment.** Media goes through a staging folder; the
   data swap is one database transaction. A kill leaves old data (and maybe
   harmless extra files). Stale staging is cleaned at the next import.
6. **Export is verified before it is called saved**, and is complete or absent
   (written to a temp name, checked, then used or deleted).
7. **Old zips still import**, including the ones the first version made.

## Zip layout (format 2)

```
stitch_genie_backup.json      the data (same name and content shape as before)
images/<uuid>.jpg             every photo in the app's photo folder
audios/<name>                 every recording, transcript file and any other
                              audio the data points at
manifest.json                 zipFormat, createdAt, appVersion, counts, and for
                              every file above: path, size, sha256
```

Old versions ignore `manifest.json`, so a format-2 zip still opens in an old
app. Zips without a manifest (format 1) are verified by the CRC32 recorded in
the zip itself.

## Import steps

1. **Open** the zip from disk (central directory only). Reject: not a zip,
   no data file, over the size limits (entry count, per-file and total size).
2. **Classify every entry** (`ZipEntryPolicy`): data file, manifest, image,
   audio, or ignored. Anything that is not a plain file name directly inside
   `images/` or `audios/` is ignored and never extracted. Duplicate names are
   rejected as corrupt.
3. **Read the data** and run it through the restore drill (`BackupDrill`):
   must parse, upgrade and have well-formed records.
4. **Safety snapshot** of the current database. If it cannot be made, stop.
5. **Stage**: stream each media entry into `import_staging/`, then verify size
   and checksum (SHA-256 from the manifest, or CRC32 for format 1).
   Any mismatch or a missing listed file: delete staging, change nothing.
6. **Place**: move verified files into the media folders (rename, no extra
   space), applying the collision rule of invariant 2.
7. **Swap the data** in one transaction (`BackupService.restoreBackup`).
8. Delete staging; ask the file picker to drop its cached copy of the zip.

## Export steps

1. Gather: data JSON from one consistent read, every file in the photo folder,
   every file in the recordings folder, plus any referenced file elsewhere
   (older recordings), de-duplicated by name.
2. Stream into `<temp>.partial` (`ZipFileEncoder`), hashing each file; write
   the manifest last.
3. **Verify** the result by opening it again: entry count, sizes, checksums,
   and the data through the restore drill. Failure deletes the file and reports
   an error.
4. Deliver: save dialog for zips up to 100 MB, share sheet above that.
5. Delete the temp file.

## Not covered / known limits

* Disk space is not checked up front (no API without a plugin); running out
  mid-way is caught, staging is deleted and nothing changes.
* The zip is not encrypted. It holds customer names and phone numbers: the user
  must keep it private.

## Result (measured, same 300 MB of photos)

| | Export peak memory | Import peak memory |
|---|---|---|
| First version | +207 MB | +365 MB |
| This design | +43 MB (flat, whatever the size) | |

(Resident memory of the test process, sampled every 25 ms through export,
verification, wipe and import: `test/heavy/zip_memory_test.dart`. The first
version's Android save dialog then needed another full copy on top.)

## Tests

* `test/backup_zip/`: entry-name policy (every zip-slip variant), manifest,
  checksums, and the reader/writer: round trips, a zip made by the first
  version, flipped bytes, truncation, missing or duplicate files, hostile names.
* `test/integration/zip_export_import_test.dart`: export, wipe the phone, import,
  compare byte for byte (photos, recordings linked from measurements and from
  orders, transcript files, old-style recordings); every failure mode leaves
  files and data unchanged; name clashes; stale staging; a tampered export is
  rejected.
* `test/heavy/zip_memory_test.dart` (`--tags heavy`): the memory bound.

## Needs a try on a real phone

The share sheet used for exports over 100 MB, and the system file picker's cache
cleanup after an import, are Android behaviour that tests cannot exercise.
