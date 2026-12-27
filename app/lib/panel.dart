import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'editor.dart';
import 'engine.dart';
import 'l10n.dart';
import 'mask.dart';
import 'presets.dart';
import 'shortcuts.dart';

/// Yan çubuktaki araçlar. [keys], aracın dokunduğu ayarlardır.
enum Tool {
  look(Act.look, Icons.photo_filter),
  light(Act.light, Icons.wb_sunny_outlined),
  colour(Act.colour, Icons.water_drop_outlined),
  detail(Act.detail, Icons.change_history),
  effects(Act.effects, Icons.auto_awesome_outlined),
  lens(Act.lens, Icons.camera_outlined),
  crop(Act.crop, Icons.crop),
  heal(Act.heal, Icons.healing),
  mask(Act.mask, Icons.brush_outlined);

  const Tool(this.act, this.icon);
  final Act act;
  final IconData icon;

  /// Doğrudan görünen kaydırıcılar.
  List<Control> get controls => switch (this) {
    light => lightControls,
    colour => [...whiteBalance, ...colourControls],
    detail => detailControls,
    effects => effectControls,
    lens => lensManual,
    _ => const [],
  };

  /// Bir tık içerideki sayfalar.
  List<Sub> get subs => [
    for (final s in Sub.values)
      if (s.tool == this) s,
  ];

  Set<String> get keys => switch (this) {
    crop => const {'crop', 'angle', 'rotate', 'flip'},
    heal => const {'heals'},
    mask => const {'masks'},
    lens => lensKeys.toSet(),
    _ => {for (final c in controls) c.key, for (final s in subs) ...s.keys},
  };
}

/// Az kullanılan ayarların sayfaları.
enum Sub {
  curve(Tool.light, 'Ton eğrisi'),
  mixer(Tool.colour, 'Renk karıştırıcı'),
  grade(Tool.colour, 'Renk tonlama'),
  sharpen(Tool.detail, 'Keskinlik ince ayarı'),
  effect(Tool.effects, 'Vinyet ve gren ince ayarı');

  const Sub(this.tool, this.label);
  final Tool tool;
  final String label;

  List<Control> get controls => switch (this) {
    sharpen => sharpenFine,
    effect => effectFine,
    _ => const [],
  };
  List<String> get keys => switch (this) {
    curve => const ['curve'],
    mixer => const ['hue', 'sat', 'lum'],
    grade => gradeKeys,
    _ => [for (final c in controls) c.key],
  };
}

