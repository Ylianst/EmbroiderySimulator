import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../emulator/lcd.dart';
import '../l10n/app_localizations.dart';
import '../state/simulator_controller.dart';

class LcdView extends StatefulWidget {
  const LcdView({
    super.key,
    required this.controller,
    this.busy = false,
    this.onOpenImage,
    this.onPowerOn,
    this.onResume,
  });

  final SimulatorController controller;
  final bool busy;
  final VoidCallback? onOpenImage;
  final VoidCallback? onPowerOn;
  final VoidCallback? onResume;

  @override
  State<LcdView> createState() => _LcdViewState();
}

class _LcdViewState extends State<LcdView> {
  ui.Image? _image;
  bool _decoding = false;
  int _revision = -1;
  int? _pointer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_update);
    _update();
  }

  @override
  void didUpdateWidget(covariant LcdView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.releaseTouch();
      oldWidget.controller.removeListener(_update);
      widget.controller.addListener(_update);
      _revision = -1;
      _update();
    }
  }

  void _update() {
    final controller = widget.controller;
    if (_decoding || controller.frameRevision == _revision) return;
    final cpu = controller.cpu;
    if (cpu == null) return;
    _revision = controller.frameRevision;
    _decoding = true;
    final pixels = lcdToRgba(cpu.mem.peek, controller.screenBase);
    ui.decodeImageFromPixels(
      pixels,
      LcdFormat.width,
      LcdFormat.height,
      ui.PixelFormat.rgba8888,
      (image) {
        _decoding = false;
        if (!mounted) {
          image.dispose();
          return;
        }
        final old = _image;
        setState(() => _image = image);
        old?.dispose();
        _update();
      },
    );
  }

  void _touch(Offset position, Size size) {
    if (!widget.controller.running) return;
    widget.controller.touch(
      (position.dx / size.width).clamp(0, 1),
      (position.dy / size.height).clamp(0, 1),
    );
  }

  void _release(int pointer) {
    if (pointer != _pointer) return;
    _pointer = null;
    widget.controller.releaseTouch();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_update);
    if (_pointer != null) {
      final controller = widget.controller;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        controller.releaseTouch();
      });
    }
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => Align(
        alignment: Alignment.topLeft,
        widthFactor: 1,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: LcdFormat.width * 2),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              boxShadow: [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: AspectRatio(
              aspectRatio: LcdFormat.width / LcdFormat.height,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final size = constraints.biggest;
                  return Semantics(
                    label: l10n.display,
                    hint: l10n.screenHint,
                    child: Listener(
                      key: const ValueKey('touchscreen'),
                      onPointerDown: (event) {
                        if (!widget.controller.running || _pointer != null) {
                          return;
                        }
                        _pointer = event.pointer;
                        _touch(event.localPosition, size);
                      },
                      onPointerMove: (event) {
                        if (event.pointer == _pointer) {
                          _touch(event.localPosition, size);
                        }
                      },
                      onPointerUp: (event) => _release(event.pointer),
                      onPointerCancel: (event) => _release(event.pointer),
                      child: MouseRegion(
                        cursor: widget.controller.running
                            ? SystemMouseCursors.click
                            : SystemMouseCursors.basic,
                        child: ColoredBox(
                          color: const Color(0xFFD8DDCC),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (widget.controller.powered && _image != null)
                                RawImage(
                                  image: _image,
                                  fit: BoxFit.fill,
                                  filterQuality: FilterQuality.none,
                                ),
                              if (!widget.controller.running)
                                _startupOverlay(l10n),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _startupOverlay(AppLocalizations l10n) {
    final controller = widget.controller;
    final busy = widget.busy || controller.busy;
    final paused =
        controller.powered && controller.status == MachineStatus.paused;
    return ColoredBox(
      color: const Color(0xFFD8DDCC),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy) ...[
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(height: 12),
              ],
              Text(
                busy
                    ? l10n.restarting
                    : paused
                    ? l10n.paused
                    : controller.hasImage
                    ? l10n.screenOff
                    : l10n.screenSelectImage,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFF414838)),
              ),
              const SizedBox(height: 12),
              if (paused)
                FilledButton(
                  onPressed: busy ? null : widget.onResume,
                  child: Text(l10n.resume),
                )
              else ...[
                if (controller.hasImage) ...[
                  FilledButton(
                    onPressed: busy ? null : widget.onPowerOn,
                    child: Text(l10n.powerOn),
                  ),
                  const SizedBox(height: 8),
                ],
                TextButton(
                  onPressed: busy ? null : widget.onOpenImage,
                  child: Text(l10n.openAndPowerOn, textAlign: TextAlign.center),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
