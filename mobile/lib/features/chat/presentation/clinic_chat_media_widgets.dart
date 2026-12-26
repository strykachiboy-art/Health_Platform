import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'communication_workspace_layout.dart';
import 'package:flutter/foundation.dart' as platform show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:just_audio/just_audio.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

import 'package:clinic_system_pro/features/chat/data/clinic_chat_media_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';

import '../data/chat_f_scoped_client.dart';
import 'chat_f_memory_camera.dart';
import 'chat_f_screen_protection.dart';
import 'communication_panels.dart';
import 'win09_docx_preview.dart';

const bool clinicChatMediaBuildEnabled = bool.fromEnvironment(
  'CLINIC_CHAT_MEDIA_ENABLED',
  defaultValue: false,
);

class ClinicChatMediaComposer extends StatefulWidget {
  const ClinicChatMediaComposer({
    super.key,
    required this.source,
    required this.conversationId,
    required this.enabled,
    required this.onConfirmed,
    required this.onOutcomeUnconfirmed,
  });

  final ClinicChatMediaRemoteDataSource source;
  final int conversationId;
  final bool enabled;
  final VoidCallback onConfirmed;
  final VoidCallback onOutcomeUnconfirmed;

  @override
  State<ClinicChatMediaComposer> createState() =>
      _ClinicChatMediaComposerState();
}

