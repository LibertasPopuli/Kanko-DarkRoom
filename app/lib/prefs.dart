import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'engine.dart';
import 'l10n.dart' as l10n;
import 'shortcuts.dart';
import 'store.dart';

/// Oturumlar arasında hatırlanan tercihler.
class Prefs extends ChangeNotifier {
  Prefs([this._dir]);
  Directory? _dir;

  String? lastFolder;
  ExportOptions export = const ExportOptions();
  final shortcuts = KeyMap();

  /// Seçilen dil; null ise sistemin dili.
  String? _language;
  String? get language => _language;
  set language(String? v) {
    _language = l10n.languages.containsKey(v) ? v : null;
    l10n.language = _language ?? l10n.systemLanguage;
    changed();
  }

  bool _strip = false, _histogram = false;

  /// Düzenleyicinin altında klasördeki fotoğraflar görünsün mü?
  bool get strip => _strip;
  set strip(bool v) {
    _strip = v;
    changed();
  }

  bool get histogram => _histogram;
  set histogram(bool v) {
    _histogram = v;
    changed();
  }

  /// Bir tercih değişti: arayüzü yenile ve kaydet.
  void changed() {
    notifyListeners();
    save();
  }

  Future<File> _file() async {
    final dir = _dir ??= await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'prefs.json'));
  }

  /// [installed], kurulum programının seçilen dili bıraktığı dosyadır.
  Future<void> load({File? installed}) async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        lastFolder = j['lastFolder'] as String?;
        if (j['export'] case final Map<String, dynamic> e) {
          export = ExportOptions.fromJson(e);
        }
        // Dil seçeneğinden önceki sürümler yalnızca Türkçeydi.
        final lang = j.containsKey('language') ? j['language'] : 'tr';
        if (l10n.languages.containsKey(lang)) _language = lang as String;
        _strip = j['strip'] == true;
        _histogram = j['histogram'] == true;
        shortcuts.load(j['shortcuts']);
      }
    } catch (e) {
      debugPrint('Tercihler okunamadı: $e');
    }
    try {
      if (installed != null && await installed.exists()) {
        final lang = (await installed.readAsString()).trim();
        if (l10n.languages.containsKey(lang)) _language = lang;
        await save();
        // Bir kez uygulanır; sonra ayarlardan yapılan seçim geçerlidir.
        await installed.delete();
      }
    } catch (e) {
      debugPrint('Kurulum dili okunamadı: $e');
    }
    l10n.language = _language ?? l10n.systemLanguage;
    notifyListeners();
  }

  Future<void> _last = Future.value();

  /// Yazmalar sıraya girer; hepsi aynı geçici dosyayı kullanır.
  Future<void> save() => _last = _last.then((_) async {
    try {
      final f = await _file();
      await f.parent.create(recursive: true);
      await writeAtomic(
        f,
        jsonEncode({
          'lastFolder': lastFolder,
          'export': export,
          'language': _language,
          'strip': _strip,
          'histogram': _histogram,
          'shortcuts': shortcuts,
        }),
      );
    } catch (e) {
      debugPrint('Tercihler yazılamadı: $e');
    }
  });
}
