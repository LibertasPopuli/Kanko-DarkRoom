import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'crop.dart';
import 'editor.dart';
import 'engine.dart';
import 'heal.dart';
import 'l10n.dart';
import 'mask.dart';

/// Fotoğrafı gösterir; yakınlaştırma, gezinme ve kırpma çerçevesi.
///
/// Motor yalnızca ekranda görünen bölgeyi, ekranın çözünürlüğünde üretir.
/// Böylece %100'de fotoğrafın gerçek pikselleri görünür.
class PhotoView extends StatefulWidget {
  const PhotoView({super.key, required this.editor});
  final Editor editor;
  @override
  State<PhotoView> createState() => _PhotoViewState();
}

class _PhotoViewState extends State<PhotoView> {
  static const _maxScale = 8.0;

  /// Bir fotoğraf pikselinin kaç ekran pikseli kapladığı; null ekrana sığdırır.
  double? _zoom;

  /// Ekranın ortasındaki nokta, 0..1.
  Offset _center = const Offset(0.5, 0.5);

  Editor get editor => widget.editor;

  /// Fiziksel piksel cinsinden yerleşim.
  Size _viewport = Size.zero;
  double _dpr = 1;
  Size get _size => editor.cropping ? editor.frameSize : editor.outputSize;
  double get _fit {
    final pad = (editor.cropping ? 28 : 12) * 2 * _dpr;
    return math.max(
      math.min(
        (_viewport.width - pad) / _size.width,
        (_viewport.height - pad) / _size.height,
      ),
      1e-3,
    );
  }

  double get _scale => editor.cropping ? _fit : _zoom ?? _fit;

  Offset _clamp(Offset c, double scale) {
    double axis(double v, double view, double full) {
      final half = view / full / 2;
      return half >= 0.5 ? 0.5 : v.clamp(half, 1 - half);
    }

    return Offset(
      axis(c.dx, _viewport.width, _size.width * scale),
      axis(c.dy, _viewport.height, _size.height * scale),
    );
  }

  /// Fotoğrafın sol üst köşesi (fiziksel); piksellere oturtulur ki %100 net olsun.
  Offset _origin(double scale, Offset center) {
    final o =
        _viewport.center(Offset.zero) -
        Offset(
          center.dx * _size.width * scale,
          center.dy * _size.height * scale,
        );
    return Offset(o.dx.roundToDouble(), o.dy.roundToDouble());
  }

  /// [at] (mantıksal konum) altındaki nokta yerinde kalacak şekilde yakınlaştırır.
  void _zoomAt(Offset at, double scale) {
    if (editor.cropping) return;
    final old = _scale;
    final double next = scale.clamp(_fit, math.max(_maxScale, _fit)).toDouble();
    final from = at * _dpr - _origin(old, _center);
    final px = Offset(from.dx / old, from.dy / old);
    final mid = px - (at * _dpr - _viewport.center(Offset.zero)) / next;
    setState(() {
      _zoom = next <= _fit * 1.001 ? null : next;
      _center = _clamp(
        Offset(mid.dx / _size.width, mid.dy / _size.height),
        next,
      );
    });
  }

  void _toggle(Offset at) => _zoomAt(at, _zoom == null ? 1.0 : 0);

  void _pan(Offset delta) {
    if (editor.cropping) return;
    final move = delta * _dpr / _scale;
    setState(
      () => _center = _clamp(
        _clamp(_center, _scale) -
            Offset(move.dx / _size.width, move.dy / _size.height),
        _scale,
      ),
    );
  }

  // ---- Maske ----

  bool get _brushing =>
      editor.healing ||
      editor.masking && editor.mask != null && editor.tool != MaskTool.shape;
  final _cursor = ValueNotifier<Offset?>(null);

  /// Tutulan tutamaç ve tutulan noktanın ona uzaklığı (çıktı pikseli).
  (int, Offset)? _handle;
  bool _painting = false;

  /// Sürüklenen leke: true ise kaynağı.
  bool? _healDrag;

