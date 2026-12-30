import 'dart:async';
import 'dart:convert';

import '../version.dart';
import 'mcp_tool.dart';

/// A Model Context Protocol server over newline-delimited JSON-RPC: one
/// message a line in, one a line out. It offers tools and nothing else.
///
/// It speaks both kinds of revision. Since 2026-07-28 every request names
/// its version in `_meta` and there is no handshake; before that a client
/// sends `initialize` first. Each request is answered in the way it was
/// asked, so nothing about the client has to be remembered.
final class McpServer {
  McpServer({required List<McpTool> tools, required this.instructions})
    : _tools = {for (final tool in tools) tool.name: tool};

  /// Revisions a request can name in its `_meta`, newest first.
  static const requestVersions = ['2026-07-28'];

  /// Revisions a client can agree on through `initialize`, newest first. The
  /// server uses only what all of them share.
  static const handshakeVersions = [
    '2025-11-25',
    '2025-06-18',
    '2025-03-26',
    '2024-11-05',
  ];

  static const _versionKey = 'io.modelcontextprotocol/protocolVersion';
  static const _capabilitiesKey = 'io.modelcontextprotocol/clientCapabilities';
  static const _serverInfoKey = 'io.modelcontextprotocol/serverInfo';

  static const _serverInfo = {'name': 'flox', 'version': packageVersion};
  static const _capabilities = {'tools': <String, Object?>{}};

  /// How long a client may keep the tool list. It cannot change while the
  /// server runs, but a restart can bring another version of flox, or
  /// `--allow-run`: hence minutes, and a cache that is not shared.
  static const _caching = {'ttlMs': 5 * 60 * 1000, 'cacheScope': 'private'};

  static const _parseError = -32700;
  static const _invalidRequest = -32600;
  static const _methodNotFound = -32601;
  static const _invalidParams = -32602;
  static const _internalError = -32603;
  static const _unsupportedVersion = -32022;

  final Map<String, McpTool> _tools;

  /// Shown to the model by the client: what the tools are for.
  final String instructions;

  /// Tool calls run one at a time: two recordings of one app at once would
  /// spoil each other.
  Future<void> _queue = Future.value();

  /// Ids of the requests not answered yet, and whether the client has
  /// cancelled each.
  final _cancelled = <Object, bool>{};

  /// Answers every message of [lines] through [send], and returns when the
  /// input ends and every answer has been sent.
  Future<void> serve(Stream<String> lines, void Function(String) send) async {
    final answers = <Future<void>>[];
    await for (final line in lines) {
      if (line.trim().isEmpty) continue;
      answers.add(
        _answer(line).then((response) {
          if (response != null) send(jsonEncode(response));
        }),
      );
    }
    await Future.wait(answers);
  }

