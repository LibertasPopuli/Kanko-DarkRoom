import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'engine.dart';
import 'l10n.dart';
import 'library.dart';

final isMobile = Platform.isAndroid || Platform.isIOS;

/// Küçük resim ızgarası.
class Gallery extends StatefulWidget {
  const Gallery({super.key, required this.library, required this.onOpen});
  final Library library;
  final ValueChanged<Entry> onOpen;
  @override
  State<Gallery> createState() => GalleryState();
}

class GalleryState extends State<Gallery> {
  final _scroll = ScrollController();
  int _columns = 1;
  double _cell = 1;
  Library get _lib => widget.library;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Ok tuşları: yatayda [dx], dikeyde [dy] kadar ilerler.
  void move(int dx, int dy) {
    final e = _lib.moveSelection(dx + dy * _columns);
    if (e != null) reveal(e);
  }

  void reveal(Entry e) {
    if (!_scroll.hasClients) return;
    final top = (_lib.visible.indexOf(e) ~/ _columns) * _cell;
    final pos = _scroll.position;
    final to = top < pos.pixels
        ? top
        : top + _cell > pos.pixels + pos.viewportDimension
        ? top + _cell - pos.viewportDimension
        : pos.pixels;
    _scroll.jumpTo(to.clamp(0, pos.maxScrollExtent));
  }

  Entry? _tapped;
  DateTime _tapTime = DateTime(0);

  void _tap(Entry e) {
    if (isMobile) {
      _lib.selected.isEmpty ? widget.onOpen(e) : _lib.select(e, toggle: true);
      return;
    }
    // Çift tıklama elle izlenir; yoksa tek tıklama gecikir.
    final now = DateTime.now();
    final twice =
        _tapped == e &&
        now.difference(_tapTime) < const Duration(milliseconds: 400);
    _tapped = twice ? null : e;
    _tapTime = now;
    if (twice) return widget.onOpen(e);
    final k = HardwareKeyboard.instance;
    _lib.select(
      e,
      toggle: k.isControlPressed || k.isMetaPressed,
      range: k.isShiftPressed,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _columns = math.max((box.maxWidth / 200).round(), 2);
      _cell = box.maxWidth / _columns;
      final list = _lib.visible;
      if (list.isEmpty) {
        return Center(
          child: Text(
            _lib.total == 0
                ? tr('Bu klasörde fotoğraf yok (alt klasörlere bakılmaz).')
                : tr('Bu süzmeye uyan fotoğraf yok.'),
          ),
        );
      }
      return Scrollbar(
        controller: _scroll,
        child: GridView.builder(
          controller: _scroll,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: _columns,
          ),
          itemCount: list.length,
          itemBuilder: (context, i) {
            final e = list[i];
            return Tile(
              key: ObjectKey(e),
              library: _lib,
              entry: e,
              selected: _lib.selected.contains(e),
              onTap: () => _tap(e),
              onLongPress: isMobile ? () => _lib.select(e, toggle: true) : null,
            );
          },
        ),
      );
    },
  );
}

/// Galerideki veya şeritteki bir fotoğraf.
class Tile extends StatefulWidget {
  const Tile({
    super.key,
    required this.library,
    required this.entry,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    this.compact = false,
  });
  final Library library;
  final Entry entry;
  final bool selected, compact;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  @override
  State<Tile> createState() => _TileState();
}

class _TileState extends State<Tile> {
  @override
  void initState() {
    super.initState();
    widget.library.want(widget.entry);
  }

