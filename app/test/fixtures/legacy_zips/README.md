# Zips made by the real old exporter

`exporter_sept_release_v1.zip` was produced by running the actual
`BackupExportService.exportLocalBackupAsZip` from commit `b0455d1` (the
September release, 1.0.0+3; the exporter is unchanged since 2026-06-24, so this
is also the format of every export made by the app until the zip rewrite) against
synthetic data: two customers (one with a Gujarati name), two orders with
photos and a part payment, a measurement with a recording. No manifest, no
`formatVersion`, deflated entries, `images/` and `audios/` folders. Note what
that exporter left out: the recording linked from an *order* (`order-only.wav`).

To make another one: check out an old commit in a worktree, seed data, stub
`FilePicker.platform.saveFile` to capture its `bytes`, and call the real exporter.

Real exports from users (April, June, and 2026-10-28) were also imported into a
scratch database during development, field by field, and all matched; they hold
customer data, so they are not committed.