  Future<Map<String, Object?>?> _answer(String line) async {
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      return _error(null, _parseError, 'The message is not valid JSON.');
    }
    if (message is! Map<String, Object?> || message['method'] is! String) {
      // A response to a request this server never made, or a batch.
      return message is Map<String, Object?> && !message.containsKey('method')
          ? null
          : _error(null, _invalidRequest, 'Expected one JSON-RPC request.');
    }
    final method = message['method'] as String;
    final params = switch (message['params']) {
      final Map<String, Object?> params => params,
      _ => const <String, Object?>{},
    };
    if (!message.containsKey('id')) {
      // Notifications get no answer. Only one of them asks for something.
      if (method == 'notifications/cancelled') _cancel(params['requestId']);
      return null;
    }
    final id = message['id'];
    if (id != null) _cancelled[id] = false;
    Map<String, Object?> response;
    try {
      response = {
        'jsonrpc': '2.0',
        'id': id,
        'result': await _result(id, method, params),
      };
    } on _RpcError catch (error) {
      response = _error(id, error.code, error.message, error.data);
    } catch (error) {
      response = _error(id, _internalError, '$error');
    }
    return _cancelled.remove(id) ?? false ? null : response;
  }

  /// Marks a request that still waits for its answer. A tool that already
  /// runs is not interrupted, but its answer is not sent.
  void _cancel(Object? id) {
    if (id != null && _cancelled.containsKey(id)) _cancelled[id] = true;
  }

  Future<Map<String, Object?>> _result(
    Object? id,
    String method,
    Map<String, Object?> params,
  ) async {
    final meta = switch (params['_meta']) {
      final Map<String, Object?> meta => meta,
      _ => const <String, Object?>{},
    };
    if (method != 'server/discover' &&
        !meta.containsKey(_versionKey) &&
        !meta.containsKey(_capabilitiesKey)) {
      return _answerAfterHandshake(id, method, params);
    }
    final version = meta[_versionKey];
    if (version is! String) {
      throw const _RpcError(
        _invalidParams,
        'The request must name its protocol version as $_versionKey in _meta.',
      );
    }
    if (!requestVersions.contains(version)) {
      throw _RpcError(
        _unsupportedVersion,
        'Unsupported protocol version',
        data: {'supported': requestVersions, 'requested': version},
      );
    }
    if (meta[_capabilitiesKey] is! Map<String, Object?>) {
      throw const _RpcError(
        _invalidParams,
        'The request must carry $_capabilitiesKey in _meta.',
      );
    }
    return {
      'resultType': 'complete',
      ...switch (method) {
        'server/discover' => {
          'supportedVersions': requestVersions,
          'capabilities': _capabilities,
          'instructions': instructions,
          ..._caching,
        },
        'tools/list' => {..._listTools(), ..._caching},
        'tools/call' => await _callTool(id, params),
        _ => throw _unknown(method),
      },
      '_meta': {_serverInfoKey: _serverInfo},
    };
  }

  /// Answers as the revisions with a handshake have it.
  Future<Map<String, Object?>> _answerAfterHandshake(
    Object? id,
    String method,
    Map<String, Object?> params,
  ) async {
    switch (method) {
      case 'initialize':
        final requested = params['protocolVersion'];
        return {
          'protocolVersion':
              handshakeVersions.contains(requested)
                  ? requested
                  : handshakeVersions.first,
          'capabilities': _capabilities,
          'serverInfo': _serverInfo,
          'instructions': instructions,
        };
      case 'ping':
        return {};
      case 'tools/list':
        return _listTools();
      case 'tools/call':
        return _callTool(id, params);
      default:
        throw _unknown(method);
    }
  }

  Map<String, Object?> _listTools() => {
    'tools': [for (final tool in _tools.values) tool.toJson()],
  };

  Future<Map<String, Object?>> _callTool(
    Object? id,
    Map<String, Object?> params,
  ) async {
    final name = params['name'];
    if (name is! String) {
      throw const _RpcError(_invalidParams, 'tools/call needs a name.');
    }
    final tool = _tools[name];
    if (tool == null) {
      throw _RpcError(_invalidParams, 'Unknown tool: $name');
    }
    final arguments = params['arguments'] ?? const <String, Object?>{};
    if (arguments is! Map<String, Object?>) {
      throw const _RpcError(_invalidParams, 'arguments must be an object.');
    }
    final output = _queue.then((_) async {
      // Cancelled while another tool ran: there is no one to run it for.
      if (_cancelled[id] ?? false) return (text: '', ok: false);
      return tool.call(arguments);
    });
    _queue = output.then((_) {}, onError: (Object _) {});
    final (:text, :ok) = await output;
    return {
      'content': [
        {'type': 'text', 'text': text},
      ],
      'isError': !ok,
    };
  }

  static _RpcError _unknown(String method) =>
      _RpcError(_methodNotFound, 'Unknown method: $method');

  static Map<String, Object?> _error(
    Object? id,
    int code,
    String message, [
    Object? data,
  ]) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message, if (data != null) 'data': data},
  };
}

final class _RpcError implements Exception {
  const _RpcError(this.code, this.message, {this.data});

  final int code;
  final String message;
  final Object? data;
}
