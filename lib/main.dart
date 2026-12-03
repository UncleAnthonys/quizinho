import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb) await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  try {
    if (demoMode) AppSettings.forceVoiceOff = true;
    final settings = await AppSettings.load();
    final repo = await openFootballRepository();
    final sound = SoundService(settings);
    await sound.init();
    final voice = VoiceService(settings);
    // iPhone: build the player-name voice model in the background while
    // people set up teams; it's kept on the phone afterwards.
    if (settings.voiceOn) unawaited(voice.prepareModel());
    // Listen for purchases from the start (incl. ones finished while closed).
    final purchases = Purchases(settings);
    unawaited(purchases.init());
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
              : (_joinCode == null ? const HomeScreen() : JoinScreen(code: _joinCode)),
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
/// screen. Laptop browsers: the game in a phone-width column.
class PhoneFrame extends StatelessWidget {
  const PhoneFrame({required this.child});
  final Widget child;

  /// A tablet held upright is laid out as a big phone this wide, then scaled
  /// up to fill the whole screen (the way phone-first party games look on iPad).
  static const tabletWidth = 560.0;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    // Phones (either way up) fill the screen.
    if (size.width <= 520 || size.height < 600) return child;
    // An upright tablet (iPad, app or browser): everything bigger, edge to edge.
    if (size.height > size.width) {
      final k = size.width / tabletWidth;
      final logical = Size(tabletWidth, size.height / k);
      return FittedBox(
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
