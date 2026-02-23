// lib/cubeGame/game_state.dart
import 'dart:convert';
import 'dart:math' as math;

typedef Cell = ({int r, int c});

enum MoveDir { up, down, left, right, upLeft, upRight, downLeft, downRight }

enum KnockbackTier { low, medium, high }

extension KnockbackTierDistance on KnockbackTier {
  int get cells => switch (this) {
    KnockbackTier.low => 1,
    KnockbackTier.medium => 2,
    KnockbackTier.high => 3,
  };
}

MoveDir oppositeDir(MoveDir dir) {
  switch (dir) {
    case MoveDir.up:
      return MoveDir.down;
    case MoveDir.down:
      return MoveDir.up;
    case MoveDir.left:
      return MoveDir.right;
    case MoveDir.right:
      return MoveDir.left;
    case MoveDir.upLeft:
      return MoveDir.downRight;
    case MoveDir.upRight:
      return MoveDir.downLeft;
    case MoveDir.downLeft:
      return MoveDir.upRight;
    case MoveDir.downRight:
      return MoveDir.upLeft;
  }
}

typedef DirRun = ({MoveDir dir, int count});

enum EnemyKind { wall, pike, bouncer }

abstract final class Enemy {
  final String id;
  final Cell cell;
  final int hp;
  final int touchDamage;

  const Enemy({
    required this.id,
    required this.cell,
    required this.hp,
    this.touchDamage = 1,
  });

  EnemyKind get kind;

  bool get isAlive => hp > 0;

  bool get blocksMovement => true;

  bool get canTakeTurn => false;

  int get turnInterval => 1;

  KnockbackTier? get knockbackTier => null;

  Enemy copyWith({Cell? cell, int? hp, int? touchDamage});

  Enemy takeDamage(int amount) {
    if (amount <= 0) return this;
    final nextHp = math.max(0, hp - amount);
    if (nextHp == hp) return this;
    return copyWith(hp: nextHp);
  }

  Map<String, Object?> toJson();

  static Enemy fromJson(Map<String, Object?> json) {
    final kindName = json['kind'] as String;
    final kind = EnemyKind.values.firstWhere((k) => k.name == kindName);

    return switch (kind) {
      EnemyKind.wall => WallEnemy.fromJson(json),
      EnemyKind.pike => PikeEnemy.fromJson(json),
      EnemyKind.bouncer => BouncerEnemy.fromJson(json),
    };
  }
}

final class WallEnemy extends Enemy {
  const WallEnemy({
    required super.id,
    required super.cell,
    super.hp = 2,
    super.touchDamage = 0,
  });

  @override
  EnemyKind get kind => EnemyKind.wall;

  @override
  WallEnemy copyWith({Cell? cell, int? hp, int? touchDamage}) {
    return WallEnemy(
      id: id,
      cell: cell ?? this.cell,
      hp: hp ?? this.hp,
      touchDamage: touchDamage ?? this.touchDamage,
    );
  }

  @override
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'id': id,
    'r': cell.r,
    'c': cell.c,
    'hp': hp,
    'touchDamage': touchDamage,
  };

  factory WallEnemy.fromJson(Map<String, Object?> json) {
    return WallEnemy(
      id: json['id'] as String,
      cell: (r: (json['r'] as num).toInt(), c: (json['c'] as num).toInt()),
      hp: (json['hp'] as num).toInt(),
      touchDamage: (json['touchDamage'] as num?)?.toInt() ?? 0,
    );
  }
}

final class PikeEnemy extends Enemy {
  const PikeEnemy({
    required super.id,
    required super.cell,
    super.hp = 2,
    super.touchDamage = 1,
  });

  @override
  EnemyKind get kind => EnemyKind.pike;

  @override
  PikeEnemy copyWith({Cell? cell, int? hp, int? touchDamage}) {
    return PikeEnemy(
      id: id,
      cell: cell ?? this.cell,
      hp: hp ?? this.hp,
      touchDamage: touchDamage ?? this.touchDamage,
    );
  }

