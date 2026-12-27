/// Rust motoruna köprü. Ağır işler ayrı bir isolate'te çalışır; arayüz takılmaz.
@DefaultAsset('package:negatif/engine.dart')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:ffi' as ffi show Size;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;

import 'package:ffi/ffi.dart';

import 'l10n.dart';

@Native<Pointer<Utf8> Function()>(symbol: 'ng_last_error')
external Pointer<Utf8> _lastError();
@Native<Pointer<Void> Function(Pointer<Utf8>)>(symbol: 'ng_open')
external Pointer<Void> _open(Pointer<Utf8> path);
@Native<Void Function(Pointer<Void>)>(symbol: 'ng_close')
external void _close(Pointer<Void> photo);
@Native<Pointer<Utf8> Function(Pointer<Void>)>(symbol: 'ng_info')
external Pointer<Utf8> _info(Pointer<Void> photo);
@Native<Pointer<Utf8> Function(Pointer<Void>)>(symbol: 'ng_lenses')
external Pointer<Utf8> _lenses(Pointer<Void> photo);
@Native<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>(
  symbol: 'ng_heal_sources',
)
external Pointer<Utf8> _healSources(Pointer<Void> photo, Pointer<Utf8> json);
@Native<Double Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>(
  symbol: 'ng_find',
)
external double _find(
  Pointer<Void> photo,
  Pointer<Utf8> json,
  Pointer<Utf8> kind,
);
@Native<
  Bool Function(Pointer<Void>, Pointer<Utf8>, Pointer<Double>, ffi.Size, Bool)
>(symbol: 'ng_locate')
external bool _locate(
  Pointer<Void> photo,
  Pointer<Utf8> json,
  Pointer<Double> points,
  int n,
  bool toSource,
);
@Native<Void Function(Pointer<Utf8>)>(symbol: 'ng_free_string')
external void _freeString(Pointer<Utf8> s);
@Native<
  Bool Function(
    Pointer<Void>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Uint8>,
    ffi.Size,
    Pointer<Uint32>,
  )
>(symbol: 'ng_render')
external bool _render(
  Pointer<Void> photo,
  Pointer<Utf8> json,
  Pointer<Utf8> view,
  Pointer<Uint8> out,
  int len,
  Pointer<Uint32> hist,
);
@Native<
  Bool Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)
>(symbol: 'ng_export_jpeg')
external bool _exportJpeg(
  Pointer<Void> photo,
  Pointer<Utf8> json,
  Pointer<Utf8> path,
  Pointer<Utf8> options,
);

@Native<Void Function(Double, Double, Double, Pointer<Double>)>(
  symbol: 'ng_fit_crop',
)
external void _fitCrop(double w, double h, double angle, Pointer<Double> rect);
@Native<Void Function(Pointer<Double>, ffi.Size, Pointer<Float>)>(
  symbol: 'ng_curve',
)
external void _curve(Pointer<Double> points, int n, Pointer<Float> out);

@Native<Bool Function(Uint32, Uint32, Pointer<Utf8>, Pointer<Double>)>(
  symbol: 'ng_geometry',
)
external bool _geometry(int w, int h, Pointer<Utf8> json, Pointer<Double> out);

@Native<Bool Function(Pointer<Utf8>, Pointer<Utf8>)>(symbol: 'ng_thumbnail')
external bool _thumbnail(Pointer<Utf8> path, Pointer<Utf8> out);
@Native<Bool Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>(
  symbol: 'ng_save_thumbnail',
)
external bool _saveThumbnail(
  Pointer<Void> photo,
  Pointer<Utf8> json,
  Pointer<Utf8> out,
);

class ExportOptions {
  const ExportOptions({
    this.quality = 92,
    this.maxEdge = 0,
    this.stripLocation = false,
  });
  ExportOptions.fromJson(Map<String, dynamic> j)
    : quality = j['quality'] as int,
      maxEdge = j['maxEdge'] as int,
      stripLocation = j['stripLocation'] as bool;
  final int quality;

  /// Uzun kenar en fazla bu kadar piksel; 0 özgün boyut.
  final int maxEdge;
  final bool stripLocation;

  Map<String, Object> toJson() => {
    'quality': quality,
    'maxEdge': maxEdge,
    'stripLocation': stripLocation,
  };
}

