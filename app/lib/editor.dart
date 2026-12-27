import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'crop.dart';
import 'engine.dart';
import 'heal.dart' show HealMark;
import 'l10n.dart';
import 'mask.dart';
import 'store.dart';

/// Bir kaydırıcının tanımı. [key], motordaki Settings alanının adıdır;
/// [index] verilirse alan [count] elemanlı bir listedir (HSL, renk tonlama).
class Control {
  const Control(
    this.key,
    this.label,
    this.min,
    this.max, {
    this.digits = 0,
    this.index,
    this.count = 8,
    this.initial = 0,
    this.mask = false,
  });
  final String key, label;
  final double min, max;
  final int digits;
  final int? index;
  final int count;

  /// Dokunulmamışken geçerli değer.
  final double initial;

  /// Seçili maskenin ayarı.
  final bool mask;
}

const temp = Control('temp', 'Sıcaklık', 2000, 15000);
const tint = Control('tint', 'Ton', -150, 150);
const angle = Control('angle', 'Ufuk düzeltme', -45, 45, digits: 1);

const whiteBalance = [temp, tint];
const lightControls = [
  Control('exposure', 'Pozlama', -5, 5, digits: 2),
  Control('contrast', 'Kontrast', -100, 100),
  Control('highlights', 'Açık bölgeler', -100, 100),
  Control('shadows', 'Gölgeler', -100, 100),
  Control('whites', 'Beyazlar', -100, 100),
  Control('blacks', 'Siyahlar', -100, 100),
];
const colourControls = [
  Control('vibrance', 'Canlılık', -100, 100),
  Control('saturation', 'Doygunluk', -100, 100),
];
const effectControls = [
  Control('texture', 'Doku', -100, 100),
  Control('clarity', 'Berraklık', -100, 100),
  Control('dehaze', 'Pus giderme', -100, 100),
  Control('vignette', 'Vinyet', -100, 100),
  Control('grain', 'Film greni', 0, 100),
];
const effectFine = [
  Control('vignetteMid', 'Vinyet orta noktası', 0, 100, initial: 50),
  Control('vignetteFeather', 'Vinyet yumuşaklığı', 0, 100, initial: 50),
  Control('grainSize', 'Gren boyu', 0, 100, initial: 50),
];
const detailControls = [
  Control('sharpen', 'Keskinlik', 0, 100),
  Control('noiseLuma', 'Kumlanma azaltma', 0, 100),
  Control('noiseColor', 'Renkli kumlanma azaltma', 0, 100),
];
const sharpenFine = [
  Control('sharpenRadius', 'Keskinlik yarıçapı', 0.5, 2, digits: 1, initial: 1),
  Control('sharpenMask', 'Yalnızca kenarlar', 0, 100),
];
const lensManual = [
  Control('lensDistortion', 'Eğrilik (fıçı / yastık)', -100, 100),
  Control('lensVignette', 'Köşe ışığı', -100, 100),
  Control('perspectiveY', 'Dikey perspektif', -100, 100),
  Control('perspectiveX', 'Yatay perspektif', -100, 100),
];
const lensKeys = [
  'lens',
  'lensPick',
  'lensDistortion',
  'lensVignette',
  'perspectiveY',
  'perspectiveX',
];
const gradeMix = [
  Control('gradeBlend', 'Geçiş#blend', 0, 100, initial: 50),
  Control('gradeBalance', 'Denge', -100, 100),
];
const gradeKeys = [
  'gradeHue',
  'gradeSat',
  'gradeLum',
  'gradeBlend',
  'gradeBalance',
];
const hslColours = [
  ('Kırmızı', ui.Color(0xFFE5484D)),
  ('Turuncu', ui.Color(0xFFF08A3C)),
  ('Sarı', ui.Color(0xFFE8CF45)),
  ('Yeşil', ui.Color(0xFF4DB564)),
  ('Turkuaz', ui.Color(0xFF3CC3C3)),
  ('Mavi', ui.Color(0xFF4A7DE8)),
  ('Mor', ui.Color(0xFF8E5CE0)),
  ('Eflatun', ui.Color(0xFFD957B8)),
];

/// "Önce" görünümünde korunan, renge dokunmayan alanlar.
const _geometry = {'crop', 'angle', 'rotate', 'flip'};

