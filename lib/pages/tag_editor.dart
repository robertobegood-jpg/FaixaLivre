import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../l10n/l10n.dart';
import '../music/local/musicbrainz_tags.dart';
import '../music/local/metadata.dart';
import '../music/local/tag_editor.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'common.dart';

void openTagEditor(
  BuildContext context,
  List<String> paths, {
  bool searchLyrics = false,
}) {
  if (!context.mounted || paths.isEmpty) return;
  final app = context.appRead;
  showDialogCard(
    context,
    title: context.l10n.tagEdit,
    width: 570,
    body: (close) => _TagEditor(
      app: app,
      paths: paths,
      close: close,
      searchLyrics: searchLyrics,
    ),
  );
}

class _TagEditor extends StatefulWidget {
  const _TagEditor({
    required this.app,
    required this.paths,
    required this.close,
    required this.searchLyrics,
  });

  final AppState app;
  final List<String> paths;
  final VoidCallback close;
  final bool searchLyrics;

  @override
  State<_TagEditor> createState() => _TagEditorState();
}

class _TagEditorState extends State<_TagEditor> {
  final _inputs = {
    for (final field in AudioTagField.values) field: TextEditingController(),
  };
  final _focus = {for (final field in AudioTagField.values) field: FocusNode()};
  List<TagFile> _files = const [];
  List<String> _failed = const [];
  List<TagEdit>? _preview;
  List<LyricEdit>? _lyricPreview;
  List<String> _noMatch = const [];
  List<String> _onlineFailed = const [];
  OnlineTrackLookup? _lookup;
  int _searched = 0;
  final _excluded = <String>{};
  final _expanded = <String>{};
  List<AudioTagField> _fields = const [];
  bool get _canEditTags => _fields.isNotEmpty;
  bool _busy = true;
  int? _saved;

