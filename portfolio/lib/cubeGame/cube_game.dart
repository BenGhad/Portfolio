// cubeGame/lib/cube_game.dart
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'game_state.dart';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Grid Game',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true),
      home: const GameScreen(),
    );
  }
}

typedef SlashEvent = ({List<Cell> cells, MoveDir dir});

MoveDir _dirFromSigns(int dr, int dc) => switch ((dr, dc)) {
  (-1, 0) => MoveDir.up,
  (1, 0) => MoveDir.down,
  (0, -1) => MoveDir.left,
  (0, 1) => MoveDir.right,
  (-1, -1) => MoveDir.upLeft,
  (-1, 1) => MoveDir.upRight,
  (1, -1) => MoveDir.downLeft,
  (1, 1) => MoveDir.downRight,
  _ => throw StateError('Invalid (dr,dc)=($dr,$dc)'),
};

(int, int) _baseDelta(MoveDir dir) => switch (dir) {
  MoveDir.up => (-1, 0),
  MoveDir.down => (1, 0),
  MoveDir.left => (0, -1),
  MoveDir.right => (0, 1),
  MoveDir.upLeft => (-1, -1),
  MoveDir.upRight => (-1, 1),
  MoveDir.downLeft => (1, -1),
  MoveDir.downRight => (1, 1),
};

class GameScreen extends StatefulWidget {
  const GameScreen({super.key});

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> {
  late final GameController _ctrl = GameController();

  late GameState _prev = _ctrl.state;

  SlashEvent? _slash;
  int _slashSeq = 0;

  Timer? _slashClear;

  late final void Function(GameState) _listener = _handleStateChanged;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_listener);
  }

  @override
  void dispose() {
    _slashClear?.cancel();
    _ctrl.removeListener(_listener);
    super.dispose();
  }


  void _handleStateChanged(GameState next) {
    final prev = _prev;
    _prev = next;

    // Fire slash only when a slingshot pop happens (stack shrinks).
    final popped = prev.dirStack.length > next.dirStack.length;
    if (popped) {
      final dr = next.mainR - prev.mainR;
      final dc = next.mainC - prev.mainC;

      final steps = math.max(dr.abs(), dc.abs());
      if (steps > 0) {
        final sdr = dr == 0 ? 0 : dr ~/ dr.abs();
        final sdc = dc == 0 ? 0 : dc ~/ dc.abs();
        final dir = _dirFromSigns(sdr, sdc);

        _slash = (
        dir: dir,
        cells: <Cell>[
          for (var i = 1; i <= steps; i++)
            (r: prev.mainR + sdr * i, c: prev.mainC + sdc * i),
        ],
        );
        _slashSeq++;

        _slashClear?.cancel();
        final seq = _slashSeq;
        _slashClear = Timer(const Duration(milliseconds: 240), () {
          if (!mounted) return;
          if (_slashSeq != seq) return;
          setState(() => _slash = null);
        });
      }
    }

    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = _ctrl.state;

    return Scaffold(
      appBar: AppBar(title: Text('${s.rows}x${s.cols} Grid')),
      body: _KeyboardControls(
        onMove: _ctrl.move,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _GridView(
                rows: s.rows,
                cols: s.cols,
                mainR: s.mainR,
                mainC: s.mainC,
                stack: s.dirStack,
                slingWidth: s.slingWidth,
                slash: _slash,
                slashSeq: _slashSeq,
                onTapCell: (r, c) => _ctrl.setMain((r: r, c: c)),
              ),
              const SizedBox(height: 16),
              _DirStackHud(stack: s.dirStack),
              const SizedBox(height: 8),
              _Controls(onMove: _ctrl.move),
            ],
          ),
        ),
      ),
    );
  }
}

class _DirStackHud extends StatelessWidget {
  final List<DirRun> stack; // head is index 0

  const _DirStackHud({required this.stack});

  @override
  Widget build(BuildContext context) {
    if (stack.isEmpty) return const Text('dirStack: (empty)');

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('dirStack (head → tail)'),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          alignment: WrapAlignment.center,
          children: [for (final run in stack) _DirChip(run: run)],
        ),
      ],
    );
  }
}

class _DirChip extends StatelessWidget {
  final DirRun run;

  const _DirChip({required this.run});

