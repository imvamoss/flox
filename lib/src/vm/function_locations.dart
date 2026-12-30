import 'package:vm_service/vm_service.dart';

import '../cpu/cpu_profile.dart';
import '../cpu/perfetto_samples.dart';

/// Sends one request to the app; see `VmServiceAppConnection`.
typedef Ask = Future<T> Function<T>(String method, Future<T> Function() send);

/// Finds where sampled functions are defined: their import URI and line.
///
/// A Perfetto trace gives the path a file had on the machine that built the
/// app, and no line. Both are looked up here with small requests, for the
/// sampled functions alone, where `getCpuSamples` sends them for every
/// function in the program.
final class FunctionLocations {
  FunctionLocations(this._service, this._isolateId, this._ask);

  static const _mixinLibrary = 'dart:mixin_deduplication';

  final VmService _service;
  final String _isolateId;
  final Ask _ask;

  /// Whether a request of [locate] failed, so that some functions lack a file
  /// or a line that the app could have told.
  bool get incomplete => _incomplete;
  bool _incomplete = false;

  /// [functions] in the same order. What the VM does not tell about one
  /// stays null: a function without its line is still worth naming.
  Future<List<CpuFunction>> locate(List<PerfettoFunction> functions) async {
    final uris = await _importUris({
      for (final function in functions)
        if (function.path case final path?) path,
    });
    final lines = await _lines({
      for (final function in functions)
        if (uris[function.path] case final uri?) (uri, _member(function.name)),
    });
    return [
      for (final function in functions)
        CpuFunction(
          name: CpuFunction.displayName(function.name),
          kind: _kind(function),
          uri: uris[function.path],
          line: lines[(uris[function.path], _member(function.name))],
        ),
    ];
  }

  /// As `getCpuSamples` would call it. A trace does not say, but only Dart
  /// code has a file.
  static String _kind(PerfettoFunction function) =>
      function.path != null
          ? 'Dart'
          : function.name == '<unknown Dart function>'
          ? 'Collected'
          : 'Native';

  /// The member of a library that [name] is or, for a closure or a local
  /// function, that it is written in.
  static ({String? owner, String member}) _member(String name) {
    final constructor = name.startsWith('new ');
    final parts = (constructor ? name.substring(4) : name).split('.');
    if (constructor) return (owner: parts.first, member: parts.join('.'));
    if (parts.length == 1 || parts[1].startsWith('<')) {
      return (owner: null, member: parts.first);
    }
    return (owner: parts.first, member: parts[1]);
  }

  Future<Map<String?, String>> _importUris(Set<String> paths) async {
    if (paths.isEmpty) return const {};
    final asked = paths.toList();
    final found = await _orNull(
      'lookupPackageUris',
      () => _service.lookupPackageUris(_isolateId, asked),
    );
    final uris = found?.uris ?? const <String?>[];
    return {
      for (final (index, path) in asked.indexed)
        if (index < uris.length)
          if (uris[index] case final uri?) path: uri,
    };
  }

  /// The line of each of [wanted]: a member of a file, by import URI.
  Future<Map<(String?, ({String? owner, String member})), int>> _lines(
    Set<(String, ({String? owner, String member}))> wanted,
  ) async {
    if (wanted.isEmpty) return const {};
    final owners = <String, Set<String?>>{};
    for (final (uri, member) in wanted) {
      owners.putIfAbsent(uri, () => {}).add(member.owner);
    }
    final lines = <(String?, ({String? owner, String member})), int>{};
    void note(String? owner, List<FuncRef>? functions) {
      for (final function in functions ?? const <FuncRef>[]) {
        final key = (
          function.location?.script?.uri,
          (owner: owner, member: function.name ?? ''),
        );
        if (function.location?.line case final line?
            when wanted.contains(key)) {
          lines[key] = line;
        }
      }
    }

    final isolate = await _orNull(
      'getIsolate',
      () => _service.getIsolate(_isolateId),
    );
    final refs = isolate?.libraries ?? const <LibraryRef>[];
    final libraryIds = await _libraryIds(owners.keys.toSet(), refs);
    // The parts of a library are files of their own, so one library can be
    // asked for the classes of several.
    final wantedOf = <String, Set<String?>>{};
    for (final MapEntry(key: uri, value: id) in libraryIds.entries) {
      wantedOf.putIfAbsent(id, () => {}).addAll(owners[uri]!);
    }
    final libraries = <Library>[];
    await Future.wait([
      for (final MapEntry(key: id, value: names) in wantedOf.entries)
        () async {
          final library = await _object(id);
          if (library is! Library) return;
          libraries.add(library);
          if (names.contains(null)) note(null, library.functions);
          await Future.wait([
            for (final ref in library.classes ?? const <ClassRef>[])
              if (names.contains(ref.name))
                _object(ref.id!).then((object) {
                  if (object is Class) note(ref.name, object.functions);
                }),
          ]);
        }(),
    ]);

    // The members of a mixin are compiled into each class it is mixed into,
    // named `_Page&State&TickerProviderStateMixin`. The compiler keeps one of
    // each kind, in a library of its own.
    final mixins = {
      for (final key in wanted)
        if (!lines.containsKey(key) && key.$2.owner != null) key.$2.owner!,
    };
    if (mixins.isEmpty) return lines;
    for (final ref in refs) {
      if (ref.uri != _mixinLibrary) continue;
      if (await _object(ref.id!) case final Library library) {
        libraries.add(library);
      }
    }
    await Future.wait([
      for (final library in libraries)
        for (final ref in library.classes ?? const <ClassRef>[])
          if (ref.name?.split('&') case [
            _,
            ...,
            final last,
          ] when mixins.contains(last))
            _object(ref.id!).then((object) {
              if (object is Class) note(last, object.functions);
            }),
    ]);
    return lines;
  }

  /// The id of the library that each file of [uris] belongs to.
  Future<Map<String, String>> _libraryIds(
    Set<String> uris,
    List<LibraryRef> libraries,
  ) async {
    final ids = {
      for (final library in libraries)
        if (uris.contains(library.uri)) library.uri!: library.id!,
    };
    // A part, or a patch file of the SDK, is a script of a library that goes
    // by another URI.
    final parts = uris.difference(ids.keys.toSet());
    if (parts.isEmpty) return ids;
    final scripts = await _orNull(
      'getScripts',
      () => _service.getScripts(_isolateId),
    );
    await Future.wait([
      for (final ref in scripts?.scripts ?? const <ScriptRef>[])
        if (parts.contains(ref.uri))
          _object(ref.id!).then((script) {
            final id = script is Script ? script.library?.id : null;
            if (id != null) ids[ref.uri!] = id;
          }),
    ]);
    return ids;
  }

  Future<Obj?> _object(String id) =>
      _orNull('getObject', () => _service.getObject(_isolateId, id));

  /// Null when the app refuses, is lost, or answers with what the client
  /// cannot read: the samples are in hand by now and are kept without what is
  /// missing here.
  Future<T?> _orNull<T>(String method, Future<T> Function() send) async {
    try {
      return await _ask(method, send);
    } on Object {
      _incomplete = true;
      return null;
    }
  }
}
