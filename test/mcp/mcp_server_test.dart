import 'dart:convert';

import 'package:flox/src/mcp/mcp_server.dart';
import 'package:flox/src/mcp/mcp_tool.dart';
import 'package:flox/src/version.dart';
import 'package:test/test.dart';

void main() {
  final calls = <String>[];

  McpTool tool(String name, {bool ok = true, Duration? takes}) => McpTool(
    name: name,
    description: 'The $name tool.',
    inputSchema: const {'type': 'object'},
    readOnly: name == 'read',
    call: (arguments) async {
      calls.add('$name starts');
      if (takes != null) await Future<void>.delayed(takes);
      calls.add('$name ends');
      return (text: jsonEncode({'ok': ok, 'arguments': arguments}), ok: ok);
    },
  );

  /// Sends [messages], one a line, and returns the answers by id.
  Future<List<Map<String, Object?>>> exchange(
    List<Object> messages, {
    List<McpTool>? tools,
  }) async {
    final sent = <String>[];
    await McpServer(
      tools: tools ?? [tool('read'), tool('fail', ok: false)],
      instructions: 'How to use it.',
    ).serve(
      Stream.fromIterable([
        for (final message in messages)
          message is String ? message : jsonEncode(message),
      ]),
      sent.add,
    );
    return [for (final line in sent) jsonDecode(line) as Map<String, Object?>];
  }

  Map<String, Object?> request(int id, String method, [Object? params]) => {
    'jsonrpc': '2.0',
    'id': id,
    'method': method,
    if (params != null) 'params': params,
  };

  setUp(calls.clear);

  test(
    'initialize agrees on a protocol version and describes itself',
    () async {
      final answers = await exchange([
        request(1, 'initialize', {
          'protocolVersion': '2025-03-26',
          'capabilities': <String, Object?>{},
          'clientInfo': {'name': 'test', 'version': '1'},
        }),
        {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        request(2, 'initialize', {'protocolVersion': '2099-01-01'}),
      ]);

      // The notification gets no answer.
      expect(answers, hasLength(2));
      expect(answers[0], {
        'jsonrpc': '2.0',
        'id': 1,
        'result': {
          'protocolVersion': '2025-03-26',
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': {'name': 'flox', 'version': packageVersion},
          'instructions': 'How to use it.',
        },
      });
      // An unknown version is answered with the newest this server knows.
      expect(
        (answers[1]['result'] as Map<String, Object?>)['protocolVersion'],
        McpServer.supportedVersions.first,
      );
    },
  );

  test('lists its tools', () async {
    final answers = await exchange([request(1, 'tools/list')]);

    expect((answers.single['result'] as Map<String, Object?>)['tools'], [
      {
        'name': 'read',
        'description': 'The read tool.',
        'inputSchema': {'type': 'object'},
        'annotations': {'readOnlyHint': true},
      },
      {
        'name': 'fail',
        'description': 'The fail tool.',
        'inputSchema': {'type': 'object'},
      },
    ]);
  });

  test('calls a tool and returns what it printed', () async {
    final answers = await exchange([
      request(1, 'tools/call', {
        'name': 'read',
        'arguments': {'top': 3},
      }),
      request(2, 'tools/call', {'name': 'fail'}),
    ]);

    expect(answers[0]['result'], {
      'content': [
        {'type': 'text', 'text': '{"ok":true,"arguments":{"top":3}}'},
      ],
      'isError': false,
    });
    // A tool that fails is still an answer, marked as an error.
    expect(answers[1]['result'], containsPair('isError', true));
  });

  test('runs tool calls one at a time, and answers a ping meanwhile', () async {
    final answers = await exchange(
      [
        request(1, 'tools/call', {'name': 'slow'}),
        request(2, 'tools/call', {'name': 'quick'}),
        request(3, 'ping'),
      ],
      tools: [
        tool('slow', takes: const Duration(milliseconds: 50)),
        tool('quick'),
      ],
    );

    expect(calls, ['slow starts', 'slow ends', 'quick starts', 'quick ends']);
    // The ping did not wait for the tools.
    expect(answers.first, {
      'jsonrpc': '2.0',
      'id': 3,
      'result': <String, Object?>{},
    });
    expect(answers.map((answer) => answer['id']), unorderedEquals([1, 2, 3]));
  });

  test('refuses what it does not understand', () async {
    final answers = await exchange([
      'not json',
      '[]',
      request(1, 'resources/list'),
      request(2, 'tools/call', {'name': 'absent'}),
      request(3, 'tools/call', {'name': 'read', 'arguments': 3}),
      request(4, 'tools/call'),
      // Neither a response nor an unknown notification is answered.
      {'jsonrpc': '2.0', 'id': 9, 'result': <String, Object?>{}},
      {'jsonrpc': '2.0', 'method': 'notifications/cancelled'},
      '',
    ]);

    int code(Map<String, Object?> answer) =>
        (answer['error'] as Map<String, Object?>)['code'] as int;
    final byId = {for (final answer in answers) answer['id']: answer};
    expect(answers, hasLength(6));
    expect(
      answers.where((answer) => answer['id'] == null).map(code),
      unorderedEquals([-32700, -32600]),
    );
    expect(code(byId[1]!), -32601);
    expect(code(byId[2]!), -32602);
    expect(code(byId[3]!), -32602);
    expect(code(byId[4]!), -32602);
    expect(calls, isEmpty);
  });

  test(
    'a tool that throws is an internal error, and later calls still run',
    () async {
      final answers = await exchange(
        [
          request(1, 'tools/call', {'name': 'broken'}),
          request(2, 'tools/call', {'name': 'read'}),
        ],
        tools: [
          McpTool(
            name: 'broken',
            description: '',
            inputSchema: const {},
            call: (_) => throw StateError('boom'),
          ),
          tool('read'),
        ],
      );

      final byId = {for (final answer in answers) answer['id']: answer};
      expect(byId[1]!['error'], containsPair('code', -32603));
      expect(byId[2]!['result'], containsPair('isError', false));
    },
  );
}
