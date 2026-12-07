import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// TagLib's C property API preserves audio data and fields outside the edit.
final class NativeTags {
  NativeTags._(DynamicLibrary library)
    : _open = library
          .lookupFunction<
            Pointer<Void> Function(Pointer<Utf16>),
            Pointer<Void> Function(Pointer<Utf16>)
          >('taglib_file_new_wchar'),
      _free = library
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('taglib_file_free'),
      _read = library
          .lookupFunction<
            Pointer<Pointer<Utf8>> Function(Pointer<Void>, Pointer<Utf8>),
            Pointer<Pointer<Utf8>> Function(Pointer<Void>, Pointer<Utf8>)
          >('taglib_property_get'),
      _freeValues = library
          .lookupFunction<
            Void Function(Pointer<Pointer<Utf8>>),
            void Function(Pointer<Pointer<Utf8>>)
          >('taglib_property_free'),
      _set = library
          .lookupFunction<
            Void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
            void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
          >('taglib_property_set'),
      _save = library
          .lookupFunction<
            Int Function(Pointer<Void>),
            int Function(Pointer<Void>)
          >('taglib_file_save');

  static final NativeTags? instance = _load();

  static NativeTags? _load() {
    if (!Platform.isWindows) return null;
    try {
      final directory =
          Platform.environment['FAIXALIVRE_TAGLIB_TEST_DIR'] ??
          p.dirname(Platform.resolvedExecutable);
      return NativeTags._(DynamicLibrary.open(p.join(directory, 'tag_c.dll')));
    } on ArgumentError {
      return null;
    }
  }

  final Pointer<Void> Function(Pointer<Utf16>) _open;
  final void Function(Pointer<Void>) _free;
  final Pointer<Pointer<Utf8>> Function(Pointer<Void>, Pointer<Utf8>) _read;
  final void Function(Pointer<Pointer<Utf8>>) _freeValues;
  final void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>) _set;
  final int Function(Pointer<Void>) _save;

  T _withFile<T>(String path, T Function(Pointer<Void>, Arena) action) =>
      using((arena) {
        final file = _open(path.toNativeUtf16(allocator: arena));
        if (file == nullptr) {
          throw FormatException('Cannot open audio tags', path);
        }
        try {
          return action(file, arena);
        } finally {
          _free(file);
        }
      });

  Map<String, List<String>> read(String path, Iterable<String> keys) =>
      _withFile(path, (file, arena) {
        final result = <String, List<String>>{};
        for (final key in keys) {
          final values = _read(file, key.toNativeUtf8(allocator: arena));
          if (values == nullptr) continue;
          try {
            result[key] = [
              for (var i = 0; values[i] != nullptr; i++)
                values[i].toDartString(),
            ];
          } finally {
            _freeValues(values);
          }
        }
        return result;
      });

  void write(String path, Map<String, String> changes) =>
      _withFile(path, (file, arena) {
        for (final MapEntry(:key, :value) in changes.entries) {
          _set(
            file,
            key.toNativeUtf8(allocator: arena),
            value.isEmpty ? nullptr : value.toNativeUtf8(allocator: arena),
          );
        }
        if (_save(file) == 0) {
          throw FileSystemException('Could not save audio tags', path);
        }
      });
}
