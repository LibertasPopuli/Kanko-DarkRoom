import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'engine.dart';

/// Düzenleme ayarlarını uygulamanın veri klasöründe saklar.
///
/// Anahtar dosyanın yolu değil içeriğidir: fotoğraf taşınsa veya adı değişse de
/// ayarları bulunur, fotoğraf klasörlerine hiçbir şey yazılmaz.
class EditStore {
  EditStore([this._dir]);
  Directory? _dir;

  static const _version = 1;
  static const _sample = 256 * 1024;

  Future<File> _file(String key) async {
    final dir = _dir ??= Directory(
      p.join((await getApplicationSupportDirectory()).path, 'edits'),
    );
    await dir.create(recursive: true);
    return File(p.join(dir.path, '$key.json'));
  }

  /// Boyut ile baş ve sondaki parçaların özeti; büyük RAW'ı baştan sona okumaz.
  static Future<String> fingerprint(String path) async {
    final f = await File(path).open();
    try {
      final len = await f.length();
      final head = await f.read(_sample);
      await f.setPosition(len > _sample ? len - _sample : 0);
      final tail = await f.read(_sample);
      return sha256.convert([
        ...utf8.encode('$len:'),
        ...head,
        ...tail,
      ]).toString();
    } finally {
      await f.close();
    }
  }

  Future<Settings> load(String key) async {
    try {
      final f = await _file(key);
      if (!await f.exists()) return {};
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return Map<String, Object>.from(j['settings'] as Map);
    } catch (e) {
      // Bozuk kayıt fotoğrafın açılmasını engellemesin.
      debugPrint('Ayarlar okunamadı: $e');
      return {};
    }
  }

  Future<void> save(String key, String photo, Settings settings) async {
    final f = await _file(key);
    if (settings.isEmpty) {
      if (await f.exists()) await f.delete();
      return;
    }
    // Yarıda kesilirse eski kayıt bozulmasın diye önce yanına yaz.
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'version': _version,
        'photo': p.basename(photo),
        'settings': settings,
      }),
      flush: true,
    );
    await tmp.rename(f.path);
  }
}