  @override
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'id': id,
    'r': cell.r,
    'c': cell.c,
    'hp': hp,
    'touchDamage': touchDamage,
  };

  factory PikeEnemy.fromJson(Map<String, Object?> json) {
    return PikeEnemy(
      id: json['id'] as String,
      cell: (r: (json['r'] as num).toInt(), c: (json['c'] as num).toInt()),
      hp: (json['hp'] as num?)?.toInt() ?? 2,
      touchDamage: (json['touchDamage'] as num?)?.toInt() ?? 1,
    );
  }
}

final class BouncerEnemy extends Enemy {
  const BouncerEnemy({
    required super.id,
    required super.cell,
    super.hp = 1,
    super.touchDamage = 1,
  });

  @override
  EnemyKind get kind => EnemyKind.bouncer;

  @override
  bool get canTakeTurn => true;

  @override
  int get turnInterval => 2;

  @override
  KnockbackTier get knockbackTier => KnockbackTier.high;

  @override
  BouncerEnemy copyWith({Cell? cell, int? hp, int? touchDamage}) {
    return BouncerEnemy(
      id: id,
      cell: cell ?? this.cell,
      hp: hp ?? this.hp,
      touchDamage: touchDamage ?? this.touchDamage,
    );
  }

  @override
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'id': id,
    'r': cell.r,
    'c': cell.c,
    'hp': hp,
    'touchDamage': touchDamage,
  };

  factory BouncerEnemy.fromJson(Map<String, Object?> json) {
    return BouncerEnemy(
      id: json['id'] as String,
      cell: (r: (json['r'] as num).toInt(), c: (json['c'] as num).toInt()),
      hp: (json['hp'] as num?)?.toInt() ?? 1,
      touchDamage: (json['touchDamage'] as num?)?.toInt() ?? 1,
    );
  }
}

final class GameState {
  final int rows;
  final int cols;

  /// Main block position.
  final int mainR;
  final int mainC;

  /// Stack of direction runs. Head is index 0.
  /// Invariant: counts are >= 1.
  /// Start with 1 dirRun
  final List<DirRun> dirStack;
  final int slingLength;

  /// Width of slash attack
  /// Increases slash width by n * 2 tiles
  final int slingWidth;
  final int xp;
  final int level;

  final int maxHP;
  final int hp;
  final List<Enemy> enemies;
  final int enemyTurn;

  const GameState({
    this.rows = 15,
    this.cols = 15,
    required this.mainR,
    required this.mainC,
    required this.dirStack,
    required this.slingLength,
    required this.slingWidth,
    required this.xp,
    required this.level,
    required this.maxHP,
    required this.hp,
    required this.enemies,
    required this.enemyTurn,
  });

  factory GameState.initial({int rows = 15, int cols = 15}) {
    return GameState(
      rows: rows,
      cols: cols,
      mainR: rows ~/ 2,
      mainC: cols ~/ 2,
      dirStack: const [],
      slingLength: 5,
      slingWidth: 0,
      xp: 0,
      level: 0,
      maxHP: 3,
      hp: 3,
      enemies: _defaultEnemies(rows, cols),
      enemyTurn: 0,
    );
  }

  bool inBounds(int r, int c) => r >= 0 && r < rows && c >= 0 && c < cols;

  bool isMainAt(int r, int c) => r == mainR && c == mainC;

  Enemy? enemyAt(int r, int c) {
    for (final enemy in enemies) {
      if (!enemy.isAlive) continue;
      if (enemy.cell.r == r && enemy.cell.c == c) return enemy;
    }
    return null;
  }

