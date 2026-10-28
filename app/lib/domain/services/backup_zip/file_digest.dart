import 'dart:io';

import 'package:archive/archive.dart' show getCrc32;
import 'package:crypto/crypto.dart' as crypto;

/// Size and checksums of a file, computed by streaming it once, so even a
/// very large file is never held in memory.
class FileDigest {
  final int size;
  final String sha256;
  final int crc32;

  const FileDigest({required this.size, required this.sha256, required this.crc32});

  static Future<FileDigest> of(File file) async {
    final sink = _DigestSink();
    final hasher = crypto.sha256.startChunkedConversion(sink);
    var crc = 0;
    var size = 0;
    await for (final chunk in file.openRead()) {
      hasher.add(chunk);
      crc = getCrc32(chunk, crc);
      size += chunk.length;
    }
    hasher.close();
    return FileDigest(size: size, sha256: sink.value!.toString(), crc32: crc);
  }

  static String sha256OfBytes(List<int> bytes) =>
      crypto.sha256.convert(bytes).toString();
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
