import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'editor.dart';
import 'engine.dart';
import 'mask.dart';
import 'presets.dart';

/// Düzenleme araçları.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.editor, required this.presets});
  final Editor editor;
  final PresetStore presets;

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
          title: 'Hazır görünümler',
          editor: editor,
          child: PresetList(editor: editor, presets: presets),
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
          title: 'Netlik',
          editor: editor,
          keys: [for (final c in presence) c.key],
          child: _sliders(presence),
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
        Section(
          title: 'Renk tonlama',
          editor: editor,
          keys: gradeKeys,
          child: GradeEditor(editor: editor),
        ),
        Section(
          title: 'Keskinlik ve kumlanma',
          editor: editor,
          keys: [for (final c in detail) c.key],
          child: _sliders(detail),
        ),
        Section(
          title: 'Lens ve perspektif',
          editor: editor,
          keys: lensKeys,
          child: Column(
            children: [
              LensSwitch(editor: editor),
              _sliders(lensManual),
            ],
          ),
        ),
        Section(
          title: 'Efektler',
          editor: editor,
          keys: [for (final c in effects) c.key],
          child: _sliders(effects),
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
    this.keys = const [],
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
  /// Kapatılan bölümler başka fotoğrafta da kapalı kalsın. Uzun paneli
  /// boğmamak için az kullanılanlar kapalı başlar.
  static final _closed = {
    'Hazır görünümler',
    'Ton eğrisi',
    'Renk karıştırıcı (HSL)',
    'Renk tonlama',
    'Lens ve perspektif',
    'Efektler',
  };
  bool get _open => !_closed.contains(widget.title);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 8),
      InkWell(
        onTap: () => setState(
          () =>
              _open ? _closed.add(widget.title) : _closed.remove(widget.title),
        ),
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
    final enabled = editor.busy == null && !editor.showOriginal;
    return ValueSlider(
      label: c.label,
      swatch: swatch,
      value: v,
      min: c.min,
      max: c.max,
      digits: c.digits,
      // Sıcaklıkta eşit adım eşit renk değişimi versin.
      log: c.key == temp.key && !c.mask,
      unit: c.mask
          ? ''
          : c.key == temp.key
          ? ' K'
          : c.key == angle.key
          ? '°'
          : '',
      onReset: () => editor.reset(c),
      onChanged: enabled ? (x) => editor.set(c, x) : null,
      onChangeEnd: editor.endGesture,
    );
  }
}

/// Adı ve değeri üstünde yazan kaydırıcı.
class ValueSlider extends StatelessWidget {
  const ValueSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    this.digits = 0,
    this.unit = '',
    this.log = false,
    this.swatch,
    this.onReset,
    required this.onChanged,
    this.onChangeEnd,
  });
  final String label, unit;
  final double value, min, max;
  final int digits;

  /// Logaritmik ölçek.
  final bool log;
  final Color? swatch;
  final VoidCallback? onReset, onChangeEnd;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    double enc(double x) => log ? math.log(x) : x;
    double dec(double x) => log ? math.exp(x) : x;
    return GestureDetector(
      // Çift tıklama varsayılana döndürür.
      onDoubleTap: onChanged == null ? null : onReset,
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
              Expanded(child: Text(label)),
              Text(
                '${value > 0 && min < 0 ? '+' : ''}'
                '${value.toStringAsFixed(digits)}$unit',
              ),
            ],
          ),
          Slider(
            padding: const EdgeInsets.symmetric(vertical: 8),
            min: enc(min),
            max: enc(max),
            value: enc(value.clamp(min, max)),
            semanticFormatterCallback: (x) => dec(x).toStringAsFixed(digits),
            onChanged: onChanged == null ? null : (x) => onChanged!(dec(x)),
            onChangeEnd: (_) => onChangeEnd?.call(),
          ),
        ],
      ),
    );
  }
}

/// Lens veritabanıyla düzeltme.
class LensSwitch extends StatelessWidget {
  const LensSwitch({super.key, required this.editor});
  final Editor editor;

  Future<void> _choose(BuildContext context) async {
    final photo = editor.photo!;
    final all = await photo.lenses();
    if (!context.mounted || editor.photo != photo) return;
    final id = await showDialog<String>(
      context: context,
      builder: (_) => LensDialog(lens: photo.info.lens, choices: all),
    );
    if (id != null && editor.photo == photo) editor.setLens(true, pick: id);
  }