/// Araçların simgeleri; yanda dikey, altta yatay durur.
class ToolBarStrip extends StatelessWidget {
  const ToolBarStrip({
    super.key,
    required this.editor,
    required this.shortcuts,
    required this.selected,
    required this.onSelect,
    required this.axis,
    this.labels = true,
  });
  final Editor editor;
  final KeyMap shortcuts;
  final Tool selected;
  final ValueChanged<Tool> onSelect;
  final Axis axis;
  final bool labels;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final flat = axis == Axis.horizontal;
      final n = Tool.values.length;
      final width = flat ? math.max(box.maxWidth / n, 40.0) : 76.0;
      return SingleChildScrollView(
        scrollDirection: axis,
        child: Flex(
          direction: axis,
          children: [
            for (final t in Tool.values)
              SizedBox(width: width, child: _button(context, t)),
          ],
        ),
      );
    },
  );

  Widget _button(BuildContext context, Tool t) {
    final c = Theme.of(context).colorScheme;
    final on = t == selected;
    final color = on ? c.primary : Colors.white60;
    return Tooltip(
      message: shortcuts.tip(t.act),
      excludeFromSemantics: true,
      child: Semantics(
        selected: on,
        button: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Material(
            color: on ? c.secondaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: editor.ready ? () => onSelect(t) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Badge(
                      // Bu araçta değişiklik var.
                      isLabelVisible: t.keys.any(editor.settings.containsKey),
                      smallSize: 6,
                      backgroundColor: c.primary,
                      child: Icon(t.icon, size: 22, color: color),
                    ),
                    if (labels) ...[
                      const SizedBox(height: 4),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          tr(t.act.label),
                          maxLines: 1,
                          style: TextStyle(fontSize: 11, color: color),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Seçili aracın ayarları.
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.editor,
    required this.presets,
    required this.tool,
    required this.sub,
    required this.onSub,
    this.histogram = false,
    this.below = false,
    this.columns = 1,
  });
  final Editor editor;
  final PresetStore presets;
  final Tool tool;

  /// Açık alt sayfa.
  final Sub? sub;
  final ValueChanged<Sub?> onSub;
  final bool histogram;

  /// Fotoğrafın altında mı duruyor? O zaman yer kazanmak için başlık yoktur.
  final bool below;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final sub = this.sub;
    final reset = TextButton(
      onPressed:
          editor.ready &&
              (sub?.keys ?? tool.keys).any(editor.settings.containsKey)
          ? () => editor.resetKeys(sub?.keys ?? tool.keys)
          : null,
      child: Text(tr('Sıfırla')),
    );
    return ListView(
      key: PageStorageKey('panel-${tool.name}-${sub?.name}'),
      padding: EdgeInsets.fromLTRB(20, below ? 12 : 14, 20, 20),
      children: [
        if (editor.photo!.info.damaged)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              tr('Dosya hasarlı: görüntünün bir kısmı okunamadı.'),
              style: _small(context)
                  .copyWith(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (histogram && !below) ...[
          SizedBox(
            height: 80,
            child: CustomPaint(painter: HistogramPainter(editor.histogram)),
          ),
          const SizedBox(height: 10),
        ],
        if (sub != null)
          Row(
            children: [
              IconButton(
                tooltip: tr('Geri'),
                visualDensity: VisualDensity.compact,
                onPressed: () => onSub(null),
                icon: const Icon(Icons.arrow_back, size: 20),
              ),
              const SizedBox(width: 4),
              Expanded(child: _title(context, sub.label)),
              reset,
            ],
          )
        else if (!below)
          SizedBox(
            height: 40,
            child: Row(
              children: [
                Expanded(child: _title(context, tool.act.label)),
                if (tool != Tool.look) reset,
              ],
            ),
          ),
        SizedBox(height: below && sub == null ? 0 : 12),
        ...switch (sub) {
          Sub.curve => [
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: below ? 240 : 320),
                child: CurveEditor(editor: editor),
              ),
            ),
          ],
          Sub.mixer => [HslMixer(editor: editor, columns: columns)],
          Sub.grade => [_narrow(GradeEditor(editor: editor))],
          Sub.sharpen || Sub.effect => [_sliders(sub!.controls)],
          null => [
            if (tool == Tool.look) PresetList(editor: editor, presets: presets),
            if (tool == Tool.lens) _narrow(LensSwitch(editor: editor)),
            _sliders(tool.controls),
            for (final s in tool.subs) _more(context, s),
            if (below && tool != Tool.look)
              Align(alignment: Alignment.centerRight, child: reset),
          ],
        },
      ],
    );
  }

  Widget _title(BuildContext context, String label) => Text(
    tr(label),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: Theme.of(context).textTheme.titleMedium,
  );

  Widget _narrow(Widget child) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: child,
    ),
  );

  Widget _more(BuildContext context, Sub s) {
    final changed = s.keys.any(editor.settings.containsKey);
    return Column(
      children: [
        const Divider(height: 1, color: Colors.white10),
        InkWell(
          onTap: () => onSub(s),
          child: SizedBox(
            height: 46,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr(s.label),
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
                if (changed)
                  Icon(
                    Icons.circle,
                    size: 7,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right,
                  size: 20,
                  color: Colors.white38,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _sliders(List<Control> controls) => Columns(
    count: columns,
    gap: below ? 0 : 8,
    children: [
      for (final c in controls)
        ControlSlider(key: ValueKey(c.key), editor: editor, control: c),
    ],
  );
}

/// Çocukları soldan sağa, [count] sütuna dizer.
class Columns extends StatelessWidget {
  const Columns({
    super.key,
    required this.count,
    this.gap = 0,
    required this.children,
  });
  final int count;

  /// Satırların altındaki boşluk.
  final double gap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var i = 0; i < children.length; i += count) ...[
        Row(
          children: [
            for (var j = 0; j < count; j++) ...[
              if (j > 0) const SizedBox(width: 36),
              Expanded(
                child: i + j < children.length
                    ? children[i + j]
                    : const SizedBox(),
              ),
            ],
          ],
        ),
        SizedBox(height: gap),
      ],
    ],
  );
}

/// Çekim bilgileri ve histogram.
class InfoDialog extends StatelessWidget {
  const InfoDialog({super.key, required this.editor});
  final Editor editor;

  @override
  Widget build(BuildContext context) {
    final i = editor.photo!.info;
    final out = editor.outputSize;
    final shot = [
      if (i.iso > 0) 'ISO ${i.iso.round()}',
      if (i.shutter > 0)
        tr('{n} sn', {
          'n': i.shutter < 0.4
              ? '1/${(1 / i.shutter).round()}'
              : number(i.shutter, 1),
        }),
      if (i.aperture > 0) 'f/${number(i.aperture, 1)}',
      if (i.focal > 0) '${i.focal.round()} mm',
    ].join('   ');
    return AlertDialog(
      title: Text(tr('Fotoğraf bilgisi')),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 110,
              width: double.infinity,
              child: CustomPaint(painter: HistogramPainter(editor.histogram)),
            ),
            const SizedBox(height: 16),
            for (final line in [
              i.camera,
              i.lens,
              shot,
              '${out.width.round()} × ${out.height.round()}',
            ])
              if (line.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(line),
                ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Kapat')),
        ),
      ],
    );
  }
}

