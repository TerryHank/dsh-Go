// On-device frame test. Only a local launcher with DSH_GO_FRAME_REPORT=1
// activates it. Production starts always render the unmodified child.
import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/widgets.dart';

class PhoneFrames extends StatefulWidget {
  const PhoneFrames({super.key, required this.child});
  final Widget child;

  @override
  State<PhoneFrames> createState() => _PhoneFramesState();
}

class _PhoneFramesState extends State<PhoneFrames> with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(vsync: this, duration: const Duration(seconds: 1));
  final _elapsed = Stopwatch();
  final _timings = <FrameTiming>[];
  late final Timer _start;
  Timer? _end;
  int _frames = 0;

  void _record(List<FrameTiming> timings) => _timings.addAll(timings);

  @override
  void initState() {
    super.initState();
    _start = Timer(const Duration(seconds: 8), () {
      WidgetsBinding.instance.addTimingsCallback(_record);
      _elapsed.start();
      debugPrint('DSH_MOTION begin');
      _animation.addListener(() => _frames++);
      _animation.repeat(reverse: true);
      _end = Timer(const Duration(seconds: 10), () {
        _animation.stop();
        _elapsed.stop();
        WidgetsBinding.instance.removeTimingsCallback(_record);
        final ms = _elapsed.elapsedMilliseconds;
        final builds = _timings.map((t) => t.buildDuration.inMicroseconds).toList()..sort();
        final raster = _timings.map((t) => t.rasterDuration.inMicroseconds).toList()..sort();
        debugPrint(
          'DSH_MOTION end ms=$ms callbacks=$_frames timingCount=${builds.length} '
          'buildUs=${builds.isEmpty ? 0 : builds[builds.length ~/ 2]} '
          'rasterUs=${raster.isEmpty ? 0 : raster[raster.length ~/ 2]}',
        );
        _animation.reset();
      });
    });
  }

  @override
  void dispose() {
    _start.cancel();
    _end?.cancel();
    if (_elapsed.isRunning) WidgetsBinding.instance.removeTimingsCallback(_record);
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SlideTransition(
    position: Tween<Offset>(begin: Offset.zero, end: const Offset(0.12, 0)).animate(_animation),
    child: RepaintBoundary(child: widget.child),
  );
}
