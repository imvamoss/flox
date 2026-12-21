/// What a tool call produced: the text of a JSON envelope, and whether it
/// reports success.
typedef ToolOutput = ({String text, bool ok});

/// One tool of the MCP server.
final class McpTool {
  const McpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.call,
    this.readOnly = false,
  });

  final String name;
  final String description;

  /// The JSON Schema of the tool's arguments.
  final Map<String, Object?> inputSchema;

  /// Whether the tool only reads: no app is touched and no file is written.
  final bool readOnly;

  final Future<ToolOutput> Function(Map<String, Object?> arguments) call;

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
    if (readOnly) 'annotations': {'readOnlyHint': true},
  };
}