/// Yeri fotoğrafa bağlı olan, başka fotoğrafa kopyalanmayan alanlar.
const _own = {..._geometry, 'masks', 'heals', 'perspectiveY', 'perspectiveX'};

/// "Önce" görünümünde korunanlar: kare yerinden oynamasın.
const _frame = {..._geometry, ...lensKeys};

/// Fotoğrafın kendisine özgü olan, görünüm uygulanınca değişmeyen alanlar.
const _perPhoto = {'temp', 'tint', 'exposure'};
final _look = {
  for (final c in [
    ...lightControls,
    ...colourControls,
    ...effectControls,
    ...effectFine,
  ])
    if (!_perPhoto.contains(c.key)) c.key,
  'curve', 'hue', 'sat', 'lum', //
  ...gradeKeys,
};

/// Ekrana çizilecek hazır görüntü ve neyi gösterdiği.
class RenderedFrame {
  RenderedFrame(this.image, this.view, this.outputSize);
  final ui.Image image;
  final ViewSpec view;
  final ui.Size outputSize;
}

/// Açık fotoğraf, ayarları ve önizlemesi.
class Editor extends ChangeNotifier {
  Editor({EditStore? store, this.onLeave}) : _store = store ?? EditStore() {
    _sub = _store.changes.listen(_onStored);
  }
  final EditStore _store;
  late final StreamSubscription<EditChange> _sub;

  /// Ayarları değişmiş fotoğraftan ayrılırken (küçük resmi yenilemek için).
  final Future<void> Function(Photo, String key, Settings)? onLeave;

  Photo? photo;
  Settings settings = {};
  RenderedFrame? frame;
  Uint32List? histogram;
  Duration? frameTime;
  String? error;

  /// Kullanıcıya gösterilecek uzun iş; varken yeni iş başlatılmaz.
  String? busy;
  bool _showOriginal = false;
  bool _dirty = false;
  bool _rendering = false;
  bool _disposed = false;
  ViewSpec? _view;

  bool get ready => photo != null && busy == null;
  bool get edited => settings.isNotEmpty;
  bool get showOriginal => _showOriginal;
  set showOriginal(bool v) {
    if (v == _showOriginal) return;
    _showOriginal = v;
    _refresh();
  }

  // ---- Değerler ----

  double defaultOf(Control c) => c.mask
      ? c.initial
      : switch (c.key) {
          'temp' => photo?.info.temp ?? 6500,
          'tint' => photo?.info.tint ?? 0,
          'sharpen' => photo?.info.sharpen ?? 0,
          'noiseColor' => photo?.info.noiseColor ?? 0,
          _ => c.initial,
        };
  double valueOf(Control c) {
    final v = (c.mask ? mask : settings)?[c.key];
    if (v == null) return defaultOf(c);
    return ((c.index == null ? v : (v as List)[c.index!]) as num).toDouble();
  }

  /// Kaydırma sırasında sürekli çağrılır; [endGesture]'a kadar olan
  /// değişiklikler tek geri alma adımı sayılır.
  void set(Control c, double v) {
    if (c.mask) return changeMask({c.key: v}, gesture: 'mask${c.key}');
    if (c.key == 'angle') return _setAngle(v);
    _apply(_with(c, v), gesture: '${c.key}${c.index ?? ''}');
  }

  void reset(Control c) {
    if (c.mask) {
      changeMask({c.key: c.initial});
    } else if (c.key == 'angle') {
      _setAngle(0);
    } else if (c.index != null) {
      _apply(_with(c, 0));
    } else {
      _apply({...settings}..remove(c.key));
    }
    endGesture();
  }

  Settings _with(Control c, double v) {
    if (c.index == null) return {...settings, c.key: v};
    final list = [
      for (final x in settings[c.key] as List? ?? List.filled(c.count, 0))
        (x as num).toDouble(),
    ];
    list[c.index!] = v;
    if (list.every((x) => x == 0)) return {...settings}..remove(c.key);
    return {...settings, c.key: list};
  }

  bool get lens => settings['lens'] == true;

  /// Kullanıcının bu lens için seçtiği kaydın kimliği.
  String? get lensPick => switch (settings['lensPick']) {
    [final key, final String id] when key == photo?.info.lens => id,
    _ => null,
  };

  /// Uygulanan lens kaydının adı; tanınamadıysa null.
  String? get lensName =>
      lensPick?.split('|').skip(1).join('|') ?? photo?.info.lensMatch;

