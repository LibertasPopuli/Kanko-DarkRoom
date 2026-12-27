import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'editor.dart';
import 'engine.dart';
import 'l10n.dart';

/// Maske ekranında fotoğrafın üzerinde sürüklemenin ne yapacağı.
enum MaskTool { shape, add, erase }

const maskKinds = [
  ('sky', 'Gökyüzü', Icons.cloud_outlined),
  ('person', 'Kişi', Icons.person_outline),
  ('linear', 'Geçiş', Icons.gradient),
  ('radial', 'Daire', Icons.circle_outlined),
  ('brush', 'Fırça', Icons.brush_outlined),
];

const maskControls = [
  Control('exposure', 'Pozlama', -5, 5, digits: 2, mask: true),
  Control('contrast', 'Kontrast', -100, 100, mask: true),
  Control('highlights', 'Açık bölgeler', -100, 100, mask: true),
  Control('shadows', 'Gölgeler', -100, 100, mask: true),
  Control('temp', 'Sıcaklık', -100, 100, mask: true),
  Control('tint', 'Ton', -100, 100, mask: true),
  Control('saturation', 'Doygunluk', -100, 100, mask: true),
  Control('clarity', 'Berraklık', -100, 100, mask: true),
  Control('dehaze', 'Pus giderme', -100, 100, mask: true),
];
const maskFeather = Control(
  'feather',
  'Kenar yumuşaklığı',
  0,
  100,
  initial: 60,
  mask: true,
);

/// Yerini uygulamanın bulduğu maskeler.
bool isFound(String kind) => kind == 'sky' || kind == 'person';

/// "Daire 2" gibi; aynı türdekiler arasında numaralanır.
String maskName(List<Settings> masks, int i) {
  final kind = masks[i]['kind'];
  final n = masks.take(i + 1).where((m) => m['kind'] == kind).length;
  return '${tr(maskKinds.firstWhere((k) => k.$1 == kind).$2)} $n';
}

/// Görünen fotoğrafın ortasına yerleşen yeni maske.
Settings newMask(String kind, SourceMap map, Size out) {
  List<double> at(double x, double y) =>
      _list(map.toSource(Offset(out.width * x, out.height * y)));
  final k = map.scale / map.long;
  return switch (kind) {
    'linear' => {'kind': kind, 'a': at(0.5, 0.2), 'b': at(0.5, 0.6)},
    'radial' => {
      'kind': kind,
      'center': at(0.5, 0.5),
      'radius': [out.width * 0.25 * k, out.height * 0.25 * k],
      'angle': map.turn,
      'feather': maskFeather.initial,
    },
    _ => {'kind': kind},
  };
}

List<double> _list(Offset p) => [p.dx, p.dy];
Offset _point(Object? v) {
  final [x, y] = [for (final n in v! as List) (n as num).toDouble()];
  return Offset(x, y);
}

/// Maskenin tutamaçları, çıktı pikseli. Doğrusal: başlangıç, bitiş, orta.
/// Dairesel: merkez, yatay ve dikey yarıçap ucu.
List<Offset> maskHandles(Settings m, SourceMap map) {
  switch (m['kind']) {
    case 'linear':
      final a = map.toOutput(_point(m['a'])), b = map.toOutput(_point(m['b']));
      return [a, b, (a + b) / 2];
    case 'radial':
      return [
        map.toOutput(_point(m['center'])),
        _onEllipse(m, map, 0),
        _onEllipse(m, map, math.pi / 2),
      ];
    default:
      return const [];
  }
}

double _angle(Settings m) => (m['angle'] as num? ?? 0) * math.pi / 180;

/// Elipsin [t] açısındaki noktası; [k] ile küçültülür.
Offset _onEllipse(Settings m, SourceMap map, double t, [double k = 1]) {
  final r = _point(m['radius']), a = _angle(m);
  final x = r.dx * math.cos(t) * k, y = r.dy * math.sin(t) * k;
  return map.toOutput(
    _point(m['center']) +
        Offset(
          (x * math.cos(a) - y * math.sin(a)) * map.long / map.width,
          (x * math.sin(a) + y * math.cos(a)) * map.long / map.height,
        ),
  );
}

