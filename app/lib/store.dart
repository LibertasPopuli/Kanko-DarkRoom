import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'engine.dart';

/// Bir fotoğraf hakkında saklananlar. [rating] 0..5; -1 elenmiş demektir.
class EditRecord {
  const EditRecord({this.settings = const {}, this.rating = 0});
  final Settings settings;
  final int rating;
  bool get isEmpty => settings.isEmpty && rating == 0;
}

/// [settings] yalnızca ayarlar değiştirildiyse doludur (yıldız verince boş).
typedef EditChange = ({
  String key,
  EditRecord record,
  Settings? settings,
  Object? source,
});

/// Metni yarıda kesilme riski olmadan yazar: önce yanına, sonra yerine.
Future<void> writeAtomic(File f, String text) async {
  // İkinci bir pencere aynı anda aynı dosyayı yazabilir.
  final tmp = File('${f.path}.$pid.tmp');
  await tmp.writeAsString(text, flush: true);
  await tmp.rename(f.path);
}

/// Ayarları ve yıldızları uygulamanın veri klasöründe saklar.
///
/// Anahtar dosyanın yolu değil içeriğidir: fotoğraf taşınsa veya adı değişse de
/// ayarları bulunur, fotoğraf klasörlerine hiçbir şey yazılmaz.
class EditStore {
  EditStore([this._dir]);
  Directory? _dir;

  static const _version = 1;
  static const _sample = 256 * 1024;

  final _changes = StreamController<EditChange>.broadcast(sync: true);
  Stream<EditChange> get changes => _changes.stream;

  Future<File> _file(String key) async {
    final dir = _dir ??= Directory(
      p.join((await getApplicationSupportDirectory()).path, 'edits'),
    );
    await dir.create(recursive: true);
    return File(p.join(dir.path, '$key.json'));
  }

  /// Boyut ile baş ve sondaki parçaların özeti; büyük RAW'ı baştan sona okumaz.
  static String fingerprint(String path) {
    final f = File(path).openSync();
    try {
      final len = f.lengthSync();
      final head = f.readSync(_sample);
      f.setPositionSync(len > _sample ? len - _sample : 0);
      final tail = f.readSync(_sample);
      return sha256.convert([
        ...utf8.encode('$len:'),
        ...head,
        ...tail,
      ]).toString();
    } finally {
      f.closeSync();
    }
  }

  Future<EditRecord> load(String key) async {
    try {
      final f = await _file(key);
      if (!await f.exists()) return const EditRecord();
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return EditRecord(
        settings: Map<String, Object>.from(j['settings'] as Map),
        rating: j['rating'] as int? ?? 0,
      );
    } catch (e) {
      // Bozuk kayıt fotoğrafın açılmasını engellemesin.
      debugPrint('Ayarlar okunamadı: $e');
      return const EditRecord();
    }
  }

  Future<void> _last = Future.value();

  /// Verilen alanları değiştirir. İşler sıraya girer; ayar ve yıldız
  /// kayıtları birbirini ezmez. [source] değişikliği yapanı tanıtır.
  Future<void> update(
    String key,
    String photo, {
    Settings? settings,
    int? rating,
    Object? source,
  }) => _last = _last.catchError((_) {}).then((_) async {
    final old = await load(key);
    final next = EditRecord(
      settings: settings ?? old.settings,
      rating: rating ?? old.rating,
    );
    final f = await _file(key);
    if (next.isEmpty) {
      if (await f.exists()) await f.delete();
    } else {
      await writeAtomic(
        f,
        jsonEncode({
          'version': _version,
          'photo': p.basename(photo),
          'settings': next.settings,
          if (next.rating != 0) 'rating': next.rating,
        }),
      );
    }
    _changes.add((key: key, record: next, settings: settings, source: source));
  });
}
