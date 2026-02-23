// cubeGame/lib/cube_game.dart
import 'dart:async';
import 'dart:math' as math;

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
typedef EnemyDeathFx = ({int id, Cell cell, MoveDir slashDir, EnemyKind kind});
typedef EnemyJumpFx = ({
  int id,
  String enemyId,
  Cell from,
  Cell to,
  EnemyKind kind,
});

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

Offset _screenUnitForDir(MoveDir dir) {
  final (dr, dc) = _baseDelta(dir);
  final v = Offset(dc.toDouble(), dr.toDouble());
  final n = v.distance;
  if (n <= 1e-6) return Offset.zero;
  return v / n;
}

Color _enemyTintForKind(EnemyKind kind) => switch (kind) {
  EnemyKind.wall => const Color(0xFF64748B),
  EnemyKind.pike => const Color(0xFFB91C1C),
  EnemyKind.bouncer => const Color(0xFF2563EB),
};

IconData _enemyIconForKind(EnemyKind kind) => switch (kind) {
  EnemyKind.wall => Icons.square_rounded,
  EnemyKind.pike => Icons.change_history_rounded,
  EnemyKind.bouncer => Icons.circle,
};

class GameScreen extends StatefulWidget {
  final int initialSlingWidth;
  final int initialSlingLength;

