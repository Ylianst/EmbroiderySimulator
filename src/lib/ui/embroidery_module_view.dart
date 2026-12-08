import 'package:flutter/material.dart';

import '../emulator/embroidery_module.dart';
import '../emulator/hoop.dart';
import '../l10n/app_localizations.dart';
import '../state/simulator_controller.dart';
import 'image_save_menu.dart';

class EmbroideryModuleView extends StatelessWidget {
  const EmbroideryModuleView({
    super.key,
    required this.controller,
    required this.enabled,
    required this.onSelect,
    required this.onLaunch,
    required this.onStop,
    required this.onRestart,
    this.previousImage,
    this.onPrevious,
    this.onDetach,
  });

  final SimulatorController controller;
  final bool enabled;
  final VoidCallback onSelect, onLaunch, onStop, onRestart;
  final String? previousImage;
  final VoidCallback? onPrevious;
  final VoidCallback? onDetach;

  Future<void> _clearMovement(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.clearMovementTitle),
        content: Text(l10n.clearMovementConfirmation),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.clear),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted && controller.moduleAttached) {
      controller.clearModuleTrail();
    }
  }

  void _showHoopInformation(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.fittedHoop),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Text('${l10n.hoopSensorHint}\n\n${l10n.hoopMovementHint}'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final frame = controller.moduleFrame;
    final attached = controller.moduleAttached;
    final canLaunch =
        enabled &&
        controller.powered &&
        (controller.running || controller.status == MachineStatus.paused);
    final path = controller.moduleImagePath;
    final colors = Theme.of(context).colorScheme;
    final status = !attached
        ? l10n.unavailableModule
        : controller.status == MachineStatus.error
        ? l10n.error
        : controller.running
        ? null
        : l10n.modulePaused;

    final movement = SizedBox(
      width: 480,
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
        child: ImageSaveMenu(
          filename: 'hoop.png',
          child: AspectRatio(
            aspectRatio: Hoop.travelX / Hoop.travelY,
            child: CustomPaint(
              key: const ValueKey('hoop-movement'),
              painter: _HoopPainter(frame, controller.hoopCode, colors),
            ),
          ),
        ),
      ),
    );
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (onDetach != null)
          OutlinedButton.icon(
            onPressed: enabled ? onDetach : null,
            icon: const Icon(Icons.open_in_new),
            label: Text(l10n.detachEmbroidery),
          ),
        if (status != null) ...[Text(status), const SizedBox(height: 16)],
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            OutlinedButton.icon(
              onPressed: enabled && !attached ? onSelect : null,
              icon: const Icon(Icons.folder_open),
              label: Text(l10n.selectModuleImage),
            ),
            if (path == null && previousImage != null)
              OutlinedButton(
                onPressed: enabled ? onPrevious : null,
                child: Text(l10n.previousModuleImage),
              ),
            FilledButton.icon(
              onPressed: canLaunch && !attached && path != null
                  ? onLaunch
                  : null,
              icon: const Icon(Icons.play_arrow),
              label: Text(l10n.launchModule),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: OutlinedButton(
                    onPressed: enabled && attached ? onStop : null,
                    child: Text(l10n.stopModule),
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: OutlinedButton(
                    onPressed: canLaunch && attached ? onRestart : null,
                    child: Text(l10n.restartModule),
                  ),
                ),
              ],
            ),
            OutlinedButton(
              onPressed: enabled && attached
                  ? () => _clearMovement(context)
                  : null,
              child: Text(l10n.clear),
            ),
          ],
        ),
        if (!controller.powered) ...[
          const SizedBox(height: 12),
          Text(l10n.moduleNeedsPower),
        ],
        if (controller.moduleVersionMismatch) ...[
          const SizedBox(height: 12),
          Text(
            l10n.moduleVersionWarning(
              controller.machineLinkVersion!,
              controller.moduleLinkVersion!,
            ),
            style: TextStyle(color: colors.error),
          ),
        ],
        if (controller.moduleError case final error?) ...[
          const SizedBox(height: 12),
          SelectableText(error, style: TextStyle(color: colors.error)),
        ],
        const SizedBox(height: 24),
        SizedBox(
          width: 280,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(l10n.fittedHoop),
                  IconButton(
                    tooltip: l10n.hoopInformation,
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showHoopInformation(context),
                    icon: const Icon(Icons.info_outline),
                  ),
                ],
              ),
              DropdownButtonFormField<int>(
                key: ValueKey(controller.hoopCode),
                initialValue: controller.hoopCode,
                decoration: const InputDecoration(isDense: true),
                items: [
                  for (final (code, label) in [
                    (0, l10n.noHoop),
                    (1, l10n.smallHoop),
                    (3, l10n.mediumHoop),
                    (5, l10n.largeHoop),
                    (7, l10n.megaHoop),
                  ])
                    DropdownMenuItem(value: code, child: Text(label)),
                ],
                onChanged: enabled
                    ? (code) {
                        if (code != null) controller.setModuleHoop(code);
                      }
                    : null,
              ),
            ],
          ),
        ),
        if (frame != null) ...[
          const SizedBox(height: 20),
          Text(l10n.hoopPosition(frame.x, frame.y)),
          Text(
            l10n.homeSensors(
              frame.xHome ? l10n.sensorClosed : l10n.sensorOpen,
              frame.yHome ? l10n.sensorClosed : l10n.sensorOpen,
            ),
          ),
        ],
      ],
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Align(
        alignment: Alignment.topLeft,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 720) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [movement, const SizedBox(height: 24), controls],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth - 320 - 24,
                  ),
                  child: movement,
                ),
                const SizedBox(width: 24),
                Expanded(child: controls),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _HoopPainter extends CustomPainter {
  _HoopPainter(this.frame, this.code, this.colors);

  final ModuleFrame? frame;
  final int code;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    Offset point(int x, int y) => Offset(
      bounds.left + x / Hoop.travelX * bounds.width,
      bounds.bottom - y / Hoop.travelY * bounds.height,
    );
    canvas.drawRect(bounds, Paint()..color = colors.surfaceContainerHighest);
    for (final kind in HoopKind.known) {
      if (kind.code == code) {
        canvas.drawRect(
          Rect.fromCenter(
            center: bounds.center,
            width: kind.width / Hoop.travelX * bounds.width,
            height: kind.height / Hoop.travelY * bounds.height,
          ),
          Paint()
            ..color = colors.outline
            ..style = PaintingStyle.stroke,
        );
      }
    }
    final frame = this.frame;
    if (frame != null && frame.trail.isNotEmpty) {
      final path = Path()
        ..moveTo(
          point(frame.trail.first.$1, frame.trail.first.$2).dx,
          point(frame.trail.first.$1, frame.trail.first.$2).dy,
        );
      for (final (x, y) in frame.trail.skip(1)) {
        final next = point(x, y);
        path.lineTo(next.dx, next.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = colors.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    if (frame != null) {
      canvas.drawCircle(
        point(frame.x, frame.y),
        4,
        Paint()..color = colors.error,
      );
    }
  }

  @override
  bool shouldRepaint(_HoopPainter oldDelegate) =>
      oldDelegate.frame != frame ||
      oldDelegate.code != code ||
      oldDelegate.colors != colors;
}
