import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const MaterialApp(
    debugShowCheckedModeBanner: false,
    home: MatrixScreen(),
  ));
}

const double cell = 16;
const int tail = 20;
const double typing = 0.11, startDelay = 3, hold = 3, gap = 1;
const String letters =
    'アァイィウヴエカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヲン0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
const List<String> messages = [
  'Wake up, Neo...',
  'The Matrix has you...',
  'Follow the white rabbit.',
  'Knock, knock, Neo.',
];

final _random = Random();
int _glyph() => letters.codeUnitAt(_random.nextInt(letters.length));

class Drop {
  Drop(int rows) {
    reset(rows);
  }
  final List<int> chars = List.generate(tail, (_) => _glyph());
  double head = 0, speed = 0;

  void reset(int rows) {
    head = -_random.nextInt(rows + 1).toDouble();
    speed = 9 + _random.nextDouble() * 15; // строк в секунду
  }
}

class Rain extends ChangeNotifier {
  List<Drop> drops = [];
  List<Drop> back = []; // дальний слой: тусклее и медленнее
  double glow = 0.5;
  bool dense = true;
  int rows = 0;
  String text = '';
  bool cursor = true;
  bool isTyping = false;

  int _index = 0;
  double _clock = 0;
  double _phase = -startDelay;

  void resize(Size size) {
    rows = (size.height / cell).ceil();
    final columns = (size.width / cell).ceil();
    if (columns != drops.length) {
      drops = List.generate(columns, (_) => Drop(rows));
      back = List.generate(columns, (_) => Drop(rows));
    }
  }

  void _move(Drop d, double dt) {
    d.head += d.speed * dt;
    if (_random.nextDouble() < 0.05) {
      d.chars[_random.nextInt(tail)] = _glyph();
    }
    if (d.head - tail > rows) d.reset(rows);
  }

  void tick(double dt) {
    _clock += dt;
    _phase += dt;
    for (final d in drops) {
      _move(d, dt);
    }
    for (final d in back) {
      _move(d, dt * 0.55);
    }

    var message = messages[_index];
    if (_phase > message.length * typing + hold + gap) {
      _index = (_index + 1) % messages.length;
      message = messages[_index];
      _phase = 0;
    }
    final typed = (_phase / typing).floor().clamp(0, message.length);
    final visible = _phase < message.length * typing + hold;
    text = visible ? message.substring(0, typed) : '';
    isTyping = _phase >= 0 && typed < message.length;
    cursor = (_clock * 2).floor().isEven;
    notifyListeners();
  }

  /// Касание: дописать фразу или перейти к следующей.
  void skip() {
    final length = messages[_index].length * typing;
    _phase = _phase < length ? length : length + hold + gap;
  }
}

class MatrixScreen extends StatefulWidget {
  const MatrixScreen({super.key});

  @override
  State<MatrixScreen> createState() => _MatrixScreenState();
}