  /// [pick] verilirse o lens kullanılır; verilmezse kendiliğinden seçilir.
  void setLens(bool on, {String? pick}) {
    final s = {...settings}..remove('lensPick');
    on ? s['lens'] = true : s.remove('lens');
    if (on && pick != null) s['lensPick'] = [photo!.info.lens, pick];
    _apply(s);
    endGesture();
  }

  void setGrade(int range, double hue, double sat) {
    Control c(String key) => Control(key, '', 0, 360, index: range, count: 4);
    final before = settings;
    settings = _with(c('gradeHue'), hue);
    final next = _with(c('gradeSat'), sat);
    settings = before;
    _apply(next, gesture: 'grade$range');
  }

  /// Görünümü uygular; kırpma, beyaz dengesi ve pozlama fotoğrafta kalır.
  static Settings withPreset(Settings old, Settings preset) => {
    for (final e in old.entries)
      if (!_look.contains(e.key)) e.key: e.value,
    ...preset,
  };
  void applyPreset(Settings preset) {
    _apply(withPreset(settings, preset));
    endGesture();
  }

  /// Hazır görünüm olarak kaydedilecek ayarlar.
  Settings presetSettings({required bool all}) => {
    for (final e in settings.entries)
      if (all ? !_own.contains(e.key) : _look.contains(e.key)) e.key: e.value,
  };

  Settings? _copied;
  bool get canPaste => _copied != null;
  void copySettings() {
    if (photo == null) return;
    _copied = presetSettings(all: true);
    notifyListeners();
  }

  /// Kopyalananları uygular; kırpma ve maskeler [old]'daki gibi kalır.
  Settings withCopied(Settings old) => {
    for (final e in old.entries)
      if (_own.contains(e.key)) e.key: e.value,
    ...?_copied,
  };

  void pasteSettings() {
    if (!canPaste || !ready) return;
    _apply(withCopied(settings));
    endGesture();
  }

  void resetAll() {
    _apply({});
    endGesture();
  }

  /// Bir bölümün ayarlarını tek adımda sıfırlar.
  void resetKeys(Iterable<String> keys) {
    final s = {...settings};
    keys.forEach(s.remove);
    _apply(s);
    endGesture();
  }

  List<List<double>> curvePoints(String channel) {
    final c = settings['curve'] as Map?;
    final p = c?[channel] as List?;
    if (p == null || p.isEmpty) {
      return [
        [0, 0],
        [1, 1],
      ];
    }
    return [
      for (final q in p) [for (final v in q as List) (v as num).toDouble()],
    ];
  }

  void setCurve(String channel, List<List<double>> points) {
    final c = Map<String, Object>.from(settings['curve'] as Map? ?? {});
    final line =
        points.length == 2 &&
        listEquals(points[0], [0, 0]) &&
        listEquals(points[1], [1, 1]);
    line ? c.remove(channel) : c[channel] = points;
    final s = {...settings};
    c.isEmpty ? s.remove('curve') : s['curve'] = c;
    _apply(s, gesture: 'curve$channel');
  }

  // ---- Kırpma ----

  bool _cropping = false;
  bool get cropping => _cropping;
  set cropping(bool v) {
    if (v == _cropping || photo == null) return;
    _cropping = v;
    _masking = _healing = false;
    _showOriginal = false;
    notifyListeners();
  }

  /// Kilitli en/boy (piksel); null serbest.
  double? cropAspect;
  ui.Rect? _angleBase;

  double get _angle => (settings['angle'] as num?)?.toDouble() ?? 0;
  int get _rotate => (settings['rotate'] as num?)?.toInt() ?? 0;
  bool get _flip => settings['flip'] == true;

  /// 90° döndürülmüş, kırpılmamış çerçeve.
  ui.Size get frameSize {
    final i = photo!.info;
    final s = ui.Size(i.width.toDouble(), i.height.toDouble());
    return _rotate.isOdd ? s.flipped : s;
  }

  ui.Rect? get _storedCrop {
    final c = settings['crop'] as List?;
    if (c == null) return null;
    double v(int i) => (c[i] as num).toDouble();
    return ui.Rect.fromLTWH(v(0), v(1), v(2), v(3));
  }

