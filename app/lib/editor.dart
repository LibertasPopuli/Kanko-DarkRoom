import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'engine.dart';

/// Bir kaydırıcının tanımı. [key], motordaki Settings alanının adıdır.
class Control {
  const Control(this.key, this.label, this.min, this.max, {this.digits = 0});
  final String key, label;
  final double min, max;
  final int digits;
}

const temp = Control('temp', 'Sıcaklık', 2000, 15000);
const tint = Control('tint', 'Ton', -150, 150);

const sections = <String, List<Control>>{
  'Beyaz dengesi': [temp, tint],
  'Işık': [
    Control('exposure', 'Pozlama', -5, 5, digits: 2),
    Control('contrast', 'Kontrast', -100, 100),
    Control('highlights', 'Açık bölgeler', -100, 100),
    Control('shadows', 'Gölgeler', -100, 100),
    Control('whites', 'Beyazlar', -100, 100),
    Control('blacks', 'Siyahlar', -100, 100),
  ],
  'Renk': [
    Control('vibrance', 'Canlılık', -100, 100),
    Control('saturation', 'Doygunluk', -100, 100),
  ],
};

/// Açık fotoğraf, ayarları ve önizlemesi.
class Editor extends ChangeNotifier {
  Photo? photo;
  Settings settings = {};
  ui.Image? image;
  Uint32List? histogram;
  Duration? frameTime;
  String? error;

  /// Kullanıcıya gösterilecek uzun iş; varken yeni iş başlatılmaz.
  String? busy;
  bool _showOriginal = false;
  bool _dirty = false;
  bool _rendering = false;
  bool _disposed = false;

  bool get edited => settings.isNotEmpty;
  bool get showOriginal => _showOriginal;
  set showOriginal(bool v) {
    if (v == _showOriginal) return;
    _showOriginal = v;
    _refresh();
  }

  double defaultOf(Control c) => switch (c.key) {
    'temp' => photo?.info.temp ?? 6500,
    'tint' => photo?.info.tint ?? 0,
    _ => 0,
  };
  double valueOf(Control c) => settings[c.key] ?? defaultOf(c);

  void set(Control c, double v) {
    settings = {...settings, c.key: v};
    _refresh();
  }

  void reset(Control c) {
    settings = {...settings}..remove(c.key);
    _refresh();
  }

  void resetAll() {
    settings = {};
    _refresh();
  }

  Future<void> open(String path) => _task('Fotoğraf açılıyor…', () async {
    final next = await Photo.open(path);
    final old = photo;
    photo = next;
    settings = {};
    image?.dispose();
    image = null;
    histogram = null;
    unawaited(old?.close());
    _refresh();
  });

  Future<bool> export(String path) => _task(
    'Tam çözünürlükte kaydediliyor…',
    () => photo!.exportJpeg(settings, path),
  );

  void clearError() => error = null;

  Future<bool> _task(String label, Future<void> Function() job) async {
    if (busy != null) return false;
    busy = label;
    error = null;
    notifyListeners();
    try {
      await job();
    } catch (e) {
      error = '$e';
    }
    busy = null;
    if (!_disposed) notifyListeners();
    return error == null;
  }

  void _refresh() {
    _dirty = true;
    notifyListeners();
    if (!_rendering) unawaited(_loop());
  }

  /// Aynı anda tek kare işlenir; bu sırada gelen değişikliklerden yalnızca
  /// sonuncusu çizilir. Kaydırıcı hızlı oynatılınca kuyruk birikmez.
  Future<void> _loop() async {
    _rendering = true;
    while (_dirty && !_disposed && photo != null) {
      _dirty = false;
      final p = photo!;
      final watch = Stopwatch()..start();
      try {
        final f = await p.render(_showOriginal ? const {} : settings);
        final next = await _decode(f.pixels, p.info);
        if (_disposed || photo != p) {
          next.dispose();
          continue;
        }
        image?.dispose();
        image = next;
        histogram = f.histogram;
        frameTime = watch.elapsed;
      } catch (e) {
        // Fotoğraf bu arada değiştiyse eski kareye ait hata önemsizdir.
        if (photo == p) error = '$e';
      }
      if (!_disposed) notifyListeners();
    }
    _rendering = false;
  }

  static Future<ui.Image> _decode(Uint8List px, PhotoInfo i) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      px,
      i.previewWidth,
      i.previewHeight,
      ui.PixelFormat.rgba8888,
      c.complete,
    );
    return c.future;
  }

  @override
  void dispose() {
    _disposed = true;
    image?.dispose();
    unawaited(photo?.close());
    super.dispose();
  }
}