  /// [at] altındaki leke ve kaynağının mı üstünde olduğu.
  (int, bool)? _hitHeal(Offset at) {
    if (!editor.showHeals || editor.showOriginal) return null;
    final (marks, radii) = editor.healMarks;
    final p = _toOutput(at), slack = 8 * _dpr / _scale;
    bool on(List<Offset> path, double r) {
      final reach = math.max(r, slack);
      for (var i = 0; i < path.length; i++) {
        final a = path[i], b = path[math.min(i + 1, path.length - 1)];
        final d = b - a, q = p - a;
        final t = d.distanceSquared < 1e-9
            ? 0.0
            : ((q.dx * d.dx + q.dy * d.dy) / d.distanceSquared).clamp(0.0, 1.0);
        if ((q - d * t).distance <= reach) return true;
      }
      return false;
    }

    if (editor.healIndex case final i?) {
      if (on(marks[i].source, radii[i])) return (i, true);
    }
    for (var i = marks.length - 1; i >= 0; i--) {
      // Büyük bir alanın içindeki küçük leke de silinebilsin.
      if (editor.healRadius * 2.5 > radii[i] && on(marks[i].path, radii[i])) {
        return (i, false);
      }
    }
    return null;
  }

  void _tapHeal(Offset at) {
    if (_hitHeal(at) case (final i, false)) {
      return editor.selectHeal(editor.healIndex == i ? null : i);
    }
    editor
      ..beginHeal(_toOutput(at))
      ..endHeal();
  }

  bool _startHeal(Offset at) {
    final hit = _hitHeal(_down);
    if (hit != null) {
      editor
        ..selectHeal(hit.$1)
        ..grabHeal(_toOutput(_down));
      _healDrag = hit.$2;
      return false;
    }
    editor
      ..beginHeal(_toOutput(_down))
      ..extendHeal(_toOutput(at));
    return true;
  }

  /// Basılan yer; sürükleme ancak biraz ilerleyince başlamış sayılır.
  Offset _down = Offset.zero;

  Offset _toOutput(Offset p) =>
      (p * _dpr - _origin(_scale, _clamp(_center, _scale))) / _scale;
  Offset _toScreen(Offset p) =>
      (p * _scale + _origin(_scale, _clamp(_center, _scale))) / _dpr;

  (int, Offset)? _hit(Offset at) {
    final m = editor.mask;
    if (!editor.masking || _brushing || editor.showOriginal || m == null) {
      return null;
    }
    (int, Offset)? best;
    var near = 24.0;
    for (final (i, h) in maskHandles(m, editor.sourceMap).indexed) {
      final d = (_toScreen(h) - at).distance;
      if (d < near) {
        near = d;
        best = (i, h - _toOutput(at));
      }
    }
    return best;
  }

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  double _startScale = 1;
  Offset _tap = Offset.zero;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _dpr = MediaQuery.devicePixelRatioOf(context);
      _viewport = box.biggest * _dpr;
      final scale = _scale;
      final center = _clamp(
        editor.cropping ? const Offset(0.5, 0.5) : _center,
        scale,
      );
      final origin = _origin(scale, center);
      _request(scale, origin);

