import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'editor.dart';
import 'engine.dart';

/// Düzenleme araçları.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.editor});
  final Editor editor;

  @override
  Widget build(BuildContext context) {
    final small = _small(context);
    final i = editor.photo!.info;
    final out = editor.outputSize;
    final shot = [
      if (i.iso > 0) 'ISO ${i.iso.round()}',
      if (i.shutter > 0)
        i.shutter < 0.4
            ? '1/${(1 / i.shutter).round()} sn'
            : '${i.shutter.toStringAsFixed(1)} sn',
      if (i.aperture > 0) 'f/${i.aperture.toStringAsFixed(1)}',
      if (i.focal > 0) '${i.focal.round()} mm',
    ].join('  ');
    return ListView(
      key: const PageStorageKey('panel'),
      padding: const EdgeInsets.all(16),
      children: [
        SizedBox(
          height: 90,
          child: CustomPaint(painter: HistogramPainter(editor.histogram)),
        ),
        const SizedBox(height: 8),
        if (i.camera.isNotEmpty) Text(i.camera, style: small),
        if (shot.isNotEmpty) Text(shot, style: small),
        Text('${out.width.round()} × ${out.height.round()}', style: small),
        if (i.damaged)
          Text(
            'Dosya hasarlı: görüntünün bir kısmı okunamadı.',
            style: small.copyWith(color: Theme.of(context).colorScheme.error),
          ),
        Section(
          title: 'Beyaz dengesi',
          editor: editor,
          keys: [for (final c in whiteBalance) c.key],
          child: _sliders(whiteBalance),
        ),
        Section(
          title: 'Işık',
          editor: editor,
          keys: [for (final c in light) c.key],
          child: _sliders(light),
        ),
        Section(
          title: 'Ton eğrisi',
          editor: editor,
          keys: const ['curve'],
          child: CurveEditor(editor: editor),
        ),
        Section(
          title: 'Renk',
          editor: editor,
          keys: [for (final c in colour) c.key],
          child: _sliders(colour),
        ),
        Section(
          title: 'Renk karıştırıcı (HSL)',
          editor: editor,
          keys: const ['hue', 'sat', 'lum'],
          child: HslMixer(editor: editor),
        ),
        const SizedBox(height: 16),
        Text(
          '${i.gpu}\nKare: ${editor.frameTime?.inMilliseconds ?? '–'} ms',
          style: small,
        ),
      ],
    );
  }

  Widget _sliders(List<Control> controls) => Column(
    children: [
      for (final c in controls) ControlSlider(editor: editor, control: c),
    ],
  );
}

TextStyle _small(BuildContext context) =>
    Theme.of(context).textTheme.bodySmall!.copyWith(color: Colors.white60);

/// Açılıp kapanan bölüm; değişiklik varsa sıfırlama düğmesi gösterir.
class Section extends StatefulWidget {
  const Section({
    super.key,
    required this.title,
    required this.editor,
    required this.keys,
    required this.child,
  });
  final String title;
  final Editor editor;
  final List<String> keys;
  final Widget child;
  @override
  State<Section> createState() => _SectionState();
}

class _SectionState extends State<Section> {
  bool _open = true;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 8),
      InkWell(
        onTap: () => setState(() => _open = !_open),
        child: SizedBox(
          height: 36,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              if (widget.keys.any(widget.editor.settings.containsKey))
                IconButton(
                  tooltip: '${widget.title}: sıfırla',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: () => widget.editor.resetKeys(widget.keys),
                  icon: const Icon(Icons.restart_alt),
                ),
              Icon(
                _open ? Icons.expand_less : Icons.expand_more,
                size: 20,
                color: Colors.white60,
              ),
            ],
          ),
        ),
      ),
      if (_open) widget.child,
    ],
  );
}

class ControlSlider extends StatelessWidget {
  const ControlSlider({
    super.key,
    required this.editor,
    required this.control,
    this.swatch,
  });
  final Editor editor;
  final Control control;
  final Color? swatch;

  @override
  Widget build(BuildContext context) {
    final c = control;
    final v = editor.valueOf(c);
    // Sıcaklıkta eşit adım eşit renk değişimi versin diye logaritmik ölçek.
    final log = c.key == temp.key;
    double enc(double x) => log ? math.log(x) : x;
    double dec(double x) => log ? math.exp(x) : x;
    final enabled = editor.busy == null && !editor.showOriginal;
    return GestureDetector(
      // Çift tıklama varsayılana döndürür.
      onDoubleTap: enabled ? () => editor.reset(c) : null,
      child: Column(
        children: [
          Row(
            children: [
              if (swatch case final color?)
                Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
              Expanded(child: Text(c.label)),
              Text(
                '${v > 0 && !log ? '+' : ''}${v.toStringAsFixed(c.digits)}'
                '${log
                    ? ' K'
                    : c.key == angle.key
                    ? '°'
                    : ''}',
              ),
            ],
          ),
          Slider(
            padding: const EdgeInsets.symmetric(vertical: 8),
            min: enc(c.min),
            max: enc(c.max),
            value: enc(v.clamp(c.min, c.max)),
            semanticFormatterCallback: (x) => dec(x).toStringAsFixed(c.digits),
            onChanged: enabled ? (x) => editor.set(c, dec(x)) : null,
            onChangeEnd: (_) => editor.endGesture(),
          ),
        ],
      ),
    );
  }
}

