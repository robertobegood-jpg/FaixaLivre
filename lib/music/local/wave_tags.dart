import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Rewrites just the selected RIFF INFO fields and copies every other chunk
/// byte for byte. The INFO reader interprets text as ISO-8859-1.
void writeWaveTags(File input, File output, Map<String, String?> fields) {
  final source = input.openSync();
  try {
    final target = output.openSync(mode: FileMode.write);
    try {
      final header = _read(source, 12);
      final end = source.lengthSync();
      if (!_matches(header, 0, 'RIFF') ||
          !_matches(header, 8, 'WAVE') ||
          _size(header, 4) != end - 8) {
        throw const FormatException('Unsupported WAV header');
      }
      target.writeFromSync(header);
      final updates = {
        for (final entry in fields.entries)
          if (entry.value != null) entry.key: entry.value!,
      };
      while (source.positionSync() < end) {
        final header = _read(source, 8);
        final start = source.positionSync();
        final size = _size(header, 4);
        final padded = size + (size & 1);
        if (padded > end - start) {
          throw const FormatException('Invalid WAV chunk size');
        }
        if (_matches(header, 0, 'LIST') &&
            size >= 4 &&
            _matches(_read(source, 4), 0, 'INFO')) {
          final remaining = _stripFields(
            _read(source, size - 4),
            updates.keys.toSet(),
          );
          _writeInfo(target, remaining);
          source.setPositionSync(start + padded);
        } else {
          source.setPositionSync(start);
          target.writeFromSync(header);
          var remaining = padded;
          while (remaining > 0) {
            final count = remaining > 65536 ? 65536 : remaining;
            target.writeFromSync(_read(source, count));
            remaining -= count;
          }
        }
      }
      final info = BytesBuilder();
      for (final entry in updates.entries) {
        final value = [...latin1.encode(entry.value), 0];
        info
          ..add(ascii.encode(entry.key))
          ..add(_encodedSize(value.length))
          ..add(value);
        if (value.length.isOdd) info.addByte(0);
      }
      _writeInfo(target, info.takeBytes());
      final size = target.positionSync() - 8;
      if (size > 0xffffffff) {
        throw const FormatException('WAV exceeds RIFF size limit');
      }
      target
        ..setPositionSync(4)
        ..writeFromSync(_encodedSize(size));
    } finally {
      target.closeSync();
    }
  } finally {
    source.closeSync();
  }
}

Uint8List _stripFields(Uint8List bytes, Set<String> keys) {
  final remaining = BytesBuilder();
  var offset = 0;
  while (offset < bytes.length) {
    if (offset + 8 > bytes.length) {
      throw const FormatException('Invalid WAV INFO chunk');
    }
    final size = _size(bytes, offset + 4);
    final next = offset + 8 + size + (size & 1);
    if (next > bytes.length) {
      throw const FormatException('Invalid WAV INFO field size');
    }
    final key = String.fromCharCodes(bytes, offset, offset + 4);
    if (!keys.contains(key)) {
      remaining.add(Uint8List.sublistView(bytes, offset, next));
    }
    offset = next;
  }
  return remaining.takeBytes();
}

void _writeInfo(RandomAccessFile file, Uint8List bytes) {
  if (bytes.isEmpty) return;
  file
    ..writeFromSync(ascii.encode('LIST'))
    ..writeFromSync(_encodedSize(bytes.length + 4))
    ..writeFromSync(ascii.encode('INFO'))
    ..writeFromSync(bytes);
}

Uint8List _read(RandomAccessFile file, int count) {
  final bytes = file.readSync(count);
  if (bytes.length != count) throw const FormatException('Truncated WAV file');
  return bytes;
}

bool _matches(Uint8List bytes, int offset, String text) =>
    String.fromCharCodes(bytes, offset, offset + text.length) == text;

int _size(Uint8List bytes, int offset) =>
    ByteData.sublistView(bytes).getUint32(offset, Endian.little);

Uint8List _encodedSize(int size) =>
    (ByteData(4)..setUint32(0, size, Endian.little)).buffer.asUint8List();