  ui.Rect get crop => fitCrop(frameSize, _angle, _storedCrop ?? fullCrop);

  /// Dışa aktarılacak piksel boyutu.
  ui.Size get outputSize {
    final f = frameSize, c = crop;
    double px(double v) => v.roundToDouble().clamp(1, double.infinity);
    return ui.Size(px(c.width * f.width), px(c.height * f.height));
  }

  Settings _withCrop(Settings s, ui.Rect? r) {
    final full = r == null || (r.width > 1 - 1e-6 && r.height > 1 - 1e-6);
    if (full) return {...s}..remove('crop');
    return {
      ...s,
      'crop': [r.left, r.top, r.width, r.height],
    };
  }

  void setCrop(ui.Rect r) => _apply(_withCrop(settings, r), gesture: 'crop');

  void setAspect(double? aspect) {
    cropAspect = aspect;
    if (aspect == null) return notifyListeners();
    _apply(
      _withCrop(settings, cropWithAspect(fullCrop, frameSize, _angle, aspect)),
    );
    endGesture();
  }

  void _setAngle(double v) {
    // Sürükleme boyunca başlangıçtaki kırpma esas alınır; açı geri
    // getirilince çerçeve de eski boyuna döner.
    if (_gesture != 'angle') _angleBase = _storedCrop;
    final base = _angleBase;
    final s = {...settings, 'angle': v};
    if (v == 0) s.remove('angle');
    _apply(
      base == null ? s : _withCrop(s, fitCrop(frameSize, v, base)),
      gesture: 'angle',
    );
  }

  void rotate({required bool clockwise}) {
    final c = _storedCrop;
    final turned = c == null
        ? null
        : clockwise
        ? ui.Rect.fromLTWH(1 - c.bottom, c.left, c.height, c.width)
        : ui.Rect.fromLTWH(c.top, 1 - c.right, c.height, c.width);
    // Çevirme döndürmeden sonra uygulandığı için çevrilmişken yön terstir.
    final q = (_rotate + (clockwise != _flip ? 1 : 3)) % 4;
    final s = {..._withCrop(settings, turned), 'rotate': q};
    if (q == 0) s.remove('rotate');
    if (cropAspect case final a?) cropAspect = 1 / a;
    _apply(s);
    endGesture();
  }

  void flip() {
    final c = _storedCrop;
    final s = _withCrop(
      settings,
      c == null
          ? null
          : ui.Rect.fromLTWH(1 - c.right, c.top, c.width, c.height),
    );
    _flip ? s.remove('flip') : s['flip'] = true;
    if (_angle != 0) s['angle'] = -_angle;
    _apply(s);
    endGesture();
  }

  void resetGeometry() {
    cropAspect = null;
    resetKeys(_geometry);
  }

  // ---- Maskeler ----

  static const maxMasks = 8;
  bool _masking = false;
  bool get masking => _masking;
  set masking(bool v) {
    if (v == _masking || photo == null) return;
    _masking = v;
    _cropping = _healing = false;
    _showOriginal = false;
    selectMask(masks.isEmpty ? null : 0);
  }

  List<Settings> get masks => [
    for (final m in settings['masks'] as List? ?? const [])
      Settings.from(m as Map),
  ];
  int? _mask;

  /// Seçili maskenin sırası; geri alma ile silinmiş olabilir.
  int? get maskIndex => switch (_mask) {
    final i? when i < masks.length => i,
    _ => null,
  };
  Settings? get mask => switch (maskIndex) {
    final i? => masks[i],
    null => null,
  };

  MaskTool _tool = MaskTool.shape;
  MaskTool get tool => _tool;
  set tool(MaskTool v) {
    _tool = v;
    notifyListeners();
  }

  /// Fırça: boy, yumuşaklık ve güç, 0..100.
  double brushSize = 40, brushFeather = 60, brushFlow = 100;
  void setBrush({double? size, double? feather, double? flow}) {
    brushSize = (size ?? brushSize).clamp(1, 100);
    brushFeather = feather ?? brushFeather;
    brushFlow = flow ?? brushFlow;
    notifyListeners();
  }

  /// Uzun kenara göre fırça yarıçapı.
  double get brushRadius => 0.002 + 0.2 * brushSize * brushSize / 1e4;

  bool? _overlay;

