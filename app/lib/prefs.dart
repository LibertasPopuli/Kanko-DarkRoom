import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'engine.dart';
import 'store.dart';

/// Oturumlar arasında hatırlanan tercihler.
class Prefs {
  String? lastFolder;
  ExportOptions export = const ExportOptions();

  static Future<File> _file() async =>
      File(p.join((await getApplicationSupportDirectory()).path, 'prefs.json'));

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      lastFolder = j['lastFolder'] as String?;
      if (j['export'] case final Map<String, dynamic> e) {
        export = ExportOptions.fromJson(e);
      }
    } catch (e) {
      debugPrint('Tercihler okunamadı: $e');
    }
  }

  Future<void> save() async {
    try {
      final f = await _file();
      await f.parent.create(recursive: true);
      await writeAtomic(
        f,
        jsonEncode({'lastFolder': lastFolder, 'export': export}),
      );
    } catch (e) {
      debugPrint('Tercihler yazılamadı: $e');
    }
  }
}