  bool get _single => widget.paths.length == 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final result = await readTagFiles(widget.paths);
    if (!mounted) return;
    setState(() {
      _files = result.files;
      final available = {
        for (final file in _files) ...editableTagFields(file.path),
      };
      _fields = AudioTagField.values.where(available.contains).toList();
      _failed = result.failed;
      _busy = false;
      if (_single && _files.isNotEmpty) {
        for (final field in _fields) {
          _inputs[field]!.text = _files.single.valueOf(field);
        }
      }
    });
    if (widget.searchLyrics && _files.isNotEmpty) {
      await _search(lyrics: true);
    }
  }

  @override
  void dispose() {
    _lookup?.close();
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _prepare({required bool automatic}) {
    final manual = <AudioTagField, String>{};
    if (!automatic) {
      for (final field in _fields) {
        final value = _inputs[field]!.text.trim();
        final previous = _single ? _files.single.valueOf(field) : '';
        if (value != previous) manual[field] = value;
      }
    }
    setState(() {
      _preview = [
        for (final file in _files)
          if (supportsTagEditing(file.path))
            ?planTagEdit(
              file,
              automatic
                  ? suggestTags(file)
                  : (title: null, artist: null, album: null),
              fields: manual,
            ),
      ];
    });
  }

  void _clearPreview() {
    _preview = null;
    _lyricPreview = null;
    _noMatch = const [];
    _onlineFailed = const [];
    _excluded.clear();
    _expanded.clear();
  }

  Future<void> _search({required bool lyrics}) async {
    final lookup = OnlineTrackLookup();
    final changes = <TagEdit>[];
    final lyricsFound = <LyricEdit>[];
    final noMatch = <String>[];
    setState(() {
      _clearPreview();
      _lookup = lookup;
      _searched = 0;
    });
    final failed = <String>[];
    try {
      for (final file in _files) {
        if (!lyrics && !supportsTagEditing(file.path)) continue;
        final (fileArtist, fileTitle) = tagsFromFilename(
          p.basenameWithoutExtension(file.path),
        );
        String value(AudioTagField field) => _single && _fields.contains(field)
            ? _inputs[field]!.text
            : file.valueOf(field);
        final query = (
          title: cleanTag(value(AudioTagField.title)) ?? fileTitle,
          artist: cleanTag(value(AudioTagField.artist)) ?? fileArtist,
          album: value(AudioTagField.album).trim(),
        );
        try {
          if (lyrics) {
            final hit = await lookup.lookupLyrics(
              query,
              durationMs: file.durationMs,
            );
            if (hit == null) {
              noMatch.add(file.path);
            } else {
              lyricsFound.add((file: file, lyrics: hit));
            }
          } else {
            final hit = await lookup.lookup(query, durationMs: file.durationMs);
            if (hit == null) {
              noMatch.add(file.path);
            } else {
              final edit = planTagEdit(
                file,
                (title: hit.title, artist: hit.artist, album: hit.album),
                fields: {AudioTagField.albumArtist: ?hit.albumArtist},
              );
              if (edit != null) changes.add(edit);
            }
          }
        } catch (_) {
          failed.add(file.path);
        }
        if (!mounted || !identical(_lookup, lookup)) return;
        setState(() => _searched++);
      }
    } finally {
      lookup.close();
    }
    if (!mounted || !identical(_lookup, lookup)) return;
    setState(() {
      _lookup = null;
      _onlineFailed = failed;
      _noMatch = noMatch;
      if (lyrics) {
        _lyricPreview = lyricsFound;
      } else {
        _preview = changes;
      }
    });
  }

  Future<void> _save() async {
    final changes = [
      for (final edit in _preview ?? const <TagEdit>[])
        if (!_excluded.contains(edit.file.path)) edit,
    ];
    final lyrics = [
      for (final edit in _lyricPreview ?? const <LyricEdit>[])
        if (!_excluded.contains(edit.file.path)) edit,
    ];
    setState(() => _busy = true);
    try {
      final result = lyrics.isEmpty
          ? await widget.app.saveLocalTags(changes)
          : await widget.app.saveLocalLyrics(lyrics);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _saved = result.saved;
        _failed = [..._failed, ...result.failed];
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _saved = 0;
        _failed = [
          ..._failed,
          for (final change in changes) change.file.path,
          for (final edit in lyrics) edit.file.path,
        ];
      });
    }
  }

  Widget _previewRow(TagEdit edit, Map<AudioTagField, String> labels) {
    final (:file, :changes) = edit;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _rowHeader(file),
          for (final MapEntry(:key, :value) in changes.entries)
            tx(
              '${labels[key]}  \u2192  ${value.isEmpty ? '\u2014' : value}',
              13,
              c: P.muted,
            ),
        ],
      ),
    );
  }

  Widget _rowHeader(TagFile file) {
    final selected = !_excluded.contains(file.path);
    return Row(
      children: [
        Expanded(child: tx(p.basename(file.path), 14, w: w600)),
        IconBtn(
          selected ? 'check-circle' : 'plus-circle',
          tip: selected ? context.l10n.actionCancel : context.l10n.actionApply,
          onTap: () => setState(() {
            if (!_excluded.add(file.path)) _excluded.remove(file.path);
          }),
        ),
      ],
    );
  }

  Widget _lyricRow(LyricEdit edit) {
    final path = edit.file.path;
    final expanded = _single || _expanded.contains(path);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _rowHeader(edit.file),
          if (!_single)
            SoftPill(
              label: expanded
                  ? context.l10n.actionClose
                  : context.l10n.tagPreview,
              onTap: () => setState(() {
                if (!_expanded.add(path)) _expanded.remove(path);
              }),
            ),
          if (expanded)
            CjkText(
              edit.lyrics.text,
              style: ts(13, w: w500, c: P.muted, h: 1.45),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final labels = {
      AudioTagField.title: l.playlistColTitle,
      AudioTagField.artist: l.tagArtist,
      AudioTagField.album: l.playlistColAlbum,
      AudioTagField.albumArtist: l.tagAlbumArtist,
      AudioTagField.genre: l.tagGenre,
      AudioTagField.date: l.tagDate,
      AudioTagField.track: l.tagTrackNumber,
      AudioTagField.disc: l.tagDiscNumber,
      AudioTagField.composer: l.tagComposer,
      AudioTagField.comment: l.tagComment,
      AudioTagField.bpm: l.tagBpm,
      AudioTagField.isrc: l.tagIsrc,
    };
    final preview = _preview;
    final lyrics = _lyricPreview;
    final reviewing = preview != null || lyrics != null;
    final count = (preview?.length ?? lyrics?.length ?? 0) - _excluded.length;
    final saved = _saved;
    if (_busy) return tx(l.stateLoading, 14, c: P.muted);
    if (_lookup != null) {
      return Wrap(
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          tx(l.stateLoading, 14, c: P.muted),
          if (_searched > 0) tx(l.countSongs(_searched), 13, c: P.muted),
          SoftPill(
            label: l.actionCancel,
            onTap: () => setState(() {
              _lookup?.close();
              _lookup = null;
            }),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: CustomScrollView(
            shrinkWrap: true,
            slivers: [
              if (_failed.isNotEmpty) ...[
                SliverToBoxAdapter(child: tx(l.tagErrors, 14, w: w600)),
                SliverList.builder(
                  itemCount: _failed.length,
                  itemBuilder: (_, index) => tx(_failed[index], 12, c: P.muted),
                ),
              ],
              if (reviewing && saved == null) ...[
                if (_onlineFailed.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: tx(
                      _onlineFailed.length == _searched
                          ? l.tagOnlineFailed
                          : l.tagErrors,
                      14,
                      c: P.muted,
                    ),
                  ),
                  SliverList.builder(
                    itemCount: _onlineFailed.length,
                    itemBuilder: (_, index) =>
                        tx(p.basename(_onlineFailed[index]), 12, c: P.muted),
                  ),
                ],
                if (_noMatch.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: tx(l.tagOnlineNoMatch, 14, w: w600),
                  ),
                  SliverList.builder(
                    itemCount: _noMatch.length,
                    itemBuilder: (_, index) =>
                        tx(p.basename(_noMatch[index]), 12, c: P.muted),
                  ),
                ],
                SliverToBoxAdapter(
                  child: tx(
                    count == 0 ? l.tagNoChanges : l.countSongs(count),
                    14,
                    c: P.muted,
                  ),
                ),
              ],
              if (saved != null)
                SliverToBoxAdapter(child: tx(l.countSongs(saved), 14))
              else if (_files.isNotEmpty && !reviewing)
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      tx(
                        _single
                            ? p.basename(_files.single.path)
                            : l.countSongs(_files.length),
                        14,
                        c: P.muted,
                      ),
                      if (!_single) tx(l.tagKeepEmpty, 13, c: P.muted),
                      for (final field in _fields) ...[
                        const SizedBox(height: 12),
                        tx(labels[field]!, 13, w: w600),
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: squircle(8, color: P.surface),
                          child: InputBox(
                            controller: _inputs[field]!,
                            focusNode: _focus[field]!,
                            placeholder: labels[field]!,
                          ),
                        ),
                      ],
                    ],
                  ),
                )
              else if (preview != null)
                SliverList.builder(
                  itemCount: preview.length,
                  itemBuilder: (_, index) =>
                      _previewRow(preview[index], labels),
                )
              else if (lyrics != null)
                SliverList.builder(
                  itemCount: lyrics.length,
                  itemBuilder: (_, index) => _lyricRow(lyrics[index]),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (saved != null || _files.isEmpty)
              SoftPill(label: l.actionClose, onTap: widget.close)
            else if (reviewing) ...[
              SoftPill(
                label: l.actionBack,
                onTap: () => setState(_clearPreview),
              ),
              if (count > 0) SoftPill(label: l.actionSave, onTap: _save),
            ] else ...[
              if (_canEditTags)
                SoftPill(
                  label: l.tagSearchOnline,
                  onTap: () => _search(lyrics: false),
                ),
              SoftPill(
                label: l.tagSearchLyrics,
                onTap: () => _search(lyrics: true),
              ),
              if (_canEditTags) ...[
                SoftPill(
                  label: l.tagFromFilename,
                  onTap: () => _prepare(automatic: true),
                ),
                SoftPill(
                  label: l.tagPreview,
                  onTap: () => _prepare(automatic: false),
                ),
              ],
            ],
          ],
        ),
      ],
    );
  }
}
