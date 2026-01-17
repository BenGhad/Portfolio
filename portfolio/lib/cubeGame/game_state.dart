// lib/cubeGame/game_state.dart
import 'dart:convert';

typedef Cell = ({int r, int c});

enum MoveDir { up, down, left, right, upLeft, upRight, downLeft, downRight }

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

  const GameState({
    this.rows = 10,
    this.cols = 10,
    required this.mainR,
    required this.mainC,
    required this.dirStack,
    required this.slingLength,
    required this.slingWidth,
  });

  factory GameState.initial({int rows = 10, int cols = 10}) {
    return GameState(
      rows: rows,
      cols: cols,
      mainR: rows ~/ 2,
      mainC: cols ~/ 2,
      dirStack: const [],
      slingLength: 5,
      slingWidth: 0,
    );
  }

  bool inBounds(int r, int c) => r >= 0 && r < rows && c >= 0 && c < cols;

  bool isMainAt(int r, int c) => r == mainR && c == mainC;

  /// New state if move is valid, otherwise same state.
  GameState tryMove(MoveDir dir) {
    final (dr, dc, nextStack) = _deltaAndNextStack(dir, dirStack, slingLength);
    final nr = mainR + dr;
    final nc = mainC + dc;
    if (!inBounds(nr, nc)) return this;

    return copyWith(mainR: nr, mainC: nc, dirStack: nextStack);
  }

  /// Direct set, still validated.
  GameState trySetMain(Cell cell) {
    if (!inBounds(cell.r, cell.c)) return this;
    return copyWith(mainR: cell.r, mainC: cell.c);
  }

  GameState copyWith({
    int? rows,
    int? cols,
    int? mainR,
    int? mainC,
    List<DirRun>? dirStack,
    int? slingLength,
    int? slingWidth,
  }) {
    return GameState(
      rows: rows ?? this.rows,
      cols: cols ?? this.cols,
      mainR: mainR ?? this.mainR,
      mainC: mainC ?? this.mainC,
      dirStack: dirStack ?? this.dirStack,
      slingLength: slingLength ?? this.slingLength,
      slingWidth: slingWidth ?? this.slingWidth,
    );
  }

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

    return GameState(
      rows: (json['rows'] as num).toInt(),
      cols: (json['cols'] as num).toInt(),
      mainR: (json['mainR'] as num).toInt(),
      mainC: (json['mainC'] as num).toInt(),
      dirStack: stack,
      slingLength: (json['slingLength'] as num).toInt(),
      slingWidth: (json['slingWidth'] as num).toInt(),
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


  static List<DirRun> _decrementOrPopHead(List<DirRun> stack) {
    final head = stack.first;
    if (head.count <= 1) {
      return stack.skip(1).toList(growable: false);
    }
    return <DirRun>[(dir: head.dir, count: head.count - 1), ...stack.skip(1)];
  }
}

/// Tiny controller that owns mutable state and notifies listeners.
final class GameController {
  GameState _state;
  final List<void Function(GameState)> _listeners = [];

  GameController({GameState? initial})
    : _state = initial ?? GameState.initial();

  GameState get state => _state;

  void addListener(void Function(GameState) fn) => _listeners.add(fn);

  void removeListener(void Function(GameState) fn) => _listeners.remove(fn);

  void _emit() {
    for (final fn in List.of(_listeners)) {
      fn(_state);
    }
  }

  void move(MoveDir dir) {
    final next = _state.tryMove(dir);
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }

  void setMain(Cell cell) {
    final next = _state.trySetMain(cell);
    if (!identical(next, _state)) {
      _state = next;
      _emit();
    }
  }
}
