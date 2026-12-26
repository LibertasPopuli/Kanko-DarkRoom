import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:collection/collection.dart' show compareNatural;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'engine.dart';
import 'store.dart';

const rawExtensions = [
  'cr2', 'cr3', 'crw', 'nef', 'nrw', 'arw', 'sr2', 'raf', 'dng', 'orf', //
  'rw2', 'pef', 'srw', 'x3f', '3fr', 'iiq', 'rwl', 'kdc', 'dcr', 'erf',
];
const standardExtensions = [
  'jpg', 'jpeg', 'png', 'tif', 'tiff', 'webp', 'bmp', 'gif', //
  'heic', 'heif', 'hif', 'avif',
];
final _known = {...rawExtensions, ...standardExtensions};

bool isPhoto(String path) {
  final name = p.basename(path);
  // macOS'un bellek kartına bıraktığı "._" dosyaları fotoğraf değildir.
  return !name.startsWith('.') &&
      _known.contains(p.extension(name).replaceFirst('.', '').toLowerCase());
}

/// Galerideki bir fotoğraf.
class Entry {
  Entry(this.path, this.size, this.modified);
  final String path;
  final int size;
  final DateTime modified;
  String get name => p.basename(path);

  /// İçerik özeti (bkz. [EditStore]); arka planda hesaplanır.
  String? key;
  int rating = 0;
  bool edited = false;
  File? thumb;

  /// [thumb] eski ayarları gösteriyor, yenisi hazırlanacak.
  bool stale = false;

  /// Küçük resim yenilenince artar.
  int version = 0;

  /// Okunamadı.
  bool failed = false;
}

enum SortBy { name, date }

/// Süren toplu iş.
typedef Progress = ({String label, int done, int total});

/// Toplu bir işlemden önceki ayarlar; geri almak için.
typedef Undo = List<(Entry, Settings)>;

/// Açık klasör: fotoğraflar, süzme, seçim ve toplu işler.
class Library extends ChangeNotifier {
  Library(this.store, {this._cache}) {
    _sub = store.changes.listen(_onChange);
  }
  final EditStore store;
  Directory? _cache;
  late final StreamSubscription<EditChange> _sub;
  bool _disposed = false;

  String? folder;
  List<Entry> _all = const [];
  bool get isOpen => folder != null || _all.isNotEmpty;
  int get total => _all.length;

  // ---- Süzme ve sıralama ----

  /// En az bu kadar yıldız; 0 elenenler dışında hepsi, -1 yalnızca elenenler.
  int _minRating = 0;
  int get minRating => _minRating;
  set minRating(int v) {
    _minRating = v;
    _changed();
  }

  SortBy _sort = SortBy.name;
  SortBy get sort => _sort;
  set sort(SortBy v) {
    _sort = v;
    _order(_all);
    _changed();
  }

  List<Entry>? _visible;
  List<Entry> get visible => _visible ??= [
    for (final e in _all)
      if (_minRating < 0 ? e.rating < 0 : e.rating >= _minRating) e,
  ];

  void _order(List<Entry> list) => list.sort(
    (a, b) => switch (_sort) {
      SortBy.name => _byName(a, b),
      SortBy.date => switch (a.modified.compareTo(b.modified)) {
        0 => _byName(a, b),
        final c => c,
      },
    },
  );
  static int _byName(Entry a, Entry b) =>
      compareNatural(a.name.toLowerCase(), b.name.toLowerCase());

  Entry? find(String path) =>
      _all.where((e) => p.equals(e.path, path)).firstOrNull;

  /// Süzülmüş listede [path]'ten [step] sonraki fotoğraf.
  Entry? neighbour(String path, int step) {
    // Açık fotoğraf az önce elenip süzgecin dışında kalmış olabilir.
    final from = _all.indexWhere((e) => p.equals(e.path, path));
    for (var i = from + step; i >= 0 && i < _all.length; i += step) {
      if (visible.contains(_all[i])) return _all[i];
    }
    return null;
  }

  void _changed() {
    _visible = null;
    selected.removeWhere((e) => !visible.contains(e));
    _notify();
  }

  Timer? _soon;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Arka plan işleri ekranı saniyede yüzlerce kez yeniletmesin.
  void _notifySoon() => _soon ??= Timer(const Duration(milliseconds: 80), () {
    _soon = null;
    _notify();
  });

  // ---- Seçim ----

  final selected = <Entry>{};
  Entry? _anchor;

  void select(Entry e, {bool toggle = false, bool range = false}) {
    final list = visible;
    if (range && _anchor != null && list.contains(_anchor)) {
      final a = list.indexOf(_anchor!), b = list.indexOf(e);
      selected
        ..clear()
        ..addAll(list.sublist(math.min(a, b), math.max(a, b) + 1));
    } else {
      if (!toggle) selected.clear();
      if (!selected.remove(e)) selected.add(e);
      _anchor = e;
    }
    _notify();
  }

  void selectAll() {
    selected.addAll(visible);
    _notify();
  }

  void clearSelection() {
    selected.clear();
    _notify();
  }