      final view = GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        // Boyarken art arda tıklamalar da darbedir.
        onDoubleTapDown: _brushing ? null : (d) => _tap = d.localPosition,
        onDoubleTap: _brushing ? null : () => _toggle(_tap),
        onTapUp: _brushing
            ? (d) {
                if (editor.healing) return _tapHeal(d.localPosition);
                editor
                  ..beginStroke(_toOutput(d.localPosition))
                  ..endStroke();
              }
            : null,
        onScaleStart: (d) {
          _startScale = _scale;
          if (d.pointerCount > 1) return;
          if (editor.healing) {
            _painting = _startHeal(d.localFocalPoint);
            return;
          }
          _handle = _hit(_down);
          if (_brushing) {
            _painting = true;
            editor
              ..beginStroke(_toOutput(_down))
              ..extendStroke(_toOutput(d.localFocalPoint));
          }
        },
        onScaleEnd: (_) {
          if (_painting) {
            editor.healing ? editor.endHeal() : editor.endStroke();
          } else if (_handle != null || _healDrag != null) {
            editor.endGesture();
          }
          _painting = false;
          _handle = null;
          _healDrag = null;
        },
        onScaleUpdate: (d) {
          if (editor.cropping) return;
          if (_painting) {
            _cursor.value = d.localFocalPoint;
            final at = _toOutput(d.localFocalPoint);
            return editor.healing
                ? editor.extendHeal(at)
                : editor.extendStroke(at);
          }
          if (_healDrag case final source?) {
            _cursor.value = d.localFocalPoint;
            return editor.dragHeal(
              _toOutput(d.localFocalPoint),
              source: source,
            );
          }
          if ((_handle, editor.mask) case ((final i, final grab), final m?)) {
            final to = _toOutput(d.localFocalPoint) + grab;
            return editor.changeMask(
              dragHandle(m, editor.sourceMap, i, to),
              gesture: 'handle$i',
            );
          }
          if (d.scale != 1) {
            _zoomAt(d.localFocalPoint, _startScale * d.scale);
          }
          _pan(d.focalPointDelta);
        },
        child: Listener(
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) {
              if (_brushing && HardwareKeyboard.instance.isShiftPressed) {
                final by = e.scrollDelta.dx + e.scrollDelta.dy;
                editor.healing
                    ? editor.healSize -= by / 25
                    : editor.setBrush(size: editor.brushSize - by / 25);
                return;
              }
              _zoomAt(
                e.localPosition,
                _scale * math.exp(-e.scrollDelta.dy / 400),
              );
            }
          },
          // Boyarken de sağ veya orta düğmeyle gezilebilsin.
          onPointerDown: (e) => _down = e.localPosition,
          onPointerMove: (e) {
            const pan = kSecondaryMouseButton | kMiddleMouseButton;
            if (e.buttons & pan != 0) _pan(e.localDelta);
          },
          child: CustomPaint(
            size: Size.infinite,
            painter: _FramePainter(editor.frame, _size, origin, scale, _dpr),
          ),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          ClipRect(
            child: MouseRegion(
              cursor: _brushing ? SystemMouseCursors.none : MouseCursor.defer,
              onHover: (e) => _cursor.value = e.localPosition,
              onExit: (_) => _cursor.value = null,
              child: view,
            ),
          ),
          if (editor.healing && !editor.showOriginal)
            IgnorePointer(
              child: ClipRect(
                child: CustomPaint(
                  painter: _healPainter(scale / _dpr),
                  foregroundPainter: BrushCursor(
                    _cursor,
                    editor.healRadius * scale / _dpr,
                    erase: false,
                  ),
                ),
              ),
            ),
          if (editor.masking && !editor.showOriginal)
            if (editor.mask case final m?)
              IgnorePointer(
                child: ClipRect(
                  child: CustomPaint(
                    painter: MaskPainter(
                      m,
                      editor.sourceMap,
                      _toScreen,
                      !_brushing,
                    ),
                    foregroundPainter: _brushing
                        ? BrushCursor(
                            _cursor,
                            editor.brushRadius *
                                editor.sourceMap.long /
                                editor.sourceMap.scale *
                                scale /
                                _dpr,
                            erase: editor.tool == MaskTool.erase,
                          )
                        : null,
                  ),
                ),
              ),
          if (editor.cropping)
            CropOverlay(
              editor: editor,
              area: (origin / _dpr) & (_size * scale / _dpr),
            )
          else
            Positioned(
              left: 12,
              bottom: 8,
              child: TextButton(
                style: TextButton.styleFrom(backgroundColor: Colors.black54),
                onPressed: () => _toggle(box.biggest.center(Offset.zero)),
                child: Text(
                  '${_zoom == null ? '${tr('Sığdır')} · ' : ''}'
                  '${tr('%{n}', {'n': (scale * 100).round()})}',
                ),
              ),
            ),
        ],
      );
    },
  );

  HealPainter _healPainter(double k) {
    final (marks, radii) = editor.showHeals
        ? editor.healMarks
        : (const <HealMark>[], const <double>[]);
    List<Offset> place(List<Offset> p) => [for (final q in p) _toScreen(q)];
    return HealPainter(
      [for (final m in marks) (path: place(m.path), source: place(m.source))],
      [for (final r in radii) r * k],
      editor.healIndex,
      place(editor.healPath),
      editor.healRadius * k,
    );
  }

  void _request(double scale, Offset origin) {
    if (_viewport.isEmpty) return;
    final full = Offset.zero & _size;
    final seen = Rect.fromLTRB(
      (-origin.dx / scale).floorToDouble(),
      (-origin.dy / scale).floorToDouble(),
      ((_viewport.width - origin.dx) / scale).ceilToDouble(),
      ((_viewport.height - origin.dy) / scale).ceilToDouble(),
    ).intersect(full);
    if (seen.width < 1 || seen.height < 1) return;
    // %100'ün üstünde fazladan piksel üretmenin anlamı yok; büyütmeyi ekran yapar.
    final k = math.min(scale, 4096 / seen.longestSide).clamp(0.0, 1.0);
    editor.setView(
      ViewSpec(
        seen,
        math.max((seen.width * k).round(), 1),
        math.max((seen.height * k).round(), 1),
        uncropped: editor.cropping,
        showMask: editor.shownMask,
      ),
    );
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter(this.frame, this.size, this.origin, this.scale, this.dpr);
  final RenderedFrame? frame;
  final Size size;
  final Offset origin;
  final double scale, dpr;

  @override
  void paint(Canvas canvas, Size area) {
    final f = frame;
    if (f == null) return;
    canvas.scale(1 / dpr);
    var k = scale;
    var o = origin;
    if (f.outputSize != size) {
      // Kırpma az önce değişti, yeni kare yolda: eskisini kendi oranında göster.
      final now = origin & (size * scale);
      k = math.min(
        now.width / f.outputSize.width,
        now.height / f.outputSize.height,
      );
      o =
          now.center -
          Offset(f.outputSize.width * k / 2, f.outputSize.height * k / 2);
    }
    final r = f.view.rect;
    canvas.drawImageRect(
      f.image,
      Offset.zero & Size(f.image.width.toDouble(), f.image.height.toDouble()),
      Rect.fromLTWH(
        o.dx + r.left * k,
        o.dy + r.top * k,
        r.width * k,
        r.height * k,
      ),
      Paint()
        // Büyütmede pikseller olduğu gibi görünsün.
        ..filterQuality = k >= 2 ? FilterQuality.none : FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      old.frame != frame ||
      old.size != size ||
      old.origin != origin ||
      old.scale != scale ||
      old.dpr != dpr;
}

/// Kırpma çerçevesi. [area], fotoğrafın ekrandaki yeri.
class CropOverlay extends StatefulWidget {
  const CropOverlay({super.key, required this.editor, required this.area});
  final Editor editor;
  final Rect area;
  @override
  State<CropOverlay> createState() => _CropOverlayState();
}

class _CropOverlayState extends State<CropOverlay> {
  Grip? _grip;
  late Rect _start;
  Offset _moved = Offset.zero;

  Rect get _onScreen {
    final c = widget.editor.crop, a = widget.area;
    return Rect.fromLTWH(
      a.left + c.left * a.width,
      a.top + c.top * a.height,
      c.width * a.width,
      c.height * a.height,
    );
  }

  Grip? _hit(Offset p) {
    const reach = 22.0;
    final r = _onScreen;
    if (!r.inflate(reach).contains(p)) return null;
    int side(double v, double lo, double hi) {
      // Küçük çerçevede ortadan tutup taşımaya da yer kalsın.
      final m = math.min(reach, (hi - lo) / 4);
      return v < lo + m
          ? -1
          : v > hi - m
          ? 1
          : 0;
    }

    return (x: side(p.dx, r.left, r.right), y: side(p.dy, r.top, r.bottom));
  }

  MouseCursor _cursor = MouseCursor.defer;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: _cursor,
    onHover: (e) {
      final c = switch (_hit(e.localPosition)) {
        null => MouseCursor.defer,
        moveGrip => SystemMouseCursors.move,
        (x: 0, y: _) => SystemMouseCursors.resizeUpDown,
        (x: _, y: 0) => SystemMouseCursors.resizeLeftRight,
        (:final x, :final y) =>
          x == y
              ? SystemMouseCursors.resizeUpLeftDownRight
              : SystemMouseCursors.resizeUpRightDownLeft,
      };
      if (c != _cursor) setState(() => _cursor = c);
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onPanStart: (d) {
        _grip = _hit(d.localPosition);
        _start = widget.editor.crop;
        _moved = Offset.zero;
      },
      onPanUpdate: (d) {
        final g = _grip;
        if (g == null) return;
        _moved += d.delta;
        final e = widget.editor;
        e.setCrop(
          dragCrop(
            _start,
            g,
            Offset(
              _moved.dx / widget.area.width,
              _moved.dy / widget.area.height,
            ),
            frame: e.frameSize,
            angle: e.valueOf(angle),
            aspect: e.cropAspect,
          ),
        );
      },
      onPanEnd: (_) => widget.editor.endGesture(),
      onPanCancel: widget.editor.endGesture,
      child: CustomPaint(size: Size.infinite, painter: _CropPainter(_onScreen)),
    ),
  );
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.rect);
  final Rect rect;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(rect),
      Paint()..color = const Color(0xB0121212),
    );
    final thin = Paint()
      ..color = Colors.white38
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = rect.left + rect.width * i / 3;
      final y = rect.top + rect.height * i / 3;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), thin);
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), thin);
    }
    canvas.drawRect(
      rect,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final thick = Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.square;
    final l = math.min(18.0, rect.shortestSide / 3);
    for (final (c, sx, sy) in [
      (rect.topLeft, 1, 1),
      (rect.topRight, -1, 1),
      (rect.bottomLeft, 1, -1),
      (rect.bottomRight, -1, -1),
    ]) {
      canvas.drawLine(c, c + Offset(l * sx, 0), thick);
      canvas.drawLine(c, c + Offset(0, l * sy), thick);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.rect != rect;
}