class HslMixer extends StatefulWidget {
  const HslMixer({super.key, required this.editor});
  final Editor editor;
  @override
  State<HslMixer> createState() => _HslMixerState();
}

class _HslMixerState extends State<HslMixer> {
  String _key = 'hue';

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 12, top: 4),
        child: SegmentedButton<String>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(EdgeInsets.zero),
            textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 13)),
          ),
          segments: const [
            ButtonSegment(value: 'hue', label: Text('Ton')),
            ButtonSegment(value: 'sat', label: Text('Doygunluk')),
            ButtonSegment(value: 'lum', label: Text('Işık')),
          ],
          selected: {_key},
          onSelectionChanged: (s) => setState(() => _key = s.first),
        ),
      ),
      for (final (i, (name, color)) in hslColours.indexed)
        ControlSlider(
          key: ValueKey('$_key$i'),
          editor: widget.editor,
          control: Control(_key, name, -100, 100, index: i),
          swatch: color,
        ),
    ],
  );
}

class CurveEditor extends StatefulWidget {
  const CurveEditor({super.key, required this.editor});
  final Editor editor;
  @override
  State<CurveEditor> createState() => _CurveEditorState();
}

class _CurveEditorState extends State<CurveEditor> {
  static const _channels = {
    'rgb': ('Tümü', Colors.white),
    'r': ('Kırmızı', Color(0xFFE05050)),
    'g': ('Yeşil', Color(0xFF50C060)),
    'b': ('Mavi', Color(0xFF6090FF)),
  };
  static const _gap = 0.02;
  static const _maxPoints = 16;

  String _channel = 'rgb';
  int? _drag;
  ({Duration at, Offset where})? _lastTap;

  List<List<double>> get _points => widget.editor.curvePoints(_channel);

  void _down(PointerDownEvent e, double side) {
    if (widget.editor.busy != null || widget.editor.showOriginal) return;
    final pts = _points;
    Offset px(List<double> q) => Offset(q[0] * side, (1 - q[1]) * side);
    final near = [
      for (var i = 0; i < pts.length; i++)
        if ((px(pts[i]) - e.localPosition).distance < 16) i,
    ].firstOrNull;
    final last = _lastTap;
    _lastTap = (at: e.timeStamp, where: e.localPosition);
    final twice =
        last != null &&
        e.timeStamp - last.at < kDoubleTapTimeout &&
        (last.where - e.localPosition).distance < 16;
    if (near != null && twice) {
      // Çift tıklama noktayı siler; uçlar yerine döner.
      _lastTap = null;
      if (near == 0) {
        pts[0] = [0, 0];
      } else if (near == pts.length - 1) {
        pts[near] = [1, 1];
      } else {
        pts.removeAt(near);
      }
      widget.editor.setCurve(_channel, pts);
      widget.editor.endGesture();
      return;
    }
    if (near != null) {
      setState(() => _drag = near);
      return;
    }
    if (pts.length >= _maxPoints) return;
    final x = (e.localPosition.dx / side).clamp(0.0, 1.0);
    final i = pts.indexWhere((q) => q[0] > x);
    final at = i < 0 ? pts.length : i;
    if (at > 0 && x - pts[at - 1][0] < _gap) return;
    if (at < pts.length && pts[at][0] - x < _gap) return;
    pts.insert(at, [x, (1 - e.localPosition.dy / side).clamp(0.0, 1.0)]);
    widget.editor.setCurve(_channel, pts);
    setState(() => _drag = at);
  }

  void _move(PointerMoveEvent e, double side) {
    final i = _drag;
    if (i == null) return;
    final pts = _points;
    if (i >= pts.length) return;
    final lo = i == 0 ? 0.0 : pts[i - 1][0] + _gap;
    final hi = i == pts.length - 1 ? 1.0 : pts[i + 1][0] - _gap;
    pts[i] = [
      (e.localPosition.dx / side).clamp(lo, math.max(lo, hi)),
      (1 - e.localPosition.dy / side).clamp(0.0, 1.0),
    ];
    widget.editor.setCurve(_channel, pts);
  }