  /// New state if move is valid, otherwise same state.
  GameState tryMove(MoveDir dir) {
    final (dr, dc, nextStack) = _deltaAndNextStack(dir, dirStack, slingLength);
    final nr = mainR + dr;
    final nc = mainC + dc;
    if (!inBounds(nr, nc)) return this;

    final enemy = enemyAt(nr, nc);
    if (enemy != null && enemy.blocksMovement) {
      return takeDamage(enemy.touchDamage);
    }

    return copyWith(mainR: nr, mainC: nc, dirStack: nextStack);
  }

  /// Direct set, still validated.
  GameState trySetMain(Cell cell) {
    if (!inBounds(cell.r, cell.c)) return this;
    final enemy = enemyAt(cell.r, cell.c);
    if (enemy != null && enemy.blocksMovement) {
      return takeDamage(enemy.touchDamage);
    }
    return copyWith(mainR: cell.r, mainC: cell.c);
  }

  GameState takeDamage(int amount) {
    if (amount <= 0) return this;
    final nextHp = math.max(0, hp - amount);
    if (nextHp == hp) return this;
    return copyWith(hp: nextHp);
  }

  GameState applyKnockback({required MoveDir dir, required int strength}) {
    if (strength <= 0) return this;
    final (dr, dc) = _baseDelta(dir);
    if (dr == 0 && dc == 0) return this;

    var nr = mainR;
    var nc = mainC;
    var moved = 0;

    for (var i = 0; i < strength; i++) {
      final tr = nr + dr;
      final tc = nc + dc;
      if (!inBounds(tr, tc)) break;
      if (enemyAt(tr, tc) != null) break;
      nr = tr;
      nc = tc;
      moved++;
    }

    final run = (dir: dir, count: math.max(1, moved));
    return copyWith(mainR: nr, mainC: nc, dirStack: [run]);
  }

  GameState damageEnemiesIn(Set<Cell> hitCells, {int amount = 1}) {
    if (amount <= 0 || hitCells.isEmpty || enemies.isEmpty) return this;

    var changed = false;
    final nextEnemies = <Enemy>[];
    for (final enemy in enemies) {
      if (!enemy.isAlive) continue;
      if (!hitCells.contains(enemy.cell)) {
        nextEnemies.add(enemy);
        continue;
      }

      final damaged = enemy.takeDamage(amount);
      if (damaged.hp != enemy.hp) changed = true;
      if (damaged.isAlive) {
        nextEnemies.add(damaged);
      } else {
        changed = true;
      }
    }

    if (!changed) return this;
    return copyWith(enemies: nextEnemies);
  }

  Set<Cell> slashAreaTowards(GameState next) {
    final dr = next.mainR - mainR;
    final dc = next.mainC - mainC;

    final steps = math.max(dr.abs(), dc.abs());
    if (steps <= 0) return const <Cell>{};

    final sdr = dr == 0 ? 0 : dr ~/ dr.abs();
    final sdc = dc == 0 ? 0 : dc ~/ dc.abs();

    final pdr = sdc;
    final pdc = -sdr;

    final cells = <Cell>{};
    for (var i = 1; i <= steps; i++) {
      final center = (r: mainR + sdr * i, c: mainC + sdc * i);
      if (!inBounds(center.r, center.c)) continue;
      cells.add(center);

      for (var k = 1; k <= slingWidth; k++) {
        final a = (r: center.r + pdr * k, c: center.c + pdc * k);
        final b = (r: center.r - pdr * k, c: center.c - pdc * k);
        if (inBounds(a.r, a.c)) cells.add(a);
        if (inBounds(b.r, b.c)) cells.add(b);
      }
    }
    return cells;
  }

  GameState copyWith({
    int? rows,
    int? cols,
    int? mainR,
    int? mainC,
    List<DirRun>? dirStack,
    int? slingLength,
    int? slingWidth,
    int? xp,
    int? level,
    int? maxHP,
    int? hp,
    List<Enemy>? enemies,
    int? enemyTurn,
  }) {
    return GameState(
      rows: rows ?? this.rows,
      cols: cols ?? this.cols,
      mainR: mainR ?? this.mainR,
      mainC: mainC ?? this.mainC,
      dirStack: dirStack ?? this.dirStack,
      slingLength: slingLength ?? this.slingLength,
      slingWidth: slingWidth ?? this.slingWidth,
      xp: xp ?? this.xp,
      level: level ?? this.level,
      maxHP: maxHP ?? this.maxHP,
      hp: hp ?? this.hp,
      enemies: enemies ?? this.enemies,
      enemyTurn: enemyTurn ?? this.enemyTurn,
    );
  }

