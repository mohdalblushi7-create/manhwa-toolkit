/// Manhwa Toolkit entry point.
library;

import 'dart:ui' show AppExitResponse, PlatformDispatcher;

import 'package:flutter/material.dart';

import 'services/log.dart';
import 'services/secrets.dart';
import 'services/store.dart';
import 'state.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await Store.resolveDir();
  await appLog.init(dir);
  appLog.info('starting; data folder ${dir.path}');

  FlutterError.onError = (details) {
    appLog.error('flutter error', details.exception, details.stack);
    FlutterError.presentError(details);
  };

  final store = Store(dir);
  final data = await store.load();
  final state = AppState(store, Secrets(dir), data);

  PlatformDispatcher.instance.onError = (e, st) {
    appLog.error('uncaught', e, st);
    return true;
  };
  runApp(_Lifecycle(state: state, child: ManhwaToolkitApp(state: state)));
}

/// Flushes pending saves when the app is closed.
class _Lifecycle extends StatefulWidget {
  final AppState state;
  final Widget child;
  const _Lifecycle({required this.state, required this.child});

  @override
  State<_Lifecycle> createState() => _LifecycleState();
}

class _LifecycleState extends State<_Lifecycle> {
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onExitRequested: () async {
        await widget.state.store.flush();
        return AppExitResponse.exit;
      },
      onPause: () => widget.state.store.flush(),
      onDetach: () => widget.state.store.flush(),
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