TextStyle _small(BuildContext context) =>
    Theme.of(context).textTheme.bodySmall!.copyWith(color: Colors.white60);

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
      label: tr(c.label),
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
      origin: editor.defaultOf(c),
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
    this.origin,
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

  /// Dokunulmamış değer; çubuk buradan boyanır.
  final double? origin;
  final VoidCallback? onReset, onChangeEnd;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    double enc(double x) => log ? math.log(x) : x;
    double dec(double x) => log ? math.exp(x) : x;
    final from = (origin ?? min).clamp(min, max);
    final changed =
        origin != null && number(value, digits) != number(from, digits);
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
                '${min < 0 && value > 0 && number(value, digits) != number(0, digits) ? '+' : ''}'
                '${number(value, digits)}$unit',
                style: TextStyle(
                  color: changed
                      ? Theme.of(context).colorScheme.primary
                      : Colors.white54,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackShape: OriginTrack(
                (enc(from) - enc(min)) / (enc(max) - enc(min)),
              ),
            ),
            child: Slider(
              padding: const EdgeInsets.symmetric(vertical: 8),
              min: enc(min),
              max: enc(max),
              value: enc(value.clamp(min, max)),
              semanticFormatterCallback: (x) => number(dec(x), digits),
              onChanged: onChanged == null ? null : (x) => onChanged!(dec(x)),
              onChangeEnd: (_) => onChangeEnd?.call(),
            ),
          ),
        ],
      ),
    );
  }
}

/// Çubuğu uçtan değil, dokunulmamış değerden başlayarak boyar.
class OriginTrack extends SliderTrackShape with BaseSliderTrackShape {
  const OriginTrack(this.origin);

