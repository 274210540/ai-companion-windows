import 'dart:io';

import 'package:companion/bridge.dart';
import 'package:path/path.dart' as p;

// Run the compiled probe beside the fixture build only, after verify_browser.ps1.
Future<void> main() async {
  if (p.basename(p.dirname(Platform.resolvedExecutable)) != 'bridge-fixture') {
    throw StateError('Expected build/bridge-fixture');
  }
  final voice = DeviceHost();
  try {
    final ready = await voice.request({'op': 'voice'});
    if (ready['synthetic'] != true) {
      throw StateError('Synthetic input required');
    }
    await voice.request({'op': 'start'});
    final response = await voice.request({'op': 'stop'});
    if ((response['text'] as String).isEmpty) throw StateError('No transcript');
    stdout.writeln('PASS synthetic dictation');
  } finally {
    voice.close();
  }

  final browser = DeviceHost();
  try {
    const origin = 'https://fixture.example';
    await browser.request({
      'op': 'open',
      'origin': origin,
      'url': '$origin/index.html',
    });
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      try {
        final page = await browser.request({'op': 'page'});
        if (!(page['text'] as String).contains('Bridge test page')) {
          throw StateError('Wrong page');
        }
        stdout.writeln('PASS isolated WebView2');
        return;
      } on DeviceFailure {
        if (i == 19) rethrow;
      }
    }
  } finally {
    browser.close();
  }
}