  /// Ok tuşlarıyla gezinme; yeni seçilen fotoğrafı döndürür.
  Entry? moveSelection(int step) {
    final list = visible;
    if (list.isEmpty) return null;
    final from = _anchor == null ? -1 : list.indexOf(_anchor!);
    final to = from < 0 ? 0 : (from + step).clamp(0, list.length - 1);
    select(list[to]);
    return list[to];
  }

  // ---- Açma ----

  int _generation = 0;
  Map<String, dynamic> _index = {};
  static String _stamp(Entry e) =>
      '${e.name}|${e.size}|${e.modified.millisecondsSinceEpoch}';

  Future<Directory> _cacheDir() async =>
      _cache ??= await getApplicationCacheDirectory();
  Future<File> thumbFile(String key) async {
    final dir = Directory(p.join((await _cacheDir()).path, 'thumbs'));
    await dir.create(recursive: true);
    return File(p.join(dir.path, '$key.jpg'));
  }

  Future<File> _indexFile(String folder) async {
    final dir = Directory(p.join((await _cacheDir()).path, 'folders'));
    await dir.create(recursive: true);
    return File(
      p.join(dir.path, '${sha256.convert(utf8.encode(folder))}.json'),
    );
  }

  /// Klasörü okur; okunamazsa hata fırlatır ve eskisi açık kalır.
  Future<void> openFolder(String path) async {
    final files = await Directory(path)
        .list()
        .where((f) => f is File && isPhoto(f.path))
        .map((f) => f.path)
        .toList();
    await _load(path, files);
  }

  Future<void> openFiles(List<String> paths) => _load(null, paths);

  /// Klasörde sonradan eklenen veya silinenleri yansıtır.
  Future<void> refresh() async {
    if (folder case final f?) await openFolder(f);
  }

  Future<void> _load(String? path, List<String> files) async {
    final generation = ++_generation;
    final list = <Entry>[];
    for (final f in files) {
      final s = await File(f).stat();
      if (s.type != FileSystemEntityType.notFound) {
        list.add(Entry(f, s.size, s.modified));
      }
    }
    _order(list);
    var index = <String, dynamic>{};
    if (path != null) {
      try {
        final f = await _indexFile(path);
        if (await f.exists()) index = jsonDecode(await f.readAsString());
      } catch (_) {
        // Yalnızca önbellek; yeniden hesaplanır.
      }
    }
    if (_disposed || generation != _generation) return;
    folder = path;
    _all = list;
    _index = index;
    _anchor = null;
    selected.clear();
    _wanted.clear();
    _queue
      ..clear()
      ..addAll(list.reversed);
    _changed();
    unawaited(_identifyAll(generation));
  }

  /// Yıldızlara göre süzebilmek için önce bütün kayıtlar okunur.
  Future<void> _identifyAll(int generation) async {
    final list = List.of(_all);
    var next = 0;
    Future<void> run() async {
      while (next < list.length && generation == _generation && !_disposed) {
        await _identify(list[next++]);
      }
    }

    // Küçük resimler, dosya özetleri bitmeden de gelmeye başlasın.
    for (final w in _workers) {
      unawaited(_thumbs(w, generation));
    }
    await Future.wait([run(), run(), run()]);
    if (generation != _generation || _disposed || folder == null) return;
    _visible = null;
    _notify();
    try {
      await writeAtomic(
        await _indexFile(folder!),
        jsonEncode({for (final e in list) _stamp(e): ?e.key}),
      );
    } catch (e) {
      debugPrint('Klasör dizini yazılamadı: $e');
    }
  }

  final _identifying = <Entry, Future<void>>{};
  Future<void> _identify(Entry e) => e.key != null || e.failed
      ? Future.value()
      : _identifying[e] ??= _identifyNow(e).whenComplete(() {
          // remove'un döndürdüğü Future'ı bekletme; kendisidir.
          _identifying.remove(e);
        });
  Future<void> _identifyNow(Entry e) async {
    try {
      final path = e.path;
      final known = _index[_stamp(e)] as String?;
      final String key =
          known ?? await _reader.run(() => EditStore.fingerprint(path));
      final r = await store.load(key);
      e
        ..key = key
        ..rating = r.rating
        ..edited = r.settings.isNotEmpty;
      _visible = null;
    } catch (_) {
      e.failed = true;
    }
    _notifySoon();
  }

  // ---- Küçük resimler ----

  final _reader = Worker();
  final _workers = List.generate(
    (Platform.numberOfProcessors ~/ 2).clamp(1, 3),
    (_) => Worker(),
  );

  /// Sondan alınır: ekranda görünenler [want] ile en sona geçer.
  final _queue = <Entry>[];
  final _wanted = <Entry>{};
  final _running = <Worker>{};

  /// Ekranda görünen fotoğraf; küçük resmi öne alınır.
  void want(Entry e) {
    if ((e.thumb == null || e.stale) && !e.failed) _wanted.add(e);
  }

  void unwant(Entry e) => _wanted.remove(e);