  @override
  Widget build(BuildContext context) {
    final name = editor.lensName;
    final enabled = editor.busy == null && !editor.showOriginal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Lens düzeltme', style: TextStyle(fontSize: 14)),
          subtitle: Text(
            name ?? 'Lens tanınamadı, listeden seçebilirsin.',
            style: _small(context),
          ),
          value: editor.lens && name != null,
          onChanged: !enabled
              ? null
              : (on) =>
                    on && name == null ? _choose(context) : editor.setLens(on),
        ),
        TextButton(
          onPressed: enabled ? () => _choose(context) : null,
          child: Text(name == null ? 'Lens seç' : 'Bu lens değilse seç'),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class LensDialog extends StatefulWidget {
  const LensDialog({super.key, required this.lens, required this.choices});
  final String lens;
  final List<LensChoice> choices;
  @override
  State<LensDialog> createState() => _LensDialogState();
}

class _LensDialogState extends State<LensDialog> {
  String _find = '';

  @override
  Widget build(BuildContext context) {
    final words = _find.toLowerCase().split(' ');
    final shown = [
      for (final c in widget.choices)
        if (words.every(c.name.toLowerCase().contains)) c,
    ];
    return AlertDialog(
      title: const Text('Lens seç'),
      content: SizedBox(
        width: 460,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.lens.isNotEmpty)
              Text('Fotoğrafta yazan: ${widget.lens}', style: _small(context)),
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Ara, örneğin "sigma 17-70"',
              ),
              onChanged: (v) => setState(() => _find = v),
            ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Text(
                        widget.choices.isEmpty
                            ? 'Bu kamera için kayıtlı lens yok. Aşağıdaki '
                                  'kaydırıcılarla elle düzeltebilirsin.'
                            : 'Bulunamadı',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : Material(
                      type: MaterialType.transparency,
                      child: ListView(
                        children: [
                          for (final c in shown)
                            ListTile(
                              dense: true,
                              title: Text(c.name),
                              subtitle: c.sure
                                  ? const Text('Fotoğrafla uyuşuyor')
                                  : null,
                              onTap: () => Navigator.pop(context, c.id),
                            ),
                        ],
                      ),
                    ),
            ),
            Text(
              'Lens ölçümleri: Lensfun projesi (CC BY-SA 3.0)',
              style: _small(context),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgeç'),
        ),
      ],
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
  static const _keys = ['hue', 'sat', 'lum'];
  String _key = 'hue';

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Tabs(
        names: const ['Ton', 'Doygunluk', 'Işık'],
        selected: _keys.indexOf(_key),
        onChanged: (i) => setState(() => _key = _keys[i]),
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

/// Dokunmayı panelin kaydırmasından önce kapar.
class Eager extends StatelessWidget {
  const Eager({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => RawGestureDetector(
    gestures: {
      EagerGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
            EagerGestureRecognizer.new,
            (_) {},
          ),
    },
    child: child,
  );
}

class PresetList extends StatelessWidget {
  const PresetList({super.key, required this.editor, required this.presets});
  final Editor editor;
  final PresetStore presets;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: presets,
    builder: (context, _) => Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final e in builtInPresets)
          ActionChip(
            label: Text(e.name),
            onPressed: () => editor.applyPreset(e.settings),
          ),
        for (final e in presets.items)
          InputChip(
            label: Text(e.name),
            onPressed: () => editor.applyPreset(e.settings),
            deleteButtonTooltipMessage: 'Sil',
            onDeleted: () => _delete(context, e.name),
          ),
        ActionChip(
          avatar: const Icon(Icons.add, size: 18),
          label: const Text('Bu görünümü kaydet'),
          onPressed: editor.edited ? () => _save(context) : null,
        ),
      ],
    ),
  );

  Future<void> _delete(BuildContext context, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('"$name" silinsin mi?'),
        content: const Text('Bu görünümü uyguladığın fotoğraflar değişmez.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (ok == true) await presets.remove(name);
  }

  Future<void> _save(BuildContext context) async {
    final r = await showDialog<({String name, bool all})>(
      context: context,
      builder: (_) =>
          _SavePreset(taken: {for (final e in presets.items) e.name}),
    );
    if (r != null) {
      await presets.add(r.name, editor.presetSettings(all: r.all));
    }
  }
}

class _SavePreset extends StatefulWidget {
  const _SavePreset({required this.taken});
  final Set<String> taken;
  @override
  State<_SavePreset> createState() => _SavePresetState();
}

class _SavePresetState extends State<_SavePreset> {
  final _name = TextEditingController();
  bool _all = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, (name: name, all: _all));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Görünümü kaydet'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _name,
          autofocus: true,
          decoration: InputDecoration(
            labelText: 'Ad',
            helperText: widget.taken.contains(_name.text.trim())
                ? 'Bu adda bir görünüm var, yerine yazılacak.'
                : null,
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _done(),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _all,
          onChanged: (v) => setState(() => _all = v!),
          title: const Text('Beyaz dengesi, pozlama ve keskinliği de kaydet'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Vazgeç'),
      ),
      FilledButton(
        onPressed: _name.text.trim().isEmpty ? null : _done,
        child: const Text('Kaydet'),
      ),
    ],
  );
}