class EngineException implements Exception {
  EngineException(this.message);
  final String message;
  @override
  String toString() => message;
}

class PhotoInfo {
  PhotoInfo(Map<String, dynamic> j)
    : width = j['width'],
      height = j['height'],
      isRaw = j['isRaw'],
      damaged = j['damaged'],
      camera = j['camera'],
      iso = (j['iso'] as num).toDouble(),
      shutter = (j['shutter'] as num).toDouble(),
      aperture = (j['aperture'] as num).toDouble(),
      focal = (j['focal'] as num).toDouble(),
      temp = (j['temp'] as num).toDouble(),
      tint = (j['tint'] as num).toDouble(),
      gpu = j['gpu'],
      lens = j['lens'],
      lensMatch = j['lensMatch'],
      sharpen = (j['sharpen'] as num).toDouble(),
      noiseColor = (j['noiseColor'] as num).toDouble();

  final int width, height;
  final bool isRaw;

  /// Dosyanın bir kısmı okunamadı.
  final bool damaged;
  final String camera, gpu;
  final double iso, shutter, aperture, focal, temp, tint;

  /// Fotoğrafta yazan lens ve ona uyan düzeltme kaydının adı.
  final String lens;
  final String? lensMatch;

  /// Dosya türüne göre değişen başlangıç değerleri.
  final double sharpen, noiseColor;
}

/// Seçilebilecek lens. [sure]: fotoğraftaki bilgilerle uyuşuyor.
typedef LensChoice = ({String id, String name, bool sure});

typedef Frame = ({Uint8List pixels, Uint32List histogram});

/// Motordaki Settings yapısının JSON karşılığı; yalnızca değişmiş alanlar
/// bulunur. Yerinde değiştirilmez, hep kopyalanır.
typedef Settings = Map<String, Object>;

/// Çıktının hangi bölgesinin ([rect], çıktı pikseli) hangi boyutta çizileceği.
class ViewSpec {
  const ViewSpec(
    this.rect,
    this.width,
    this.height, {
    this.uncropped = false,
    this.showMask,
  });
  final Rect rect;
  final int width, height;

  /// Kırpma ekranı: tüm çerçeveyi göster.
  final bool uncropped;

  /// Kapladığı yer kırmızı gösterilecek maske.
  final int? showMask;

  Map<String, Object> toJson() => {
    'x': rect.left,
    'y': rect.top,
    'width': rect.width,
    'height': rect.height,
    'outWidth': width,
    'outHeight': height,
    'uncropped': uncropped,
    'showMask': ?showMask,
  };

  @override
  bool operator ==(Object other) =>
      other is ViewSpec &&
      other.rect == rect &&
      other.width == width &&
      other.height == height &&
      other.uncropped == uncropped &&
      other.showMask == showMask;
  @override
  int get hashCode => Object.hash(rect, width, height, uncropped, showMask);
}

/// Kırpmayı (0..1) ufuk açısı uygulanmış çerçevenin içine sığdırır.
Rect fitCrop(Size frame, double angle, Rect r) => using((a) {
  final p = a<Double>(4);
  p.asTypedList(4).setAll(0, [r.left, r.top, r.width, r.height]);
  _fitCrop(frame.width, frame.height, angle, p);
  return Rect.fromLTWH(p[0], p[1], p[2], p[3]);
});

/// Kırpılmış/döndürülmüş çıktıdaki konumların kaynak fotoğraftaki yeri.
class SourceMap {
  SourceMap(this.width, this.height, Settings geometry) {
    using((a) {
      final p = a<Double>(8);
      final json = jsonEncode(geometry).toNativeUtf8(allocator: a);
      if (!_geometry(width, height, json, p)) _fail();
      _m = List.of(p.asTypedList(8).skip(2));
    });
  }
  final int width, height;
  late final List<double> _m;

  double get long => math.max(width, height).toDouble();

  /// Bir çıktı pikselinin kaç kaynak pikseli ettiği.
  double get scale => math.sqrt(_m[0] * _m[0] + _m[3] * _m[3]);

  /// Çıktının x ekseninin kaynaktaki yönü, derece.
  double get turn => math.atan2(_m[3], _m[0]) * 180 / math.pi;

