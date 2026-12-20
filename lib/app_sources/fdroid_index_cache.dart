import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart';
import 'package:obtainium/core/logging/app_logger.dart';

typedef FdroidIndexRequest =
    Future<Response> Function(String url, Map<String, String> headers);

class FdroidIndexCache {
  final Future<Directory> Function() cacheDirProvider;

  FdroidIndexCache(this.cacheDirProvider);

  Future<Response> fetch(String url, FdroidIndexRequest request) async {
    Directory? dir;
    try {
      dir = await cacheDirProvider();
    } catch (_) {}
    if (dir == null) return request(url, const {});

    final key = sha256.convert(utf8.encode(url)).toString();
    final bodyFile = File('${dir.path}/$key.body');
    final metaFile = File('${dir.path}/$key.meta');
    final meta = _readMeta(metaFile);
    final headers = <String, String>{};
    if (meta.etag != null) headers['If-None-Match'] = meta.etag!;
    if (meta.lastModified != null) {
      headers['If-Modified-Since'] = meta.lastModified!;
    }

    final res = await request(url, headers);
    if (res.statusCode == 304) {
      if (bodyFile.existsSync()) {
        try {
          final bytes = await bodyFile.readAsBytes();
          // A body that is not UTF-8 throws here, and is fetched afresh,
          // rather than when the source reads it.
          utf8.decode(bytes);
          _writeMeta(metaFile, res.headers);
          // A 304 carries no Content-Type, and http treats a body without one
          // as Latin-1, which an index in any other script cannot pass.
          // Indexes are UTF-8.
          return Response.bytes(
            bytes,
            200,
            request: res.request ?? Request('GET', Uri.parse(url)),
            headers: {
              ...res.headers,
              'content-type': 'application/octet-stream; charset=utf-8',
            },
          );
        } catch (e) {
          AppLogger.warn('Failed to read cached F-Droid index: $e');
          return request(url, const {});
        }
      }
      return request(url, const {});
    }

    if (res.statusCode == 200) {
      try {
        final etag = res.headers['etag'];
        final lastModified = res.headers['last-modified'];
        if ((etag == null || etag.isEmpty) &&
            (lastModified == null || lastModified.isEmpty)) {
          if (bodyFile.existsSync()) bodyFile.deleteSync();
          if (metaFile.existsSync()) metaFile.deleteSync();
        } else {
          await _writeBody(bodyFile, res.bodyBytes);
          _writeMeta(metaFile, res.headers);
        }
      } catch (e) {
        AppLogger.warn('Failed to cache F-Droid index: $e');
      }
    }
    return res;
  }

  static int _tmpCounter = 0;

  /// Parallel update checks of apps from one repo fetch the same index, so a
  /// body must never be visible half-written to a reader serving a 304: write
  /// it beside the target and rename it over, which replaces it atomically.
  Future<void> _writeBody(File file, List<int> bytes) async {
    final tmp = File(
      '${file.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${_tmpCounter++}.tmp',
    );
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  _IndexMeta _readMeta(File file) {
    if (!file.existsSync()) return const _IndexMeta();
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return const _IndexMeta();
      final etag = decoded['etag'];
      final lastModified = decoded['lastModified'];
      return _IndexMeta(
        etag: etag is String && etag.isNotEmpty ? etag : null,
        lastModified: lastModified is String && lastModified.isNotEmpty
            ? lastModified
            : null,
      );
    } catch (_) {
      return const _IndexMeta();
    }
  }

  void _writeMeta(File file, Map<String, String> headers) {
    final etag = headers['etag'];
    final lastModified = headers['last-modified'];
    if ((etag == null || etag.isEmpty) &&
        (lastModified == null || lastModified.isEmpty)) {
      return;
    }
    try {
      file.writeAsStringSync(
        jsonEncode({'etag': etag, 'lastModified': lastModified}),
      );
    } catch (e) {
      AppLogger.warn('Failed to write F-Droid index metadata: $e');
    }
  }
}

class _IndexMeta {
  final String? etag;
  final String? lastModified;

  const _IndexMeta({this.etag, this.lastModified});
}
