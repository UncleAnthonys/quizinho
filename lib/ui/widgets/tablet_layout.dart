import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// iPad (and other tablets) in the app: both ways up. Upright, the app is the
/// phone layout scaled up to fill the screen. Sideways (on a stand or flat on
/// the table), buzzer games spread across the whole screen - question in the
/// middle, a buzzer down each side - and every other screen sits big in the
/// middle (see PhoneFrame in main.dart).
abstract final class TabletLayout {
  /// A tablet: its short side is 600 points or more.
  static bool get isTablet {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return false;
    final v = views.first;
    return v.physicalSize.shortestSide / v.devicePixelRatio >= 600;
  }

  /// The orientations the app allows outside buzzer games: phones upright,
  /// tablets any way.
  static Future<void> applyOrientations() async {
    if (kIsWeb) return;
    await SystemChrome.setPreferredOrientations(isTablet
        ? DeviceOrientation.values
        : [DeviceOrientation.portraitUp]);
  }

  /// Screens on show that want the whole sideways tablet screen (buzzer games).
  static final wideRequests = ValueNotifier<int>(0);

  /// A tablet on its side, with the whole screen to lay out across (a phone
  /// on its side is far shorter than this).
  static bool sidewaysTablet(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height && size.height >= 480;
  }
}

/// Wrap a screen that's laid out for the whole width of a sideways tablet.
class WideOnTablet extends StatefulWidget {
  const WideOnTablet({super.key, required this.child});
  final Widget child;

  @override
  State<WideOnTablet> createState() => _WideOnTabletState();
}

class _WideOnTabletState extends State<WideOnTablet> {
  @override
  void initState() {
    super.initState();
    // After this frame: the frame above can't rebuild mid-build.
    SchedulerBinding.instance.addPostFrameCallback((_) => TabletLayout.wideRequests.value++);
  }

  @override
  void dispose() {
    SchedulerBinding.instance.addPostFrameCallback((_) => TabletLayout.wideRequests.value--);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
