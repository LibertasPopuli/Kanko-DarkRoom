import 'package:material_ui/material_ui.dart';

import 'editor.dart';
import 'gallery.dart' show isMobile;
import 'l10n.dart';
import 'panel.dart';

/// Leke silme ekranının araçları.
class HealPanel extends StatelessWidget {
  const HealPanel({super.key, required this.editor});
  final Editor editor;

  @override
  Widget build(BuildContext context) {
    final n = editor.heals.length, selected = editor.heal;
    final small = Theme.of(context).textTheme.bodySmall!
        .copyWith(color: Colors.white60);
    return ListView(
      key: const PageStorageKey('lekeler'),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('Leke silme'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            FilledButton(
              onPressed: () => editor.healing = false,
              child: Text(tr('Bitti')),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ValueSlider(
          label: tr('Fırça boyu'),
          value: editor.healSize,
          min: 1,
          max: 100,
          onChanged: (v) => editor.healSize = v,
        ),
        const SizedBox(height: 8),
        if (selected == null)
          Text(
            [
              tr('Lekeden biraz büyük bir fırçayla tıkla ya da üzerini boya.'),
              tr('Sonucu değiştirmek için silinen yere tıkla.'),
            ].join('\n\n'),
            style: small,
          )
        else ...[
          Text(
            tr('Turuncu daireyi sürükleyerek dokunun alındığı yeri değiştir.'),
            style: small,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: editor.removeHeal,
                icon: const Icon(Icons.undo, size: 18),
                label: Text(tr('Lekeyi geri getir')),
              ),
              if (selected['source'] != null)
                OutlinedButton(
                  onPressed: editor.autoHeal,
                  child: Text(tr('Yeri kendisi seçsin')),
                ),
            ],
          ),
        ],
        if (n > 0) ...[
          const SizedBox(height: 8),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              tr('İşaretleri göster'),
              style: const TextStyle(fontSize: 14),
            ),
            value: editor.showHeals,
            onChanged: (v) => editor.showHeals = v,
          ),
          Row(
            children: [
              Expanded(child: Text(tr('Silinen: {n}', {'n': n}), style: small)),
              TextButton(
                onPressed: () => editor.resetKeys(const ['heals']),
                child: Text(tr('Hepsini geri getir')),
              ),
            ],
          ),
        ],
        if (!isMobile) ...[
          const SizedBox(height: 12),
          Text(
            tr('Fırça boyu: Shift ve fare tekerleği · Gezinme: sağ tuş'),
            style: small,
          ),
        ],
      ],
    );
  }
}

/// Lekenin ekrandaki yeri: orta çizgisi ve dokunun alındığı yer.
typedef HealMark = ({List<Offset> path, List<Offset> source});

class HealPainter extends CustomPainter {
  HealPainter(this.marks, this.radii, this.selected, this.drawing, this.brush);
  final List<HealMark> marks;
  final List<double> radii;
  final int? selected;

  /// Çizilmekte olan darbe ve yarıçapı.
  final List<Offset> drawing;
  final double brush;

  static void _shape(Canvas canvas, List<Offset> p, double r, Paint paint) {
    if (p.length < 2) {
      if (p.isNotEmpty) canvas.drawCircle(p.first, r, paint);
      return;
    }
    canvas.drawPath(
      Path()..addPolygon(p, false),
      Paint()
        ..color = paint.color
        ..blendMode = paint.blendMode
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  /// Yalnızca dış çizgi: kalın şeklin içi oyulur.
  static void _outline(
    Canvas canvas,
    Size size,
    List<(List<Offset>, double)> shapes,
    Color color,
  ) {
    canvas.saveLayer(Offset.zero & size, Paint());
    for (final (grow, c) in [
      (2.0, Colors.black54),
      (1.0, color),
      (-0.6, null),
    ]) {
      final paint = Paint()
        ..color = c ?? Colors.black
        ..blendMode = c == null ? BlendMode.clear : BlendMode.srcOver;
      for (final (p, r) in shapes) {
        _shape(canvas, p, r + grow, paint);
      }
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    const accent = Color(0xFFE8A04A);
    _outline(canvas, size, [
      for (final (i, m) in marks.indexed)
        if (i != selected) (m.path, radii[i]),
    ], Colors.white70);
    if (selected case final i? when i < marks.length) {
      final m = marks[i];
      _outline(canvas, size, [(m.path, radii[i])], Colors.white);
      if (m.source.isNotEmpty) {
        final a = m.path[m.path.length ~/ 2], b = m.source[m.path.length ~/ 2];
        canvas.drawLine(
          a,
          b,
          Paint()
            ..color = accent.withValues(alpha: 0.6)
            ..strokeWidth = 1.2,
        );
        _outline(canvas, size, [(m.source, radii[i])], accent);
      }
    }
    if (drawing.isNotEmpty) {
      _shape(canvas, drawing, brush, Paint()..color = Colors.white38);
    }
  }

  @override
  bool shouldRepaint(HealPainter old) => true;
}
