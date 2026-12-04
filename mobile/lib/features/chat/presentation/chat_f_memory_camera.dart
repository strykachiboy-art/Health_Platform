import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';

import 'chat_f_screen_protection.dart';

/// Converts a bounded YUV420 frame using the real per-plane strides. No file,
/// gallery API, external camera intent, EXIF or camera-roll write is involved.
Future<Uint8List> chatFEncodeFrame(CameraImage frame) async {
  final w = frame.width, h = frame.height;
  if (w < 1 ||
      h < 1 ||
      w * h > 12000000 ||
      frame.planes.length != 3 ||
      frame.format.group != ImageFormatGroup.yuv420) {
    throw const FormatException('Unsupported camera frame');
  }
  final rgba = Uint8List(w * h * 4);
  int sample(Plane p, int x, int y) {
    final stride = p.bytesPerPixel;
    if (stride == null || stride < 1 || p.bytesPerRow < 1) {
      throw const FormatException('Unsupported plane stride');
    }
    final i = y * p.bytesPerRow + x * stride;
    if (i < 0 || i >= p.bytes.length) {
      throw const FormatException('Invalid plane');
    }
    return p.bytes[i];
  }

  int clip(int n) => n.clamp(0, 255).toInt();
  ui.Image? image;
  try {
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final yy = sample(frame.planes[0], x, y) - 16;
        final u = sample(frame.planes[1], x ~/ 2, y ~/ 2) - 128;
        final v = sample(frame.planes[2], x ~/ 2, y ~/ 2) - 128;
        final i = (y * w + x) * 4;
        rgba[i] = clip((298 * yy + 409 * v + 128) >> 8);
        rgba[i + 1] = clip((298 * yy - 100 * u - 208 * v + 128) >> 8);
        rgba[i + 2] = clip((298 * yy + 516 * u + 128) >> 8);
        rgba[i + 3] = 255;
      }
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      w,
      h,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    image = await done.future;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null || data.lengthInBytes > 8 * 1024 * 1024) {
      throw const FormatException('Camera frame exceeds clinic limit');
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    rgba.fillRange(0, rgba.length, 0);
    image?.dispose();
  }
}

class ChatFMemoryCamera extends StatefulWidget {
  const ChatFMemoryCamera({
    super.key,
    required this.guard,
    required this.revision,
  });
  final SessionNavigationGuard guard;
  final int revision;
  @override
  State<ChatFMemoryCamera> createState() => _ChatFMemoryCameraState();
}

class _ChatFMemoryCameraState extends State<ChatFMemoryCamera>
    with WidgetsBindingObserver {
  CameraController? _controller;
  bool _active = true, _shoot = false, _encoding = false, _finished = false;
  String? _error;
  Timer? _deadline;
  bool get _current =>
      mounted &&
      _active &&
      !_finished &&
      widget.guard.canAccessProtectedRoutes &&
      widget.guard.revision == widget.revision;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.guard.addListener(_cancel);
    _deadline = Timer(const Duration(seconds: 85), _cancel);
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      if (!ChatFScreenProtection.supportsStill ||
          !await ChatFScreenProtection.verified() ||
          !_current) {
        throw StateError('Protected camera unavailable');
      }
      final devices = await availableCameras();
      if (!_current || devices.isEmpty) throw StateError('Camera unavailable');
      final camera = devices.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => devices.first,
      );
      final controller = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      _controller = controller;
      await controller.initialize();
      if (!_current) return;
      await controller.startImageStream((frame) {
        if (!_current || !_shoot || _encoding) return;
        _encoding = true;
        unawaited(_encode(frame));
      });
      if (_current) setState(() {});
    } on Object {
      if (_current) {
        setState(
          () => _error =
              'Protected camera unavailable. Close and review permissions.',
        );
      }
    }
  }

  Future<void> _encode(CameraImage frame) async {
    Uint8List? bytes;
    try {
      bytes = await chatFEncodeFrame(frame);
      if (!_current ||
          !await ChatFScreenProtection.verified() ||
          !mounted ||
          !_current) {
        _cancel();
        return;
      }
      _finished = true;
      final result = bytes;
      bytes = null;
      Navigator.of(context).pop(result);
    } on Object {
      if (_current) {
        setState(() {
          _error = 'Capture failed. No image was retained.';
          _shoot = false;
        });
      }
    } finally {
      if (bytes != null) bytes.fillRange(0, bytes.length, 0);
      _encoding = false;
    }
  }

  void _cancel() {
    if (!_finished && mounted) {
      _active = false;
      _finished = true;
      Navigator.of(context).pop<Uint8List>();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancel();
  }

  @override
  void dispose() {
    _active = false;
    _deadline?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    widget.guard.removeListener(_cancel);
    final controller = _controller;
    _controller = null;
    if (controller != null) unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      appBar: AppBar(title: const Text('Protected clinic camera')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Non-diagnostic staff photo. Capture sends directly to private clinic storage. No gallery copy.',
              ),
            ),
            if (_error != null) Text(_error!),
            if (controller != null &&
                controller.value.isInitialized &&
                _current)
              Flexible(child: CameraPreview(controller)),
            if (_error == null &&
                (controller == null || !controller.value.isInitialized))
              const CircularProgressIndicator(),
            FilledButton.icon(
              onPressed:
                  _current &&
                      !_shoot &&
                      _error == null &&
                      controller?.value.isStreamingImages == true
                  ? () => setState(() => _shoot = true)
                  : null,
              icon: const Icon(Icons.camera_alt_outlined),
              label: const Text('Capture and send'),
            ),
            TextButton(onPressed: _cancel, child: const Text('Cancel')),
          ],
        ),
      ),
    );
  }
}
