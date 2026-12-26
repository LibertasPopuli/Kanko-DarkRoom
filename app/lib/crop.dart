import 'dart:math' as math;
import 'dart:ui';

import 'engine.dart';

const fullCrop = Rect.fromLTWH(0, 0, 1, 1);

/// Kırpma çerçevesinin tutulan yeri: -1 sol/üst, 1 sağ/alt, 0 orta.
typedef Grip = ({int x, int y});
const moveGrip = (x: 0, y: 0);

bool _inside(Size frame, double angle, Rect r) {
  if (r.left < -1e-9 || r.top < -1e-9) return false;
  if (r.right > 1 + 1e-9 || r.bottom > 1 + 1e-9) return false;
  return (fitCrop(frame, angle, r).width - r.width).abs() < 1e-6;
}

/// [from] ile [to] arasında fotoğrafın dışına taşmayan en ileri nokta.
Rect _towards(Size frame, double angle, Rect from, Rect to) {
  if (_inside(frame, angle, to)) return to;
  var lo = 0.0, hi = 1.0;
  for (var i = 0; i < 16; i++) {
    final mid = (lo + hi) / 2;
    if (_inside(frame, angle, Rect.lerp(from, to, mid)!)) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return Rect.lerp(from, to, lo)!;
}

/// Çerçeveyi sürükler. [r] ve [delta] 0..1 ölçeğinde, [frame] piksel boyutu,
/// [aspect] kilitliyse piksel cinsinden en/boy.
Rect dragCrop(
  Rect r,
  Grip grip,
  Offset delta, {
  required Size frame,
  double angle = 0,
  double? aspect,
}) {
  // Eksenler ayrı denenir; kenara dayanınca diğer yönde kaymaya devam eder.
  if (grip == moveGrip) {
    final a = _towards(frame, angle, r, r.shift(Offset(delta.dx, 0)));
    return _towards(frame, angle, a, a.shift(Offset(0, delta.dy)));
  }
  const min = 0.03;
  Rect resize(double dx, double dy) => Rect.fromLTRB(
    grip.x < 0 ? math.min(r.left + dx, r.right - min) : r.left,
    grip.y < 0 ? math.min(r.top + dy, r.bottom - min) : r.top,
    grip.x > 0 ? math.max(r.right + dx, r.left + min) : r.right,
    grip.y > 0 ? math.max(r.bottom + dy, r.top + min) : r.bottom,
  );
  if (aspect == null) {
    final a = _towards(frame, angle, r, resize(delta.dx, 0));
    final b = resize(delta.dx, delta.dy);
    return _towards(
      frame,
      angle,
      a,
      Rect.fromLTRB(a.left, b.top, a.right, b.bottom),
    );
  }
  // 0..1 ölçeğindeki en/boy.
  final k = aspect * frame.height / frame.width;
  final t = resize(delta.dx, delta.dy);
  final w = switch (grip) {
    (x: 0, y: _) => t.height * k,
    (x: _, y: 0) => t.width,
    _ => math.max(t.width, t.height * k),
  };
  final h = w / k;
  final left = switch (grip.x) {
    < 0 => r.right - w,
    0 => r.center.dx - w / 2,
    _ => r.left,
  };
  final top = switch (grip.y) {
    < 0 => r.bottom - h,
    0 => r.center.dy - h / 2,
    _ => r.top,
  };
  return _towards(frame, angle, r, Rect.fromLTWH(left, top, w, h));
}

/// [r]'nin merkezinde, onun alanına sığan en büyük [aspect] oranlı çerçeve.
Rect cropWithAspect(Rect r, Size frame, double angle, double aspect) {
  final k = aspect * frame.height / frame.width;
  final w = math.min(r.width, r.height * k);
  return fitCrop(
    frame,
    angle,
    Rect.fromCenter(center: r.center, width: w, height: w / k),
  );
}