  (GameState next, bool leveledUp) addXp(int delta) {
    var nextXp = xp + delta;
    var nextLevel = level;

    bool up = false;
    while (nextXp >= _xpNeeded(nextLevel)) {
      nextXp -= _xpNeeded(nextLevel);
      nextLevel++;
      up = true;
    }

    return (copyWith(xp: nextXp, level: nextLevel), up);
  }

  int _xpNeeded(int lvl) => 100 + (lvl - 1) * 25;

  Map<String, Object?> toJson() => {
    'rows': rows,
    'cols': cols,
    'mainR': mainR,
    'mainC': mainC,
    'dirStack': dirStack
        .map((e) => {'dir': e.dir.name, 'count': e.count})
        .toList(),
    'slingLength': slingLength,
    'slingWidth': slingWidth,
    'xp': xp,
    'level': level,
    'maxHP': maxHP,
    'hp': hp,
    'enemies': enemies.map((e) => e.toJson()).toList(growable: false),
    'enemyTurn': enemyTurn,
  };

  factory GameState.fromJson(Map<String, Object?> json) {
    final raw = (json['dirStack'] as List?) ?? const [];
    final stack = raw
        .map((e) {
          final m = e as Map;
          final dirName = m['dir'] as String;
          final count = (m['count'] as num).toInt();
          return (
            dir: MoveDir.values.firstWhere((d) => d.name == dirName),
            count: count,
          );
        })
        .toList(growable: false);
    final rawEnemies = (json['enemies'] as List?) ?? const [];
    final enemies = rawEnemies
        .map((e) {
          final map = Map<String, Object?>.from(e as Map);
          return Enemy.fromJson(map);
        })
        .toList(growable: false);

    return GameState(
      rows: (json['rows'] as num).toInt(),
      cols: (json['cols'] as num).toInt(),
      mainR: (json['mainR'] as num).toInt(),
      mainC: (json['mainC'] as num).toInt(),
      dirStack: stack,
      slingLength: (json['slingLength'] as num).toInt(),
      slingWidth: (json['slingWidth'] as num).toInt(),
      xp: (json['xp'] as num).toInt(),
      level: (json['level'] as num).toInt(),
      maxHP: (json['maxHP'] as num).toInt(),
      hp: (json['hp'] as num).toInt(),
      enemies: enemies,
      enemyTurn: (json['enemyTurn'] as num?)?.toInt() ?? 0,
    );
  }

  String encode() => jsonEncode(toJson());

  static GameState decode(String s) => GameState.fromJson(jsonDecode(s));

  static (int, int) _baseDelta(MoveDir dir) {
    return switch (dir) {
      MoveDir.up => (-1, 0),
      MoveDir.down => (1, 0),
      MoveDir.left => (0, -1),
      MoveDir.right => (0, 1),
      MoveDir.upLeft => (-1, -1),
      MoveDir.upRight => (-1, 1),
      MoveDir.downLeft => (1, -1),
      MoveDir.downRight => (1, 1),
    };
  }

