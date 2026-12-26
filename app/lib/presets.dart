import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'engine.dart';

typedef Preset = ({String name, Settings settings});

const _curveFade = {
  'rgb': [
    [0.0, 0.06],
    [0.25, 0.23],
    [0.75, 0.78],
    [1.0, 0.97],
  ],
};

const List<Preset> builtInPresets = [
  (
    name: 'Canlı',
    settings: {'contrast': 12.0, 'vibrance': 35.0, 'clarity': 15.0},
  ),
  (
    name: 'Yumuşak portre',
    settings: {
      'highlights': -25.0,
      'shadows': 20.0,
      'texture': -30.0,
      'clarity': -12.0,
      'vibrance': 10.0,
      'gradeHue': [0.0, 0.0, 35.0, 0.0],
      'gradeSat': [0.0, 0.0, 12.0, 0.0],
    },
  ),
  (
    name: 'Sinematik',
    settings: {
      'contrast': 15.0,
      'highlights': -30.0,
      'shadows': 15.0,
      'saturation': -12.0,
      'gradeHue': [200.0, 0.0, 35.0, 0.0],
      'gradeSat': [38.0, 0.0, 32.0, 0.0],
      'vignette': -20.0,
    },
  ),
  (
    name: 'Film',
    settings: {
      'curve': _curveFade,
      'saturation': -8.0,
      'gradeHue': [170.0, 0.0, 45.0, 0.0],
      'gradeSat': [14.0, 0.0, 16.0, 0.0],
      'grain': 30.0,
    },
  ),
  (
    name: 'Manzara',
    settings: {
      'highlights': -40.0,
      'shadows': 30.0,
      'clarity': 25.0,
      'dehaze': 18.0,
      'vibrance': 25.0,
    },
  ),
  (
    name: 'Siyah beyaz',
    settings: {'saturation': -100.0, 'contrast': 15.0, 'clarity': 12.0},
  ),
  (
    name: 'Sert siyah beyaz',
    settings: {
      'saturation': -100.0,
      'contrast': 45.0,
      'clarity': 40.0,
      'blacks': -20.0,
      'grain': 35.0,
      'vignette': -30.0,
    },
  ),
];

/// Kullanıcının kaydettiği görünümler; uygulamanın veri klasöründe tek dosya.
class PresetStore extends ChangeNotifier {
  PresetStore([this._dir]);
  Directory? _dir;
  List<Preset> items = const [];
  Future<void> _last = Future.value();

  Future<File> _file() async {
    final dir = _dir ??= await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'presets.json'));
  }

  Future<void> load() async {
    final f = await _file();
    if (!await f.exists()) return;
    try {
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      items = [
        for (final e in j['presets'] as List)
          (
            name: e['name'] as String,
            settings: Map<String, Object>.from(e['settings'] as Map),
          ),
      ];
      notifyListeners();
    } catch (e) {
      // Üzerine yazıp kullanıcının görünümlerini yok etme; kenara al.
      debugPrint('Hazır görünümler okunamadı: $e');
      await f.rename('${f.path}.bozuk');
    }
  }

  Future<void> add(String name, Settings settings) => _save([
    for (final e in items)
      if (e.name != name) e,
    (name: name, settings: settings),
  ]);

  Future<void> remove(String name) => _save([
    for (final e in items)
      if (e.name != name) e,
  ]);

  Future<void> _save(List<Preset> next) {
    items = next;
    notifyListeners();
    // Yazmalar sıraya girer; yarıda kesilen yazma eski dosyayı bozmaz.
    return _last = _last.catchError((_) {}).then((_) async {
      final f = await _file();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'version': 1,
          'presets': [
            for (final e in next) {'name': e.name, 'settings': e.settings},
          ],
        }),
        flush: true,
      );
      await tmp.rename(f.path);
    });
  }
}
