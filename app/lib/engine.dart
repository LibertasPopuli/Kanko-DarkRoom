/// Rust motoruna köprü. Ağır işler ayrı bir isolate'te çalışır; arayüz takılmaz.
@DefaultAsset('package:negatif/engine.dart')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

@Native<Pointer<Utf8> Function()>(symbol: 'ng_last_error')
external Pointer<Utf8> _lastError();
@Native<Pointer<Void> Function(Pointer<Utf8>)>(symbol: 'ng_open')
external Pointer<Void> _open(Pointer<Utf8> path);
@Native<Void Function(Pointer<Void>)>(symbol: 'ng_close')
external void _close(Pointer<Void> photo);
@Native<Pointer<Utf8> Function(Pointer<Void>)>(symbol: 'ng_info')
external Pointer<Utf8> _info(Pointer<Void> photo);
@Native<Void Function(Pointer<Utf8>)>(symbol: 'ng_free_string')
external void _freeString(Pointer<Utf8> s);
@Native<
  Bool Function(
    Pointer<Void>,
    Pointer<Utf8>,
    Pointer<Uint8>,
    Size,
    Pointer<Uint32>,
  )
>(symbol: 'ng_render')
external bool _render(
  Pointer<Void> photo,
  Pointer<Utf8> json,
  Pointer<Uint8> out,
  int len,
  Pointer<Uint32> hist,
);
@Native<Bool Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Uint8)>(
  symbol: 'ng_export_jpeg',
)
external bool _exportJpeg(
  Pointer<Void> photo,
  Pointer<Utf8> json,
  Pointer<Utf8> path,
  int quality,
);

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
      previewWidth = j['previewWidth'],
      previewHeight = j['previewHeight'],
      isRaw = j['isRaw'],
      damaged = j['damaged'],
      camera = j['camera'],
      iso = (j['iso'] as num).toDouble(),
      shutter = (j['shutter'] as num).toDouble(),
      aperture = (j['aperture'] as num).toDouble(),
      focal = (j['focal'] as num).toDouble(),
      temp = (j['temp'] as num).toDouble(),
      tint = (j['tint'] as num).toDouble(),
      gpu = j['gpu'];

  final int width, height, previewWidth, previewHeight;
  final bool isRaw;

  /// Dosyanın bir kısmı okunamadı.
  final bool damaged;
  final String camera, gpu;
  final double iso, shutter, aperture, focal, temp, tint;
}

typedef Frame = ({Uint8List pixels, Uint32List histogram});
typedef Settings = Map<String, double>;

/// Açık bir fotoğraf. İşler sırayla yürür, bu yüzden [close] süren işi bölmez.
class Photo {
  Photo._(this._handle, this.path, this.info);
  final int _handle;
  final String path;
  final PhotoInfo info;

  static Future<Photo> open(String path) async {
    final (handle, json) = await _Worker.run(() => _openJob(path));
    return Photo._(handle, path, PhotoInfo(jsonDecode(json)));
  }

  Future<Frame> render(Settings settings) async {
    final h = _handle, len = info.previewWidth * info.previewHeight * 4;
    final json = jsonEncode(settings);
    final (data, hist) = await _Worker.run(() => _renderJob(h, json, len));
    return (pixels: data.materialize().asUint8List(), histogram: hist);
  }

  Future<void> exportJpeg(Settings settings, String path, {int quality = 92}) {
    final h = _handle, json = jsonEncode(settings);
    return _Worker.run(() => _exportJob(h, json, path, quality));
  }

  Future<void> close() {
    final h = _handle;
    return _Worker.run(() => _close(Pointer.fromAddress(h)));
  }
}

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

(TransferableTypedData, Uint32List) _renderJob(int h, String json, int len) =>
    using((a) {
      final out = a<Uint8>(len), hist = a<Uint32>(768);
      final ok = _render(
        Pointer.fromAddress(h),
        json.toNativeUtf8(allocator: a),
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

void _exportJob(int h, String json, String path, int quality) => using((a) {
  final ok = _exportJpeg(
    Pointer.fromAddress(h),
    json.toNativeUtf8(allocator: a),
    path.toNativeUtf8(allocator: a),
    quality,
  );
  if (!ok) _fail();
});

/// Tek ve kalıcı arka plan isolate'i.
abstract final class _Worker {
  static Future<SendPort>? _port;

  static Future<T> run<T>(T Function() job) async {
    final port = await (_port ??= _start());
    final reply = ReceivePort();
    port.send((job, reply.sendPort));
    final (Object? value, String? error) =
        await reply.first as (Object?, String?);
    if (error != null) throw EngineException(error);
    return value as T;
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
      final (Function job, SendPort reply) = m as (Function, SendPort);
      try {
        reply.send((job(), null));
      } catch (e) {
        reply.send((null, '$e'));
      }
    });
  }
}