/// [handle] tutamacı [to] (çıktı pikseli) noktasına çekilince değişen alanlar.
Map<String, Object> dragHandle(
  Settings m,
  SourceMap map,
  int handle,
  Offset to,
) {
  final q = map.toSource(to);
  if (m['kind'] == 'linear') {
    final a = _point(m['a']), b = _point(m['b']);
    if (handle == 2) {
      final d = q - (a + b) / 2;
      return {'a': _list(a + d), 'b': _list(b + d)};
    }
    return {handle == 0 ? 'a' : 'b': _list(q)};
  }
  if (handle == 0) return {'center': _list(q)};
  final d = q - _point(m['center']);
  final v = Offset(d.dx * map.width, d.dy * map.height) / map.long;
  final r = _point(m['radius']), size = math.max(v.distance, 0.005);
  final turn = handle == 1 ? 0 : math.pi / 2;
  return {
    'radius': handle == 1 ? [size, r.dy] : [r.dx, size],
    'angle': (v.direction - turn) * 180 / math.pi,
  };
}

/// Seçili maskenin çizgileri ve tutamaçları.
class MaskPainter extends CustomPainter {
  MaskPainter(this.mask, this.map, this.toScreen, this.active);
  final Settings mask;
  final SourceMap map;

  /// Çıktı pikseli -> ekran.
  final Offset Function(Offset) toScreen;

  /// Şekil taşınabiliyor mu; boyarken soluk çizilir.
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final h = [for (final p in maskHandles(mask, map)) toScreen(p)];
    if (h.isEmpty) return;
    final path = Path(), soft = Path();
    if (mask['kind'] == 'linear') {
      final d = h[1] - h[0];
      final n = d.distance < 1e-3
          ? const Offset(1, 0)
          : Offset(-d.dy, d.dx) / d.distance;
      final far = n * (size.width + size.height + h[2].distance);
      for (final (to, p) in [(path, h[0]), (path, h[1]), (soft, h[2])]) {
        to
          ..moveTo((p - far).dx, (p - far).dy)
          ..lineTo((p + far).dx, (p + far).dy);
      }
      path
        ..moveTo(h[0].dx, h[0].dy)
        ..lineTo(h[1].dx, h[1].dy);
    } else {
      final inner = 1 - (mask['feather'] as num? ?? 0) / 100;
      List<Offset> ring(double k) => [
        for (var i = 0; i < 90; i++)
          toScreen(_onEllipse(mask, map, i * math.pi / 45, k)),
      ];
      path.addPolygon(ring(1), true);
      if (inner > 0) soft.addPolygon(ring(inner), true);
    }
    // Açık ve koyu fotoğrafta da görünsün diye koyu gölgeli çizgi.
    void line(Path p, double alpha) {
      final paint = Paint()..style = PaintingStyle.stroke;
      canvas
        ..drawPath(
          p,
          paint
            ..strokeWidth = 3
            ..color = Colors.black.withValues(alpha: alpha * 0.5),
        )
        ..drawPath(
          p,
          paint
            ..strokeWidth = 1.2
            ..color = Colors.white.withValues(alpha: alpha),
        );
    }

    line(path, active ? 0.95 : 0.35);
    line(soft, active ? 0.45 : 0.15);
    if (!active) return;
    for (final (i, p) in h.indexed) {
      final move = i == (mask['kind'] == 'linear' ? 2 : 0);
      canvas
        ..drawCircle(p, move ? 8 : 6.5, Paint()..color = Colors.black54)
        ..drawCircle(
          p,
          move ? 6.5 : 5,
          Paint()..color = move ? const Color(0xFFE8A04A) : Colors.white,
        );
    }
  }

  @override
  bool shouldRepaint(MaskPainter old) => true;
}

/// Fırçanın ekrandaki boyu.
class BrushCursor extends CustomPainter {
  BrushCursor(this.at, this.radius, {required this.erase}) : super(repaint: at);
  final ValueNotifier<Offset?> at;
  final double radius;
  final bool erase;

  @override
  void paint(Canvas canvas, Size size) {
    final p = at.value;
    if (p == null) return;
    final paint = Paint()..style = PaintingStyle.stroke;
    canvas
      ..drawCircle(
        p,
        radius,
        paint
          ..strokeWidth = 3
          ..color = Colors.black38,
      )
      ..drawCircle(
        p,
        radius,
        paint
          ..strokeWidth = 1.2
          ..color = Colors.white,
      )
      ..drawLine(p - const Offset(4, 0), p + const Offset(4, 0), paint);
    if (!erase) {
      canvas.drawLine(p - const Offset(0, 4), p + const Offset(0, 4), paint);
    }
  }

  @override
  bool shouldRepaint(BrushCursor old) =>
      old.radius != radius || old.erase != erase;
}