  static const _icons = <MoveDir, IconData>{
    MoveDir.up: Icons.arrow_upward,
    MoveDir.down: Icons.arrow_downward,
    MoveDir.left: Icons.arrow_back,
    MoveDir.right: Icons.arrow_forward,
    MoveDir.upLeft: Icons.north_west,
    MoveDir.upRight: Icons.north_east,
    MoveDir.downLeft: Icons.south_west,
    MoveDir.downRight: Icons.south_east,
  };

  @override
  Widget build(BuildContext context) {
    return Chip(
      avatar: Icon(_icons[run.dir], size: 18),
      label: Text('x${run.count}'),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _KeyboardControls extends StatefulWidget {
  final Widget child;
  final ValueChanged<MoveDir> onMove;

  const _KeyboardControls({required this.child, required this.onMove});

  @override
  State<_KeyboardControls> createState() => _KeyboardControlsState();
}

class _KeyboardControlsState extends State<_KeyboardControls> {
  final _focusNode = FocusNode(debugLabel: 'GridKeyboardFocus');
  final _held = <LogicalKeyboardKey>{};

  Timer? _pending;
  LogicalKeyboardKey? _pendingKey;

  bool get _up => _held.contains(LogicalKeyboardKey.arrowUp);
  bool get _down => _held.contains(LogicalKeyboardKey.arrowDown);
  bool get _left => _held.contains(LogicalKeyboardKey.arrowLeft);
  bool get _right => _held.contains(LogicalKeyboardKey.arrowRight);

  @override
  void dispose() {
    _cancelPending();
    _held.clear();
    _focusNode.dispose();
    super.dispose();
  }

  void _cancelPending() {
    _pending?.cancel();
    _pending = null;
    _pendingKey = null;
  }

  static bool _isArrow(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.arrowUp ||
          k == LogicalKeyboardKey.arrowDown ||
          k == LogicalKeyboardKey.arrowLeft ||
          k == LogicalKeyboardKey.arrowRight;

  static MoveDir? _singleDir(LogicalKeyboardKey k) => switch (k) {
    LogicalKeyboardKey.arrowUp => MoveDir.up,
    LogicalKeyboardKey.arrowDown => MoveDir.down,
    LogicalKeyboardKey.arrowLeft => MoveDir.left,
    LogicalKeyboardKey.arrowRight => MoveDir.right,
    _ => null,
  };

  MoveDir? _chordDir() {
    if (_up && _left) return MoveDir.upLeft;
    if (_up && _right) return MoveDir.upRight;
    if (_down && _left) return MoveDir.downLeft;
    if (_down && _right) return MoveDir.downRight;
    return null;
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final k = event.logicalKey;
    if (!_isArrow(k)) return KeyEventResult.ignored;

    if (event is KeyDownEvent) {
      final wasEmpty = _held.isEmpty;
      _held.add(k);

      final diag = _chordDir();
      if (diag != null) {
        _cancelPending();
        widget.onMove(diag);
        return KeyEventResult.handled;
      }

      if (wasEmpty) {
        _cancelPending();
        _pendingKey = k;
        _pending = Timer(const Duration(milliseconds: 60), () {
          final key = _pendingKey;
          _cancelPending();
          if (!mounted || key == null) return;

          if (_held.length == 1 && _held.contains(key)) {
            final d = _singleDir(key);
            if (d != null) widget.onMove(d);
          }
        });
      }

      return KeyEventResult.handled;
    }

    if (event is KeyUpEvent) {
      _held.remove(k);
      if (_pendingKey == k) _cancelPending();
      return KeyEventResult.handled;
    }

    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      canRequestFocus: true,
      onFocusChange: (hasFocus) {
        if (!hasFocus) {
          _cancelPending();
          _held.clear();
        }
      },
      onKeyEvent: _onKeyEvent,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => FocusScope.of(context).requestFocus(_focusNode),
        child: widget.child,
      ),
    );
  }
}

class _GridView extends StatelessWidget {
  final int rows;
  final int cols;
  final int mainR;
  final int mainC;
  final List<DirRun> stack; // head is index 0
  final int slingWidth;

  final SlashEvent? slash;
  final int slashSeq;

  final void Function(int r, int c) onTapCell;

  const _GridView({
    required this.rows,
    required this.cols,
    required this.mainR,
    required this.mainC,
    required this.stack,
    required this.slingWidth,
    required this.slash,
    required this.slashSeq,
    required this.onTapCell,
  });

  static const _dirColors = <MoveDir, Color>{
    MoveDir.up: Color(0xFF2979FF),
    MoveDir.down: Color(0xFFFF6D00),
    MoveDir.left: Color(0xFFFF1744),
    MoveDir.right: Color(0xFF00C853),
    MoveDir.upLeft: Color(0xFFD500F9),
    MoveDir.upRight: Color(0xFF00BFA5),
    MoveDir.downLeft: Color(0xFF6D4C41),
    MoveDir.downRight: Color(0xFFFF4081),
  };

  static bool _inBounds(int r, int c, int rows, int cols) =>
      r >= 0 && r < rows && c >= 0 && c < cols;

  static ({
  Map<Cell, MoveDir> dirByCell,
  Set<Cell> centerCells,
  Set<Cell> fringeCells,
  Set<Cell> landingCells,
  })
  _computeSlingshotPreview({
    required int rows,
    required int cols,
    required int startR,
    required int startC,
    required List<DirRun> stack,
    required int slingWidth,
  }) {
    if (stack.isEmpty) {
      return (
      dirByCell: <Cell, MoveDir>{},
      centerCells: <Cell>{},
      fringeCells: <Cell>{},
      landingCells: <Cell>{},
      );
    }

    final dirByCell = <Cell, MoveDir>{};
    final centerCells = <Cell>{};
    final fringeCells = <Cell>{};
    final landingCells = <Cell>{};

    var curR = startR;
    var curC = startC;

    for (final run in stack) {
      final inputDir = oppositeDir(run.dir);
      final (dr, dc) = _baseDelta(inputDir);
      final scale = run.count;

      final landR = curR + dr * scale;
      final landC = curC + dc * scale;

      if (!_inBounds(landR, landC, rows, cols)) break;

      // Per-segment perpendicular for width expansion.
      final pdr = dc;
      final pdc = -dr;

      for (var i = 1; i <= scale; i++) {
        final center = (r: curR + dr * i, c: curC + dc * i);

        dirByCell.putIfAbsent(center, () => inputDir);
        centerCells.add(center);
        fringeCells.remove(center);

        for (var k = 1; k <= slingWidth; k++) {
          final a = (r: center.r + pdr * k, c: center.c + pdc * k);
          final b = (r: center.r - pdr * k, c: center.c - pdc * k);

          if (_inBounds(a.r, a.c, rows, cols) && !centerCells.contains(a)) {
            dirByCell.putIfAbsent(a, () => inputDir);
            fringeCells.add(a);
          }
          if (_inBounds(b.r, b.c, rows, cols) && !centerCells.contains(b)) {
            dirByCell.putIfAbsent(b, () => inputDir);
            fringeCells.add(b);
          }
        }
      }

      landingCells.add((r: landR, c: landC));

      curR = landR;
      curC = landC;
    }

    return (
    dirByCell: dirByCell,
    centerCells: centerCells,
    fringeCells: fringeCells,
    landingCells: landingCells,
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth.isFinite ? constraints.maxWidth : 360.0;
        final maxH = constraints.maxHeight.isFinite ? constraints.maxHeight : 360.0;
        final square = math.min(maxW, maxH);

        final maxDim = rows > cols ? rows : cols;
        final cellPx = square / maxDim;

        final gridW = cellPx * cols;
        final gridH = cellPx * rows;

        final preview = _computeSlingshotPreview(
          rows: rows,
          cols: cols,
          startR: mainR,
          startC: mainC,
          stack: stack,
          slingWidth: slingWidth,
        );

        final inset = (cellPx * 0.08).clamp(2.0, 6.0);
        final cubeSide = math.max(0.0, cellPx - inset * 2);

        final slashPoints = slash == null
            ? const <Offset>[]
            : <Offset>[
          for (final cell in slash!.cells)
            Offset((cell.c + 0.5) * cellPx, (cell.r + 0.5) * cellPx),
        ];

        return SizedBox(
          width: gridW,
          height: gridH,
          child: Stack(
            children: [
              GridView.builder(
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                itemCount: rows * cols,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  childAspectRatio: 1,
                ),
                itemBuilder: (context, index) {
                  final r = index ~/ cols;
                  final c = index % cols;
                  final cell = (r: r, c: c);

                  final dir = preview.dirByCell[cell];
                  final isLanding = preview.landingCells.contains(cell);

                  final isCenter = preview.centerCells.contains(cell);
                  final isFringe = preview.fringeCells.contains(cell);

                  final tint = dir == null ? null : _dirColors[dir]!;
                  final isPreview = tint != null;

                  // Center is strong, fringe is softer.
                  const centerFill = 0.68;
                  const landingFill = 0.88;

                  const fringeFill = 0.30;
                  const fringeLandingFill = 0.42;

                  final fillOpacity = switch ((isCenter, isFringe, isLanding)) {
                    (true, _, true) => landingFill,
                    (true, _, false) => centerFill,
                    (false, true, true) => fringeLandingFill,
                    (false, true, false) => fringeFill,
                    _ => 0.0,
                  };

                  final fill = tint?.withOpacity(fillOpacity);

                  final borderOpacity = switch ((isCenter, isFringe, isPreview)) {
                    (true, _, true) => 1.0,
                    (false, true, true) => 0.70,
                    (_, _, true) => 0.60,
                    _ => 0.40,
                  };

                  final borderWidth = switch ((isCenter, isFringe, isLanding, isPreview)) {
                    (true, _, true, _) => 3.5,
                    (true, _, false, _) => 2.0,
                    (false, true, true, _) => 2.0,
                    (false, true, false, _) => 1.2,
                    (_, _, _, true) => 0.8,
                    _ => 0.5,
                  };

                  final borderColor = (tint ?? Colors.black).withOpacity(borderOpacity);

                  return GestureDetector(
                    onTap: () => onTapCell(r, c),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: fill,
                        border: Border.all(color: borderColor, width: borderWidth),
                      ),
                    ),
                  );
                },
              ),

              // Transient slash overlay (moves with the same frame timing as the cube).
              if (slash != null && slashPoints.isNotEmpty)
                IgnorePointer(
                  child: RepaintBoundary(
                    child: _SlashOverlay(
                      key: ValueKey(slashSeq),
                      points: slashPoints,
                      dir: slash!.dir,
                      tint: _dirColors[slash!.dir] ?? Colors.white,
                      cellPx: cellPx,
                      slingWidth: slingWidth,
                    ),
                  ),
                ),

              AnimatedPositioned(
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOutCubic,
                left: mainC * cellPx,
                top: mainR * cellPx,
                child: IgnorePointer(
                  child: Padding(
                    padding: EdgeInsets.all(inset),
                    child: SizedBox(
                      width: cubeSide,
                      height: cubeSide,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(inset * 2),
                          color: Colors.black,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SlashOverlay extends StatefulWidget {
  final List<Offset> points; // centers, in traversal order
  final MoveDir dir;
  final Color tint;
  final double cellPx;
  final int slingWidth;

  const _SlashOverlay({
    super.key,
    required this.points,
    required this.dir,
    required this.tint,
    required this.cellPx,
    required this.slingWidth,
  });

  @override
  State<_SlashOverlay> createState() => _SlashOverlayState();
}

class _SlashOverlayState extends State<_SlashOverlay> with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..forward();

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ac,
      builder: (context, _) {
        return CustomPaint(
          painter: _SlashPainter(
            points: widget.points,
            dir: widget.dir,
            tint: widget.tint,
            cellPx: widget.cellPx,
            slingWidth: widget.slingWidth,
            t: _ac.value,
          ),
          size: Size.infinite,
        );
      },
    );
  }
}

class _SlashPainter extends CustomPainter {
  final List<Offset> points;
  final MoveDir dir;
  final Color tint;
  final double cellPx;
  final int slingWidth;
  final double t;

  const _SlashPainter({
    required this.points,
    required this.dir,
    required this.tint,
    required this.cellPx,
    required this.slingWidth,
    required this.t,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;

    // De-dupe consecutive identical points (can create 0-length paths).
    final pts = <Offset>[];
    for (final p in points) {
      if (pts.isEmpty || pts.last.dx != p.dx || pts.last.dy != p.dy) {
        pts.add(p);
      }
    }
    if (pts.isEmpty) return;

    // Reveal then fade out.
    const revealEnd = 0.78;
    final reveal = (t / revealEnd).clamp(0.0, 1.0);
    final fade = 1.0 - ((t - revealEnd) / (1.0 - revealEnd)).clamp(0.0, 1.0);
    if (fade <= 0.001) return;

    // Grid delta is (dr, dc) in (row, col). Screen is (x, y) = (col, row).
    final (drI, dcI) = _baseDelta(dir);

    final screenDir = Offset(dcI.toDouble(), drI.toDouble()); // x=dc, y=dr
    final n = screenDir.distance.clamp(1e-6, double.infinity);

    final dirUnit = screenDir / n;                   // along the path in screen space
    final perpUnit = Offset(-dirUnit.dy, dirUnit.dx); // perpendicular in screen space


    Path basePath;
    if (pts.length == 1) {
      final p = pts.first;
      final half = cellPx * 0.38;
      basePath = Path()
        ..moveTo(p.dx - dirUnit.dx * half, p.dy - dirUnit.dy * half)
        ..lineTo(p.dx + dirUnit.dx * half, p.dy + dirUnit.dy * half);
    } else {
      basePath = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 1; i < pts.length; i++) {
        basePath.lineTo(pts[i].dx, pts[i].dy);
      }
    }

    final metrics = basePath.computeMetrics();
    final it = metrics.iterator;
    if (!it.moveNext()) return;
    final metric = it.current;

    final totalLen = metric.length;
    if (totalLen <= 1e-6) return;

    final len = totalLen * reveal;
    if (len <= 1e-6) return;

    final sub = metric.extractPath(0.0, len);

    final centerStroke = cellPx * 0.22;
    final sideStroke = cellPx * 0.16;

    for (var k = -slingWidth; k <= slingWidth; k++) {
      final absK = k.abs();

      final softness = absK == 0 ? 1.0 : (0.38 / absK); // side lines less definite
      final w = absK == 0 ? centerStroke : sideStroke;

      final dx = perpUnit.dx * cellPx * k;
      final dy = perpUnit.dy * cellPx * k;
      final shifted = sub.shift(Offset(dx, dy));

      final glow = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w * 2.2
        ..color = tint.withOpacity(fade * softness * 0.18);

      final main = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w
        ..color = tint.withOpacity(fade * softness * (absK == 0 ? 0.95 : 0.55));

      canvas.drawPath(shifted, glow);
      canvas.drawPath(shifted, main);
    }

    final tan = metric.getTangentForOffset(len);
    if (tan != null) {
      final head = tan.position;

      final headHalf = cellPx * (0.32 + slingWidth * 0.12);
      final headPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = cellPx * 0.14
        ..color = tint.withOpacity(fade);

      final a = head - perpUnit * headHalf;
      final b = head + perpUnit * headHalf;

      canvas.drawLine(a, b, headPaint);

      final dot = Paint()..color = tint.withOpacity(fade * 0.85);
      canvas.drawCircle(head, cellPx * 0.12, dot);
    }
  }

  @override
  bool shouldRepaint(covariant _SlashPainter old) {
    return old.t != t ||
        old.points != points ||
        old.dir != dir ||
        old.tint != tint ||
        old.cellPx != cellPx ||
        old.slingWidth != slingWidth;
  }
}

class _Controls extends StatelessWidget {
  final ValueChanged<MoveDir> onMove;

  const _Controls({required this.onMove});

  static const _icons = <MoveDir, IconData>{
    MoveDir.upLeft: Icons.north_west,
    MoveDir.up: Icons.keyboard_arrow_up,
    MoveDir.upRight: Icons.north_east,
    MoveDir.left: Icons.keyboard_arrow_left,
    MoveDir.right: Icons.keyboard_arrow_right,
    MoveDir.downLeft: Icons.south_west,
    MoveDir.down: Icons.keyboard_arrow_down,
    MoveDir.downRight: Icons.south_east,
  };

  Widget _btn(MoveDir dir) {
    return IconButton(
      onPressed: () => onMove(dir),
      icon: Icon(_icons[dir]),
      tooltip: dir.name,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _btn(MoveDir.upLeft),
            _btn(MoveDir.up),
            _btn(MoveDir.upRight),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _btn(MoveDir.left),
            const SizedBox(width: 24),
            _btn(MoveDir.right),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _btn(MoveDir.downLeft),
            _btn(MoveDir.down),
            _btn(MoveDir.downRight),
          ],
        ),
      ],
    );
  }
}