  @override
  void dispose() {
    widget.library.unwant(widget.entry);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final c = Theme.of(context).colorScheme;
    return Semantics(
      label: e.name,
      selected: widget.selected,
      button: true,
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: Container(
          margin: EdgeInsets.all(widget.compact ? 2 : 4),
          decoration: BoxDecoration(
            color: widget.selected ? c.secondaryContainer : c.surface,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              width: 2,
              color: widget.selected ? c.primary : Colors.transparent,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: Opacity(
                  opacity: e.rating < 0 ? 0.35 : 1,
                  child: Padding(
                    padding: EdgeInsets.all(widget.compact ? 2 : 6),
                    child: Center(child: _image(e)),
                  ),
                ),
              ),
              if (!widget.compact) ...[
                SizedBox(
                  height: 18,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Stars(rating: e.rating),
                      if (e.edited)
                        Padding(
                          padding: EdgeInsets.only(left: 6),
                          child: Tooltip(
                            message: tr('Düzenlendi'),
                            child: Icon(
                              Icons.tune,
                              size: 14,
                              color: Colors.white60,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                  child: Text(
                    e.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _image(Entry e) {
    if (e.thumb case final f?) {
      return Image.file(
        f,
        key: ValueKey(e.version),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
      );
    }
    return Icon(
      e.failed ? Icons.broken_image_outlined : Icons.photo_outlined,
      color: Colors.white24,
    );
  }
}

/// Yıldızlar; [onRate] verilirse tıklanabilir. Aynı yıldıza ikinci tıklama siler.
class Stars extends StatelessWidget {
  const Stars({super.key, required this.rating, this.onRate, this.size = 14});
  final int rating;
  final double size;
  final ValueChanged<int>? onRate;

  @override
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.primary;
    if (onRate == null) {
      if (rating < 0) {
        return Icon(Icons.block, size: size, color: Colors.white60);
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rating; i++)
            Icon(Icons.star, size: size, color: on),
        ],
      );
    }
    Widget button(String tip, IconData icon, bool lit, VoidCallback tap) =>
        IconButton(
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: BoxConstraints.tight(Size.square(size + 12)),
          iconSize: size,
          onPressed: tap,
          icon: Icon(icon, color: lit ? on : Colors.white38),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          button(
            tr('{n} yıldız', {'n': i}),
            i <= rating ? Icons.star : Icons.star_border,
            i <= rating,
            () => onRate!(rating == i ? 0 : i),
          ),
        button(
          tr('Ele'),
          Icons.block,
          rating < 0,
          () => onRate!(rating < 0 ? 0 : -1),
        ),
      ],
    );
  }
}

/// Düzenleyicinin altındaki fotoğraf şeridi.
class Filmstrip extends StatefulWidget {
  const Filmstrip({
    super.key,
    required this.library,
    required this.current,
    required this.onOpen,
  });
  final Library library;
  final String current;
  final ValueChanged<Entry> onOpen;
  @override
  State<Filmstrip> createState() => _FilmstripState();
}

class _FilmstripState extends State<Filmstrip> {
  static const _width = 96.0;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _center());
  }

  @override
  void didUpdateWidget(Filmstrip old) {
    super.didUpdateWidget(old);
    if (old.current != widget.current) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _center());
    }
  }

  void _center() {
    final e = widget.library.find(widget.current);
    if (e == null || !_scroll.hasClients) return;
    final i = widget.library.visible.indexOf(e);
    if (i < 0) return;
    final pos = _scroll.position;
    _scroll.animateTo(
      (i * _width + _width / 2 - pos.viewportDimension / 2).clamp(
        0,
        pos.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.library.visible;
    final current = widget.library.find(widget.current);
    return SizedBox(
      height: 76,
      child: ListView.builder(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        itemExtent: _width,
        itemCount: list.length,
        itemBuilder: (context, i) => Tile(
          key: ObjectKey(list[i]),
          library: widget.library,
          entry: list[i],
          selected: list[i] == current,
          compact: true,
          onTap: () => widget.onOpen(list[i]),
        ),
      ),
    );
  }
}

/// Dışa aktarma seçenekleri; vazgeçilirse null döner.
Future<ExportOptions?> askExport(
  BuildContext context,
  ExportOptions initial, {
  int count = 1,
}) => showDialog(
  context: context,
  builder: (_) => _ExportDialog(initial: initial, count: count),
);

class _ExportDialog extends StatefulWidget {
  const _ExportDialog({required this.initial, required this.count});
  final ExportOptions initial;
  final int count;
  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  late int _quality = widget.initial.quality;
  late int _edge = widget.initial.maxEdge;
  late bool _strip = widget.initial.stripLocation;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.count == 1
          ? tr('JPEG olarak kaydet')
          : tr('{n} fotoğrafı kaydet', {'n': widget.count}),
    ),
    content: SizedBox(
      width: 340,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<int>(
            initialValue: _edge,
            decoration: InputDecoration(labelText: tr('Boyut (uzun kenar)')),
            items: [
              DropdownMenuItem(value: 0, child: Text(tr('Özgün boyut'))),
              DropdownMenuItem(value: 3840, child: Text('3840 px (4K)')),
              DropdownMenuItem(value: 2048, child: Text('2048 px (web)')),
              DropdownMenuItem(
                value: 1080,
                child: Text(tr('1080 px (sosyal medya)')),
              ),
            ],
            onChanged: (v) => setState(() => _edge = v!),
          ),
          const SizedBox(height: 16),
          Text(tr('Kalite: {n}', {'n': _quality})),
          Slider(
            min: 60,
            max: 100,
            divisions: 40,
            value: _quality.toDouble().clamp(60, 100),
            onChanged: (v) => setState(() => _quality = v.round()),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _strip,
            onChanged: (v) => setState(() => _strip = v!),
            title: Text(tr('Konum bilgisini sil')),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Vazgeç')),
      ),
      FilledButton(
        autofocus: true,
        onPressed: () => Navigator.pop(
          context,
          ExportOptions(
            quality: _quality,
            maxEdge: _edge,
            stripLocation: _strip,
          ),
        ),
        child: Text(tr('Kaydet')),
      ),
    ],
  );
}
