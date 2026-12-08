import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// iPad (and other tablets) in the app: always on its side, the way it sits
/// on a stand or a case. Buzzer games spread across the whole screen -
/// question in the middle, buzzers down the sides or along the bottom - and
/// every other screen sits big in the middle (see PhoneFrame in main.dart).
abstract final class TabletLayout {
  /// A tablet: its short side is 600 points or more.
  static bool get isTablet {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return false;
    final v = views.first;
    return v.physicalSize.shortestSide / v.devicePixelRatio >= 600;
  }

  /// The orientations the app allows outside buzzer games: phones upright,
  /// tablets on their side (either way round).
  static Future<void> applyOrientations() async {
    if (kIsWeb) return;
    await SystemChrome.setPreferredOrientations(isTablet
        ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
        : [DeviceOrientation.portraitUp]);
  }

  /// Screens on show that want the whole sideways tablet screen, each with
  /// the height to lay it out at (the newest wins): buzzer games 560, the
  /// home screen the upright height, so it can spread to the corners.
  static final _requests = <Object, double>{};
  static final wideRequests = ValueNotifier<double>(0);
  static void _update() => wideRequests.value = _requests.isEmpty ? 0 : _requests.values.last;

  /// A tablet on its side, with the whole screen to lay out across (a phone
  /// on its side is far shorter than this).
  static bool sidewaysTablet(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height && size.height >= 480;
  }
}

/// Wrap a screen that's laid out for the whole width of a sideways tablet.
class WideOnTablet extends StatefulWidget {
  const WideOnTablet({super.key, required this.child, this.height = 560});
  final Widget child;

  /// The height it's laid out at: smaller makes everything bigger.
  final double height;

  @override
  State<WideOnTablet> createState() => _WideOnTabletState();
}

class _WideOnTabletState extends State<WideOnTablet> {
  Animation<double>? _covering;
  bool _on = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A full-screen page pushed on top (setup over home, say) covers this
    // one: it lets go of the wide screen while that page is showing. Dialogs
    // over it don't count (they don't move the page underneath).
    final covering = ModalRoute.of(context)?.secondaryAnimation;
    if (covering != _covering) {
      _covering?.removeStatusListener(_onCover);
      _covering = covering?..addStatusListener(_onCover);
    }
    _onCover(covering?.status ?? AnimationStatus.dismissed);
  }

  void _onCover(AnimationStatus status) => _set(status == AnimationStatus.dismissed);

  void _set(bool on) {
    if (on == _on) return;
    _on = on;
    // After this frame: the frame above can't rebuild mid-build.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (on && mounted) {
        TabletLayout._requests[this] = widget.height;
      } else {
        TabletLayout._requests.remove(this);
      }
      TabletLayout._update();
    });
  }

  @override
  void dispose() {
    _covering?.removeStatusListener(_onCover);
    _on = false;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      TabletLayout._requests.remove(this);
      TabletLayout._update();
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
