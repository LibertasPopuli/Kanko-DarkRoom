// Galeri: yıldız, süzme, toplu işlem ve toplu kayıt; gerçek motorla.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:negatif/editor.dart';
import 'package:negatif/engine.dart';
import 'package:negatif/library.dart';
import 'package:negatif/store.dart';

Future<void> until(bool Function() done, String what) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(done(), isTrue, reason: 'zaman aşımı: $what');
}

Future<void> photo(String path, int grey) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec)
      .drawColor(ui.Color.fromARGB(255, grey, grey, grey), ui.BlendMode.src);
  final img = await rec.endRecording().toImage(64, 48);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  File(path).writeAsBytesSync(png!.buffer.asUint8List());
}

/// JPEG'in ortasındaki parlaklık.
Future<int> brightness(String path) async {
  final codec = await ui.instantiateImageCodec(File(path).readAsBytesSync());
  final img = (await codec.getNextFrame()).image;
  final px = (await img.toByteData())!;
  return px.getUint8((img.height ~/ 2 * img.width + img.width ~/ 2) * 4);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir, photos;
  late EditStore store;
  late Library lib;
  Library create() => Library(store, cache: Directory('${dir.path}/önbellek'));

  setUp(() {
    dir = Directory.systemTemp.createTempSync('negatif');
    photos = Directory('${dir.path}/foto ğüş')..createSync();
    store = EditStore(Directory('${dir.path}/kayit'));
    lib = create();
  });
  tearDown(() {
    lib.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> open(Library l) async {
    for (final (i, name) in ['b.png', 'A.png', 'c.PNG'].indexed) {
      final f = '${photos.path}/$name';
      if (!File(f).existsSync()) await photo(f, 100 + i * 20);
    }
    File('${photos.path}/not.txt').writeAsStringSync('fotoğraf değil');
    File('${photos.path}/._b.png').writeAsStringSync('macOS çöpü');
    await l.openFolder(photos.path);
    await until(
      () => l.visible.every((e) => e.thumb != null || e.failed),
      'küçük resimler',
    );
  }

  testWidgets('klasörü listeler, yıldızlar süzülür ve kalıcıdır', (t) async {
    await t.runAsync(() async {
      await open(lib);
      expect(lib.visible.map((e) => e.name), ['A.png', 'b.png', 'c.PNG']);
      expect(lib.visible.every((e) => e.thumb!.existsSync()), isTrue);

      final [a, b, c] = lib.visible;
      await lib.rate([a], 4);
      await lib.rate([b], 2);
      await lib.rate([c], -1);
      expect(lib.visible, [a, b]);
      lib.minRating = 3;
      expect(lib.visible, [a]);
      lib.minRating = -1;
      expect(lib.visible, [c]);
      lib.minRating = 0;
      expect(lib.neighbour(a.path, 1), b);
      expect(lib.neighbour(b.path, 1), isNull);
      expect(lib.neighbour(c.path, -1), b);

      final again = create();
      await open(again);
      expect(again.visible.map((e) => e.rating), [4, 2]);
      again.dispose();
    });
  });

  testWidgets('yıldız ile ayar birbirini ezmez', (t) async {
    await t.runAsync(() async {
      await open(lib);
      final e = lib.visible.first;
      final editor = Editor(store: store, onLeave: lib.updateThumb);
      await editor.open(e.path);
      final before = await brightness(e.thumb!.path);
      editor.set(const Control('exposure', '', -5, 5), 1.5);
      await lib.rate([e], 5);
      await editor.leave();
      final r = await store.load(e.key!);
      expect((r.rating, r.settings['exposure']), (5, 1.5));
      expect(e.edited, isTrue);
      expect(await brightness(e.thumb!.path), greaterThan(before + 20));

      // Galeriden yapılan değişiklik açık fotoğrafa da yansır, geri alınabilir.
      await lib.apply([e], (old) => {...old, 'contrast': 10.0});
      expect(editor.settings, {'exposure': 1.5, 'contrast': 10.0});
      editor.undo();
      expect(editor.settings, {'exposure': 1.5});
      await editor.flush();
      expect((await store.load(e.key!)).rating, 5);
      editor.dispose();
    });
  });

  testWidgets('toplu uygula, geri al ve toplu kaydet', (t) async {
    await t.runAsync(() async {
      await open(lib);
      final list = lib.visible.toList();
      final undo = await lib.apply(list, (_) => {'exposure': 1.0});
      await until(
        () => list.every((e) => !e.stale && e.version > 1),
        'yeni resimler',
      );
      expect(await brightness(list[0].thumb!.path), greaterThan(140));

      final out = Directory('${dir.path}/çıktı')..createSync();
      File('${photos.path}/bozuk.nef').writeAsStringSync('bozuk');
      await lib.refresh();
      const options = ExportOptions(maxEdge: 32);
      for (final n in [3, 6]) {
        final r = await lib.exportAll(lib.visible, out.path, options);
        expect(r.saved, 3);
        expect(r.failed, ['bozuk.nef']);
        // İkinci sefer eskilerin üzerine yazmamalı.
        expect(out.listSync(), hasLength(n));
      }
      expect(await brightness('${out.path}/A-darkroom.jpg'), greaterThan(140));
      expect(lib.progress, isNull);

      await lib.undo(undo);
      expect(lib.visible.any((e) => e.edited), isFalse);
    });
  });

  testWidgets('seçim: tek, aralık, ekleme', (t) async {
    await t.runAsync(() async {
      await open(lib);
      final [a, b, c] = lib.visible;
      lib.select(a);
      lib.select(c, range: true);
      expect(lib.selected, {a, b, c});
      lib.select(b, toggle: true);
      expect(lib.selected, {a, c});
      lib.select(b);
      expect(lib.selected, {b});
      expect(lib.moveSelection(1), c);
      expect(lib.moveSelection(1), c);
      expect(lib.selected, {c});
    });
  });
}