  /// Returns (dr, dc, nextStack).
  ///
  /// Stack update:
  /// - empty: push (dir,1)
  /// - same as head: increment head
  /// - opposite of head: slingshot (scale = head.count), then pop head
  /// - otherwise: push new (dir,1)
  static (int, int, List<DirRun>) _deltaAndNextStack(
    MoveDir dir,
    List<DirRun> stack,
    int stackLen,
  ) {
    assert(stackLen >= 1);

    final (baseDr, baseDc) = _baseDelta(dir);

    if (stack.isEmpty) {
      return (baseDr, baseDc, [(dir: dir, count: 1)]);
    }

    final head = stack.first;

    if (dir == head.dir) {
      final next = <DirRun>[
        (dir: head.dir, count: head.count + 1),
        ...stack.skip(1),
      ];
      return (baseDr, baseDc, next);
    }

    if (dir == oppositeDir(head.dir)) {
      final scale = head.count;
      final next = stack.skip(1).toList(growable: false);
      return (baseDr * scale, baseDc * scale, next);
    }

    var next = <DirRun>[(dir: dir, count: 1), ...stack];

    if (next.length > stackLen) {
      next = next.sublist(0, stackLen); // drop oldest tail
    }

    return (baseDr, baseDc, next);
  }

  static List<Enemy> _defaultEnemies(int rows, int cols) {
    final wallCells = <Cell>[
      (r: 1, c: 1),
      (r: 1, c: cols - 2),
      (r: rows - 2, c: 1),
      (r: rows - 2, c: cols - 2),
      (r: rows ~/ 2, c: 1),
      (r: rows ~/ 2, c: cols - 2),
    ];
    final pikeCells = <Cell>[
      (r: 1, c: cols ~/ 2),
      (r: rows - 2, c: cols ~/ 2),
      (r: rows ~/ 2 - 2, c: cols ~/ 2),
      (r: rows ~/ 2 + 2, c: cols ~/ 2),
    ];
    final bouncerCells = <Cell>[
      (r: 2, c: cols ~/ 2),
      (r: rows - 3, c: cols ~/ 2),
      (r: rows ~/ 2, c: 2),
      (r: rows ~/ 2, c: cols - 3),
    ];
    final center = (r: rows ~/ 2, c: cols ~/ 2);
    final seen = <Cell>{};
    final enemies = <Enemy>[];

    var id = 0;
    for (final cell in wallCells) {
      if (cell == center) continue;
      if (cell.r < 0 || cell.r >= rows || cell.c < 0 || cell.c >= cols) {
        continue;
      }
      if (!seen.add(cell)) continue;

      enemies.add(WallEnemy(id: 'wall_$id', cell: cell));
      id++;
    }

    var pikeId = 0;
    for (final cell in pikeCells) {
      if (cell == center) continue;
      if (cell.r < 0 || cell.r >= rows || cell.c < 0 || cell.c >= cols) {
        continue;
      }
      if (!seen.add(cell)) continue;

      enemies.add(PikeEnemy(id: 'pike_$pikeId', cell: cell));
      pikeId++;
    }

    var bouncerId = 0;
    for (final cell in bouncerCells) {
      if (cell == center) continue;
      if (cell.r < 0 || cell.r >= rows || cell.c < 0 || cell.c >= cols) {
        continue;
      }
      if (!seen.add(cell)) continue;

      enemies.add(BouncerEnemy(id: 'bouncer_$bouncerId', cell: cell));
      bouncerId++;
    }

    return enemies;
  }
}

/// Tiny controller that owns mutable state and notifies listeners.
final class GameController {
  GameState _state;
  int _enemyClock;
  final List<void Function(GameState)> _listeners = [];

  GameController({GameState? initial})
    : _state = initial ?? GameState.initial(),
      _enemyClock = 0 {
    _enemyClock = _state.enemyTurn;
  }

  GameState get state => _state;

  void addListener(void Function(GameState) fn) => _listeners.add(fn);

  void removeListener(void Function(GameState) fn) => _listeners.remove(fn);

  void _emit() {
    for (final fn in List.of(_listeners)) {
      fn(_state);
    }
  }