class _ClinicChatMediaComposerState extends State<ClinicChatMediaComposer>
    with WidgetsBindingObserver {
  ClinicChatMediaSelection? _selection;
  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _chunks;
  Timer? _recordLimit;
  BytesBuilder _recording = BytesBuilder(copy: true);
  bool _busy = false;
  bool _recordingNow = false;
  bool _locked = false;
  String? _notice;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.source.read.sessionNavigationGuard.addListener(_onSessionChanged);
  }

  @override
  void didUpdateWidget(covariant ClinicChatMediaComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.source.read.sessionNavigationGuard,
      widget.source.read.sessionNavigationGuard,
    )) {
      oldWidget.source.read.sessionNavigationGuard.removeListener(
        _onSessionChanged,
      );
      widget.source.read.sessionNavigationGuard.addListener(_onSessionChanged);
      _clear();
    }
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.conversationId != widget.conversationId ||
        oldWidget.enabled != widget.enabled) {
      _clear();
    }
  }

  void _wipe(Uint8List? bytes) {
    bytes?.fillRange(0, bytes.length, 0);
  }

  void _clear() {
    _generation++;
    _recordLimit?.cancel();
    _recordLimit = null;
    unawaited(_recorder?.cancel());
    unawaited(_chunks?.cancel());
    _chunks = null;
    _recordingNow = false;
    _wipe(_selection?.bytes);
    _selection = null;
    _wipe(_recording.takeBytes());
    _recording = BytesBuilder(copy: true);
    _notice = null;
    _busy = false;
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(_clear);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached)) {
      setState(_clear);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.source.read.sessionNavigationGuard.removeListener(_onSessionChanged);
    _clear();
    final recorder = _recorder;
    if (recorder != null) unawaited(recorder.dispose());
    super.dispose();
  }

  bool get _canUse =>
      mounted &&
      widget.enabled &&
      !_busy &&
      !_locked &&
      widget.source.read.sessionNavigationGuard.canAccessProtectedRoutes &&
      !widget.source.outcomeUnconfirmed;

  void _select(ClinicChatMediaSelection item, int generation) {
    if (!mounted || generation != _generation || !_canUse) {
      _wipe(item.bytes);
      return;
    }
    try {
      ClinicChatMediaRemoteDataSource.validate(item);
      setState(() {
        _wipe(_selection?.bytes);
        _selection = item;
        _notice = null;
      });
    } on Object {
      _wipe(item.bytes);
      setState(() => _notice = 'Unsupported or oversized media.');
    }
  }

  Future<void> _capture() async {
    if (!_canUse ||
        !chatFStaged ||
        !ChatFScreenProtection.supportsStill ||
        _recordingNow) {
      return;
    }
    final generation = _generation;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final saved = await widget.source.capturePhoto(
        conversationId: widget.conversationId,
        protected: ChatFScreenProtection.verified,
        takeFrame: (revision) async {
          if (!mounted || generation != _generation) return null;
          return Navigator.of(context).push<Uint8List>(
            MaterialPageRoute<Uint8List>(
              builder: (_) => ChatFMemoryCamera(
                guard: widget.source.read.sessionNavigationGuard,
                revision: revision,
              ),
            ),
          );
        },
      );
      if (mounted && generation == _generation) {
        setState(
          () => _notice = saved == null
              ? 'Capture cancelled.'
              : 'Photo confirmed in clinic-private storage.',
        );
        if (saved != null) widget.onConfirmed();
      }
    } on ClinicChatMediaOutcomeUnconfirmed {
      if (mounted && generation == _generation) {
        setState(() {
          _locked = true;
          _notice = 'Capture outcome unconfirmed. Do not resend.';
        });
        widget.onOutcomeUnconfirmed();
      }
    } on Object {
      if (mounted && generation == _generation) {
        setState(() => _notice = 'Protected capture rejected or unavailable.');
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<bool> _configured(String kind, int generation) async {
    try {
      final caps = await widget.source.capabilities(widget.conversationId);
      if (!mounted || generation != _generation || !widget.enabled) return false;
      if (kind == 'image' ? caps.gallery : kind == 'audio' ? caps.voice : caps.document) return true;
      setState(() => _notice = kind == 'image'
          ? 'Image import is not authorized for this conversation.'
          : kind == 'audio'
          ? 'Voice notes are not enabled for this conversation.'
          : 'Documents are not enabled for this conversation.');
    } on ApiException catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _notice = 'Media capability check failed (HTTP ${error.statusCode ?? "unknown"}).');
      }
    } on Object {
      if (mounted && generation == _generation) {
        setState(() => _notice = 'Media configuration could not be verified.');
      }
    }
    return false;
  }

  Future<void> _gallery() async {
    if (!_canUse || !widget.source.imageImportEnabled || _recordingNow) return;
    final generation = _generation;
    setState(() { _busy = true; _notice = null; });
    Uint8List? bytes;
    try {
      if (!await _configured('image', generation) ||
          !await ChatFScreenProtection.verified() || !mounted || generation != _generation) {
        return;
      }
      final file = await FilePicker.pickFile(type: FileType.custom,
          allowedExtensions: ['jpg','jpeg','png']);
      if (file == null || !mounted || generation != _generation) return;
      final length = await file.length();
      if (!mounted || generation != _generation) return;
      if (length == null || length <= 0 || length > 8 * 1024 * 1024) {
        setState(() => _notice = 'Choose a JPEG or PNG up to 8 MB.');
        return;
      }
      final name = file.name.toLowerCase();
      final mime = name.endsWith('.png') ? 'image/png' :
          (name.endsWith('.jpg') || name.endsWith('.jpeg') ? 'image/jpeg' : null);
      if (mime == null) return;
      bytes = await file.readAsBytes();
      if (!mounted || generation != _generation || !await ChatFScreenProtection.verified() ||
          !mounted || generation != _generation) {
        return;
      }
      final selected = bytes;
      bytes = null;
      setState(() => _busy = false);
      _select(ClinicChatMediaSelection(kind:'image',name:'clinical-image.${mime == 'image/png' ? 'png' : 'jpg'}',mime:mime,bytes:selected),generation);
    } on Object {
      if (mounted && generation == _generation) setState(() => _notice = 'Protected image selection unavailable.');
    } finally {
      _wipe(bytes);
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _document() async {
    if (!_canUse) return;
    final generation = _generation;
    setState(() { _busy = true; _notice = null; });
    try {
      if (!await _configured('document', generation)) return;
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'docx'],
      );
      if (file == null || !mounted || generation != _generation) return;
      final int? length = await file.length();
      if (!mounted || generation != _generation) return;
      if (length == null || length <= 0 || length > 25 * 1024 * 1024) {
        setState(() => _notice = 'Document exceeds the supported size limit.');
        return;
      }
      final data = await file.readAsBytes();
      if (!mounted || generation != _generation) { _wipe(data); return; }
      setState(() => _busy = false);
      final lower = file.name.toLowerCase();
      final mime = lower.endsWith('.pdf')
          ? 'application/pdf'
          : lower.endsWith('.docx')
          ? 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
          : null;
      if (mime == null) {
        _wipe(data);
        return;
      }
      _select(
        ClinicChatMediaSelection(
          kind: 'document',
          name: file.name,
          mime: mime,
          bytes: data,
        ),
        generation,
      );
    } on Object {
      if (mounted && generation == _generation) {
        setState(() => _notice = 'Document selection unavailable.');
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _startRecording() async {
    if (!_canUse || _selection != null || _recordingNow) return;
    final generation = _generation;
    bool current() => mounted && generation == _generation &&
        widget.enabled && widget.source.read.sessionNavigationGuard.canAccessProtectedRoutes;
    setState(() { _busy = true; _notice = 'Opening microphone…'; });
    AudioRecorder? recorder;
    try {
      if (!await _configured('audio', generation) || !current()) return;
      recorder = _recorder ??= AudioRecorder();
      if (!await recorder.hasPermission()) {
        if (current()) setState(() => _notice = 'Microphone permission denied.');
        return;
      }
      if (!current()) return;
      _wipe(_recording.takeBytes());
      _recording = BytesBuilder(copy: true);
      final chunks = await recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1,
      ));
      if (!current()) { await recorder.cancel(); return; }
      setState(() { _recordingNow = true; _notice = null; });
      _chunks = chunks.listen((part) {
        if (!current() || !_recordingNow) return;
        if (_recording.length + part.length > 4800000) {
          unawaited(_stopRecording());
          return;
        }
        _recording.add(part);
      }, onError: (Object error) {
        if (current()) {
          setState(() {
            _clear();
            _notice = 'Microphone stream interrupted. Record again.';
          });
        }
      });
      _recordLimit = Timer(const Duration(seconds: 150), () {
        if (current()) unawaited(_stopRecording());
      });
    } on Object {
      if (recorder != null) {
        try { await recorder.cancel(); } on Object { /* no content logged */ }
      }
      if (current()) setState(() { _recordingNow = false; _notice = 'Voice recorder unavailable.'; });
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  static Uint8List _wave(Uint8List pcm) {
    final header = ByteData(44);
    void four(int offset, String text) {
      for (var i = 0; i < 4; i++) {
        header.setUint8(offset + i, text.codeUnitAt(i));
      }
    }

    four(0, 'RIFF');
    header.setUint32(4, 36 + pcm.length, Endian.little);
    four(8, 'WAVE');
    four(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, 16000, Endian.little);
    header.setUint32(28, 32000, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    four(36, 'data');
    header.setUint32(40, pcm.length, Endian.little);
    final wav = Uint8List(44 + pcm.length);
    wav.setRange(0, 44, header.buffer.asUint8List());
    wav.setRange(44, wav.length, pcm);
    return wav;
  }

  Future<void> _stopRecording() async {
    if (!_recordingNow) return;
    final generation = _generation;
    _recordLimit?.cancel();
    _recordLimit = null;
    setState(() { _recordingNow = false; _busy = true; });
    try {
      await _recorder?.stop();
      await _chunks?.cancel();
      _chunks = null;
      if (!mounted || generation != _generation) return;
      final raw = _recording.takeBytes();
      _recording = BytesBuilder(copy: true);
      setState(() => _busy = false);
      if (raw.length < 3200 || raw.length > 4800000 || raw.length.isOdd) {
        _wipe(raw);
        if (mounted) {
          setState(() => _notice = 'Recording length not supported.');
        }
        return;
      }
      final wav = _wave(raw);
      _wipe(raw);
      _select(
        ClinicChatMediaSelection(
          kind: 'audio',
          name: 'clinical-voice.wav',
          mime: 'audio/wav',
          bytes: wav,
        ),
        generation,
      );
    } on Object {
      if (mounted && generation == _generation) {
        setState(() { _busy = false; _notice = 'Recording could not be completed.'; });
      }
    }
  }

  Future<void> _send() async {
    final item = _selection;
    if (!_canUse || item == null) return;
    final generation = _generation;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (!await _configured(item.kind, generation) ||
          (item.kind == 'image' && !await ChatFScreenProtection.verified()) ||
          !mounted || generation != _generation) {
        if (mounted && generation == _generation) setState(() => _busy = false);
        return;
      }
      await widget.source.upload(
        conversationId: widget.conversationId,
        selection: item,
        requestId: Uuid().v4(),
      );
      if (mounted && generation == _generation) {
        setState(() {
          _wipe(item.bytes);
          _selection = null;
          _busy = false;
          _notice = 'Media confirmed by server.';
        });
        widget.onConfirmed();
      }
    } on ClinicChatMediaOutcomeUnconfirmed {
      if (mounted && generation == _generation) {
        setState(() {
          _locked = true;
          _busy = false;
          _notice = 'Upload outcome unconfirmed. Do not resend.';
        });
        widget.onOutcomeUnconfirmed();
      }
    } on ApiException catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _busy = false;
          _notice = switch (error.statusCode) {
            401 => 'Session expired. Sign in again before sending.',
            403 || 404 => 'Attachment access or clinic policy denied this upload.',
            413 => 'Attachment exceeds the server size limit.',
            409 => error.serverMessage == 'Clinic private media allocation exhausted'
                ? 'Private-media allocation exhausted. Ask your clinic administrator to review capacity.'
                : 'Upload conflict or storage reconciliation required. Refresh before sending.',
            422 || 400 => error.serverMessage ?? 'The server rejected this file or its media validation (HTTP ${error.statusCode}).',
            429 => 'Server rate limit reached. Wait before sending again.',
            _ => 'Upload rejected (HTTP ${error.statusCode ?? "unknown"}).',
          };
        });
      }
    } on Object {
      if (mounted && generation == _generation) {
        setState(() {
          _busy = false;
          _notice = 'Media unavailable. Check the verified session and connection.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selection;
    return CommunicationPanel(padding: const EdgeInsets.all(8), child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Private attachments', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: communicationWorkspaceStaged ? FontWeight.w600 : null)),
        Wrap(
          spacing: 8,
          children: [
            IconButton(
              key: const ValueKey('chat-f-camera'),
              tooltip: ChatFScreenProtection.supportsStill
                  ? 'Capture clinical photo'
                  : 'Protected camera not supported on this device',
              onPressed:
                  _canUse &&
                      !_recordingNow &&
                      _selection == null &&
                      chatFStaged &&
                      ChatFScreenProtection.supportsStill
                  ? _capture
                  : null,
              icon: const Icon(Icons.photo_camera_outlined),
            ),
            IconButton(
              key: const ValueKey('chat-f-gallery'),
              tooltip: widget.source.imageImportEnabled
                  ? 'Import authorized staff image (JPEG or PNG)'
                  : 'Gallery image import disabled by protected capture policy',
              onPressed: _canUse && !_recordingNow && widget.source.imageImportEnabled
                  ? _gallery : null,
              icon: const Icon(Icons.photo_library_outlined),
            ),
            IconButton(
              key: const ValueKey('chat-f-document'),
              tooltip: 'Select PDF or DOCX document',
              onPressed: _canUse && !_recordingNow ? _document : null,
              icon: const Icon(Icons.attach_file),
            ),
            IconButton(
              key: const ValueKey('chat-f-record'),
              tooltip: _recordingNow ? 'Stop recording' : 'Record voice note',
              onPressed: _canUse && selected == null
                  ? (_recordingNow ? _stopRecording : _startRecording)
                  : null,
              icon: Icon(
                _recordingNow ? Icons.stop_circle_outlined : Icons.mic_none,
              ),
            ),
          ],
        ),
        if (_recordingNow)
          const Text('Recording voice note · maximum 150 seconds'),
        if (selected != null) ...[
          Text(
            '${selected.name} · ${(selected.bytes.length / 1024).toStringAsFixed(0)} KB',
            key: const ValueKey('chat-f-selection'),
          ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton(
                key: const ValueKey('chat-f-cancel'),
                onPressed: _canUse
                    ? () => setState(() {
                        _wipe(_selection?.bytes);
                        _selection = null;
                      })
                    : null,
                child: const Text('Remove'),
              ),
              FilledButton(
                key: const ValueKey('chat-f-upload'),
                onPressed: _canUse ? _send : null,
                child: const Text('Send attachment'),
              ),
            ],
          ),
        ],
        if (_busy) const LinearProgressIndicator(),
        if (_notice != null)
          Text(_notice!, key: const ValueKey('chat-f-media-status')),
      ],
    ));
  }
}