  /// 0-1 arasında yer.
  final double origin;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    final r = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    void bar(double a, double b, Color color) => context.canvas.drawRRect(
      RRect.fromLTRBR(a, r.top, b, r.bottom, Radius.circular(r.height / 2)),
      Paint()..color = color,
    );
    bar(r.left, r.right, sliderTheme.inactiveTrackColor!);
    final x = r.left + r.width * origin;
    bar(
      math.min(x, thumbCenter.dx),
      math.max(x, thumbCenter.dx),
      isEnabled
          ? sliderTheme.activeTrackColor!
          : sliderTheme.disabledActiveTrackColor!,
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
          title: Text(tr('Lens düzeltme'), style: TextStyle(fontSize: 14)),
          subtitle: Text(
            name ?? tr('Lens tanınamadı, listeden seçebilirsin.'),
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
          child: Text(tr(name == null ? 'Lens seç' : 'Bu lens değilse seç')),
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
      title: Text(tr('Lens seç')),
      content: SizedBox(
        width: 460,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.lens.isNotEmpty)
              Text(
                tr('Fotoğrafta yazan: {lens}', {'lens': widget.lens}),
                style: _small(context),
              ),
            TextField(
              autofocus: true,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: tr('Ara, örneğin "sigma 17-70"'),
              ),
              onChanged: (v) => setState(() => _find = v),
            ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Text(
                        widget.choices.isEmpty
                            ? tr(
                                'Bu kamera için kayıtlı lens yok. Kaydırıcılarla elle düzeltebilirsin.',
                              )
                            : tr('Bulunamadı'),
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
                                  ? Text(tr('Fotoğrafla uyuşuyor'))
                                  : null,
                              onTap: () => Navigator.pop(context, c.id),
                            ),
                        ],
                      ),
                    ),
            ),
            Text(
              tr('Lens ölçümleri: Lensfun projesi (CC BY-SA 3.0)'),
              style: _small(context),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Vazgeç')),
        ),
      ],
    );
  }
}