  /// Maskenin yeri kırmızı gösterilsin mi. Kullanıcı seçmediyse, maskenin
  /// görünür bir etkisi olana kadar açıktır.
  bool get overlay => _overlay ?? !maskControls.any((c) => valueOf(c) != 0);
  set overlay(bool v) {
    _overlay = v;
    notifyListeners();
  }

  int? get shownMask =>
      _masking && !_showOriginal && overlay ? maskIndex : null;

  void selectMask(int? i) {
    _mask = i;
    _overlay = null;
    final m = mask;
    _tool = m == null || m['kind'] == 'brush' ? MaskTool.add : MaskTool.shape;
    endGesture();
    notifyListeners();
  }

  /// Gökyüzü ve kişi önce fotoğrafta aranır; bulunamazsa maske eklenmez.
  Future<void> addMask(String kind) async {
    if (!ready || masks.length >= maxMasks) return;
    if (isFound(kind)) {
      final sky = kind == 'sky';
      final found = await _task(
        sky ? tr('Gökyüzü aranıyor…') : tr('Kişiler aranıyor…'),
        () async {
          if (await photo!.find(kind, settings) < 0.002) {
            throw EngineException(
              sky
                  ? tr('Bu fotoğrafta gökyüzü bulunamadı.')
                  : tr('Bu fotoğrafta kişi bulunamadı.'),
            );
          }
        },
      );
      if (!found || _disposed || !_masking) return;
    }
    final all = masks;
    _apply({
      ...settings,
      'masks': [...all, newMask(kind, sourceMap, outputSize)],
    });
    selectMask(all.length);
  }

  void removeMask(int i) {
    _setMasks(masks..removeAt(i));
    selectMask(masks.isEmpty ? null : i.clamp(0, masks.length - 1));
  }

  /// Seçili maskenin ([at] verilirse onun) alanlarını değiştirir; null siler.
  void changeMask(Map<String, Object?> change, {int? at, String? gesture}) {
    final i = at ?? maskIndex;
    if (i == null) return;
    final all = masks, m = all[i];
    for (final MapEntry(:key, :value) in change.entries) {
      value == null ? m.remove(key) : m[key] = value;
    }
    _setMasks(all, gesture: gesture == null ? null : '$gesture$i');
    if (gesture == null) endGesture();
  }

  void _setMasks(List<Settings> all, {String? gesture}) => _apply(
    all.isEmpty
        ? ({...settings}..remove('masks'))
        : {...settings, 'masks': all},
    gesture: gesture,
  );

  /// Kırpılmış çıktı ile kaynak fotoğraf arasındaki dönüşüm.
  SourceMap get sourceMap => SourceMap(photo!.info.width, photo!.info.height, {
    for (final e in settings.entries)
      if (_geometry.contains(e.key)) e.key: e.value,
  });

  SourceMap? _strokeMap;
  List<double> _points = const [];

  /// Fırça darbesi. Konumlar çıktı pikselidir.
  void beginStroke(ui.Offset at) {
    if (!ready || showOriginal || mask == null || tool == MaskTool.shape) {
      return;
    }
    endGesture();
    _strokeMap = sourceMap;
    _points = [];
    _stroke(at);
  }

  void extendStroke(ui.Offset at) {
    if (_strokeMap != null) _stroke(at);
  }

  void endStroke() {
    _strokeMap = null;
    endGesture();
  }

  void _stroke(ui.Offset at) {
    final map = _strokeMap!, q = map.toSource(at);
    final first = _points.isEmpty;
    if (!first) {
      final n = _points.length;
      final dx = (q.dx - _points[n - 2]) * map.width;
      final dy = (q.dy - _points[n - 1]) * map.height;
      // Fırçaya göre küçük adımlar sonucu değiştirmez, kaydı büyütür.
      if (ui.Offset(dx, dy).distance < brushRadius * map.long * 0.1) return;
    }
    double r(double v) => (v * 1e5).roundToDouble() / 1e5;
    _points = [..._points, r(q.dx), r(q.dy)];
    final old = mask?['strokes'] as List? ?? const [];
    changeMask({
      'strokes': [
        ...first ? old : old.take(old.length - 1),
        {
          'radius': brushRadius,
          'feather': brushFeather,
          'flow': brushFlow,
          'erase': tool == MaskTool.erase,
          'points': _points,
        },
      ],
    }, gesture: 'stroke');
  }