// ignore: experimental_member_use
class _MemoryAudioSource extends StreamAudioSource {
  _MemoryAudioSource(this.bytes, this.mime);
  final Uint8List bytes;
  final String mime;

  @override
  // ignore: experimental_member_use
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final begin = (start ?? 0).clamp(0, bytes.length).toInt();
    final finish = (end ?? bytes.length).clamp(begin, bytes.length).toInt();
    // ignore: experimental_member_use
    return StreamAudioResponse(
      sourceLength: bytes.length,
      contentLength: finish - begin,
      offset: begin,
      stream: Stream.value(bytes.sublist(begin, finish)),
      contentType: mime,
    );
  }
}

class ClinicChatMediaAttachmentTile extends StatefulWidget {
  const ClinicChatMediaAttachmentTile({
    super.key,
    required this.source,
    required this.message,
    required this.attachment,
  });
  final ClinicChatMediaRemoteDataSource source;
  final ClinicChatMessage message;
  final ClinicChatAttachment attachment;

  @override
  State<ClinicChatMediaAttachmentTile> createState() =>
      _ClinicChatMediaAttachmentTileState();
}

class _ClinicChatMediaAttachmentTileState
    extends State<ClinicChatMediaAttachmentTile>
    with WidgetsBindingObserver {
  AudioPlayer? _player;
  Uint8List? _bytes;
  Uint8List? _pdfPage;
  String? _docxText;
  int _pdfIndex = 0;
  bool _nativeVoice = false;
  static const _voiceChannel = MethodChannel('clinic_system_pro/protected_media');

  bool get _windows => platform.defaultTargetPlatform == platform.TargetPlatform.windows;

  Future<void> _stopVoice() async {
    if (_nativeVoice) {
      _nativeVoice = false;
      try { await _voiceChannel.invokeMethod<bool>('stopWav'); }
      on Object { /* native destruction also stops playback */ }
    }
    final player = _player;
    if (player != null) {
      try { await player.stop(); } on Object { /* no private content logged */ }
    }
  }

  void _wipePdfPage() {
    final page = _pdfPage;
    _pdfPage = null;
    if (page != null) {
      unawaited(MemoryImage(page).evict());
      page.fillRange(0, page.length, 0);
    }
  }

  Future<void> _renderPdfPage(int index, int generation) async {
    final document = _bytes;
    if (document == null || index < 0 || index > 199 ||
        !await ChatFScreenProtection.verified() || !mounted || generation != _generation) {
      throw StateError('Protected PDF unavailable.');
    }
    // Render only one bounded page at a time; never open an external viewer.
    final raster = await Printing.raster(document, pages: [index], dpi: 72)
        .first.timeout(const Duration(seconds: 15));
    if (raster.width < 1 || raster.height < 1 || raster.width * raster.height > 4000000) {
      throw const FormatException('PDF page exceeds preview limit.');
    }
    final png = await raster.toPng();
    final protected = await ChatFScreenProtection.verified();
    if (!mounted || generation != _generation || !protected) {
      png.fillRange(0, png.length, 0);
      if (mounted && generation == _generation) setState(_clear);
      return;
    }
    _wipePdfPage();
    _pdfPage = png;
    _pdfIndex = index;
    _notice = 'Protected PDF · page ${index + 1}';
  }

  Future<void> _navigatePdf(int index) async {
    if (_busy || _bytes == null) return;
    final generation = _generation;
    setState(() => _busy = true);
    try {
      await _renderPdfPage(index, generation);
    } on Object {
      if (mounted && generation == _generation) {
        final protected = await ChatFScreenProtection.verified();
        if (mounted && generation == _generation) {
          if (!protected) { setState(_clear); } else { _notice = 'Page unavailable or end of document.'; }
        }
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }
  bool _busy = false;
  String? _notice;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.source.read.sessionNavigationGuard.addListener(_onSessionChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) setState(_clear);
  }

  void _clear() {
    _generation++;
    unawaited(_stopVoice());
    _wipePdfPage();
    _docxText = null;
    unawaited(_player?.dispose());
    _player = null;
    final oldBytes = _bytes;
    if (oldBytes != null) {
      unawaited(MemoryImage(oldBytes).evict());
      oldBytes.fillRange(0, oldBytes.length, 0);
    }
    _bytes = null;
    _notice = null;
    _busy = false;
  }

  void _onSessionChanged() {
    if (mounted) setState(_clear);
  }

  @override
  void didUpdateWidget(covariant ClinicChatMediaAttachmentTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.source.read.sessionNavigationGuard,
      widget.source.read.sessionNavigationGuard,
    )) {
      oldWidget.source.read.sessionNavigationGuard.removeListener(
        _onSessionChanged,
      );
      widget.source.read.sessionNavigationGuard.addListener(_onSessionChanged);
      _clear();
    }
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.attachment.id != widget.attachment.id ||
        oldWidget.message.id != widget.message.id ||
        widget.message.status == ClinicMessageStatus.deleted) {
      _clear();
    }
  }

  @override
  void dispose() {
    widget.source.read.sessionNavigationGuard.removeListener(_onSessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    _clear();
    super.dispose();
  }

  Future<void> _open() async {
    if (_busy ||
        !widget.source.read.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    final generation = _generation;
    setState(() { _busy = true; _notice = null; });
    try {
      if (!await ChatFScreenProtection.verified() ||
          !mounted ||
          generation != _generation) {
        if (mounted && generation == _generation) {
          setState(() { _clear(); _notice = 'Protected display is unavailable on this device.'; });
        }
        return;
      }
      final data = await widget.source.download(
        message: widget.message,
        attachment: widget.attachment,
      );
      if (!mounted ||
          generation != _generation ||
          !await ChatFScreenProtection.verified() ||
          !mounted ||
          generation != _generation) {
        data.fillRange(0, data.length, 0);
        return;
      }
      await _stopVoice();
      if (!mounted || generation != _generation) { data.fillRange(0, data.length, 0); return; }
      _wipePdfPage();
      _docxText = null;
      final oldBytes = _bytes;
      if (oldBytes != null) {
        unawaited(MemoryImage(oldBytes).evict());
        oldBytes.fillRange(0, oldBytes.length, 0);
      }
      _bytes = data;
      if (widget.attachment.mimeType.startsWith('audio/')) {
        if (_windows) {
          if (widget.attachment.mimeType != 'audio/wav') {
            throw const FormatException('Windows private playback requires WAV.');
          }
          _nativeVoice = true;
          if (await _voiceChannel.invokeMethod<bool>('playWav', data) != true ||
              !mounted || generation != _generation) {
            await _stopVoice();
            throw StateError('Private voice playback unavailable.');
          }
          _notice = 'Voice note · stop playback below';
        } else {
          final player = _player ??= AudioPlayer();
          await player.setAudioSource(_MemoryAudioSource(data, widget.attachment.mimeType));
          if (mounted && generation == _generation) unawaited(player.play());
        }
      } else if (widget.attachment.mimeType == 'application/pdf') {
        await _renderPdfPage(0, generation);
      } else if (widget.attachment.mimeType.contains('wordprocessingml')) {
        // Only extract bounded text. No active Office content or external viewer.
        final text = previewWin09Docx(data);
        final protected = await ChatFScreenProtection.verified();
        if (!mounted || generation != _generation || !protected) {
          if (mounted && generation == _generation) setState(_clear);
          return;
        }
        data.fillRange(0, data.length, 0);
        _bytes = null;
        _docxText = text;
        _notice = 'DOCX text preview only. Layout, images and other parts are omitted.';
      }
      if (mounted && generation == _generation) setState(() => _busy = false);
    } on ApiException catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _clear();
          _notice = 'Attachment retrieval failed (HTTP ${error.statusCode ?? "unknown"}).';
        });
      }
    } on Object {
      if (mounted && generation == _generation) {
        setState(() {
          _clear();
          _notice = 'Attachment unavailable, unsupported or access changed.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: communicationWorkspaceStaged ? CrossAxisAlignment.start : CrossAxisAlignment.center,
    children: [
      Text(widget.attachment.fileName ??
          (widget.attachment.mimeType.startsWith('audio/') ? 'Voice note' : 'Private attachment'),
          maxLines: 2, overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelLarge),
      TextButton.icon(
        key: ValueKey('chat-f-download-${widget.attachment.id}'),
        onPressed: _busy ? null : _open,
        icon: const Icon(Icons.lock_outline),
        label: Text(
          widget.attachment.mimeType.startsWith('audio/')
              ? 'Play authorized voice note'
              : 'View protected attachment',
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_bytes != null && widget.attachment.mimeType.startsWith('audio/'))
        TextButton.icon(
          onPressed: () async {
            await _stopVoice();
            if (mounted) setState(() => _notice = 'Playback stopped.');
          },
          icon: const Icon(Icons.stop_circle_outlined),
          label: const Text('Stop playback'),
        ),
      if (_docxText != null) ...[
        const Text('Document text preview · not the original formatted document'),
        ConstrainedBox(constraints: const BoxConstraints(maxHeight: 360, maxWidth: 540),
          child: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(12),
            child: Text(_docxText!, style: Theme.of(context).textTheme.bodyMedium)))),
        TextButton(onPressed: _busy ? null : () => setState(_clear), child: const Text('Close document')),
      ],
      if (_pdfPage != null) ...[
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540, maxHeight: 420),
          child: Image.memory(_pdfPage!, fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const Text('Preview unavailable')),
        ),
        Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
          IconButton(tooltip: 'Previous PDF page', onPressed: _busy || _pdfIndex == 0
              ? null : () => _navigatePdf(_pdfIndex - 1), icon: const Icon(Icons.chevron_left)),
          Text('Page ${_pdfIndex + 1}'),
          IconButton(tooltip: 'Next PDF page', onPressed: _busy || _pdfIndex >= 199
              ? null : () => _navigatePdf(_pdfIndex + 1), icon: const Icon(Icons.chevron_right)),
          TextButton(onPressed: _busy ? null : () => setState(_clear), child: const Text('Close preview')),
        ]),
      ],
      if (_bytes != null && widget.attachment.mimeType.startsWith('image/'))
        Image.memory(
          _bytes!,
          width: 180,
          height: 140,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const Text('Image unavailable'),
        ),
      if (_notice != null) Text(_notice!),
    ],
    );
    return communicationWorkspaceStaged
        ? CommunicationPanel(padding: const EdgeInsets.all(10), child: content)
        : content;
  }
}