  const GameScreen({
    super.key,
    this.initialSlingWidth = 0,
    this.initialSlingLength = 5,
  });

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> {
  static const Duration _enemyTickInterval = Duration(milliseconds: 420);

  final GlobalKey _bodyStackKey = GlobalKey();
  final GlobalKey _gridViewKey = GlobalKey();
  late final GameController _ctrl;

  late GameState _prev;
  bool _showMenu = true;
  bool _showSettings = false;
  bool _menuBusy = false;
  bool _menuIntroReady = false;
  bool _playExitUp = false;
  bool _suppressSlashOnce = false;

  late double _menuSlingWidth = widget.initialSlingWidth.clamp(0, 4).toDouble();
  late double _menuSlingLength = widget.initialSlingLength
      .clamp(1, 20)
      .toDouble();

  SlashEvent? _slash;
  int _slashSeq = 0;

  Timer? _slashClear;
  Timer? _damageFlashClear;
  Timer? _deathShakeTicker;
  Timer? _enemyTick;
  bool _playerHitFlash = false;
  MoveDir? _pendingMoveDir;

  int _cubeMoveSeq = 0;
  MoveDir _cubeMoveDir = MoveDir.right;
  int _cubeBumpSeq = 0;
  MoveDir _cubeBumpDir = MoveDir.right;

  final List<EnemyDeathFx> _enemyDeaths = [];
  int _enemyDeathSeq = 0;
  final List<EnemyJumpFx> _enemyJumps = [];
  int _enemyJumpSeq = 0;

  bool _isDying = false;
  bool _playerHidden = false;
  bool _deathShaking = false;
  int _deathShakeTick = 0;
  bool _showPlayerExplosion = false;
  int _playerExplosionSeq = 0;
  Cell? _playerExplosionCell;
  bool _showPause = false;
  bool _showGameOver = false;
  bool _showScreenExplosion = false;
  int _screenExplosionSeq = 0;
  Offset? _screenExplosionStart;
  Offset? _playerScreenCenter;
  DateTime? _enemyTickBlockedUntil;

  late final void Function(GameState) _listener = _handleStateChanged;

  @override
  void initState() {
    super.initState();
    _ctrl = GameController(
      initial: GameState.initial().copyWith(
        slingWidth: widget.initialSlingWidth.clamp(0, 4).toInt(),
        slingLength: widget.initialSlingLength.clamp(1, 20).toInt(),
      ),
    );
    _prev = _ctrl.state;
    _ctrl.addListener(_listener);
    _kickMenuIntro();
    WidgetsBinding.instance.addPostFrameCallback((_) => _capturePlayerCenter());
  }

  @override
  void dispose() {
    _slashClear?.cancel();
    _damageFlashClear?.cancel();
    _deathShakeTicker?.cancel();
    _enemyTick?.cancel();
    _ctrl.removeListener(_listener);
    super.dispose();
  }

  bool get _controlsLocked =>
      _showMenu || _showPause || _isDying || _showGameOver;
  bool get _realtimeActive =>
      !_showMenu && !_showPause && !_isDying && !_showGameOver;

  void _syncRealtimeLoop() {
    if (!_realtimeActive) {
      _enemyTick?.cancel();
      _enemyTick = null;
      return;
    }
    if (_enemyTick != null) return;

    _enemyTick = Timer.periodic(_enemyTickInterval, (_) {
      if (!mounted || !_realtimeActive) return;
      final blockedUntil = _enemyTickBlockedUntil;
      if (blockedUntil != null) {
        if (DateTime.now().isBefore(blockedUntil)) return;
        _enemyTickBlockedUntil = null;
      }
      _ctrl.stepRealtime();
    });
  }

  void _schedulePlayerCenterCapture() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _capturePlayerCenter());
  }

  void _capturePlayerCenter() {
    if (!mounted) return;
    final gridCtx = _gridViewKey.currentContext;
    final bodyCtx = _bodyStackKey.currentContext;
    if (gridCtx == null || bodyCtx == null) return;
    final gridBox = gridCtx.findRenderObject() as RenderBox?;
    final bodyBox = bodyCtx.findRenderObject() as RenderBox?;
    if (gridBox == null ||
        bodyBox == null ||
        !gridBox.hasSize ||
        !bodyBox.hasSize) {
      return;
    }

    final s = _ctrl.state;
    final cellW = gridBox.size.width / s.cols;
    final cellH = gridBox.size.height / s.rows;
    final localOnGrid = Offset(
      (s.mainC + 0.5) * cellW,
      (s.mainR + 0.5) * cellH,
    );
    final global = gridBox.localToGlobal(localOnGrid);
    _playerScreenCenter = bodyBox.globalToLocal(global);
  }

  Offset _fallbackExplosionStart() {
    final bodyCtx = _bodyStackKey.currentContext;
    final bodyBox = bodyCtx?.findRenderObject() as RenderBox?;
    if (bodyBox == null || !bodyBox.hasSize) {
      return const Offset(200, 200);
    }
    return bodyBox.size.center(Offset.zero);
  }

  void _kickMenuIntro() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_showMenu || _showSettings || _playExitUp) return;
      setState(() => _menuIntroReady = true);
    });
  }

  void _syncMenuValuesFromState() {
    final s = _ctrl.state;
    _menuSlingWidth = s.slingWidth.toDouble();
    _menuSlingLength = s.slingLength.toDouble();
  }

  void _openMenu() {
    setState(() {
      _syncMenuValuesFromState();
      _showMenu = true;
      _showPause = false;
      _showSettings = false;
      _playExitUp = false;
      _menuBusy = false;
      _menuIntroReady = false;
    });
    _syncRealtimeLoop();
    _kickMenuIntro();
  }

  void _requestMove(MoveDir dir) {
    if (_controlsLocked) return;
    _pendingMoveDir = dir;
    final before = _ctrl.state;
    final dashAttempt =
        before.dirStack.isNotEmpty &&
        dir == oppositeDir(before.dirStack.first.dir);
    _ctrl.move(dir);
    final after = _ctrl.state;
    if (identical(before, after)) {
      _pendingMoveDir = null;
      return;
    }

    if (dashAttempt &&
        (after.mainR != before.mainR || after.mainC != before.mainC)) {
      _enemyTickBlockedUntil = DateTime.now().add(
        const Duration(milliseconds: 210),
      );
    }
  }

  void _togglePauseFromEsc() {
    if (_showMenu || _showGameOver || _isDying) return;
    setState(() {
      _showPause = !_showPause;
    });
    _syncRealtimeLoop();
  }

  void _resumeFromPause() {
    if (!_showPause) return;
    setState(() {
      _showPause = false;
    });
    _syncRealtimeLoop();
  }

  void _restartFromPause() {
    if (!_showPause) return;
    final s = _ctrl.state;
    _suppressSlashOnce = true;
    _slashClear?.cancel();
    _slash = null;
    _playerHitFlash = false;
    _pendingMoveDir = null;
    _enemyDeaths.clear();
    _enemyJumps.clear();
    _playerHidden = false;
    _showPlayerExplosion = false;
    _playerExplosionCell = null;
    _showPause = false;
    _showScreenExplosion = false;
    _screenExplosionStart = null;
    _enemyTickBlockedUntil = null;
    _ctrl.resetBoard(slingWidth: s.slingWidth, slingLength: s.slingLength);
    setState(() {});
    _syncRealtimeLoop();
  }

  void _startDeathSequence(GameState snapshot) {
    if (_isDying || _showGameOver) return;
    _capturePlayerCenter();

    _isDying = true;
    _showPause = false;
    _deathShaking = true;
    _deathShakeTick = 0;
    _playerHidden = false;
    _showPlayerExplosion = false;
    _playerExplosionCell = (r: snapshot.mainR, c: snapshot.mainC);
    _enemyDeaths.clear();
    _enemyJumps.clear();
    _showScreenExplosion = false;
    _screenExplosionStart = null;
    _slashClear?.cancel();
    _slash = null;
    _enemyTickBlockedUntil = null;
    _syncRealtimeLoop();

    _deathShakeTicker?.cancel();
    _deathShakeTicker = Timer.periodic(const Duration(milliseconds: 32), (
      timer,
    ) {
      if (!mounted || !_deathShaking) {
        timer.cancel();
        return;
      }
      setState(() => _deathShakeTick++);
    });

    Future<void>.delayed(const Duration(milliseconds: 760), () {
      if (!mounted || !_isDying) return;
      _deathShakeTicker?.cancel();
      setState(() {
        _deathShaking = false;
        _playerHidden = true;
        _showPlayerExplosion = true;
        _playerExplosionSeq++;
        _showScreenExplosion = true;
        _screenExplosionStart =
            _playerScreenCenter ?? _fallbackExplosionStart();
        _screenExplosionSeq++;
      });

      Future<void>.delayed(const Duration(milliseconds: 1180), () {
        if (!mounted || !_isDying) return;
        setState(() {
          _showPlayerExplosion = false;
          _showScreenExplosion = false;
          _showGameOver = true;
        });
      });
    });
  }

  void _restartAfterGameOver({required bool toMenu}) {
    final s = _ctrl.state;
    _deathShakeTicker?.cancel();

    _isDying = false;
    _playerHidden = false;
    _deathShaking = false;
    _deathShakeTick = 0;
    _showPlayerExplosion = false;
    _showGameOver = false;
    _showPause = false;
    _showScreenExplosion = false;
    _screenExplosionStart = null;
    _playerExplosionCell = null;
    _pendingMoveDir = null;
    _enemyDeaths.clear();
    _enemyJumps.clear();
    _slashClear?.cancel();
    _slash = null;
    _playerHitFlash = false;
    _suppressSlashOnce = true;
    _enemyTickBlockedUntil = null;

    _ctrl.resetBoard(slingWidth: s.slingWidth, slingLength: s.slingLength);

    setState(() {
      _showMenu = toMenu;
      _showSettings = false;
      _menuBusy = false;
      _menuIntroReady = false;
      _playExitUp = false;
      _syncMenuValuesFromState();
    });
    _syncRealtimeLoop();
    if (toMenu) _kickMenuIntro();
  }

  void _handleStateChanged(GameState next) {
    final prev = _prev;
    final attemptedDir = _pendingMoveDir;
    _pendingMoveDir = null;
    _prev = next;
    final moved = next.mainR != prev.mainR || next.mainC != prev.mainC;
    MoveDir? travelDir;
    if (moved) {
      final dr = next.mainR - prev.mainR;
      final dc = next.mainC - prev.mainC;
      final sdr = dr == 0 ? 0 : dr ~/ dr.abs();
      final sdc = dc == 0 ? 0 : dc ~/ dc.abs();
      travelDir = _dirFromSigns(sdr, sdc);
      _cubeMoveDir = travelDir;
      _cubeMoveSeq++;
    }

    final tookDamage = next.hp < prev.hp;
    if (tookDamage) {
      _damageFlashClear?.cancel();
      _playerHitFlash = true;
      _damageFlashClear = Timer(const Duration(milliseconds: 200), () {
        if (!mounted) return;
        setState(() => _playerHitFlash = false);
      });
    }

    if (next.hp <= 0 && prev.hp > 0) {
      _startDeathSequence(next);
      setState(() {});
      return;
    }

    if (_suppressSlashOnce) {
      _suppressSlashOnce = false;
      _slash = null;
      setState(() {});
      _schedulePlayerCenterCapture();
      return;
    }

    if (tookDamage && !moved && attemptedDir != null) {
      _cubeBumpDir = attemptedDir;
      _cubeBumpSeq++;
    }

    // Fire slash only when a slingshot pop happens (stack shrinks).
    final popped = prev.dirStack.length > next.dirStack.length;
    MoveDir? slashDir;
    if (popped && moved) {
      final dr = next.mainR - prev.mainR;
      final dc = next.mainC - prev.mainC;
      final steps = math.max(dr.abs(), dc.abs());
      if (steps > 0) {
        final sdr = dr == 0 ? 0 : dr ~/ dr.abs();
        final sdc = dc == 0 ? 0 : dc ~/ dc.abs();
        final dir = _dirFromSigns(sdr, sdc);
        slashDir = dir;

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

    final nextIds = next.enemies.map((e) => e.id).toSet();
    final deadEnemies = <Enemy>[
      for (final enemy in prev.enemies)
        if (!nextIds.contains(enemy.id)) enemy,
    ];
    if (deadEnemies.isNotEmpty) {
      final fxDir = slashDir ?? travelDir ?? _cubeMoveDir;
      for (final enemy in deadEnemies) {
        _enemyDeaths.add((
          id: _enemyDeathSeq++,
          cell: enemy.cell,
          slashDir: fxDir,
          kind: enemy.kind,
        ));
      }
    }

    final prevById = <String, Enemy>{
      for (final enemy in prev.enemies) enemy.id: enemy,
    };
    for (final enemy in next.enemies) {
      final before = prevById[enemy.id];
      if (before == null) continue;
      if (before.kind != EnemyKind.bouncer || enemy.kind != EnemyKind.bouncer) {
        continue;
      }
      if (before.cell == enemy.cell) continue;

      _enemyJumps.removeWhere((fx) => fx.enemyId == enemy.id);
      _enemyJumps.add((
        id: _enemyJumpSeq++,
        enemyId: enemy.id,
        from: before.cell,
        to: enemy.cell,
        kind: enemy.kind,
      ));
    }

    setState(() {});
    _schedulePlayerCenterCapture();
  }

  void _handleEnemyDeathFxDone(int id) {
    if (!mounted) return;
    setState(() {
      _enemyDeaths.removeWhere((fx) => fx.id == id);
    });
  }

  void _handleEnemyJumpFxDone(int id) {
    if (!mounted) return;
    setState(() {
      _enemyJumps.removeWhere((fx) => fx.id == id);
    });
  }

  void _applyMenuSettings() {
    _ctrl.setSlingWidth(_menuSlingWidth.round().clamp(0, 4).toInt());
    _ctrl.setSlingLength(_menuSlingLength.round().clamp(1, 20).toInt());
  }

  void _resetBoardForPlay() {
    final width = _menuSlingWidth.round().clamp(0, 4).toInt();
    final length = _menuSlingLength.round().clamp(1, 20).toInt();
    _suppressSlashOnce = true;
    _deathShakeTicker?.cancel();
    _damageFlashClear?.cancel();
    _pendingMoveDir = null;
    _playerHitFlash = false;
    _enemyDeaths.clear();
    _enemyJumps.clear();
    _isDying = false;
    _playerHidden = false;
    _deathShaking = false;
    _deathShakeTick = 0;
    _showPlayerExplosion = false;
    _playerExplosionCell = null;
    _showPause = false;
    _showGameOver = false;
    _showScreenExplosion = false;
    _screenExplosionStart = null;
    _enemyTickBlockedUntil = null;
    _ctrl.resetBoard(slingWidth: width, slingLength: length);
    _slash = null;
  }

  Future<void> _handlePlayPressed() async {
    if (_menuBusy) return;
    _applyMenuSettings();
    _resetBoardForPlay();
    setState(() {
      _menuBusy = true;
      _showSettings = false;
      _playExitUp = true;
    });

    await Future<void>.delayed(const Duration(milliseconds: 620));
    if (!mounted) return;
    setState(() {
      _showMenu = false;
      _playExitUp = false;
      _menuBusy = false;
      _menuIntroReady = false;
    });
    _syncRealtimeLoop();
  }

  void _handleSettingsPressed() {
    if (_menuBusy) return;
    setState(() => _showSettings = true);
  }

  void _handleSettingsBack() {
    if (_menuBusy) return;
    setState(() {
      _showSettings = false;
      _menuIntroReady = false;
    });
    _kickMenuIntro();
  }

  Widget _menuPill({
    required Widget child,
    VoidCallback? onPressed,
    Color? fillColor,
    Color? borderColor,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 26,
      vertical: 18,
    ),
  }) {
    final shape = StadiumBorder(
      side: BorderSide(
        color: borderColor ?? const Color(0xFFD1D5DB),
        width: 1.1,
      ),
    );

    return Material(
      color: fillColor ?? Colors.white,
      shape: shape,
      elevation: 0,
      shadowColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        customBorder: shape,
        child: Padding(padding: padding, child: child),
      ),
    );
  }

  Widget _buildMainMenuPanel(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 560;
    final title = Theme.of(context).textTheme.displaySmall?.copyWith(
      color: const Color(0xFF0F172A),
      fontSize: compact ? 40 : 48,
      fontWeight: FontWeight.w800,
      letterSpacing: 1.2,
      height: 1.0,
    );

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: compact ? 430 : 560),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _menuPill(
              onPressed: null,
              fillColor: Colors.white,
              borderColor: const Color(0xFFCBD5E1),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 24 : 34,
                vertical: compact ? 22 : 28,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('Cube Game', style: title),
              ),
            ),
            SizedBox(height: compact ? 14 : 18),
            _menuPill(
              onPressed: _menuBusy ? null : _handlePlayPressed,
              fillColor: const Color(0xFF2563EB),
              borderColor: const Color(0xFF1D4ED8),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 20 : 28,
                vertical: compact ? 18 : 20,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.play_circle_fill_rounded,
                    color: Colors.white,
                    size: compact ? 30 : 34,
                  ),
                  SizedBox(width: compact ? 8 : 12),
                  Text(
                    'Play',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: compact ? 22 : 26,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: compact ? 10 : 12),
            _menuPill(
              onPressed: _menuBusy ? null : _handleSettingsPressed,
              fillColor: Colors.white,
              borderColor: const Color(0xFFCBD5E1),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 18 : 24,
                vertical: compact ? 15 : 17,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.tune_rounded,
                    color: const Color(0xFF0F172A),
                    size: compact ? 23 : 25,
                  ),
                  SizedBox(width: compact ? 8 : 10),
                  Text(
                    'Settings',
                    style: TextStyle(
                      color: const Color(0xFF0F172A),
                      fontSize: compact ? 18 : 21,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsPanel(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 620;
    const ink = Color(0xFF111827);
    const subInk = Color(0xFF475569);

    final labelStyle = Theme.of(context).textTheme.titleMedium?.copyWith(
      color: ink,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.2,
    );

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: compact ? 460 : 620),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 20),
        child: Material(
          elevation: 0,
          shadowColor: Colors.transparent,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(compact ? 30 : 34),
            side: const BorderSide(color: Color(0xFFD1D5DB), width: 1.2),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 20 : 28,
              vertical: compact ? 20 : 24,
            ),
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: const Color(0xFF2563EB),
                inactiveTrackColor: const Color(0xFFDBEAFE),
                thumbColor: const Color(0xFF1D4ED8),
                overlayColor: const Color(0x332563EB),
                valueIndicatorColor: const Color(0xFF111827),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.settings_suggest_rounded,
                        color: const Color(0xFF1D4ED8),
                        size: compact ? 26 : 30,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Settings',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(
                              color: ink,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.6,
                            ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Sling Width: ${_menuSlingWidth.round()}',
                    style: labelStyle,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'How wide each slash fans out from the center line.',
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: subInk),
                  ),
                  Slider(
                    value: _menuSlingWidth,
                    min: 0,
                    max: 4,
                    divisions: 4,
                    label: _menuSlingWidth.round().toString(),
                    onChanged: (value) =>
                        setState(() => _menuSlingWidth = value),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Sling Length: ${_menuSlingLength.round()}',
                    style: labelStyle,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'How many runs are kept in the movement sling stack.',
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: subInk),
                  ),
                  Slider(
                    value: _menuSlingLength,
                    min: 1,
                    max: 20,
                    divisions: 19,
                    label: _menuSlingLength.round().toString(),
                    onChanged: (value) =>
                        setState(() => _menuSlingLength = value),
                  ),
                  const SizedBox(height: 14),
                  _menuPill(
                    onPressed: () {
                      _applyMenuSettings();
                      _handleSettingsBack();
                    },
                    fillColor: const Color(0xFF2563EB),
                    borderColor: const Color(0xFF1D4ED8),
                    child: const Center(
                      child: Text(
                        'Apply',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _menuPill(
                    onPressed: _handleSettingsBack,
                    fillColor: Colors.white,
                    borderColor: const Color(0xFFCBD5E1),
                    child: const Center(
                      child: Text(
                        'Back',
                        style: TextStyle(
                          color: ink,
                          fontWeight: FontWeight.w700,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPausePanel(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Material(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: const BorderSide(color: Color(0xFFD1D5DB), width: 1.2),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Paused',
                  style: TextStyle(
                    color: Color(0xFF0F172A),
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Press Esc to continue.',
                  style: TextStyle(color: Color(0xFF475569)),
                ),
                const SizedBox(height: 18),
                _menuPill(
                  onPressed: _resumeFromPause,
                  fillColor: const Color(0xFF2563EB),
                  borderColor: const Color(0xFF1D4ED8),
                  child: const Center(
                    child: Text(
                      'Continue',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _menuPill(
                  onPressed: _restartFromPause,
                  fillColor: Colors.white,
                  borderColor: const Color(0xFFCBD5E1),
                  child: const Center(
                    child: Text(
                      'Restart Run',
                      style: TextStyle(
                        color: Color(0xFF0F172A),
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _ctrl.state;
    final playerAlignX = s.cols <= 1
        ? 0.0
        : ((s.mainC / (s.cols - 1)) * 2.0 - 1.0).clamp(-1.0, 1.0);
    final playerAlignY = s.rows <= 1
        ? 0.0
        : ((s.mainR / (s.rows - 1)) * 2.0 - 1.0).clamp(-1.0, 1.0);
    final playerAlign = Alignment(playerAlignX, playerAlignY);
    final deathZoom = !_isDying
        ? 1.0
        : (_deathShaking ? 2.8 : (_showPlayerExplosion ? 1.0 : 1.0));
    final deathZoomDuration = _deathShaking
        ? const Duration(milliseconds: 460)
        : const Duration(milliseconds: 980);
    final mainOffset = _playExitUp
        ? const Offset(0, -1.35)
        : (_showSettings
              ? const Offset(-1.18, 0)
              : (_menuIntroReady ? Offset.zero : const Offset(0, 0.30)));

    final mainOpacity = _playExitUp
        ? 0.0
        : (_showSettings ? 0.06 : (_menuIntroReady ? 1.0 : 0.0));

    final settingsOffset = _showSettings ? Offset.zero : const Offset(1.18, 0);
    final settingsOpacity = _showSettings ? 1.0 : 0.0;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF8FAFC),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text('${s.rows}x${s.cols} Grid'),
        actions: [
          IconButton(
            onPressed: _controlsLocked ? null : _openMenu,
            icon: const Icon(Icons.menu),
            tooltip: 'Menu',
          ),
        ],
      ),
      body: Stack(
        key: _bodyStackKey,
        children: [
          _KeyboardControls(
            onMove: _requestMove,
            onTogglePause: _togglePauseFromEsc,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedScale(
                    duration: deathZoomDuration,
                    curve: Curves.easeInOutCubicEmphasized,
                    alignment: playerAlign,
                    scale: deathZoom,
                    child: _GridView(
                      key: _gridViewKey,
                      rows: s.rows,
                      cols: s.cols,
                      mainR: s.mainR,
                      mainC: s.mainC,
                      stack: s.dirStack,
                      slingWidth: s.slingWidth,
                      enemies: s.enemies,
                      enemyDeaths: _enemyDeaths,
                      onEnemyDeathFxDone: _handleEnemyDeathFxDone,
                      enemyJumps: _enemyJumps,
                      onEnemyJumpFxDone: _handleEnemyJumpFxDone,
                      playerHitFlash: _playerHitFlash,
                      cubeMoveSeq: _cubeMoveSeq,
                      cubeMoveDir: _cubeMoveDir,
                      cubeBumpSeq: _cubeBumpSeq,
                      cubeBumpDir: _cubeBumpDir,
                      playerHidden: _playerHidden,
                      deathShaking: _deathShaking,
                      deathShakeTick: _deathShakeTick,
                      showPlayerExplosion: _showPlayerExplosion,
                      playerExplosionCell: _playerExplosionCell,
                      playerExplosionSeq: _playerExplosionSeq,
                      slash: _slash,
                      slashSeq: _slashSeq,
                      onTapCell: (r, c) {
                        if (_controlsLocked) return;
                        _ctrl.setMain((r: r, c: c));
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  _CombatHud(
                    hp: s.hp,
                    maxHp: s.maxHP,
                    enemyCount: s.enemies.length,
                  ),
                  const SizedBox(height: 16),
                  _DirStackHud(stack: s.dirStack),
                  const SizedBox(height: 8),
                  _Controls(onMove: _requestMove),
                ],
              ),
            ),
          ),
          if (_showMenu)
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.90),
                ),
                child: Stack(
                  children: [
                    Align(
                      child: AnimatedSlide(
                        offset: mainOffset,
                        duration: const Duration(milliseconds: 620),
                        curve: _playExitUp
                            ? Curves.easeInBack
                            : Curves.easeOutBack,
                        child: AnimatedOpacity(
                          opacity: mainOpacity,
                          duration: const Duration(milliseconds: 420),
                          curve: Curves.easeOutCubic,
                          child: _buildMainMenuPanel(context),
                        ),
                      ),
                    ),
                    Align(
                      child: IgnorePointer(
                        ignoring: !_showSettings,
                        child: AnimatedSlide(
                          offset: settingsOffset,
                          duration: const Duration(milliseconds: 620),
                          curve: Curves.easeOutBack,
                          child: AnimatedOpacity(
                            opacity: settingsOpacity,
                            duration: const Duration(milliseconds: 420),
                            curve: Curves.easeOutCubic,
                            child: _buildSettingsPanel(context),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_showPause)
            Positioned.fill(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.74),
                      ),
                    ),
                  ),
                  _buildPausePanel(context),
                ],
              ),
            ),
          if (_showScreenExplosion && _screenExplosionStart != null)
            Positioned.fill(
              child: IgnorePointer(
                child: _ScreenBounceBurst(
                  key: ValueKey('screen-burst-$_screenExplosionSeq'),
                  start: _screenExplosionStart!,
                  tint: const Color(0xFF0F172A),
                  duration: const Duration(milliseconds: 1180),
                  particleCount: 170,
                ),
              ),
            ),
          if (_showGameOver)
            Positioned.fill(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.78),
                      ),
                    ),
                  ),
                  Center(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: -1.0, end: 0.0),
                      duration: const Duration(milliseconds: 520),
                      curve: Curves.easeOutBack,
                      builder: (context, value, child) {
                        final h = MediaQuery.sizeOf(context).height;
                        return Transform.translate(
                          offset: Offset(0, value * h * 0.56),
                          child: child,
                        );
                      },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 430),
                        child: Material(
                          elevation: 0,
                          color: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(28),
                            side: const BorderSide(
                              color: Color(0xFFD1D5DB),
                              width: 1.2,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 26,
                              vertical: 24,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.warning_amber_rounded,
                                  color: Color(0xFFDC2626),
                                  size: 38,
                                ),
                                const SizedBox(height: 10),
                                const Text(
                                  'Game Over',
                                  style: TextStyle(
                                    color: Color(0xFF0F172A),
                                    fontSize: 34,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                const Text(
                                  'The cube shattered. Try another run.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Color(0xFF334155),
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 20),
                                _menuPill(
                                  onPressed: () =>
                                      _restartAfterGameOver(toMenu: false),
                                  fillColor: const Color(0xFF2563EB),
                                  borderColor: const Color(0xFF1D4ED8),
                                  child: const Center(
                                    child: Text(
                                      'Retry',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 19,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                _menuPill(
                                  onPressed: () =>
                                      _restartAfterGameOver(toMenu: true),
                                  fillColor: Colors.white,
                                  borderColor: const Color(0xFFCBD5E1),
                                  child: const Center(
                                    child: Text(
                                      'Menu',
                                      style: TextStyle(
                                        color: Color(0xFF0F172A),
                                        fontSize: 18,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _DirStackHud extends StatelessWidget {
  final List<DirRun> stack; // head is index 0

  const _DirStackHud({required this.stack});

  @override
  Widget build(BuildContext context) {
    if (stack.isEmpty) {
      return const Text(
        'dirStack: (empty)',
        style: TextStyle(color: Color(0xFF64748B)),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'dirStack (head -> tail)',
          style: TextStyle(
            color: Color(0xFF334155),
            fontWeight: FontWeight.w600,
          ),
        ),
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

class _CombatHud extends StatelessWidget {
  final int hp;
  final int maxHp;
  final int enemyCount;

  const _CombatHud({
    required this.hp,
    required this.maxHp,
    required this.enemyCount,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 10,
      runSpacing: 8,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < maxHp; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Icon(
                    i < hp ? Icons.favorite : Icons.favorite_border,
                    size: 17,
                    color: i < hp
                        ? const Color(0xFFDC2626)
                        : const Color(0xFFFCA5A5),
                  ),
                ),
              const SizedBox(width: 6),
              Text(
                '$hp/$maxHp',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF334155),
                ),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber_rounded, size: 17),
              const SizedBox(width: 6),
              Text(
                'Enemies: $enemyCount',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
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
      backgroundColor: Colors.white,
      side: const BorderSide(color: Color(0xFFD1D5DB)),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _KeyboardControls extends StatefulWidget {
  final Widget child;
  final ValueChanged<MoveDir> onMove;
  final VoidCallback onTogglePause;

  const _KeyboardControls({
    required this.child,
    required this.onMove,
    required this.onTogglePause,
  });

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
    if (k == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        _cancelPending();
        _held.clear();
        widget.onTogglePause();
      }
      return KeyEventResult.handled;
    }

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
  final List<Enemy> enemies;
  final List<EnemyDeathFx> enemyDeaths;
  final void Function(int id) onEnemyDeathFxDone;
  final List<EnemyJumpFx> enemyJumps;
  final void Function(int id) onEnemyJumpFxDone;
  final bool playerHitFlash;
  final int cubeMoveSeq;
  final MoveDir cubeMoveDir;
  final int cubeBumpSeq;
  final MoveDir cubeBumpDir;
  final bool playerHidden;
  final bool deathShaking;
  final int deathShakeTick;
  final bool showPlayerExplosion;
  final Cell? playerExplosionCell;
  final int playerExplosionSeq;

  final SlashEvent? slash;
  final int slashSeq;

  final void Function(int r, int c) onTapCell;

  const _GridView({
    super.key,
    required this.rows,
    required this.cols,
    required this.mainR,
    required this.mainC,
    required this.stack,
    required this.slingWidth,
    required this.enemies,
    required this.enemyDeaths,
    required this.onEnemyDeathFxDone,
    required this.enemyJumps,
    required this.onEnemyJumpFxDone,
    required this.playerHitFlash,
    required this.cubeMoveSeq,
    required this.cubeMoveDir,
    required this.cubeBumpSeq,
    required this.cubeBumpDir,
    required this.playerHidden,
    required this.deathShaking,
    required this.deathShakeTick,
    required this.showPlayerExplosion,
    required this.playerExplosionCell,
    required this.playerExplosionSeq,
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
        final maxW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 360.0;
        final maxH = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 360.0;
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
        final jumpingIds = <String>{
          for (final jump in enemyJumps) jump.enemyId,
        };
        final enemyByCell = <Cell, Enemy>{
          for (final enemy in enemies)
            if (enemy.isAlive && !jumpingIds.contains(enemy.id))
              enemy.cell: enemy,
        };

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
                  final enemy = enemyByCell[cell];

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

                  final fill = tint?.withValues(alpha: fillOpacity);

                  final borderOpacity = switch ((
                    isCenter,
                    isFringe,
                    isPreview,
                  )) {
                    (true, _, true) => 1.0,
                    (false, true, true) => 0.70,
                    (_, _, true) => 0.60,
                    _ => 0.40,
                  };

                  final borderWidth = switch ((
                    isCenter,
                    isFringe,
                    isLanding,
                    isPreview,
                  )) {
                    (true, _, true, _) => 3.5,
                    (true, _, false, _) => 2.0,
                    (false, true, true, _) => 2.0,
                    (false, true, false, _) => 1.2,
                    (_, _, _, true) => 0.8,
                    _ => 0.5,
                  };

                  final borderColor = (tint ?? const Color(0xFFCBD5E1))
                      .withValues(alpha: borderOpacity);
                  final enemyTint = enemy == null
                      ? null
                      : _enemyTintForKind(enemy.kind);

                  return GestureDetector(
                    onTap: () => onTapCell(r, c),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: fill,
                        border: Border.all(
                          color: borderColor,
                          width: borderWidth,
                        ),
                      ),
                      child: enemy == null
                          ? null
                          : Stack(
                              children: [
                                Positioned.fill(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: enemyTint!.withValues(
                                        alpha: isPreview ? 0.52 : 0.72,
                                      ),
                                    ),
                                  ),
                                ),
                                Center(
                                  child: Icon(
                                    _enemyIconForKind(enemy.kind),
                                    size: (cellPx * 0.52)
                                        .clamp(12.0, 32.0)
                                        .toDouble(),
                                    color: Colors.white.withValues(alpha: 0.94),
                                  ),
                                ),
                                if (enemy.hp > 1)
                                  Positioned(
                                    top: 1,
                                    right: 1,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(8),
                                        color: Colors.black.withValues(
                                          alpha: 0.76,
                                        ),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 2,
                                        ),
                                        child: Text(
                                          enemy.hp.toString(),
                                          style: TextStyle(
                                            fontSize: (cellPx * 0.20)
                                                .clamp(8.0, 12.0)
                                                .toDouble(),
                                            height: 1,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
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

              for (final fx in enemyDeaths)
                Positioned(
                  left: fx.cell.c * cellPx,
                  top: fx.cell.r * cellPx,
                  child: IgnorePointer(
                    child: SizedBox(
                      width: cellPx,
                      height: cellPx,
                      child: _EnemyDeathEffect(
                        key: ValueKey('enemy-death-${fx.id}'),
                        kind: fx.kind,
                        slashDir: fx.slashDir,
                        seed: fx.id,
                        onDone: () => onEnemyDeathFxDone(fx.id),
                      ),
                    ),
                  ),
                ),

              for (final jump in enemyJumps)
                Positioned(
                  left: jump.from.c * cellPx,
                  top: jump.from.r * cellPx,
                  child: IgnorePointer(
                    child: SizedBox(
                      width: cellPx,
                      height: cellPx,
                      child: _EnemyJumpEffect(
                        key: ValueKey('enemy-jump-${jump.id}'),
                        kind: jump.kind,
                        from: jump.from,
                        to: jump.to,
                        cellPx: cellPx,
                        onDone: () => onEnemyJumpFxDone(jump.id),
                      ),
                    ),
                  ),
                ),

              if (showPlayerExplosion && playerExplosionCell != null)
                Positioned(
                  left: playerExplosionCell!.c * cellPx,
                  top: playerExplosionCell!.r * cellPx,
                  child: IgnorePointer(
                    child: SizedBox(
                      width: cellPx,
                      height: cellPx,
                      child: Stack(
                        children: [
                          _PixelBurstEffect(
                            key: ValueKey(
                              'player-burst-core-$playerExplosionSeq',
                            ),
                            tint: const Color(0xFF0F172A),
                            seed: playerExplosionSeq * 17 + 5,
                            duration: const Duration(milliseconds: 640),
                            particleCount: 150,
                            spreadFactor: 1.95,
                          ),
                          _PixelBurstEffect(
                            key: ValueKey(
                              'player-burst-spark-$playerExplosionSeq',
                            ),
                            tint: const Color(0xFF334155),
                            seed: playerExplosionSeq * 23 + 19,
                            duration: const Duration(milliseconds: 560),
                            particleCount: 90,
                            spreadFactor: 1.55,
                          ),
                        ],
                      ),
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
                      child: _PlayerPixel(
                        size: cubeSide,
                        radius: inset * 2,
                        hitFlash: playerHitFlash,
                        moveSeq: cubeMoveSeq,
                        moveDir: cubeMoveDir,
                        bumpSeq: cubeBumpSeq,
                        bumpDir: cubeBumpDir,
                        hidden: playerHidden,
                        deathShaking: deathShaking,
                        deathShakeTick: deathShakeTick,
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

void _paintPixelBurst({
  required Canvas canvas,
  required Rect bounds,
  required double t,
  required Color tint,
  required int seed,
  required int particleCount,
  required double spreadFactor,
}) {
  if (t <= 0) return;
  final eased = Curves.easeOut.transform(t.clamp(0.0, 1.0));
  final fade = 1.0 - Curves.easeIn.transform(t.clamp(0.0, 1.0));
  if (fade <= 0.001) return;

  final center = bounds.center;
  final burstRadius = bounds.shortestSide * (0.22 + 0.95 * spreadFactor);
  final baseSize = (bounds.shortestSide * 0.11).clamp(1.2, 8.0).toDouble();
  final paint = Paint()..style = PaintingStyle.fill;

  for (var i = 0; i < particleCount; i++) {
    final angleDeg = (seed * 47 + i * 59 + (i % 3) * 7) % 360;
    final angle = angleDeg * math.pi / 180.0;
    final speedSeed = ((seed * 83 + i * 29) % 100) / 100.0;
    final speed = 0.25 + speedSeed * 0.95;
    final distance = burstRadius * speed * eased;
    final p = center + Offset(math.cos(angle), math.sin(angle)) * distance;

    final sizeJitter = 0.42 + (((seed * 31 + i * 17) % 100) / 100.0) * 0.92;
    final side = (baseSize * sizeJitter * (1.0 - 0.62 * eased))
        .clamp(1.0, bounds.shortestSide * 0.22)
        .toDouble();
    final rot = ((seed * 71 + i * 11) % 360) * math.pi / 180.0;

    paint.color = tint.withValues(alpha: (0.96 * fade).clamp(0.0, 1.0));
    canvas.save();
    canvas.translate(p.dx, p.dy);
    canvas.rotate(rot);
    canvas.drawRect(
      Rect.fromCenter(center: Offset.zero, width: side, height: side),
      paint,
    );
    canvas.restore();
  }

  final dustCount = (particleCount * 0.38).round();
  for (var i = 0; i < dustCount; i++) {
    final angleDeg = (seed * 29 + i * 97) % 360;
    final angle = angleDeg * math.pi / 180.0;
    final speedSeed = ((seed * 11 + i * 41) % 100) / 100.0;
    final distance = burstRadius * (0.36 + speedSeed * 1.2) * eased;
    final p = center + Offset(math.cos(angle), math.sin(angle)) * distance;
    final side = (baseSize * (0.32 + speedSeed * 0.34) * (1.0 - 0.45 * eased))
        .clamp(0.7, bounds.shortestSide * 0.08)
        .toDouble();
    paint.color = tint.withValues(alpha: (0.55 * fade).clamp(0.0, 1.0));
    canvas.drawRect(
      Rect.fromCenter(center: p, width: side, height: side),
      paint,
    );
  }
}

class _PlayerPixel extends StatefulWidget {
  final double size;
  final double radius;
  final bool hitFlash;
  final int moveSeq;
  final MoveDir moveDir;
  final int bumpSeq;
  final MoveDir bumpDir;
  final bool hidden;
  final bool deathShaking;
  final int deathShakeTick;

  const _PlayerPixel({
    required this.size,
    required this.radius,
    required this.hitFlash,
    required this.moveSeq,
    required this.moveDir,
    required this.bumpSeq,
    required this.bumpDir,
    required this.hidden,
    required this.deathShaking,
    required this.deathShakeTick,
  });

  @override
  State<_PlayerPixel> createState() => _PlayerPixelState();
}

class _PlayerPixelState extends State<_PlayerPixel>
    with TickerProviderStateMixin {
  late final AnimationController _move = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  late final AnimationController _bump = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 170),
  );

  late int _seenMoveSeq = widget.moveSeq;
  late int _seenBumpSeq = widget.bumpSeq;

  @override
  void didUpdateWidget(covariant _PlayerPixel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.moveSeq != _seenMoveSeq) {
      _seenMoveSeq = widget.moveSeq;
      _move.forward(from: 0.0);
    }
    if (widget.bumpSeq != _seenBumpSeq) {
      _seenBumpSeq = widget.bumpSeq;
      _bump.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _move.dispose();
    _bump.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hidden) return const SizedBox.shrink();

    return AnimatedBuilder(
      animation: Listenable.merge([_move, _bump]),
      builder: (context, _) {
        final moveWave = math.sin(
          math.pi * Curves.easeOut.transform(_move.value),
        );
        final moveAxis = _screenUnitForDir(widget.moveDir);
        final ax = moveAxis.dx.abs();
        final ay = moveAxis.dy.abs();
        var scaleX = 1.0;
        var scaleY = 1.0;
        if (ax > ay) {
          scaleX += 0.26 * moveWave;
          scaleY -= 0.18 * moveWave;
        } else if (ay > ax) {
          scaleX -= 0.18 * moveWave;
          scaleY += 0.26 * moveWave;
        } else {
          scaleX += 0.16 * moveWave;
          scaleY += 0.16 * moveWave;
        }

        final bumpWave = math.sin(
          math.pi * Curves.easeOut.transform(_bump.value),
        );
        final bumpVec = _screenUnitForDir(widget.bumpDir);
        final bumpOffset = bumpVec * (widget.size * 0.17 * bumpWave);

        final shakeAmp = (widget.size * 0.14).clamp(2.1, 6.1).toDouble();
        final shakeX = (((widget.deathShakeTick * 37) % 7) - 3) / 3.0;
        final shakeY = (((widget.deathShakeTick * 53) % 7) - 3) / 3.0;
        final shakeOffset = widget.deathShaking
            ? Offset(shakeX * shakeAmp, shakeY * shakeAmp)
            : Offset.zero;

        return Transform.translate(
          offset: bumpOffset + shakeOffset,
          child: Transform.scale(
            scaleX: scaleX,
            scaleY: scaleY,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.radius),
                color: widget.hitFlash ? const Color(0xFFDC2626) : Colors.black,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _EnemyDeathEffect extends StatefulWidget {
  final EnemyKind kind;
  final MoveDir slashDir;
  final int seed;
  final VoidCallback onDone;

  const _EnemyDeathEffect({
    super.key,
    required this.kind,
    required this.slashDir,
    required this.seed,
    required this.onDone,
  });

  @override
  State<_EnemyDeathEffect> createState() => _EnemyDeathEffectState();
}

class _EnemyDeathEffectState extends State<_EnemyDeathEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  )..forward();

  @override
  void initState() {
    super.initState();
    _ac.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onDone();
      }
    });
  }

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
          painter: _EnemyDeathPainter(
            kind: widget.kind,
            slashDir: widget.slashDir,
            seed: widget.seed,
            t: _ac.value,
          ),
          size: Size.infinite,
        );
      },
    );
  }
}

class _EnemyJumpEffect extends StatefulWidget {
  final EnemyKind kind;
  final Cell from;
  final Cell to;
  final double cellPx;
  final VoidCallback onDone;

  const _EnemyJumpEffect({
    super.key,
    required this.kind,
    required this.from,
    required this.to,
    required this.cellPx,
    required this.onDone,
  });

  @override
  State<_EnemyJumpEffect> createState() => _EnemyJumpEffectState();
}

class _EnemyJumpEffectState extends State<_EnemyJumpEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 290),
  )..forward();

  @override
  void initState() {
    super.initState();
    _ac.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onDone();
      }
    });
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dx = (widget.to.c - widget.from.c) * widget.cellPx;
    final dy = (widget.to.r - widget.from.r) * widget.cellPx;
    final tint = _enemyTintForKind(widget.kind);
    final icon = _enemyIconForKind(widget.kind);

    return AnimatedBuilder(
      animation: _ac,
      builder: (context, _) {
        final t = Curves.easeInOut.transform(_ac.value);
        final jump = -math.sin(math.pi * t) * widget.cellPx * 0.42;
        final squash = 1.0 + math.sin(math.pi * t) * 0.12;
        final shadowScale = 0.62 + 0.28 * t;

        return Transform.translate(
          offset: Offset(dx * t, dy * t + jump),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: widget.cellPx * 0.16,
                top: widget.cellPx * 0.72 + jump * 0.26,
                child: Transform.scale(
                  scaleX: shadowScale,
                  scaleY: 0.52,
                  child: Container(
                    width: widget.cellPx * 0.62,
                    height: widget.cellPx * 0.26,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
              Center(
                child: Transform.scale(
                  scaleX: squash,
                  scaleY: (2.0 - squash).clamp(0.84, 1.16),
                  child: Container(
                    width: widget.cellPx * 0.70,
                    height: widget.cellPx * 0.70,
                    decoration: BoxDecoration(
                      color: tint.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(widget.cellPx * 0.22),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.82),
                        width: (widget.cellPx * 0.04)
                            .clamp(1.0, 2.4)
                            .toDouble(),
                      ),
                    ),
                    child: Icon(
                      icon,
                      size: (widget.cellPx * 0.38).clamp(12.0, 30.0).toDouble(),
                      color: Colors.white,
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

class _EnemyDeathPainter extends CustomPainter {
  final EnemyKind kind;
  final MoveDir slashDir;
  final int seed;
  final double t;

  const _EnemyDeathPainter({
    required this.kind,
    required this.slashDir,
    required this.seed,
    required this.t,
  });

  static double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;

  static List<Offset> _clipHalf(
    List<Offset> poly,
    Offset normal,
    double lineD,
    bool keepPositive,
  ) {
    bool inside(Offset p) {
      final d = _dot(p, normal) - lineD;
      return keepPositive ? d >= 0 : d <= 0;
    }

    Offset intersection(Offset a, Offset b) {
      final da = _dot(a, normal) - lineD;
      final db = _dot(b, normal) - lineD;
      final denom = (da - db);
      if (denom.abs() <= 1e-8) return a;
      final ratio = (da / denom).clamp(0.0, 1.0);
      return Offset(a.dx + (b.dx - a.dx) * ratio, a.dy + (b.dy - a.dy) * ratio);
    }

    if (poly.isEmpty) return const <Offset>[];
    final out = <Offset>[];

    for (var i = 0; i < poly.length; i++) {
      final cur = poly[i];
      final prev = poly[(i + poly.length - 1) % poly.length];
      final curInside = inside(cur);
      final prevInside = inside(prev);

      if (curInside) {
        if (!prevInside) out.add(intersection(prev, cur));
        out.add(cur);
      } else if (prevInside) {
        out.add(intersection(prev, cur));
      }
    }

    return out;
  }

  static Path _pathFromPolygon(List<Offset> poly) {
    final p = Path();
    if (poly.isEmpty) return p;
    p.moveTo(poly.first.dx, poly.first.dy);
    for (var i = 1; i < poly.length; i++) {
      p.lineTo(poly[i].dx, poly[i].dy);
    }
    p.close();
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    const splitPortion = 0.58;
    final splitT = (t / splitPortion).clamp(0.0, 1.0);
    final explodeT = ((t - splitPortion) / (1.0 - splitPortion)).clamp(
      0.0,
      1.0,
    );

    final tint = _enemyTintForKind(kind);
    final baseRect = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width * 0.70,
      height: size.height * 0.70,
    );
    final corners = <Offset>[
      baseRect.topLeft,
      baseRect.topRight,
      baseRect.bottomRight,
      baseRect.bottomLeft,
    ];

    final slashUnit = _screenUnitForDir(slashDir);
    var splitNormal = Offset(-slashUnit.dy, slashUnit.dx);
    final snLen = splitNormal.distance;
    if (snLen <= 1e-6) {
      splitNormal = const Offset(0, 1);
    } else {
      splitNormal /= snLen;
    }

    final center = baseRect.center;
    final lineD = _dot(center, splitNormal);
    final halfA = _clipHalf(corners, splitNormal, lineD, true);
    final halfB = _clipHalf(corners, splitNormal, lineD, false);
    final sep = size.shortestSide * 0.22 * Curves.easeOut.transform(splitT);
    final fadeHalves = (1.0 - explodeT * 1.35).clamp(0.0, 1.0);

    if (fadeHalves > 0.001) {
      final fill = Paint()
        ..style = PaintingStyle.fill
        ..color = tint.withValues(alpha: 0.84 * fadeHalves);
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (size.shortestSide * 0.05).clamp(1.0, 2.5).toDouble()
        ..color = Colors.white.withValues(alpha: 0.16 * fadeHalves);

      if (halfA.length >= 3) {
        final p = _pathFromPolygon(halfA);
        canvas.save();
        canvas.translate(splitNormal.dx * sep, splitNormal.dy * sep);
        canvas.drawPath(p, fill);
        canvas.drawPath(p, stroke);
        canvas.restore();
      }
      if (halfB.length >= 3) {
        final p = _pathFromPolygon(halfB);
        canvas.save();
        canvas.translate(-splitNormal.dx * sep, -splitNormal.dy * sep);
        canvas.drawPath(p, fill);
        canvas.drawPath(p, stroke);
        canvas.restore();
      }
    }

    if (explodeT > 0.0) {
      _paintPixelBurst(
        canvas: canvas,
        bounds: baseRect.inflate(size.shortestSide * 0.05),
        t: explodeT,
        tint: tint,
        seed: seed,
        particleCount: 30,
        spreadFactor: 0.96,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _EnemyDeathPainter old) {
    return old.t != t ||
        old.seed != seed ||
        old.kind != kind ||
        old.slashDir != slashDir;
  }
}

class _PixelBurstEffect extends StatefulWidget {
  final Color tint;
  final int seed;
  final Duration duration;
  final int particleCount;
  final double spreadFactor;

  const _PixelBurstEffect({
    super.key,
    required this.tint,
    required this.seed,
    required this.duration,
    required this.particleCount,
    required this.spreadFactor,
  });

  @override
  State<_PixelBurstEffect> createState() => _PixelBurstEffectState();
}

class _PixelBurstEffectState extends State<_PixelBurstEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: widget.duration,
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
          painter: _PixelBurstPainter(
            t: _ac.value,
            tint: widget.tint,
            seed: widget.seed,
            particleCount: widget.particleCount,
            spreadFactor: widget.spreadFactor,
          ),
          size: Size.infinite,
        );
      },
    );
  }
}

class _PixelBurstPainter extends CustomPainter {
  final double t;
  final Color tint;
  final int seed;
  final int particleCount;
  final double spreadFactor;

  const _PixelBurstPainter({
    required this.t,
    required this.tint,
    required this.seed,
    required this.particleCount,
    required this.spreadFactor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    _paintPixelBurst(
      canvas: canvas,
      bounds: Offset.zero & size,
      t: t,
      tint: tint,
      seed: seed,
      particleCount: particleCount,
      spreadFactor: spreadFactor,
    );
  }

  @override
  bool shouldRepaint(covariant _PixelBurstPainter old) {
    return old.t != t ||
        old.tint != tint ||
        old.seed != seed ||
        old.particleCount != particleCount ||
        old.spreadFactor != spreadFactor;
  }
}

class _ScreenBounceBurst extends StatefulWidget {
  final Offset start;
  final Color tint;
  final Duration duration;
  final int particleCount;

  const _ScreenBounceBurst({
    super.key,
    required this.start,
    required this.tint,
    this.duration = const Duration(milliseconds: 1200),
    this.particleCount = 140,
  });

  @override
  State<_ScreenBounceBurst> createState() => _ScreenBounceBurstState();
}

class _ScreenBounceBurstState extends State<_ScreenBounceBurst>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: widget.duration,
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
          painter: _ScreenBounceBurstPainter(
            t: _ac.value,
            start: widget.start,
            tint: widget.tint,
            particleCount: widget.particleCount,
          ),
          size: Size.infinite,
        );
      },
    );
  }
}

class _ScreenBounceBurstPainter extends CustomPainter {
  final double t;
  final Offset start;
  final Color tint;
  final int particleCount;

  const _ScreenBounceBurstPainter({
    required this.t,
    required this.start,
    required this.tint,
    required this.particleCount,
  });

  static double _reflect1D(
    double start,
    double velocity,
    double time,
    double min,
    double max,
  ) {
    final span = max - min;
    if (span <= 1e-6) return min;
    final period = span * 2.0;
    var x = (start - min) + velocity * time;
    x %= period;
    if (x < 0) x += period;
    if (x > span) x = period - x;
    return min + x;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (t <= 0 || size.isEmpty) return;
    final fade = (1.0 - Curves.easeIn.transform(t.clamp(0.0, 1.0))).clamp(
      0.0,
      1.0,
    );
    if (fade <= 0.001) return;

    final minX = 2.0;
    final minY = 2.0;
    final maxX = size.width - 2.0;
    final maxY = size.height - 2.0;
    final s = Offset(start.dx.clamp(minX, maxX), start.dy.clamp(minY, maxY));

    final simT = t * 1.65; // normalized "seconds" for travel distance
    final baseSide = (size.shortestSide * 0.012).clamp(1.2, 5.4).toDouble();
    final fill = Paint()..style = PaintingStyle.fill;

    for (var i = 0; i < particleCount; i++) {
      final angle = ((i * 37 + 13) % 360) * math.pi / 180.0;
      final speedJitter = ((i * 17 + 29) % 100) / 100.0;
      final speed = 260.0 + speedJitter * 820.0;
      final vx = math.cos(angle) * speed;
      final vy = math.sin(angle) * speed;

      final x = _reflect1D(s.dx, vx, simT, minX, maxX);
      final y = _reflect1D(s.dy, vy, simT, minY, maxY);

      final sideJitter = 0.46 + (((i * 53 + 11) % 100) / 100.0) * 0.96;
      final side = (baseSide * sideJitter * (1.0 - 0.36 * t))
          .clamp(0.9, 10.0)
          .toDouble();
      final rot = ((i * 41 + 7) % 360) * math.pi / 180.0;
      fill.color = tint.withValues(alpha: (0.92 * fade).clamp(0.0, 1.0));

      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(rot);
      canvas.drawRect(
        Rect.fromCenter(center: Offset.zero, width: side, height: side),
        fill,
      );
      canvas.restore();
    }

    final dustCount = (particleCount * 0.42).round();
    fill.color = tint.withValues(alpha: (0.38 * fade).clamp(0.0, 1.0));
    for (var i = 0; i < dustCount; i++) {
      final angle = ((i * 71 + 19) % 360) * math.pi / 180.0;
      final speedJitter = ((i * 31 + 37) % 100) / 100.0;
      final speed = 140.0 + speedJitter * 520.0;
      final vx = math.cos(angle) * speed;
      final vy = math.sin(angle) * speed;
      final x = _reflect1D(s.dx, vx, simT, minX, maxX);
      final y = _reflect1D(s.dy, vy, simT, minY, maxY);
      final side = (baseSide * (0.24 + speedJitter * 0.5))
          .clamp(0.6, 4.0)
          .toDouble();
      canvas.drawRect(
        Rect.fromCenter(center: Offset(x, y), width: side, height: side),
        fill,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ScreenBounceBurstPainter old) {
    return old.t != t ||
        old.start != start ||
        old.tint != tint ||
        old.particleCount != particleCount;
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

class _SlashOverlayState extends State<_SlashOverlay>
    with SingleTickerProviderStateMixin {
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

    final dirUnit = screenDir / n; // along the path in screen space
    final perpUnit = Offset(
      -dirUnit.dy,
      dirUnit.dx,
    ); // perpendicular in screen space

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

      final softness = absK == 0
          ? 1.0
          : (0.38 / absK); // side lines less definite
      final w = absK == 0 ? centerStroke : sideStroke;

      final dx = perpUnit.dx * cellPx * k;
      final dy = perpUnit.dy * cellPx * k;
      final shifted = sub.shift(Offset(dx, dy));

      final glow = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w * 2.2
        ..color = tint.withValues(alpha: fade * softness * 0.18);

      final main = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w
        ..color = tint.withValues(
          alpha: fade * softness * (absK == 0 ? 0.95 : 0.55),
        );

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
        ..color = tint.withValues(alpha: fade);

      final a = head - perpUnit * headHalf;
      final b = head + perpUnit * headHalf;

      canvas.drawLine(a, b, headPaint);

      final dot = Paint()..color = tint.withValues(alpha: fade * 0.85);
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
    return Material(
      color: Colors.white,
      shape: const CircleBorder(
        side: BorderSide(color: Color(0xFFCBD5E1), width: 1.0),
      ),
      child: IconButton(
        onPressed: () => onMove(dir),
        icon: Icon(_icons[dir], color: const Color(0xFF0F172A)),
        tooltip: dir.name,
      ),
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