  // ---- Leke silme ----

  bool _healing = false;
  bool get healing => _healing;
  set healing(bool v) {
    if (v == _healing || photo == null) return;
    _healing = v;
    _cropping = _masking = _showOriginal = false;
    _heal = null;
    _healPath = const [];
    endGesture();
    // Kapatılan yerlerin kaynakları da öğrenilsin.
    _refresh();
  }

  double _healSize = 30;
  double get healSize => _healSize;
  set healSize(double v) {
    _healSize = v.clamp(1, 100);
    notifyListeners();
  }

  /// Fırçanın yarıçapı, çıktı pikseli.
  double get healRadius =>
      (0.001 + 0.07 * _healSize * _healSize / 1e4) *
      photo!.info.width.clamp(photo!.info.height, double.infinity);

  bool _showHeals = true;
  bool get showHeals => _showHeals;
  set showHeals(bool v) {
    _showHeals = v;
    if (!v) _heal = null;
    notifyListeners();
  }

  List<Settings> get heals => [
    for (final h in settings['heals'] as List? ?? const [])
      Settings.from(h as Map),
  ];
  int? _heal;

  /// Seçili lekenin sırası; geri alma ile silinmiş olabilir.
  int? get healIndex => switch (_heal) {
    final i? when i < heals.length => i,
    _ => null,
  };
  Settings? get heal => switch (healIndex) {
    final i? => heals[i],
    null => null,
  };
  void selectHeal(int? i) {
    _heal = i;
    notifyListeners();
  }

  /// Motorun seçtiği kaynaklar.
  List<ui.Offset> _sources = const [];

  /// Konumları etkileyen ayarlar.
  Settings get _placing => {
    for (final e in settings.entries)
      if (_frame.contains(e.key)) e.key: e.value,
  };

  static List<ui.Offset> _offsets(Object? v) {
    final p = [for (final n in v! as List) (n as num).toDouble()];
    return [
      for (var i = 0; i + 1 < p.length; i += 2) ui.Offset(p[i], p[i + 1]),
    ];
  }

  ui.Offset? _sourceOf(int i, Settings h) => h['source'] == null
      ? _sources.elementAtOrNull(i)
      : _offsets(h['source']).single;

  (Object, Object, List<HealMark>, List<double>)? _marks;

  /// Lekelerin çıktıdaki yerleri ve yarıçapları (çıktı pikseli).
  (List<HealMark>, List<double>) get healMarks {
    if (_marks case (final s, final src, final m, final r)
        when identical(s, settings) && identical(src, _sources)) {
      return (m, r);
    }
    final i = photo!.info;
    final long = i.width > i.height ? i.width : i.height;
    final all = heals;
    // Tek çağrıda çevir: her leke için çizgi, bir yarıçap noktası, kaynak.
    final flat = <ui.Offset>[];
    for (final (n, h) in all.indexed) {
      final path = _offsets(h['points']), by = _sourceOf(n, h);
      flat
        ..addAll(path)
        ..add(
          path.first +
              ui.Offset((h['radius']! as num) * long / i.width.toDouble(), 0),
        )
        ..addAll([
          if (by != null)
            for (final p in path) p + by,
        ]);
    }
    final out = photo!.locate(_placing, flat, toSource: false);
    final marks = <HealMark>[], radii = <double>[];
    var at = 0;
    for (final (n, h) in all.indexed) {
      final count = (h['points']! as List).length ~/ 2;
      final path = out.sublist(at, at + count);
      radii.add((out[at + count] - path.first).distance);
      at += count + 1;
      final has = _sourceOf(n, h) != null;
      marks.add((
        path: path,
        source: has ? out.sublist(at, at + count) : const [],
      ));
      if (has) at += count;
    }
    _marks = (settings, _sources, marks, radii);
    return (marks, radii);
  }

  List<ui.Offset> _healPath = const [];

  /// Çizilmekte olan darbe, çıktı pikseli.
  List<ui.Offset> get healPath => _healPath;

  void beginHeal(ui.Offset at) {
    if (!ready || showOriginal) return;
    endGesture();
    _heal = null;
    _healPath = [at];
    notifyListeners();
  }

  void extendHeal(ui.Offset at) {
    if (_healPath.isEmpty ||
        (at - _healPath.last).distance < healRadius * 0.25) {
      return;
    }
    _healPath = [..._healPath, at];
    notifyListeners();
  }