class _MatrixScreenState extends State<MatrixScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _rain = Rain();
  final _player = AudioPlayer();
  final Map<int, TextPainter> _glyphs = {};
  late final Ticker _ticker;
  final ui.Image _halo = _makeHalo();

  /// Ореол размывается один раз, а не в каждом кадре.
  static ui.Image _makeHalo() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawCircle(
        const Offset(24, 24),
        9,
        Paint()
          ..color = const Color(0xFF39FF14)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(48, 48);
    picture.dispose();
    return image;
  }

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xF0061006),
      barrierColor: Colors.transparent,
      builder: (_) => StatefulBuilder(
        builder: (_, update) => Theme(
          data: ThemeData.dark(),
          child: SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                title: const Text('Свечение'),
                subtitle: Slider(
                  value: _rain.glow,
                  activeColor: const Color(0xFF39FF14),
                  onChanged: (v) => update(() => _rain.glow = v),
                ),
              ),
              SwitchListTile(
                title: const Text('Плотный дождь'),
                value: _rain.dense,
                activeColor: const Color(0xFF39FF14),
                onChanged: (v) => update(() => _rain.dense = v),
              ),
            ]),
          ),
        ),
      ),
    );
  }
  Duration _last = Duration.zero;
  bool _audioReady = false;
  bool _active = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initAudio();
    WakelockPlus.enable();
    _ticker = createTicker(_onTick)..start();
  }

  Future<void> _initAudio() async {
    try {
      await _player.setAsset('assets/matrix.mp3');
      await _player.setLoopMode(LoopMode.one);
      _audioReady = true;
    } catch (e) {
      debugPrint('Аудио недоступно: $e');
    }
  }

  void _onTick(Duration elapsed) {
    // Ограничение, чтобы после сворачивания анимация не прыгала.
    final dt = min((elapsed - _last).inMicroseconds / 1e6, 0.05);
    _last = elapsed;
    _rain.tick(dt);
    _syncAudio();
  }

  void _syncAudio() {
    if (!_audioReady) return;
    final wanted = _active; // музыка по кругу, пока приложение открыто
    if (wanted != _player.playing) {
      wanted ? _player.play() : _player.pause();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _syncAudio();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _player.dispose();
    WakelockPlus.disable();
    _halo.dispose();
    _rain.dispose();
    for (final p in _glyphs.values) {
      p.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _rain.skip,
        onLongPress: _openSettings,
        child: LayoutBuilder(builder: (context, box) {
          _rain.resize(box.biggest);
          return CustomPaint(
            size: box.biggest,
            painter: MatrixPainter(_rain, _glyphs, _halo),
          );
        }),
      ),
    );
  }
}

class MatrixPainter extends CustomPainter {
  MatrixPainter(this.rain, this.glyphs, this.halo) : super(repaint: rain);

  final Rain rain;
  final ui.Image halo;
  final Map<int, TextPainter> glyphs;

  TextPainter _glyphPainter(int code, int depth, [int layer = 0]) {
    return glyphs.putIfAbsent((code * tail + depth) * 2 + layer, () {
      final fade = (tail - depth) / tail;
      final color = layer == 1
          ? const Color(0xFF1E8C32).withAlpha((170 * fade).round())
          : depth == 0
              ? const Color(0xFFE8FFE8)
              : const Color(0xFF35D04A).withAlpha((255 * fade).round());
      return TextPainter(
        text: TextSpan(
          text: String.fromCharCode(code),
          style: TextStyle(
            color: color,
            fontSize: cell - 2,
            fontFamily: 'monospace',
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    final haloPaint = Paint()
      ..color = Colors.white.withAlpha((255 * rain.glow).round());
    final taken = List<bool>.filled(rain.rows + 2, false);
    for (var i = 0; i < rain.drops.length; i++) {
      taken.fillRange(0, taken.length, false);
      final x = i * cell;
      for (var layer = 0; layer < (rain.dense ? 2 : 1); layer++) {
        final d = layer == 0 ? rain.drops[i] : rain.back[i];
        final head = d.head.floor();
        for (var j = 0; j < tail; j++) {
          final row = head - j;
          // ближний слой перекрывает дальний, буквы не накладываются
          if (row < 0 || row > rain.rows || taken[row]) continue;
          taken[row] = true;
          final y = row * cell;
          if (j == 0 && layer == 0) {
            canvas.drawImage(halo, Offset(x - 17, y - 16), haloPaint);
          }
          _glyphPainter(d.chars[j], j, layer).paint(canvas, Offset(x, y));
        }
      }
    }

    if (rain.text.isEmpty) return;
    const green = Color(0xFF39FF14);
    final message = TextPainter(
      text: TextSpan(
        text: rain.cursor ? '${rain.text}█' : '${rain.text} ',
        style: const TextStyle(
          color: green,
          fontSize: 22,
          fontFamily: 'monospace',
          shadows: [Shadow(blurRadius: 10, color: green)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width - 40);
    final origin = Offset((size.width - message.width) / 2, size.height / 2.2);
    // Тёмная подложка, чтобы фраза читалась поверх дождя.
    canvas.drawRect((origin & message.size).inflate(10),
        Paint()..color = const Color(0xCC000000));
    message.paint(canvas, origin);
    message.dispose();
  }

  @override
  bool shouldRepaint(MatrixPainter oldDelegate) => false;
}
