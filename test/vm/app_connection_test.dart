import 'dart:io';

import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/vm/app_connection.dart';
import 'package:test/test.dart';

void main() {
  test('gives up on an app that connects but does not answer', () async {
    // What the forwarded port of an app Android has stopped looks like.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    server.listen((request) async {
      sockets.add(await WebSocketTransformer.upgrade(request));
    });
    addTearDown(() async {
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });

    final watch = Stopwatch()..start();
    await expectLater(
      VmServiceAppConnection.connect(
        Uri.parse('http://127.0.0.1:${server.port}/token=/'),
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(
        isA<Failure>()
            .having((f) => f.code, 'code', FailureCode.unavailableCapability)
            .having((f) => f.message, 'message', contains('does not answer'))
            .having((f) => f.remediation, 'remediation', contains('front')),
      ),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('says so when nothing listens at the URI', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close(force: true);

    await expectLater(
      VmServiceAppConnection.connect(Uri.parse('http://127.0.0.1:$port/t=/')),
      throwsA(
        isA<Failure>().having(
          (f) => f.message,
          'message',
          startsWith('Could not connect to the VM Service'),
        ),
      ),
    );
  });
}