  static double _round(double v) => (v * 1e5).roundToDouble() / 1e5;

  /// Darbe bitince leke bir kerede kapatılır.
  void endHeal() {
    final path = _healPath;
    if (path.isEmpty || !ready) return;
    _healPath = const [];
    final i = photo!.info;
    final out = photo!.locate(_placing, [
      ...path,
      path.first + ui.Offset(healRadius, 0),
    ], toSource: true);
    final edge = out.removeLast() - out.first;
    final all = heals;
    _setHeals([
      ...all,
      {
        'points': [
          for (final p in out) ...[_round(p.dx), _round(p.dy)],
        ],
        'radius':
            ui.Offset(edge.dx * i.width, edge.dy * i.height).distance /
            (i.width > i.height ? i.width : i.height),
      },
    ]);
    endGesture();
    selectHeal(all.length);
  }

  (Settings, ui.Offset grab, ui.Offset source)? _healDrag;

  /// Seçili lekeyi ya da kaynağını tutar.
  void grabHeal(ui.Offset at) {
    final i = healIndex;
    if (i == null || !ready) return;
    endGesture();
    final h = heals[i];
    _healDrag = (
      h,
      photo!.locate(_placing, [at], toSource: true).single,
      _sourceOf(i, h) ?? ui.Offset.zero,
    );
  }

  void dragHeal(ui.Offset at, {required bool source}) {
    final i = healIndex;
    if ((_healDrag, i) case ((final h, final grab, final from), final i?)) {
      final d = photo!.locate(_placing, [at], toSource: true).single - grab;
      _setHeals(
        heals
          ..[i] = {
            ...h,
            if (source)
              'source': [_round(from.dx + d.dx), _round(from.dy + d.dy)]
            else
              'points': [
                for (final p in _offsets(h['points'])) ...[
                  _round(p.dx + d.dx),
                  _round(p.dy + d.dy),
                ],
              ],
          },
        gesture: 'heal$i$source',
      );
    }
  }

  void autoHeal() {
    final i = healIndex;
    if (i == null) return;
    _setHeals(heals..[i].remove('source'));
    endGesture();
  }

  void removeHeal() {
    final i = healIndex;
    if (i == null) return;
    _setHeals(heals..removeAt(i));
    endGesture();
    selectHeal(null);
  }

  void _setHeals(List<Settings> all, {String? gesture}) => _apply(
    all.isEmpty
        ? ({...settings}..remove('heals'))
        : {...settings, 'heals': all},
    gesture: gesture,
  );

  // ---- Geri alma ----

  final _undo = <Settings>[], _redo = <Settings>[];
  String? _gesture;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void _apply(Settings next, {String? gesture}) {
    if (gesture == null || gesture != _gesture) {
      _undo.add(settings);
      if (_undo.length > 200) _undo.removeAt(0);
    }
    _gesture = gesture;
    _redo.clear();
    settings = next;
    _saveSoon();
    _refresh();
  }

  void endGesture() => _gesture = null;
  void undo() => _step(_undo, _redo);
  void redo() => _step(_redo, _undo);
  void _step(List<Settings> from, List<Settings> to) {
    if (from.isEmpty || busy != null) return;
    to.add(settings);
    settings = from.removeLast();
    endGesture();
    _saveSoon();
    _refresh();
  }

  // ---- Kayıt ----