  /// Çıktı pikseli -> kaynakta 0..1.
  Offset toSource(Offset p) => Offset(
    (_m[0] * p.dx + _m[1] * p.dy + _m[2]) / width,
    (_m[3] * p.dx + _m[4] * p.dy + _m[5]) / height,
  );

  Offset toOutput(Offset q) {
    final x = q.dx * width - _m[2], y = q.dy * height - _m[5];
    final det = _m[0] * _m[4] - _m[1] * _m[3];
    return Offset((_m[4] * x - _m[1] * y) / det, (_m[0] * y - _m[3] * x) / det);
  }
}

/// Ton eğrisinin 256 örneği (0..1).
Float32List sampleCurve(List<List<double>> points) => using((a) {
  final p = a<Double>(math.max(points.length, 1) * 2), out = a<Float>(256);
  for (var i = 0; i < points.length; i++) {
    p[i * 2] = points[i][0];
    p[i * 2 + 1] = points[i][1];
  }
  _curve(p, points.length, out);
  return Float32List.fromList(out.asTypedList(256));
});

/// Açık bir fotoğraf. İşler sırayla yürür, bu yüzden [close] süren işi bölmez.
class Photo {
  Photo._(this._handle, this.path, this.info, this._worker);
  final Worker _worker;
  final int _handle;
  final String path;
  final PhotoInfo info;

  static Future<Photo> open(String path, {Worker? worker}) async {
    final w = worker ?? Worker.main;
    final (handle, json) = await w.run(() => _openJob(path));
    return Photo._(handle, path, PhotoInfo(jsonDecode(json)), w);
  }

  Future<Frame> render(Settings settings, ViewSpec view) async {
    final h = _handle, len = view.width * view.height * 4;
    final json = jsonEncode(settings), v = jsonEncode(view);
    final (data, hist) = await _worker.run(() => _renderJob(h, json, v, len));
    return (pixels: data.materialize().asUint8List(), histogram: hist);
  }

  /// Bu fotoğrafta kullanılmış olabilecek lensler, en olası başta.
  Future<List<LensChoice>> lenses() async {
    final h = _handle;
    final json = await _worker.run(() => _lensesJob(h));
    return [
      for (final j in (jsonDecode(json) as List).cast<Map<String, dynamic>>())
        (id: j['id'], name: j['name'], sure: j['sure']),
    ];
  }

  /// Gökyüzünü ('sky') ya da kişileri ('person') bulur; fotoğrafta kapladığı
  /// yeri (0..1) döndürür. Sonuç, fotoğraf kapanana kadar motorda saklanır.
  Future<double> find(String kind, Settings settings) {
    final h = _handle, json = jsonEncode(settings);
    return _worker.run(() => _findJob(h, json, kind));
  }

  /// Her lekenin kapatıldığı dokunun uzaklığı (0..1).
  Future<List<Offset>> healSources(Settings settings) async {
    final h = _handle, json = jsonEncode(settings);
    final out = await _worker.run(() => _healSourcesJob(h, json));
    return [
      for (final [x as num, y as num] in (jsonDecode(out) as List).cast<List>())
        Offset(x.toDouble(), y.toDouble()),
    ];
  }

  /// Çıktı pikselleri -> ham fotoğraftaki yerleri (0..1) ya da tersi. Lens
  /// düzeltmesini de hesaba katar. Fotoğraf kapatılmadan çağrılmalı.
  List<Offset> locate(
    Settings settings,
    List<Offset> points, {
    required bool toSource,
  }) => using((a) {
    final p = a<Double>(math.max(points.length, 1) * 2);
    for (final (i, q) in points.indexed) {
      p[i * 2] = q.dx;
      p[i * 2 + 1] = q.dy;
    }
    final json = jsonEncode(settings).toNativeUtf8(allocator: a);
    final h = Pointer<Void>.fromAddress(_handle);
    if (!_locate(h, json, p, points.length, toSource)) _fail();
    return [
      for (var i = 0; i < points.length; i++) Offset(p[i * 2], p[i * 2 + 1]),
    ];
  });

  Future<void> exportJpeg(
    Settings settings,
    String path, {
    ExportOptions options = const ExportOptions(),
  }) {
    final h = _handle, json = jsonEncode(settings), o = jsonEncode(options);
    return _worker.run(() => _exportJob(h, json, path, o));
  }