  void addXP(int exp) {
    final (next, _) = _state.addXp(exp);
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  void takeDamage(int amount) {
    final next = _state.takeDamage(amount);
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  void move(MoveDir dir) {
    final prev = _state;
    final isDash =
        prev.dirStack.isNotEmpty && dir == oppositeDir(prev.dirStack.first.dir);
    final next = isDash ? _performDash(prev, dir) : _performStep(prev, dir);

    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  GameState _performStep(GameState prev, MoveDir dir) {
    var next = prev.tryMove(dir);

    final popped = prev.dirStack.length > next.dirStack.length;
    if (popped) {
      final hitArea = prev.slashAreaTowards(next);
      next = next.damageEnemiesIn(hitArea);
    }

    return next;
  }

  GameState _performDash(GameState prev, MoveDir dir) {
    if (prev.dirStack.isEmpty) return prev;
    final head = prev.dirStack.first;
    final dashDistance = head.count;
    if (dashDistance <= 0) return prev;

    final (dr, dc) = GameState._baseDelta(dir);

    var r = prev.mainR;
    var c = prev.mainC;
    for (var i = 0; i < dashDistance; i++) {
      final nr = r + dr;
      final nc = c + dc;
      if (!prev.inBounds(nr, nc)) break;
      r = nr;
      c = nc;
    }

    if (r == prev.mainR && c == prev.mainC) return prev;

    final nextStack = prev.dirStack.skip(1).toList(growable: false);
    var next = prev.copyWith(mainR: r, mainC: c, dirStack: nextStack);
    final hitArea = prev.slashAreaTowards(next);
    next = next.damageEnemiesIn(hitArea, amount: 99);
    return next;
  }

  void stepRealtime() {
    if (_state.hp <= 0 || _state.enemies.isEmpty) return;
    _enemyClock++;
    final next = _resolveEnemyTurn(_state, _enemyClock);
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  GameState _resolveEnemyTurn(GameState state, int turn) {
    if (state.hp <= 0 || state.enemies.isEmpty) return state;

    final occupied = <Cell>{
      for (final enemy in state.enemies)
        if (enemy.isAlive) enemy.cell,
    };

    final updated = <Enemy>[];
    var playerR = state.mainR;
    var playerC = state.mainC;
    var playerHp = state.hp;
    var playerStack = state.dirStack;
    var changed = false;

    for (var i = 0; i < state.enemies.length; i++) {
      final enemy = state.enemies[i];
      if (!enemy.isAlive) continue;
      if (!enemy.canTakeTurn) {
        updated.add(enemy);
        continue;
      }
      if (enemy.turnInterval > 1 && turn % enemy.turnInterval != 0) {
        updated.add(enemy);
        continue;
      }

      final step = _stepTowards(enemy.cell, (
        r: playerR,
        c: playerC,
      ), allowDiagonal: enemy.kind == EnemyKind.bouncer);
      if (step == null) {
        updated.add(enemy);
        continue;
      }

      final tr = enemy.cell.r + step.$1;
      final tc = enemy.cell.c + step.$2;
      final target = (r: tr, c: tc);
      final attackDir = _dirFromStep(step.$1, step.$2);
      final tileBlocker = state.enemyAt(tr, tc);

      if (target.r == playerR && target.c == playerC) {
        final nextHp = math.max(0, playerHp - enemy.touchDamage);
        if (nextHp != playerHp) changed = true;
        playerHp = nextHp;

        final tier = enemy.knockbackTier;
        if (playerHp > 0 && tier != null) {
          final knocked = _knockbackCell(
            start: (r: playerR, c: playerC),
            dir: attackDir,
            strength: tier.cells,
            rows: state.rows,
            cols: state.cols,
            blocked: occupied,
          );
          if (knocked.$1.r != playerR || knocked.$1.c != playerC) {
            changed = true;
          }
          playerR = knocked.$1.r;
          playerC = knocked.$1.c;
          final nextStack = [(dir: attackDir, count: math.max(1, knocked.$2))];
          if (!_sameDirStack(playerStack, nextStack)) {
            changed = true;
          }
          playerStack = nextStack;
        } else {
          final nextStack = [(dir: attackDir, count: 1)];
          if (!_sameDirStack(playerStack, nextStack)) {
            changed = true;
          }
          playerStack = nextStack;
        }

        updated.add(enemy);
        if (playerHp <= 0) {
          for (var j = i + 1; j < state.enemies.length; j++) {
            final tail = state.enemies[j];
            if (tail.isAlive) updated.add(tail);
          }
          break;
        }
        continue;
      }

      if (!state.inBounds(tr, tc) ||
          (tileBlocker != null &&
              tileBlocker.id != enemy.id &&
              tileBlocker.blocksMovement) ||
          occupied.contains(target) ||
          (target.r == playerR && target.c == playerC)) {
        updated.add(enemy);
        continue;
      }

      occupied.remove(enemy.cell);
      occupied.add(target);
      updated.add(enemy.copyWith(cell: target));
      changed = true;
    }

    if (!changed) return state;

    return state.copyWith(
      mainR: playerR,
      mainC: playerC,
      hp: playerHp,
      dirStack: playerStack,
      enemies: updated,
      enemyTurn: turn,
    );
  }

  static bool _sameDirStack(List<DirRun> a, List<DirRun> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final l = a[i];
      final r = b[i];
      if (l.dir != r.dir || l.count != r.count) return false;
    }
    return true;
  }

  static (int, int)? _stepTowards(
    Cell from,
    Cell to, {
    required bool allowDiagonal,
  }) {
    final dr = to.r - from.r;
    final dc = to.c - from.c;
    if (dr == 0 && dc == 0) return null;

    if (allowDiagonal) {
      return (dr.sign, dc.sign);
    }

    if (dr.abs() >= dc.abs()) {
      return (dr.sign, 0);
    }
    return (0, dc.sign);
  }

  static MoveDir _dirFromStep(int dr, int dc) {
    if (dr < 0 && dc == 0) return MoveDir.up;
    if (dr > 0 && dc == 0) return MoveDir.down;
    if (dr == 0 && dc < 0) return MoveDir.left;
    if (dr == 0 && dc > 0) return MoveDir.right;
    if (dr < 0 && dc < 0) return MoveDir.upLeft;
    if (dr < 0 && dc > 0) return MoveDir.upRight;
    if (dr > 0 && dc < 0) return MoveDir.downLeft;
    if (dr > 0 && dc > 0) return MoveDir.downRight;
    throw StateError('Expected non-zero direction, got ($dr,$dc)');
  }

  static (Cell, int) _knockbackCell({
    required Cell start,
    required MoveDir dir,
    required int strength,
    required int rows,
    required int cols,
    required Set<Cell> blocked,
  }) {
    if (strength <= 0) return (start, 0);
    final (dr, dc) = GameState._baseDelta(dir);

    var r = start.r;
    var c = start.c;
    var moved = 0;
    for (var i = 0; i < strength; i++) {
      final nr = r + dr;
      final nc = c + dc;
      final candidate = (r: nr, c: nc);
      if (nr < 0 || nr >= rows || nc < 0 || nc >= cols) break;
      if (blocked.contains(candidate)) break;
      r = nr;
      c = nc;
      moved++;
    }

    return ((r: r, c: c), moved);
  }

  void setMain(Cell cell) {
    final next = _state.trySetMain(cell);
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  void setSlingWidth(int width) {
    final next = _state.copyWith(slingWidth: width.clamp(0, 4).toInt());
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  void setSlingLength(int length) {
    final next = _state.copyWith(slingLength: length.clamp(1, 20).toInt());
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  void resetBoard({required int slingWidth, required int slingLength}) {
    _state = GameState.initial(rows: _state.rows, cols: _state.cols).copyWith(
      slingWidth: slingWidth.clamp(0, 4).toInt(),
      slingLength: slingLength.clamp(1, 20).toInt(),
    );
    _enemyClock = _state.enemyTurn;
    _emit();
  }
}
