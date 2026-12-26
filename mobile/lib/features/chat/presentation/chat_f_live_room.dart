import 'dart:async';

import 'package:flutter/material.dart';

import 'communication_workspace_layout.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../data/chat_f_scoped_client.dart';
import '../data/clinic_chat_read_remote_data_source.dart';
import 'chat_f_screen_protection.dart';
import 'communication_panels.dart';

/// Staged, server-offer / complete ICE-answer only. No local recording, public
/// STUN fallback, synthetic connected status, or automatic reconnect.
class ChatFLiveRoom extends StatefulWidget {
  const ChatFLiveRoom({
    super.key,
    required this.read,
    required this.kind,
    required this.sessionId,
    required this.video,
  });
  final ClinicChatReadRemoteDataSource read;
  final String kind;
  final int sessionId;
  final bool video;
  @override
  State<ChatFLiveRoom> createState() => _ChatFLiveRoomState();
}

class _ChatFLiveRoomState extends State<ChatFLiveRoom>
    with WidgetsBindingObserver {
  late final ChatFScopedClient _api;
  RTCPeerConnection? _peer;
  MediaStream? _local;
  RTCVideoRenderer? _localView;
  final _remoteViews = <String, RTCVideoRenderer>{};
  final _remoteStreams = <String, MediaStream>{};
  final _rendering = <String>{};
  String? _connection;
  String _notice =
      'Not connected. Join explicitly to request server admission.';
  bool _started = false, _stopped = false, _busy = false, _connected = false;
  bool _audioOnly = false, _muted = false, _polling = false;
  Timer? _timer;
  Stopwatch? _negotiation;
  String get _root => 'api/v1/chat/media/${widget.kind}/${widget.sessionId}';
  bool get _current => mounted && !_stopped && _api.current;
  @override
  void initState() {
    super.initState();
    _api = ChatFScopedClient(widget.read);
    WidgetsBinding.instance.addObserver(this);
    widget.read.sessionNavigationGuard.addListener(_invalidate);
  }

  void _check() {
    if (!_current) throw StateError('Media session closed');
  }

  Future<void> _verify() async {
    _check();
    await _api.check();
    if (!await ChatFScreenProtection.verified()) {
      throw StateError('Screen protection unavailable');
    }
    _check();
  }

  static Future<void> _releaseStream(MediaStream stream) async {
    for (final track in stream.getTracks()) {
      try {
        await track.stop();
      } on Object {
        /* continue closing all tracks */
      }
    }
    try {
      await stream.dispose();
    } on Object {
      /* native teardown */
    }
  }

  Future<void> _render(RTCTrackEvent event) async {
    if (!_current || event.track.kind != 'video' || _audioOnly) return;
    final id = event.track.id;
    if (id == null || !_rendering.add(id)) return;
    MediaStream? stream;
    RTCVideoRenderer? renderer;
    try {
      await _verify();
      final created = await createLocalMediaStream('csp-remote-$id');
      stream = created;
      await created.addTrack(event.track);
      final view = RTCVideoRenderer();
      renderer = view;
      await view.initialize();
      _check();
      if (_audioOnly) return;
      view.srcObject = created;
      setState(() {
        _remoteStreams[id] = created;
        _remoteViews[id] = view;
      });
      stream = null;
      renderer = null;
    } on Object {
      if (_current) {
        unawaited(_stop('Remote video unavailable. Connection closed.'));
      }
    } finally {
      if (renderer != null) await renderer.dispose();
      // Do not stop a remote receiver track merely because the view failed.
      if (stream != null) await stream.dispose();
    }
  }

  Future<void> _join() async {
    if (_started || !chatFStaged || !_current) return;
    setState(() {
      _started = true;
      _busy = true;
      _notice = 'Requesting authorized media admission…';
    });
    try {
      await _verify();
      final watch = Stopwatch()..start();
      final offer = await _api.request(
        '$_root/offer',
        body: {},
        timeout: const Duration(seconds: 3),
      );
      final id = offer['connection_id'];
      if (id is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
        throw const FormatException('Invalid admission');
      }
      _connection = id;
      if (!_current) {
        await _leave(id);
        return;
      }
      final sdp = offer['sdp'],
          tracks = offer['tracks'],
          ice = offer['ice_servers'],
          lease = offer['lease_ms'];
      if (offer['media_available'] != true ||
          offer['media_connected'] != false ||
          sdp is! String ||
          !sdp.startsWith('v=0') ||
          sdp.length > 65536 ||
          tracks is! Map<String, dynamic> ||
          tracks['up'] is! Map<String, dynamic> ||
          ice is! List ||
          ice.length > 8 ||
          lease is! int ||
          lease < 1000 ||
          lease > 8000) {
        throw const FormatException('Invalid media admission');
      }
      final up = tracks['up'] as Map<String, dynamic>;
      final audioMid = up['audio'], videoMid = up['video'];
      if (audioMid is! String ||
          (widget.video && videoMid is! String) ||
          (!widget.video && videoMid != null)) {
        throw const FormatException('Track authority mismatch');
      }
      void deadline() {
        _check();
        if (watch.elapsedMilliseconds >= lease - 500) {
          throw StateError('Admission expired');
        }
      }

      deadline();
      final pc = await createPeerConnection({
        'iceServers': ice,
        'sdpSemantics': 'unified-plan',
      });
      if (!_current) {
        await pc.close();
        await pc.dispose();
        return;
      }
      _peer = pc;
      pc.onTrack = (event) {
        unawaited(_render(event));
      };
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      await _verify();
      deadline();
      final local = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': widget.video
            ? {'width': 640, 'height': 480, 'frameRate': 15}
            : false,
      });
      if (!_current) {
        await _releaseStream(local);
        return;
      }
      _local = local;
      deadline();
      if (local.getAudioTracks().length != 1 ||
          local.getVideoTracks().length != (widget.video ? 1 : 0)) {
        throw StateError('Unexpected device tracks');
      }
      final transceivers = await pc.getTransceivers();
      final audio = transceivers.singleWhere((t) => t.mid == audioMid);
      await audio.sender.replaceTrack(local.getAudioTracks().single);
      if (widget.video) {
        final video = transceivers.singleWhere((t) => t.mid == videoMid);
        await video.sender.replaceTrack(local.getVideoTracks().single);
      }
      deadline();
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      while (await pc.getIceGatheringState() !=
          RTCIceGatheringState.RTCIceGatheringStateComplete) {
        deadline();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      deadline();
      final complete = (await pc.getLocalDescription())?.sdp;
      if (complete == null ||
          !complete.startsWith('v=0') ||
          complete.length > 65536) {
        throw StateError('Incomplete ICE answer');
      }
      await _verify();
      deadline();
      final accepted = await _api.request(
        '$_root/answer',
        body: {'connection_id': id, 'sdp': complete},
        timeout: const Duration(seconds: 2),
      );
      if (accepted['answer_accepted'] != true ||
          accepted['connection_id'] != id) {
        throw StateError('Answer denied');
      }
      _check();
      _negotiation = Stopwatch()..start();
      _timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_poll()),
      );
      if (widget.video) {
        final view = RTCVideoRenderer();
        await view.initialize();
        if (!_current) {
          await view.dispose();
          return;
        }
        view.srcObject = local;
        _localView = view;
      }
      if (_current) {
        setState(() {
          _busy = false;
          _notice = 'Answer accepted. Waiting for actual server media proof.';
        });
      }
      await _poll();
    } on Object {
      await _stop(
        'Admission, device permission or transport unavailable. Leave and explicitly reopen; no automatic retry.',
      );
    }
  }

  Future<void> _poll() async {
    final id = _connection;
    if (!_current || _polling || id == null) return;
    _polling = true;
    try {
      await _verify();
      final state = await _api.request(
        '$_root/status',
        body: {'connection_id': id},
        timeout: const Duration(seconds: 2),
      );
      if (state['connection_id'] != id || state['media_connected'] is! bool) {
        throw const FormatException('Invalid media status');
      }
      final connected = state['media_connected'] == true;
      if (!connected &&
          (_connected || (_negotiation?.elapsed.inSeconds ?? 0) >= 15)) {
        await _stop(
          'Media connection was not established or was lost. Devices stopped.',
        );
        return;
      }
      if (_current) {
        setState(() {
          _connected = connected;
          _notice = _connected
              ? 'Server confirms media connected. No automatic recording.'
              : 'Negotiating; media not yet confirmed.';
        });
      }
    } on Object {
      await _stop('Authorization or media renewal lost. Devices stopped.');
    } finally {
      _polling = false;
    }
  }

  Future<void> _onlyAudio() async {
    final id = _connection;
    if (!_current || !_connected || _busy || id == null || _audioOnly) return;
    setState(() {
      _busy = true;
      _audioOnly = true;
    });
    // Stop the camera immediately; a rejected request never re-enables it.
    try {
      for (final track in _local?.getVideoTracks() ?? <MediaStreamTrack>[]) {
        track.enabled = false;
        await track.stop();
      }
      final result = await _api.request(
        '$_root/audio-only',
        body: {'connection_id': id, 'enabled': true},
        timeout: const Duration(seconds: 2),
      );
      if (result['connection_id'] != id || result['audio_only'] != true) {
        throw StateError('Audio-only rejected');
      }
      if (_current) setState(() => _busy = false);
    } on Object {
      await _stop('Audio-only transition unavailable. Devices stopped.');
    }
  }

  Future<void> _leave(String id) async {
    if (_api.current) {
      try {
        await _api.request(
          '$_root/leave',
          body: {'connection_id': id},
          timeout: const Duration(seconds: 2),
        );
      } on Object {
        /* The server's bounded lease expires if leave cannot commit. */
      }
    }
  }

  Future<void> _stop(String notice, {bool notify = true}) async {
    if (_stopped) return;
    _stopped = true;
    _timer?.cancel();
    final id = _connection;
    final local = _local, peer = _peer, view = _localView;
    _local = null;
    _peer = null;
    _localView = null;
    final views = _remoteViews.values.toList(),
        streams = _remoteStreams.values.toList();
    _remoteViews.clear();
    _remoteStreams.clear();
    if (local != null) {
      for (final track in local.getTracks()) {
        track.enabled = false;
      }
    }
    if (notify && mounted) {
      setState(() {
        _busy = false;
        _connected = false;
        _notice = notice;
      });
    }
    if (local != null) await _releaseStream(local);
    if (peer != null) {
      try {
        await peer.close();
      } on Object {
        /* teardown */
      }
      try {
        await peer.dispose();
      } on Object {
        /* teardown */
      }
    }
    for (final renderer in [...views, ?view]) {
      try {
        renderer.srcObject = null;
        await renderer.dispose();
      } on Object {
        /* teardown */
      }
    }
    for (final stream in streams) {
      try {
        await stream.dispose();
      } on Object {
        /* teardown */
      }
    }
    if (id != null) await _leave(id);
    _api.dispose();
  }

  void _invalidate() {
    unawaited(_stop('Session changed. Devices stopped.'));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _invalidate();
  }

  @override
  void dispose() {
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stop('Closed', notify: false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => communicationWorkspaceFrame(context, Scaffold(
    appBar: AppBar(
      title: Text(
        widget.video ? 'Protected video session' : 'Protected audio session',
      ),
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (communicationWorkspaceStaged)
          const CommunicationSectionTitle('Session readiness'),
        MediaConnectionPanel(video: widget.video, started: _started, stopped: _stopped,
          busy: _busy, connected: _connected, notice: _notice),
        const SizedBox(height: 16),
        if (!_stopped && !_connected)
          const CommunicationPanel(child: CommunicationHeading(icon: Icons.videocam_off_outlined,
            title: 'Media not confirmed', subtitle: 'Join explicitly. No automatic connection or recording.')),
        if (!_stopped && !_connected) const SizedBox(height: 16),
        if (widget.video && !_audioOnly && !_stopped &&
            (_localView != null || (_connected && _remoteViews.isNotEmpty))) ...[
          LayoutBuilder(builder: (context, constraints) {
            final width = constraints.maxWidth >= 680 ? (constraints.maxWidth - 12) / 2 : constraints.maxWidth;
            Widget tile(RTCVideoRenderer renderer, String label, {bool mirror = false}) => SizedBox(
              width: width,
              child: CommunicationPanel(padding: const EdgeInsets.all(8), child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [Text(label), const SizedBox(height: 8),
                  AspectRatio(aspectRatio: 4 / 3, child: ClipRRect(borderRadius: BorderRadius.circular(10), child: RTCVideoView(renderer, mirror: mirror)))],
              )),
            );
            return Wrap(spacing: 12, runSpacing: 12, children: [
              if (_localView != null) tile(_localView!, 'Your camera preview', mirror: true),
              if (_connected) for (final view in _remoteViews.values) tile(view, 'Remote video'),
            ]);
          }),
          const SizedBox(height: 16),
        ],
        if (communicationWorkspaceStaged)
          const CommunicationSectionTitle('Media controls'),
        CommunicationPanel(child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed:
                  chatFStaged &&
                      !_started &&
                      !_stopped &&
                      ChatFScreenProtection.supportsNative
                  ? _join
                  : null,
              child: const Text('Join media'),
            ),
            OutlinedButton(
              onPressed: _connected && !_busy
                  ? () => setState(() {
                      _muted = !_muted;
                      for (final track
                          in _local?.getAudioTracks() ?? <MediaStreamTrack>[]) {
                        track.enabled = !_muted;
                      }
                    })
                  : null,
              child: Text(_muted ? 'Unmute microphone' : 'Mute microphone'),
            ),
            OutlinedButton(
              onPressed: widget.video && _connected && !_audioOnly && !_busy
                  ? _onlyAudio
                  : null,
              child: const Text('Stop camera / audio only'),
            ),
            OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              onPressed: _started && !_stopped
                  ? () => _stop('You left the media session.')
                  : null,
              child: const Text('Leave media'),
            ),
          ],
        )),
      ],
    ),
  ));
}