/// Gölge, orta ton ve ışıklara renk veren tekerlek.
class GradeEditor extends StatefulWidget {
  const GradeEditor({super.key, required this.editor});
  final Editor editor;
  @override
  State<GradeEditor> createState() => _GradeEditorState();
}

class _GradeEditorState extends State<GradeEditor> {
  int _range = 0;

  Control _c(String key, String label, double min, double max) =>
      Control(key, label, min, max, index: _range, count: 4);

  void _pick(Offset p, double side) {
    final e = widget.editor;
    if (e.busy != null || e.showOriginal) return;
    final d = (p - Offset(side / 2, side / 2)) / (side / 2);
    // Merkeze yakın bırakınca renk tamamen kapanır.
    final sat = d.distance < 0.05 ? 0.0 : math.min(d.distance, 1.0) * 100;
    e.setGrade(_range, (d.direction * 180 / math.pi) % 360, sat);
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.editor;
    const side = 160.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Tabs(
          names: const ['Gölge', 'Orta', 'Işık', 'Genel'],
          selected: _range,
          onChanged: (i) => setState(() => _range = i),
        ),
        Center(
          child: Eager(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (v) => _pick(v.localPosition, side),
              onPointerMove: (v) => _pick(v.localPosition, side),
              onPointerUp: (_) => e.endGesture(),
              onPointerCancel: (_) => e.endGesture(),
              child: CustomPaint(
                size: const Size.square(side),
                painter: _WheelPainter(
                  e.valueOf(_c('gradeHue', '', 0, 360)),
                  e.valueOf(_c('gradeSat', '', 0, 100)),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        ControlSlider(
          key: ValueKey('sat$_range'),
          editor: e,
          control: _c('gradeSat', 'Renk miktarı', 0, 100),
        ),
        ControlSlider(
          key: ValueKey('lum$_range'),
          editor: e,
          control: _c('gradeLum', 'Parlaklık', -100, 100),
        ),
        for (final c in gradeMix) ControlSlider(editor: e, control: c),
      ],
    );
  }
}

class _WheelPainter extends CustomPainter {
  _WheelPainter(this.hue, this.sat);
  final double hue, sat;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero), r = size.width / 2;
    final area = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = SweepGradient(
          colors: [
            for (var i = 0; i <= 12; i++)
              HSVColor.fromAHSV(1, i * 30 % 360, 0.8, 0.85).toColor(),
          ],
        ).createShader(area),
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFF808080), Color(0x00808080)],
        ).createShader(area),
    );
    final p = c + Offset.fromDirection(hue * math.pi / 180, r * sat / 100);
    canvas.drawCircle(p, 7, Paint()..color = Colors.black54);
    canvas.drawCircle(
      p,
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_WheelPainter old) => old.hue != hue || old.sat != sat;
}

