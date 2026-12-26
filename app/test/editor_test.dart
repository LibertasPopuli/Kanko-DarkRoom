// Gerçek Rust motoruyla uçtan uca: aç, ayarla, kaydet.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:negatif/editor.dart';

Future<void> settle(Editor e, bool Function() done) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(done(), isTrue, reason: 'zaman aşımı: ${e.error}');
}

Future<File> grey(Directory dir) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawColor(const ui.Color(0xFF808080), ui.BlendMode.src);
  final img = await rec.endRecording().toImage(64, 48);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  return File('${dir.path}/gri-ğüş.png')
    ..writeAsBytesSync(png!.buffer.asUint8List());
}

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
    e = Editor();
  });
  tearDown(() {
    e.dispose();
    dir.deleteSync(recursive: true);
  });

  testWidgets('aç, ayarla, sıfırla, kaydet', (t) async {
    await t.runAsync(() async {
      final src = await grey(dir);
      final before = src.readAsBytesSync();
      await e.open(src.path);
      await settle(e, () => e.histogram != null);
      expect(red(e), closeTo(128, 1));

      const exposure = Control('exposure', '', -5, 5);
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
}