  Future<void> _thumbs(Worker w, int generation) async {
    if (!_running.add(w)) return;
    try {
      while (_queue.isNotEmpty && !_disposed) {
        final e = _wanted.firstOrNull ?? _queue.last;
        _wanted.remove(e);
        _queue.remove(e);
        if (e.thumb != null && !e.stale) continue;
        e.stale = false;
        await _identify(e);
        if (e.failed) continue;
        try {
          await _makeThumb(w, e);
        } catch (_) {
          e.failed = true;
        }
        _notifySoon();
      }
    } finally {
      _running.remove(w);
    }
  }

  Future<void> _makeThumb(Worker w, Entry e) async {
    final f = await thumbFile(e.key!);
    if (!await f.exists()) {
      final path = e.path, to = f.path;
      final s = (await store.load(e.key!)).settings;
      if (s.isEmpty) {
        await w.run(() => writeThumbnail(path, to));
      } else {
        final photo = await Photo.open(path, worker: w);
        try {
          await photo.saveThumbnail(s, to);
        } finally {
          await photo.close();
        }
      }
    }
    await _show(e, f);
  }

  Future<void> _show(Entry e, File f) async {
    await FileImage(f).evict();
    e
      ..thumb = f
      ..version += 1;
  }

  /// Düzenleyici fotoğraftan ayrılırken çağırır.
  Future<void> updateThumb(Photo photo, String key, Settings s) async {
    final f = await thumbFile(key);
    await photo.saveThumbnail(s, f.path);
    for (final e in _all.where((e) => e.key == key)) {
      await _show(e, f);
    }
    _notify();
  }

  void _onChange(EditChange c) {
    for (final e in _all) {
      if (e.key != c.key) continue;
      e
        ..rating = c.record.rating
        ..edited = c.record.settings.isNotEmpty;
    }
    _visible = null;
    _notifySoon();
  }

  // ---- Toplu işler ----

  Future<void> rate(Iterable<Entry> list, int rating) async {
    for (final e in list.toList()) {
      await _identify(e);
      if (e.key case final key?) {
        await store.update(key, e.path, rating: rating, source: this);
      }
    }
    _changed();
  }

  /// Seçilenlerin ayarlarını [change] ile değiştirir, eskilerini döndürür.
  Future<Undo> apply(
    Iterable<Entry> list,
    Settings Function(Settings old) change,
  ) async {
    final undo = <(Entry, Settings)>[];
    for (final e in list.toList()) {
      await _identify(e);
      final key = e.key;
      if (key == null) continue;
      final old = (await store.load(key)).settings;
      undo.add((e, old));
      await _replace(e, change(old));
    }
    _restartThumbs();
    return undo;
  }

  Future<void> undo(Undo u) async {
    for (final (e, old) in u) {
      await _replace(e, old);
    }
    _restartThumbs();
  }

  Future<void> _replace(Entry e, Settings s) async {
    await store.update(e.key!, e.path, settings: s, source: this);
    final f = await thumbFile(e.key!);
    if (await f.exists()) await f.delete();
    // Eski küçük resim, yenisi hazır olana kadar bellekten gösterilir.
    e.stale = true;
    _queue.add(e);
  }

  void _restartThumbs() {
    _notify();
    for (final w in _workers) {
      unawaited(_thumbs(w, _generation));
    }
  }

  Progress? progress;
  bool _cancelled = false;
  void cancel() => _cancelled = true;

  /// Fotoğrafları [dir] klasörüne JPEG olarak kaydeder; var olan dosyaların
  /// üzerine yazmaz. [onFile] yazılan her dosya için çağrılır.
  /// Kaydedilen sayısını ve kaydedilemeyenleri döndürür.
  Future<({int saved, List<String> failed, bool cancelled})> exportAll(
    Iterable<Entry> photos,
    String dir,
    ExportOptions options, {
    Future<void> Function(String path)? onFile,
  }) async {
    final list = photos.toList(), failed = <String>[], w = Worker();
    var saved = 0;
    _cancelled = false;
    for (final (i, e) in list.indexed) {
      if (_cancelled) break;
      progress = (label: e.name, done: i, total: list.length);
      _notify();
      try {
        await _identify(e);
        final s = e.key == null
            ? const <String, Object>{}
            : (await store.load(e.key!)).settings;
        final photo = await Photo.open(e.path, worker: w);
        try {
          final to = freeName(dir, e.path);
          await photo.exportJpeg(s, to, options: options);
          await onFile?.call(to);
          saved++;
        } finally {
          await photo.close();
        }
      } catch (err) {
        debugPrint('${e.path}: $err');
        failed.add(e.name);
      }
    }
    w.stop();
    progress = null;
    _notify();
    return (saved: saved, failed: failed, cancelled: _cancelled);
  }

  /// "DSC_1.NEF" ile "DSC_1.JPG" yan yana olabilir; hiçbirini ezme.
  static String freeName(String dir, String photo) {
    final base = p.join(dir, '${p.basenameWithoutExtension(photo)}-darkroom');
    var path = '$base.jpg';
    for (var i = 2; File(path).existsSync(); i++) {
      path = '$base-$i.jpg';
    }
    return path;
  }

  @override
  void dispose() {
    _disposed = true;
    _soon?.cancel();
    unawaited(_sub.cancel());
    super.dispose();
  }
}
