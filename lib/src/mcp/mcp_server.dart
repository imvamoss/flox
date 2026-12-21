import 'dart:async';
import 'dart:convert';

import '../version.dart';
import 'mcp_tool.dart';

/// A Model Context Protocol server over newline-delimited JSON-RPC: one
/// message a line in, one a line out. It offers tools and nothing else.
final class McpServer {
  McpServer({required List<McpTool> tools, required this.instructions})
    : _tools = {for (final tool in tools) tool.name: tool};

  /// Protocol revisions this server has been written against, newest
  /// first. It uses only what all of them share.
  static const supportedVersions = ['2025-06-18', '2025-03-26', '2024-11-05'];

  static const _parseError = -32700;
  static const _invalidRequest = -32600;
  static const _methodNotFound = -32601;
  static const _invalidParams = -32602;
  static const _internalError = -32603;

  final Map<String, McpTool> _tools;

  /// Shown to the model by the client: what the tools are for.
  final String instructions;

  /// Tool calls run one at a time: two recordings of one app at once would
  /// spoil each other.
  Future<void> _queue = Future.value();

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
    final id = message['id'];
    final isNotification = !message.containsKey('id');
    try {
      final result = await _dispatch(
        message['method'] as String,
        message['params'],
      );
      return isNotification
          ? null
          : {'jsonrpc': '2.0', 'id': id, 'result': result};
    } on _RpcError catch (error) {
      return isNotification ? null : _error(id, error.code, error.message);
    } catch (error) {
      return isNotification ? null : _error(id, _internalError, '$error');
    }
  }

  Future<Map<String, Object?>> _dispatch(String method, Object? params) async {
    switch (method) {
      case 'initialize':
        final requested =
            params is Map<String, Object?> ? params['protocolVersion'] : null;
        return {
          'protocolVersion':
              supportedVersions.contains(requested)
                  ? requested
                  : supportedVersions.first,
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': {'name': 'flox', 'version': packageVersion},
          'instructions': instructions,
        };
      case 'ping':
        return {};
      case 'tools/list':
        return {
          'tools': [for (final tool in _tools.values) tool.toJson()],
        };
      case 'tools/call':
        if (params is! Map<String, Object?> || params['name'] is! String) {
          throw const _RpcError(_invalidParams, 'tools/call needs a name.');
        }
        final tool = _tools[params['name']];
        if (tool == null) {
          throw _RpcError(_invalidParams, 'Unknown tool: ${params['name']}');
        }
        final arguments = params['arguments'] ?? const <String, Object?>{};
        if (arguments is! Map<String, Object?>) {
          throw const _RpcError(_invalidParams, 'arguments must be an object.');
        }
        final output = _queue.then((_) => tool.call(arguments));
        _queue = output.then((_) {}, onError: (Object _) {});
        final (:text, :ok) = await output;
        return {
          'content': [
            {'type': 'text', 'text': text},
          ],
          'isError': !ok,
        };
      default:
        // Notifications, such as notifications/initialized, need no answer
        // and get none; a request for something else is refused.
        throw _RpcError(_methodNotFound, 'Unknown method: $method');
    }
  }

  static Map<String, Object?> _error(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };
}

final class _RpcError implements Exception {
  const _RpcError(this.code, this.message);

  final int code;
  final String message;
}