  void _up() {
    widget.editor.endGesture();
    if (_drag != null) setState(() => _drag = null);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          for (final MapEntry(key: k, value: (name, color))
              in _channels.entries)
            Expanded(
              child: TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  foregroundColor: color,
                  backgroundColor: k == _channel ? Colors.white12 : null,
                ),
                onPressed: () => setState(() => _channel = k),
                child: Text(name, maxLines: 1),
              ),
            ),
        ],
      ),
      const SizedBox(height: 8),
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: AspectRatio(
            aspectRatio: 1,
            child: LayoutBuilder(
              builder: (context, box) {
                final side = box.maxWidth;
                // Dokunmayı panelin kaydırmasından önce kap.
                return RawGestureDetector(
                  gestures: {
                    EagerGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                          EagerGestureRecognizer
                        >(EagerGestureRecognizer.new, (_) {}),
                  },
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) => _down(e, side),
                    onPointerMove: (e) => _move(e, side),
                    onPointerUp: (_) => _up(),
                    onPointerCancel: (_) => _up(),
                    child: CustomPaint(
                      painter: _CurvePainter(
                        _points,
                        _channels[_channel]!.$2,
                        _drag,
                        widget.editor.histogram,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Text(
        'Tıkla: nokta ekle · Çift tıkla: sil',
        textAlign: TextAlign.center,
        style: _small(context),
      ),
    ],
  );
}

class _CurvePainter extends CustomPainter {
  _CurvePainter(this.points, this.color, this.active, this.histogram);
  final List<List<double>> points;
  final Color color;
  final int? active;
  final Uint32List? histogram;

  @override
  void paint(Canvas canvas, Size s) {
    canvas.clipRect((Offset.zero & s).inflate(6));
    HistogramPainter(histogram, opacity: 0.18).paint(canvas, s);
    final grid = Paint()..color = Colors.white12;
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(
        Offset(s.width * i / 4, 0),
        Offset(s.width * i / 4, s.height),
        grid,
      );
      canvas.drawLine(
        Offset(0, s.height * i / 4),
        Offset(s.width, s.height * i / 4),
        grid,
      );
    }
    canvas.drawLine(Offset(0, s.height), Offset(s.width, 0), grid);
    final path = Path();
    final c = sampleCurve(points);
    for (var i = 0; i < c.length; i++) {
      final o = Offset(i / (c.length - 1) * s.width, (1 - c[i]) * s.height);
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    for (final (i, q) in points.indexed) {
      canvas.drawCircle(
        Offset(q[0] * s.width, (1 - q[1]) * s.height),
        i == active ? 6 : 4,
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_CurvePainter old) => true;
}

/// Kırpma ekranının araçları.
class CropPanel extends StatelessWidget {
  const CropPanel({super.key, required this.editor});
  final Editor editor;

  @override
  Widget build(BuildContext context) {
    final f = editor.frameSize;
    final wide = f.width >= f.height;
    final original = f.width / f.height;
    final a = editor.cropAspect;
    bool same(double? x) =>
        x == null || a == null ? x == a : (x - a).abs() < 1e-6;
    final out = editor.outputSize;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Kırp ve döndür', style: Theme.of(context).textTheme.titleMedium),
        Text(
          '${out.width.round()} × ${out.height.round()}',
          style: _small(context),
        ),
        const SizedBox(height: 16),
        ControlSlider(editor: editor, control: angle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (name, x) in [
              ('Serbest', null),
              ('Orijinal', original),
              ('1:1', 1.0),
              for (final (p, q) in [(5, 4), (3, 2), (16, 9)])
                wide ? ('$p:$q', p / q) : ('$q:$p', q / p),
            ])
              ChoiceChip(
                label: Text(name),
                selected: same(x),
                onSelected: (_) => editor.setAspect(x),
              ),
            if (a != null && a != 1)
              ActionChip(
                avatar: const Icon(Icons.crop_rotate, size: 18),
                label: const Text('Yatay / dikey'),
                onPressed: () => editor.setAspect(1 / a),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              tooltip: 'Sola döndür',
              onPressed: () => editor.rotate(clockwise: false),
              icon: const Icon(Icons.rotate_left),
            ),
            IconButton(
              tooltip: 'Sağa döndür',
              onPressed: () => editor.rotate(clockwise: true),
              icon: const Icon(Icons.rotate_right),
            ),
            IconButton(
              tooltip: 'Yatay çevir',
              onPressed: editor.flip,
              icon: const Icon(Icons.flip),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: editor.resetGeometry,
                child: const Text('Sıfırla'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: () => editor.cropping = false,
                child: const Text('Bitti'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class HistogramPainter extends CustomPainter {
  HistogramPainter(this.data, {this.opacity = 0.6});
  final Uint32List? data;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF101010),
    );
    final d = data;
    if (d == null) return;
    // Uçlardaki yığılma (patlama) grafiğin geri kalanını ezmesin.
    var peak = 1;
    for (var i = 0; i < 768; i++) {
      if (i % 256 != 0 && i % 256 != 255) peak = math.max(peak, d[i]);
    }
    const colors = [Color(0xFFE05050), Color(0xFF50C060), Color(0xFF5080F0)];
    for (var ch = 0; ch < 3; ch++) {
      final path = Path()..moveTo(0, size.height);
      for (var i = 0; i < 256; i++) {
        final h = math.sqrt(math.min(d[ch * 256 + i] / peak, 1));
        path.lineTo(i / 255 * size.width, size.height * (1 - h));
      }
      path.lineTo(size.width, size.height);
      canvas.drawPath(
        path,
        Paint()
          ..color = colors[ch].withValues(alpha: opacity)
          ..blendMode = BlendMode.screen,
      );
    }
  }

  @override
  bool shouldRepaint(HistogramPainter old) => old.data != data;
}
