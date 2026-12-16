import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'core/analytics.dart';
import 'core/app_services.dart';
import 'core/app_settings.dart';
import 'core/purchases.dart';
import 'core/sound_service.dart';
import 'core/theme.dart';
import 'core/voice_service.dart';
import 'demo/demo.dart';
import 'data/open_repository.dart';
import 'multiplayer/guest_screen.dart';
import 'multiplayer/room.dart' show normaliseRoomCode;
import 'multiplayer/rooms_config.dart';
import 'ui/screens/home_screen.dart';
import 'ui/widgets/common.dart' show PitchBackground;
import 'ui/widgets/tablet_layout.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await TabletLayout.applyOrientations();

  try {
    if (demoMode) AppSettings.forceVoiceOff = true;
    final settings = await AppSettings.load();
    final repo = await openFootballRepository();
    final sound = SoundService(settings);
    // Sounds load alongside, never in the way: in a browser, decoding them can
    // stall (an older phone, data saver), and the page must still open.
    if (kIsWeb) {
      unawaited(sound.init());
    } else {
      await sound.init().timeout(const Duration(seconds: 4), onTimeout: () {});
    }
    final voice = VoiceService(settings);
    // iPhone: build the player-name voice model in the background while
    // people set up teams; it's kept on the phone afterwards.
    if (settings.voiceOn) unawaited(voice.prepareModel());
    // Listen for purchases from the start (incl. ones finished while closed).
    final purchases = Purchases(settings);
    unawaited(purchases.init());
    unawaited(Analytics.init());
    runApp(QuizinhoApp(
        services: AppServices(repo: repo, settings: settings, sound: sound, voice: voice, purchases: purchases)));
  } catch (e, st) {
    debugPrint('Startup failed: $e\n$st');
    runApp(_StartupError(error: '$e'));
  }
}

/// Room code from the join link, on the web build.
final String? _joinCode = kIsWeb && roomsEnabled ? Uri.base.queryParameters['join'] : null;

class QuizinhoApp extends StatefulWidget {
  const QuizinhoApp({super.key, required this.services});
  final AppServices services;

  @override
  State<QuizinhoApp> createState() => _QuizinhoAppState();
}

class _QuizinhoAppState extends State<QuizinhoApp> {
  final _navigator = GlobalKey<NavigatorState>();
  StreamSubscription<Uri>? _links;

  @override
  void initState() {
    super.initState();
    // In the app, scanning the QR code with the camera opens the app (when
    // it's installed) on this link — straight to joining, with app voice.
    if (!kIsWeb && roomsEnabled) {
      _links = AppLinks().uriLinkStream.listen(_openLink, onError: (Object e) => debugPrint('Link failed: $e'));
    }
  }

  void _openLink(Uri uri) {
    final code = normaliseRoomCode(uri.queryParameters['join'] ?? '');
    if (code.length != 4) return;
    void open() => _navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => JoinScreen(code: code)));
    if (_navigator.currentState == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => open());
    } else {
      open();
    }
  }

  @override
  void dispose() {
    _links?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppScope(
        services: widget.services,
        child: MaterialApp(
          navigatorKey: _navigator,
          title: 'Quizinho',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(),
          builder: (context, child) => demoMode ? DemoFrame(child: child!) : PhoneFrame(child: child!),
          // A phone that scanned the QR code (…?join=ABCD) goes straight to joining.
          home: demoMode
              ? const DemoStart()
              // The website is only for joining a friend's game: no hosting there.
              : (_joinCode == null ? (kIsWeb ? const JoinScreen() : const HomeScreen()) : JoinScreen(code: _joinCode)),
        ),
      );
}

class _StartupError extends StatelessWidget {
  const _StartupError({required this.error});
  final String error;

  @override
  Widget build(BuildContext context) => MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Quizinho couldn’t start.\n\n$error', textAlign: TextAlign.center),
            ),
          ),
        ),
      );
}

/// Phones: no change. Upright tablets: the phone layout, bigger, filling the
/// screen. Tablets on their side (the app): buzzer games across the whole
/// screen, everything else big in the middle. Laptop browsers: the game in a
/// phone-width column.
class PhoneFrame extends StatelessWidget {
  const PhoneFrame({required this.child});
  final Widget child;

  /// A tablet held upright is laid out as a big phone this wide, then scaled
  /// up to fill the whole screen (the way phone-first party games look on iPad).
  static const tabletWidth = 560.0;

  /// Sideways, every other screen: the upright layout (an 11-inch iPad's
  /// shape), as big as the screen's height allows, in the middle.
  static const uprightShape = Size(tabletWidth, 747);

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    // Phones (either way up) fill the screen.
    if (size.width <= 520 || size.height < 600) return child;
    final sideways = size.width > size.height;
    if (!sideways || !kIsWeb) {
      return ValueListenableBuilder<double>(
        valueListenable: TabletLayout.wideRequests,
        builder: (context, wide, _) {
          // On screen (physical points) and laid out at (logical): one
          // widget tree for every case, so turning the iPad or opening a
          // buzzer game never rebuilds the game underneath.
          final Size onScreen;
          final Size logical;
          if (!sideways) {
            onScreen = size;
            logical = Size(tabletWidth, size.height * tabletWidth / size.width);
          } else if (wide > 0) {
            onScreen = size;
            logical = Size(size.width * wide / size.height, wide);
          } else {
            final k = size.height / uprightShape.height;
            onScreen = Size(uprightShape.width * k, size.height);
            logical = uprightShape;
          }
          final k = onScreen.height / logical.height;
          // The pitch right across, behind the screen in the middle (same
          // height, so the stripes and halfway line run straight through).
          return PitchBackground(
            child: Center(
              child: SizedBox.fromSize(
                size: onScreen,
                child: FittedBox(
                  fit: BoxFit.fill,
                  child: SizedBox.fromSize(
                    size: logical,
                    child: MediaQuery(
                      data: mq.copyWith(
                        size: logical,
                        devicePixelRatio: mq.devicePixelRatio * k,
                        padding: mq.padding / k,
                        viewPadding: mq.viewPadding / k,
                        viewInsets: mq.viewInsets / k,
                      ),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    }
    // A laptop window: the game in a phone-width column.
    final width = 430.0;
    final height = size.height > 940 ? 900.0 : size.height - 24;
    return ColoredBox(
      color: const Color(0xFF020C08),
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: SizedBox(
            width: width,
            height: height,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(size: Size(width, height)),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
