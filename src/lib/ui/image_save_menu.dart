import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../l10n/app_localizations.dart';

class ImageSaveMenu extends StatefulWidget {
  const ImageSaveMenu({
    super.key,
    required this.filename,
    required this.child,
    this.enabled = true,
    this.capture,
  });

  final String filename;
  final Widget child;
  final bool enabled;
  final Future<ui.Image> Function()? capture;

  @override
  State<ImageSaveMenu> createState() => _ImageSaveMenuState();
}

class _ImageSaveMenuState extends State<ImageSaveMenu> {
  final _boundary = GlobalKey();
  bool _busy = false;

  Future<void> _showMenu(Offset position) async {
    if (_busy) return;
    _busy = true;
    final l10n = AppLocalizations.of(context);
    try {
      final overlay =
          Overlay.of(context).context.findRenderObject() as RenderBox;
      final save = await showMenu<bool>(
        context: context,
        position: RelativeRect.fromRect(
          overlay.globalToLocal(position) & Size.zero,
          Offset.zero & overlay.size,
        ),
        items: [
          PopupMenuItem(
            value: true,
            enabled: widget.enabled,
            child: Text(l10n.saveImage),
          ),
        ],
      );
      if (save != true || !mounted) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final capture = widget.capture;
      final image = capture != null
          ? await capture()
          : await (_boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
      late final ByteData? data;
      try {
        data = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (data == null) throw StateError('PNG encoding returned no data.');
      if (!mounted) return;
      final location = await getSaveLocation(
        suggestedName: widget.filename,
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'PNG',
            extensions: ['png'],
            mimeTypes: ['image/png'],
            uniformTypeIdentifiers: ['public.png'],
          ),
        ],
      );
      if (location == null) return;
      await XFile.fromData(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        mimeType: 'image/png',
        name: widget.filename,
      ).saveTo(location.path);
    } catch (error, stack) {
      debugPrintStack(label: 'Save image: $error', stackTrace: stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.imageSaveFailure('$error')),
            duration: const Duration(seconds: 8),
          ),
        );
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onSecondaryTapUp: (details) => _showMenu(details.globalPosition),
    child: RepaintBoundary(key: _boundary, child: widget.child),
  );
}
