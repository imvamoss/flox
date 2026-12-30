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

  /// A request as revision 2026-07-28 has it, which needs no handshake.
  Map<String, Object?> modern(
    int id,
    String method, {
    Map<String, Object?> params = const {},
    Object? version = '2026-07-28',
    Object? capabilities = const <String, Object?>{},
  }) => request(id, method, {
    ...params,
    '_meta': {
      if (version != null) 'io.modelcontextprotocol/protocolVersion': version,
      if (capabilities != null)
        'io.modelcontextprotocol/clientCapabilities': capabilities,
      'io.modelcontextprotocol/clientInfo': {'name': 'test', 'version': '1'},
    },
  });

  const serverInfo = {
    'io.modelcontextprotocol/serverInfo': {
      'name': 'flox',
      'version': packageVersion,
    },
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
        request(3, 'initialize', {'protocolVersion': '2026-07-28'}),
      ]);

      // The notification gets no answer.
      expect(answers, hasLength(3));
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
      // A version that is unknown, or has no handshake, is answered with the
      // newest that has one.
      for (final answer in answers.skip(1)) {
        expect(
          (answer['result'] as Map<String, Object?>)['protocolVersion'],
          '2025-11-25',
        );
      }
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

  test('a cancelled call is not answered, nor run if it still waits', () async {
    final answers = await exchange(
      [
        request(1, 'tools/call', {'name': 'slow'}),
        request(2, 'tools/call', {'name': 'quick'}),
        request(3, 'tools/call', {'name': 'quick'}),
        for (final id in [1, 2, 99])
          {
            'jsonrpc': '2.0',
            'method': 'notifications/cancelled',
            'params': {'requestId': id},
          },
      ],
      tools: [
        tool('slow', takes: const Duration(milliseconds: 50)),
        tool('quick'),
      ],
    );

    expect(answers.map((answer) => answer['id']), [3]);
    expect(calls, ['slow starts', 'slow ends', 'quick starts', 'quick ends']);
  });

  group('without a handshake', () {
    test('describes itself', () async {
      final answers = await exchange([modern(1, 'server/discover')]);

      expect(answers.single['result'], {
        'resultType': 'complete',
        'supportedVersions': ['2026-07-28'],
        'capabilities': {'tools': <String, Object?>{}},
        'instructions': 'How to use it.',
        'ttlMs': 300000,
        'cacheScope': 'private',
        '_meta': serverInfo,
      });
    });

    test('lists and calls tools', () async {
      final answers = await exchange([
        modern(1, 'tools/list'),
        modern(
          2,
          'tools/call',
          params: {
            'name': 'read',
            'arguments': {'top': 3},
          },
        ),
        modern(3, 'tools/call', params: {'name': 'fail'}),
        request(4, 'tools/list'),
      ]);
      final byId = {
        for (final answer in answers)
          answer['id']: answer['result'] as Map<String, Object?>,
      };

      expect(byId[1], {
        'resultType': 'complete',
        // The same tools as for a client that shook hands.
        'tools': byId[4]!['tools'],
        'ttlMs': 300000,
        'cacheScope': 'private',
        '_meta': serverInfo,
      });
      expect(byId[2], {
        'resultType': 'complete',
        'content': [
          {'type': 'text', 'text': '{"ok":true,"arguments":{"top":3}}'},
        ],
        'isError': false,
        '_meta': serverInfo,
      });
      expect(byId[3], containsPair('isError', true));
      // The older revisions get what they have always got.
      expect(byId[4]!.keys, ['tools']);
    });

    test('names the versions it takes when asked for another', () async {
      final answers = await exchange([
        modern(1, 'server/discover', version: '2099-01-01'),
        // Known, but only through a handshake.
        modern(2, 'tools/list', version: '2025-11-25'),
      ]);

      expect(answers.map((answer) => answer['error']), [
        for (final requested in ['2099-01-01', '2025-11-25'])
          {
            'code': -32022,
            'message': 'Unsupported protocol version',
            'data': {
              'supported': ['2026-07-28'],
              'requested': requested,
            },
          },
      ]);
    });

    test('refuses requests that lack what every request must carry', () async {
      final answers = await exchange([
        request(1, 'server/discover'),
        modern(2, 'tools/list', version: null),
        modern(3, 'tools/list', version: 20260728),
        modern(4, 'tools/call', params: {'name': 'read'}, capabilities: null),
      ]);

      expect(answers, hasLength(4));
      for (final answer in answers) {
        expect(answer['error'], containsPair('code', -32602));
      }
      expect(calls, isEmpty);
    });

    test('has no handshake and no ping', () async {
      final answers = await exchange([
        modern(1, 'initialize'),
        modern(2, 'ping'),
      ]);

      for (final answer in answers) {
        expect(answer['error'], containsPair('code', -32601));
      }
    });
  });
}