  /// Düzenlenmiş hâlin küçük resmini JPEG olarak yazar.
  Future<void> saveThumbnail(Settings settings, String path) {
    final h = _handle, json = jsonEncode(settings);
    return _worker.run(() => _saveThumbJob(h, json, path));
  }

  Future<void> close() {
    final h = _handle;
    return _worker.run(() => _close(Pointer.fromAddress(h)));
  }
}

/// Dosyayı düzenlemeye açmadan küçük resmini yazar.
void writeThumbnail(String path, String to) => using((a) {
  final ok = _thumbnail(
    path.toNativeUtf8(allocator: a),
    to.toNativeUtf8(allocator: a),
  );
  if (!ok) _fail();
});

void _saveThumbJob(int h, String json, String path) => using((a) {
  final ok = _saveThumbnail(
    Pointer.fromAddress(h),
    json.toNativeUtf8(allocator: a),
    path.toNativeUtf8(allocator: a),
  );
  if (!ok) _fail();
});

Never _fail() => throw EngineException(_lastError().toDartString());

(int, String) _openJob(String path) => using((a) {
  final photo = _open(path.toNativeUtf8(allocator: a));
  if (photo == nullptr) _fail();
  final info = _info(photo);
  if (info == nullptr) _fail();
  final json = info.toDartString();
  _freeString(info);
  return (photo.address, json);
});

(TransferableTypedData, Uint32List) _renderJob(
  int h,
  String json,
  String view,
  int len,
) => using((a) {
  final out = a<Uint8>(len), hist = a<Uint32>(768);
  final ok = _render(
    Pointer.fromAddress(h),
    json.toNativeUtf8(allocator: a),
    view.toNativeUtf8(allocator: a),
    out,
    len,
    hist,
  );
  if (!ok) _fail();
  return (
    TransferableTypedData.fromList([out.asTypedList(len)]),
    Uint32List.fromList(hist.asTypedList(768)),
  );
});

String _lensesJob(int h) {
  final s = _lenses(Pointer.fromAddress(h));
  if (s == nullptr) _fail();
  final json = s.toDartString();
  _freeString(s);
  return json;
}

double _findJob(int h, String json, String kind) => using((a) {
  final v = _find(
    Pointer.fromAddress(h),
    json.toNativeUtf8(allocator: a),
    kind.toNativeUtf8(allocator: a),
  );
  if (v < 0) _fail();
  return v;
});

String _healSourcesJob(int h, String json) => using((a) {
  final s = _healSources(
    Pointer.fromAddress(h),
    json.toNativeUtf8(allocator: a),
  );
  if (s == nullptr) _fail();
  final out = s.toDartString();
  _freeString(s);
  return out;
});

void _exportJob(int h, String json, String path, String options) => using((a) {
  final ok = _exportJpeg(
    Pointer.fromAddress(h),
    json.toNativeUtf8(allocator: a),
    path.toNativeUtf8(allocator: a),
    options.toNativeUtf8(allocator: a),
  );
  if (!ok) _fail();
});

/// Kalıcı arka plan isolate'i; işleri sırayla yapar.
class Worker {
  /// Ekrandaki fotoğrafın işleri; başka hiçbir şey bunu bekletmez.
  static final main = Worker();
  Future<SendPort>? _port;

  Future<T> run<T>(T Function() job) async {
    final port = await (_port ??= _start());
    final reply = ReceivePort();
    port.send((job, reply.sendPort));
    final (Object? value, String? error) =
        await reply.first as (Object?, String?);
    if (error != null) throw EngineException(trError(error));
    return value as T;
  }

  /// Sıradaki işler bitince isolate'i kapatır.
  void stop() {
    unawaited(_port?.then((p) => p.send(null)));
    _port = null;
  }

  static Future<SendPort> _start() async {
    final ready = ReceivePort();
    await Isolate.spawn(_main, ready.sendPort);
    return await ready.first as SendPort;
  }

  static void _main(SendPort ready) {
    final jobs = ReceivePort();
    ready.send(jobs.sendPort);
    jobs.listen((m) {
      if (m == null) return jobs.close();
      final (Function job, SendPort reply) = m as (Function, SendPort);
      try {
        reply.send((job(), null));
      } catch (e) {
        reply.send((null, '$e'));
      }
    });
  }
}