  String? _key;
  Timer? _saveTimer;
  Future<void> _saving = Future.value();

  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () => flush());
  }

  /// Bekleyen kaydı hemen yazar. Yazmalar sıraya girer, birbirini ezmez.
  Future<void> flush() {
    final key = _key, p = photo;
    if (_saveTimer != null && key != null && p != null) {
      _saveTimer!.cancel();
      _saveTimer = null;
      _stale = true;
      _saving = _store
          .update(key, p.path, settings: settings, source: this)
          .catchError((Object e) {
            error = tr('Ayarlar kaydedilemedi: {e}', {'e': e});
            if (!_disposed) notifyListeners();
          });
    }
    return _saving;
  }

  /// Küçük resim eski ayarları gösteriyor.
  bool _stale = false;

  /// Kaydeder ve küçük resmi yeniler.
  Future<void> leave() async {
    await flush();
    final key = _key, p = photo;
    if (!_stale || key == null || p == null) return;
    _stale = false;
    try {
      await onLeave?.call(p, key, settings);
    } catch (e) {
      debugPrint('Küçük resim yenilenemedi: $e');
    }
  }

  /// Açık fotoğrafın ayarları galeriden (toplu işlemle) değişti.
  void _onStored(EditChange c) {
    final next = c.settings;
    if (next == null || c.source == this || c.key != _key) return;
    if (jsonEncode(next) == jsonEncode(settings)) return;
    _undo.add(settings);
    _redo.clear();
    settings = next;
    endGesture();
    _refresh();
  }

  /// Açılmakta olan dosya.
  String? opening;

  Future<void> open(String path) async {
    if (busy != null) return;
    opening = path;
    await _task(tr('Fotoğraf açılıyor…'), () => _open(path));
    opening = null;
  }

  Future<void> _open(String path) async {
    await leave();
    final next = await Photo.open(path);
    final key = await Worker.main.run(() => EditStore.fingerprint(path));
    final saved = (await _store.load(key)).settings;
    final old = photo;
    photo = next;
    _key = key;
    settings = saved;
    _undo.clear();
    _redo.clear();
    endGesture();
    _cropping = false;
    _masking = _healing = false;
    _mask = _heal = null;
    _sources = const [];
    _healPath = const [];
    _overlay = null;
    _showOriginal = false;
    cropAspect = null;
    _view = null;
    frame?.image.dispose();
    frame = null;
    histogram = null;
    unawaited(old?.close());
  }

  Future<bool> export(
    String path, [
    ExportOptions options = const ExportOptions(),
  ]) => _task(
    tr('Kaydediliyor…'),
    () => photo!.exportJpeg(settings, path, options: options),
  );

  void clearError() => error = null;

  Future<bool> _task(String label, Future<void> Function() job) async {
    if (busy != null) return false;
    busy = label;
    error = null;
    notifyListeners();
    String? failure;
    try {
      await job();
    } catch (e) {
      failure = error = '$e';
    }
    busy = null;
    if (!_disposed) notifyListeners();
    return failure == null;
  }

  // ---- Önizleme ----

  /// Görüntü alanı neyi göstermek istediğini bildirir. Çizim sırasında
  /// çağrılabilir; dinleyicileri hemen uyarmaz.
  void setView(ViewSpec v) {
    if (v == _view) return;
    _view = v;
    _dirty = true;
    if (!_rendering) scheduleMicrotask(_start);
  }

  void _refresh() {
    _dirty = true;
    notifyListeners();
    _start();
  }

  void _start() {
    if (!_rendering) unawaited(_loop());
  }

  /// Aynı anda tek kare işlenir; bu sırada gelen değişikliklerden yalnızca
  /// sonuncusu çizilir. Kaydırıcı hızlı oynatılınca kuyruk birikmez.
  Future<void> _loop() async {
    _rendering = true;
    while (_dirty && !_disposed && photo != null && _view != null) {
      _dirty = false;
      final p = photo!, view = _view!;
      final size = view.uncropped ? frameSize : outputSize;
      final watch = Stopwatch()..start();
      try {
        final f = await p.render(
          _showOriginal
              ? {
                  for (final e in settings.entries)
                    if (_frame.contains(e.key)) e.key: e.value,
                }
              : settings,
          view,
        );
        final next = await _decode(f.pixels, view);
        if (_disposed || photo != p) {
          next.dispose();
          continue;
        }
        frame?.image.dispose();
        frame = RenderedFrame(next, view, size);
        histogram = f.histogram;
        frameTime = watch.elapsed;
        if (_healing && !_showOriginal) {
          final sources = await p.healSources(settings);
          if (photo == p) _sources = sources;
        }
      } catch (e) {
        // Fotoğraf bu arada değiştiyse eski kareye ait hata önemsizdir.
        if (photo == p) error = '$e';
      }
      if (!_disposed) notifyListeners();
    }
    _rendering = false;
  }

  static Future<ui.Image> _decode(Uint8List px, ViewSpec v) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      px,
      v.width,
      v.height,
      ui.PixelFormat.rgba8888,
      c.complete,
    );
    return c.future;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flush());
    unawaited(_sub.cancel());
    frame?.image.dispose();
    unawaited(photo?.close());
    super.dispose();
  }
}
