import 'package:flutter/widgets.dart';

// The app itself is empty: the tests live in integration_test/.
void main() => runApp(
  const Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: Text('offline_kit_firestore emulator test')),
  ),
);
