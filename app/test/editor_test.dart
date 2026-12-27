// Gerçek Rust motoruyla uçtan uca: aç, ayarla, kaydet.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:negatif/crop.dart';
import 'package:negatif/editor.dart';
import 'package:negatif/engine.dart';
import 'package:negatif/mask.dart';
import 'package:negatif/presets.dart';
import 'package:negatif/store.dart';

Future<void> settle(Editor e, bool Function() done) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(done(), isTrue, reason: 'zaman aşımı: ${e.error}');
}

/// [act] sonrasında yeni bir kare çizilmesini bekler.
Future<void> redraw(Editor e, void Function() act) async {
  final old = e.histogram;
  act();
  await settle(e, () => e.error != null || !identical(old, e.histogram));
}

Future<File> grey(Directory dir) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawColor(const ui.Color(0xFF808080), ui.BlendMode.src);
  final img = await rec.endRecording().toImage(64, 48);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  return File('${dir.path}/gri-ğüş.png')
    ..writeAsBytesSync(png!.buffer.asUint8List());
}

const _view = ViewSpec(ui.Rect.fromLTWH(0, 0, 64, 48), 64, 48);
const exposure = Control('exposure', '', -5, 5);

/// Histogramdaki kırmızı kanalın ortalaması.
double red(Editor e) {
  var sum = 0, n = 0;
  for (var i = 0; i < 256; i++) {
    sum += i * e.histogram![i];
    n += e.histogram![i];
  }
  return sum / n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late Editor e;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('negatif');
    e = Editor(store: EditStore(Directory('${dir.path}/kayit')));
  });
  tearDown(() async {
    await e.flush();
    e.dispose();
    dir.deleteSync(recursive: true);
  });

  testWidgets('aç, ayarla, sıfırla, kaydet', (t) async {
    await t.runAsync(() async {
      final src = await grey(dir);
      final before = src.readAsBytesSync();
      await e.open(src.path);
      e.setView(_view);
      await settle(e, () => e.histogram != null);
      expect(red(e), closeTo(128, 1));

      // Hızlı sürükleme: son değer kazanmalı.
      for (var v = 0.0; v <= 2; v += 0.05) {
        e.set(exposure, v);
      }
      e.set(exposure, -2);
      await settle(e, () => red(e) < 80);

      final out = '${dir.path}/çıktı.jpg';
      expect(await e.export(out), isTrue);
      expect(File(out).readAsBytesSync().take(2), [0xFF, 0xD8]);

      expect(await e.export(src.path), isFalse);
      expect(src.readAsBytesSync(), before, reason: 'orijinal değişmemeli');

      e.resetAll();
      await settle(e, () => (red(e) - 128).abs() < 1);
    });
  });

  testWidgets('bozuk dosya hata verir, açık fotoğraf korunur', (t) async {
    await t.runAsync(() async {
      await e.open((await grey(dir)).path);
      final photo = e.photo;
      final bad = File('${dir.path}/x.nef')..writeAsStringSync('bozuk');
      await e.open(bad.path);
      expect(e.error, contains('RAW açılamadı'));
      expect(e.photo, same(photo));
    });
  });

  testWidgets('ayarlar kaydedilir, dosya taşınsa da geri gelir', (t) async {
    await t.runAsync(() async {
      final src = await grey(dir);
      await e.open(src.path);
      e.set(exposure, 1.5);
      e.set(const Control('sat', '', -100, 100, index: 5), -40);
      e.setCurve('rgb', [
        [0, 0],
        [0.5, 0.6],
        [1, 1],
      ]);
      e.setCrop(const ui.Rect.fromLTWH(0.25, 0.25, 0.5, 0.5));
      await e.flush();
      final saved = e.settings;

      final moved = src.renameSync('${dir.path}/baska-ad.png');
      final again = Editor(store: EditStore(Directory('${dir.path}/kayit')));
      await again.open(moved.path);
      expect(again.settings, saved);
      expect(again.outputSize, const ui.Size(32, 24));
      again.resetAll();
      await again.flush();
      expect(Directory('${dir.path}/kayit').listSync(), isEmpty);
      again.dispose();
    });
  });

  testWidgets('geri al: bir sürükleme tek adımdır', (t) async {
    await t.runAsync(() async {
      await e.open((await grey(dir)).path);
      for (var v = 0.0; v < 1; v += 0.1) {
        e.set(exposure, v);
      }
      e.endGesture();
      e.set(exposure, 2);
      e.endGesture();
      e.undo();
      expect(e.valueOf(exposure), closeTo(0.9, 0.11));
      e.undo();
      expect(e.edited, isFalse);
      expect(e.canUndo, isFalse);
      e.redo();
      e.redo();
      expect(e.valueOf(exposure), 2);
      e.undo();
      e.set(exposure, 3);
      expect(e.canRedo, isFalse);
    });
  });

  testWidgets('döndürme ve çevirme kırpılan bölgeyi korur', (t) async {
    await t.runAsync(() async {
      await e.open((await grey(dir)).path);
      const crop = ui.Rect.fromLTWH(0, 0, 0.5, 0.25);
      e.setCrop(crop);
      e.rotate(clockwise: true);
      expect(e.crop, const ui.Rect.fromLTWH(0.75, 0, 0.25, 0.5));
      expect(e.outputSize, const ui.Size(12, 32));
      e.flip();
      expect(e.crop.left, 0);
      e.flip();
      e.rotate(clockwise: false);
      expect(e.crop, crop);
      expect(e.settings.keys, ['crop']);

      // Açı verip geri alınca çerçeve eski boyuna döner.
      e.set(angle, 20);
      e.set(angle, 40);
      expect(e.crop.width, lessThan(crop.width));
      e.set(angle, 0);
      expect(e.crop, crop);
    });
  });

  test('kırpma çerçevesi fotoğrafın dışına çıkmaz', () {
    const frame = ui.Size(600, 400);
    for (final deg in [0.0, 12.0, -30.0]) {
      for (final aspect in [null, 1.0, 1.5]) {
        for (final x in [-1, 0, 1]) {
          for (final y in [-1, 0, 1]) {
            for (final d in const [ui.Offset(2, 2), ui.Offset(-2, 1)]) {
              final start = cropWithAspect(fullCrop, frame, deg, aspect ?? 1.2);
              final r = dragCrop(
                start,
                (x: x, y: y),
                d,
                frame: frame,
                angle: deg,
                aspect: aspect,
              );
              final fit = fitCrop(frame, deg, r);
              expect(fit.width, closeTo(r.width, 1e-5));
              expect(r.width, greaterThan(0.01));
              expect(r.height, greaterThan(0.01));
              if (aspect != null) {
                expect(
                  r.width * frame.width / (r.height * frame.height),
                  closeTo(aspect, 1e-3),
                );
              }
            }
          }
        }
      }
    }
  });

  testWidgets('görünüm ve kopyalama kırpmayı ve pozlamayı korur', (t) async {
    await t.runAsync(() async {
      await e.open((await grey(dir)).path);
      e.set(exposure, 1);
      e.set(const Control('grain', '', 0, 100), 40);
      const crop = ui.Rect.fromLTWH(0, 0, 0.5, 0.5);
      e.setCrop(crop);
      e.applyPreset(builtInPresets.first.settings);
      expect(e.valueOf(exposure), 1);
      expect(e.crop, crop);
      expect(e.settings.containsKey('grain'), isFalse);
      expect(e.settings['vibrance'], 35.0);

      e.copySettings();
      e.resetAll();
      e.setCrop(const ui.Rect.fromLTWH(0.5, 0.5, 0.5, 0.5));
      e.pasteSettings();
      expect(e.crop.left, 0.5);
      expect(e.valueOf(exposure), 1);
      expect(e.settings['vibrance'], 35.0);
      e.undo();
      expect(e.settings.keys, ['crop']);

      e.setGrade(2, 40, 30);
      expect(e.settings['gradeHue'], [0, 0, 40, 0]);
      expect(e.settings['gradeSat'], [0, 0, 30, 0]);
      e.undo();
      expect(e.settings.keys, ['crop']);
    });
  });

  testWidgets('hazır görünümlerin hepsi motorda çalışır', (t) async {
    await t.runAsync(() async {
      await e.open((await grey(dir)).path);
      await redraw(e, () => e.setView(_view));
      for (final v in builtInPresets) {
        await redraw(e, () => e.applyPreset(v.settings));
        expect(e.error, isNull, reason: v.name);
      }
    });
  });

  test('kullanıcı görünümleri saklanır', () async {
    final a = PresetStore(dir);
    await a.add('Benim', {'contrast': 10.0});
    await a.add('Diğer', {'grain': 5.0});
    await a.add('Benim', {'contrast': 20.0});
    final b = PresetStore(dir);
    await b.load();
    expect([for (final v in b.items) v.name], ['Diğer', 'Benim']);
    expect(b.items.last.settings, {'contrast': 20.0});
    await b.remove('Benim');
    final c = PresetStore(dir);
    await c.load();
    expect(c.items, hasLength(1));
  });

  test(
    'maske döndürülmüş ve kırpılmış fotoğrafta boyanan yere oturur',
    () async {
      await e.open((await grey(dir)).path);
      e
        ..rotate(clockwise: true)
        ..flip()
        ..setCrop(const ui.Rect.fromLTWH(0.1, 0.2, 0.8, 0.7))
        ..endGesture();
      final map = e.sourceMap;
      const p = ui.Offset(7, 11);
      expect((map.toOutput(map.toSource(p)) - p).distance, lessThan(1e-6));

      e
        ..masking = true
        ..addMask('brush')
        ..setBrush(size: 40, feather: 0)
        ..beginStroke(const ui.Offset(10, 10))
        ..extendStroke(const ui.Offset(10, 11))
        ..extendStroke(const ui.Offset(10, 25))
        ..endStroke();
      const pozlama = Control('exposure', '', -5, 5, mask: true);
      expect(e.shownMask, 0);
      e
        ..set(pozlama, -5)
        ..endGesture();
      expect(e.shownMask, null, reason: 'etki varken kırmızı örtü kalkar');
      final s = e.outputSize;
      final f = await e.photo!.render(
        e.settings,
        ViewSpec(ui.Offset.zero & s, s.width.round(), s.height.round()),
      );
      int at(int x, int y) => f.pixels[(y * s.width.round() + x) * 4];
      expect(at(10, 20), lessThan(40));
      expect(at(10, 10), lessThan(40));
      expect(at(25, 20), closeTo(128, 2));
      expect(at(10, 32), closeTo(128, 2));

      // Bir darbe tek geri alma adımıdır.
      e
        ..undo()
        ..undo();
      expect(e.mask, {'kind': 'brush'});
      e.undo();
      expect(e.masks, isEmpty);
      expect(e.maskIndex, null);
      e
        ..redo()
        ..redo();
      expect((e.mask!['strokes'] as List).length, 1);

      // Maskeler kopyalanmaz, yapıştırınca kaybolmaz.
      e.copySettings();
      expect(e.withCopied({}).containsKey('masks'), false);
      e.pasteSettings();
      expect(e.masks.length, 1);
    },
  );

  test('şekil maskelerinin tutamaçları çekilen yere gider', () async {
    await e.open((await grey(dir)).path);
    e
      ..rotate(clockwise: true)
      ..masking = true;
    for (final kind in ['linear', 'radial']) {
      e.addMask(kind);
      for (var i = 0; i < 3; i++) {
        final to = ui.Offset(12.0 + i * 5, 30.0 - i * 3);
        e.changeMask(dragHandle(e.mask!, e.sourceMap, i, to));
        final h = maskHandles(e.mask!, e.sourceMap)[i];
        expect((h - to).distance, lessThan(1e-6), reason: '$kind $i');
      }
    }
    expect(e.masks.length, 2);
    e.removeMask(0);
    expect(maskName(e.masks, 0), 'Daire 1');
  });

  test('lens seçimi yalnızca aynı lense uygulanır', () async {
    await e.open((await grey(dir)).path);
    expect(await e.photo!.lenses(), isEmpty);
    expect(e.lensName, null);
    e.setLens(true, pick: 'Nikon|Nikon AF Nikkor 50mm f/1.8D');
    expect(e.lensName, 'Nikon AF Nikkor 50mm f/1.8D');
    e.settings = {
      'lens': true,
      'lensPick': ['başka lens', 'Nikon|X'],
      'perspectiveY': 40.0,
    };
    expect(e.lensName, null);
    e.copySettings();
    expect(e.withCopied({}).keys, ['lens', 'lensPick']);
    await e.photo!.render(e.settings, _view);
  });

  testWidgets('leke silme: kapat, kaynağı değiştir, geri getir', (t) async {
    await t.runAsync(() async {
      // Gri zeminde siyah nokta.
      final rec = ui.PictureRecorder();
      ui.Canvas(rec)
        ..drawColor(const ui.Color(0xFF808080), ui.BlendMode.src)
        ..drawCircle(const ui.Offset(150, 100), 6, ui.Paint());
      final img = await rec.endRecording().toImage(300, 200);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      final f = File('${dir.path}/leke.png')
        ..writeAsBytesSync(png!.buffer.asUint8List());
      await e.open(f.path);
      int dark() =>
          [for (var i = 0; i < 100; i++) e.histogram![i]]
              .reduce((a, b) => a + b);
      await redraw(
        e,
        () => e.setView(
          const ViewSpec(ui.Rect.fromLTWH(0, 0, 300, 200), 300, 200),
        ),
      );
      expect(dark(), greaterThan(80));
      e
        ..setLens(true)
        ..set(lensManual[2], 40) // perspektif: konumlar yine tutmalı
        ..healing = true
        ..healSize = 60;
      expect(e.healRadius, greaterThan(7));
      final at = e.photo!.locate(e.settings, const [
        ui.Offset(0.5, 0.5),
      ], toSource: false).single;
      await redraw(
        e,
        () => e
          ..beginHeal(at)
          ..endHeal(),
      );
      await settle(
        e,
        () => dark() == 0 && e.healMarks.$1.single.source.isNotEmpty,
      );
      expect(e.healIndex, 0);
      final (marks, radii) = e.healMarks;
      expect((marks.single.path.single - at).distance, lessThan(0.1));
      expect(radii.single, closeTo(e.healRadius, 0.5));

      final from = marks.single.source.single;
      await redraw(e, () {
        e.grabHeal(from);
        for (var i = 1; i <= 5; i++) {
          e.dragHeal(from + ui.Offset(i * 2, 0), source: true);
        }
        e.endGesture();
      });
      expect((e.healMarks.$1.single.source.single - from).dx, closeTo(10, 0.5));
      e.undo();
      expect(e.heal!['source'], isNull);
      e.redo();
      e.autoHeal();
      expect(e.heal!['source'], isNull);

      // Kopyalanmaz; geri getirilince leke döner.
      e.copySettings();
      expect(e.withCopied(const {})['heals'], isNull);
      await redraw(e, e.removeHeal);
      await settle(e, () => dark() > 80);
      expect(e.settings.containsKey('heals'), isFalse);
    });
  });

  testWidgets('gökyüzü bulunur, olmayan kişi için maske eklenmez', (t) async {
    await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      ui.Canvas(rec)
        ..drawColor(const ui.Color(0xFF4A7A30), ui.BlendMode.src)
        ..drawRect(
          const ui.Rect.fromLTWH(0, 0, 600, 220),
          ui.Paint()
            ..shader = ui.Gradient.linear(
              ui.Offset.zero,
              const ui.Offset(0, 220),
              const [ui.Color(0xFF4682D7), ui.Color(0xFFB4D2F5)],
            ),
        );
      final img = await rec.endRecording().toImage(600, 400);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      final f = File('${dir.path}/gok.png')
        ..writeAsBytesSync(png!.buffer.asUint8List());
      await e.open(f.path);
      e.masking = true;
      final adding = e.addMask('sky');
      expect(e.busy, 'Gökyüzü aranıyor…');
      await adding;
      expect(e.busy, isNull);
      expect(e.mask, {'kind': 'sky'});
      expect(e.tool, MaskTool.shape);
      expect(maskName(e.masks, 0), 'Gökyüzü 1');

      await e.addMask('person');
      expect(e.masks, hasLength(1));
      expect(e.error, 'Bu fotoğrafta kişi bulunamadı.');
      e.clearError();
    });
  });
}