class HslMixer extends StatefulWidget {
  const HslMixer({super.key, required this.editor, this.columns = 1});
  final Editor editor;
  final int columns;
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
        names: [tr('Ton#hue'), tr('Doygunluk'), tr('Işık#lum')],
        selected: _keys.indexOf(_key),
        onChanged: (i) => setState(() => _key = _keys[i]),
      ),
      Columns(
        count: widget.columns,
        children: [
          for (final (i, (name, color)) in hslColours.indexed)
            ControlSlider(
              key: ValueKey('$_key$i'),
              editor: widget.editor,
              control: Control(_key, name, -100, 100, index: i),
              swatch: color,
            ),
        ],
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
            label: Text(tr(e.name)),
            onPressed: () => editor.applyPreset(e.settings),
          ),
        for (final e in presets.items)
          InputChip(
            label: Text(e.name),
            onPressed: () => editor.applyPreset(e.settings),
            deleteButtonTooltipMessage: tr('Sil'),
            onDeleted: () => _delete(context, e.name),
          ),
        ActionChip(
          avatar: const Icon(Icons.add, size: 18),
          label: Text(tr('Bu görünümü kaydet')),
          onPressed: editor.edited ? () => _save(context) : null,
        ),
      ],
    ),
  );

  Future<void> _delete(BuildContext context, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('"{ad}" silinsin mi?', {'ad': name})),
        content: Text(tr('Bu görünümü uyguladığın fotoğraflar değişmez.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Vazgeç')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Sil')),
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
    title: Text(tr('Görünümü kaydet')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _name,
          autofocus: true,
          decoration: InputDecoration(
            labelText: tr('Ad'),
            helperText: widget.taken.contains(_name.text.trim())
                ? tr('Bu adda bir görünüm var, yerine yazılacak.')
                : null,
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _done(),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _all,
          onChanged: (v) => setState(() => _all = v!),
          title: Text(tr('Beyaz dengesi, pozlama ve keskinliği de kaydet')),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Vazgeç')),
      ),
      FilledButton(
        onPressed: _name.text.trim().isEmpty ? null : _done,
        child: Text(tr('Kaydet')),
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
          names: [tr('Gölge'), tr('Orta'), tr('Işık#range'), tr('Genel#range')],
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
                child: Text(tr(name), maxLines: 1),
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
        tr('Tıkla: nokta ekle · Çift tıkla: sil'),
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
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      children: [
        Text(
          tr('Kırp ve döndür'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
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
              (tr('Serbest'), null),
              (tr('Orijinal'), original),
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
                label: Text(tr('Yatay / dikey')),
                onPressed: () => editor.setAspect(1 / a),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              tooltip: tr('Sola döndür'),
              onPressed: () => editor.rotate(clockwise: false),
              icon: const Icon(Icons.rotate_left),
            ),
            IconButton(
              tooltip: tr('Sağa döndür'),
              onPressed: () => editor.rotate(clockwise: true),
              icon: const Icon(Icons.rotate_right),
            ),
            IconButton(
              tooltip: tr('Yatay çevir'),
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
                child: Text(tr('Sıfırla')),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: () => editor.cropping = false,
                child: Text(tr('Bitti')),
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
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('Maskeler'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            FilledButton(
              onPressed: () => editor.masking = false,
              child: Text(tr('Bitti')),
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
                label: Text(tr(name)),
                tooltip: tr('Maske ekle'),
                onPressed: masks.length < Editor.maxMasks
                    ? () => editor.addMask(kind)
                    : null,
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (masks.isEmpty)
          Text(
            [
              tr(
                'Fotoğrafın yalnızca bir bölümünü düzenlemek için maske ekle.',
              ),
              '',
              tr('Gökyüzü ve Kişi: uygulama yerini kendisi bulur.'),
              tr('Geçiş: gökyüzü gibi bir kenardan başlayan alanlar.'),
              tr('Daire: yüz, çiçek gibi tek bir nesne.'),
              tr('Fırça: istediğin yeri elle boya.'),
            ].join('\n'),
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
                  tooltip: tr(
                    x['off'] == true ? 'Aç#maske' : 'Geçici olarak kapat',
                  ),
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
                  tooltip: tr('Maskeyi sil'),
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
            names: [
              if (!brush) isFound('${m['kind']}') ? tr('Seçim') : tr('Taşı'),
              tr('Boya'),
              tr('Sil#boya'),
            ],
            selected: editor.tool.index - (brush ? 1 : 0),
            onChanged: (i) =>
                editor.tool = MaskTool.values[i + (brush ? 1 : 0)],
          ),
          if (editor.tool == MaskTool.shape) ...[
            if (m['kind'] == 'radial')
              ControlSlider(editor: editor, control: maskFeather),
            if (isFound('${m['kind']}'))
              Text(
                tr('Eksik ya da fazla yerleri Boya ve Sil ile düzelt.'),
                style: _small(context),
              ),
          ] else ...[
            ValueSlider(
              label: tr('Fırça boyu'),
              value: editor.brushSize,
              min: 1,
              max: 100,
              onChanged: (x) => editor.setBrush(size: x),
            ),
            ValueSlider(
              label: tr('Fırça yumuşaklığı'),
              value: editor.brushFeather,
              min: 0,
              max: 100,
              onChanged: (x) => editor.setBrush(feather: x),
            ),
            ValueSlider(
              label: tr('Fırça gücü'),
              value: editor.brushFlow,
              min: 1,
              max: 100,
              onChanged: (x) => editor.setBrush(flow: x),
            ),
          ],
          _toggle(
            tr('Maskeyi kırmızı göster'),
            editor.overlay,
            (x) => editor.overlay = x,
          ),
          _toggle(
            tr('Ters çevir'),
            m['invert'] == true,
            (x) => editor.changeMask({'invert': x}),
          ),
          _toggle(
            tr('Yalnızca belirli parlaklık'),
            lum != null,
            (x) => editor.changeMask({
              'lum': x ? const [50.0, 100.0] : null,
            }),
          ),
          if (lum != null) ...[
            Text(
              v(0) <= 0
                  ? tr('%{b} parlaklığa kadar', {'b': v(1).round()})
                  : tr('%{a} – %{b} parlaklık arası', {
                      'a': v(0).round(),
                      'b': v(1).round(),
                    }),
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