class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.names,
    required this.selected,
    required this.onChanged,
  });
  final List<String> names;
  final int selected;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12, top: 4),
    child: SegmentedButton<int>(
      showSelectedIcon: false,
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
        textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 13)),
      ),
      segments: [
        for (final (i, n) in names.indexed)
          ButtonSegment(value: i, label: Text(n)),
      ],
      selected: {selected},
      onSelectionChanged: (s) => onChanged(s.first),
    ),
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
                return Eager(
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

/// Maske ekranının araçları.
class MaskPanel extends StatelessWidget {
  const MaskPanel({super.key, required this.editor});
  final Editor editor;

  @override
  Widget build(BuildContext context) {
    final masks = editor.masks, selected = editor.maskIndex, m = editor.mask;
    final brush = m?['kind'] == 'brush';
    final lum = m?['lum'] as List?;
    double v(int i) => (lum![i] as num).toDouble();
    return ListView(
      key: const PageStorageKey('maskeler'),
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Maskeler',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            FilledButton(
              onPressed: () => editor.masking = false,
              child: const Text('Bitti'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (kind, name, icon) in maskKinds)
              ActionChip(
                avatar: Icon(icon, size: 18),
                label: Text(name),
                tooltip: '$name maskesi ekle',
                onPressed: masks.length < Editor.maxMasks
                    ? () => editor.addMask(kind)
                    : null,
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (masks.isEmpty)
          Text(
            'Fotoğrafın yalnızca bir bölümünü düzenlemek için maske ekle.\n\n'
            'Geçiş: gökyüzü gibi bir kenardan başlayan alanlar.\n'
            'Daire: yüz, çiçek gibi tek bir nesne.\n'
            'Fırça: istediğin yeri elle boya.',
            style: _small(context),
          ),
        for (final (i, x) in masks.indexed)
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(left: 8),
            selected: i == selected,
            selectedTileColor: Colors.white10,
            leading: Icon(
              maskKinds.firstWhere((k) => k.$1 == x['kind']).$3,
              size: 20,
            ),
            title: Text(maskName(masks, i)),
            onTap: () => editor.selectMask(i),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: x['off'] == true ? 'Aç' : 'Geçici olarak kapat',
                  iconSize: 18,
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      editor.changeMask({'off': x['off'] != true}, at: i),
                  icon: Icon(
                    x['off'] == true
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                ),
                IconButton(
                  tooltip: 'Maskeyi sil',
                  iconSize: 18,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => editor.removeMask(i),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ),
        if (m != null) ...[
          const SizedBox(height: 12),
          _Tabs(
            names: [if (!brush) 'Taşı', 'Boya', 'Sil'],
            selected: editor.tool.index - (brush ? 1 : 0),
            onChanged: (i) =>
                editor.tool = MaskTool.values[i + (brush ? 1 : 0)],
          ),
          if (editor.tool == MaskTool.shape) ...[
            if (m['kind'] == 'radial')
              ControlSlider(editor: editor, control: maskFeather),
          ] else ...[
            ValueSlider(
              label: 'Fırça boyu',
              value: editor.brushSize,
              min: 1,
              max: 100,
              onChanged: (x) => editor.setBrush(size: x),
            ),
            ValueSlider(
              label: 'Fırça yumuşaklığı',
              value: editor.brushFeather,
              min: 0,
              max: 100,
              onChanged: (x) => editor.setBrush(feather: x),
            ),
            ValueSlider(
              label: 'Fırça gücü',
              value: editor.brushFlow,
              min: 1,
              max: 100,
              onChanged: (x) => editor.setBrush(flow: x),
            ),
          ],
          _toggle(
            'Maskeyi kırmızı göster',
            editor.overlay,
            (x) => editor.overlay = x,
          ),
          _toggle(
            'Ters çevir',
            m['invert'] == true,
            (x) => editor.changeMask({'invert': x}),
          ),
          _toggle(
            'Yalnızca belirli parlaklık',
            lum != null,
            (x) => editor.changeMask({
              'lum': x ? const [50.0, 100.0] : null,
            }),
          ),
          if (lum != null) ...[
            Text(
              v(0) <= 0
                  ? '%${v(1).round()} parlaklığa kadar'
                  : '%${v(0).round()} – %${v(1).round()} parlaklık arası',
              style: _small(context),
            ),
            RangeSlider(
              values: RangeValues(v(0), v(1)),
              max: 100,
              onChanged: (r) => editor.changeMask({
                'lum': [r.start, r.end],
              }, gesture: 'lum'),
              onChangeEnd: (_) => editor.endGesture(),
            ),
          ],
          const Divider(height: 24),
          for (final c in maskControls)
            ControlSlider(editor: editor, control: c),
        ],
      ],
    );
  }

  Widget _toggle(String label, bool value, ValueChanged<bool> onChanged) =>
      SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label, style: const TextStyle(fontSize: 14)),
        value: value,
        onChanged: onChanged,
      );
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
