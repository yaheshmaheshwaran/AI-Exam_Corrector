import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:exam_corrector/domain/geometry.dart';
import 'package:exam_corrector/shared/ui/ui.dart';

/// A part of a page image — a question on the paper, an answer on the
/// script — cut out on screen, with no file written. Click to see it full
/// size.
class PageSnap extends StatelessWidget {
  const PageSnap({
    super.key,
    required this.imagePath,
    required this.pageWidth,
    required this.pageHeight,
    required this.box,
    this.height = 160,
    this.maxWidth = 640,
    this.caption,
  });

  final String imagePath;

  /// The page image's size in pixels.
  final int pageWidth;
  final int pageHeight;

  /// The part to show, on 0–1 of the page.
  final NormalizedBox box;
  final double height;
  final double maxWidth;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final double cropW = math.max(1, box.width * pageWidth);
    final double cropH = math.max(1, box.height * pageHeight);
    final double scale = math.min(height / cropH, maxWidth / cropW);
    final Widget image = _Cut(
      imagePath: imagePath,
      pageWidth: pageWidth,
      pageHeight: pageHeight,
      box: box,
      scale: scale,
      decodeWidth: (pageWidth * scale * MediaQuery.devicePixelRatioOf(context)).ceil(),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (caption != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(caption!, style: context.text.caption.copyWith(color: c.textFaint)),
          ),
        MouseRegion(
          cursor: SystemMouseCursors.zoomIn,
          child: GestureDetector(
            onTap: () => _open(context),
            child: DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: c.border), borderRadius: BorderRadius.circular(4)),
              child: ClipRRect(borderRadius: BorderRadius.circular(4), child: image),
            ),
          ),
        ),
      ],
    );
  }

  void _open(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (BuildContext context) {
        final Size screen = MediaQuery.sizeOf(context);
        final double cropW = math.max(1, box.width * pageWidth);
        final double cropH = math.max(1, box.height * pageHeight);
        final double scale = math.min((screen.width - 120) / cropW, (screen.height - 160) / cropH).clamp(0.2, 2.0);
        return Dialog(
          insetPadding: const EdgeInsets.all(24),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (caption != null)
                  Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(caption!)),
                Flexible(
                  child: InteractiveViewer(
                    maxScale: 4,
                    child: _Cut(
                      imagePath: imagePath,
                      pageWidth: pageWidth,
                      pageHeight: pageHeight,
                      box: box,
                      scale: scale,
                      decodeWidth: (pageWidth * scale * MediaQuery.devicePixelRatioOf(context)).ceil(),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The page drawn at [scale], shifted so only [box] shows.
class _Cut extends StatelessWidget {
  const _Cut({
    required this.imagePath,
    required this.pageWidth,
    required this.pageHeight,
    required this.box,
    required this.scale,
    required this.decodeWidth,
  });

  final String imagePath;
  final int pageWidth;
  final int pageHeight;
  final NormalizedBox box;
  final double scale;
  final int decodeWidth;

  @override
  Widget build(BuildContext context) {
    final double width = box.width * pageWidth * scale;
    final double height = box.height * pageHeight * scale;
    return SizedBox(
      width: width,
      height: height,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: 0,
          minHeight: 0,
          maxWidth: double.infinity,
          maxHeight: double.infinity,
          child: Transform.translate(
            offset: Offset(-box.x * pageWidth * scale, -box.y * pageHeight * scale),
            child: Image.file(
              File(imagePath),
              width: pageWidth * scale,
              height: pageHeight * scale,
              fit: BoxFit.fill,
              cacheWidth: decodeWidth.clamp(64, 2400),
              filterQuality: FilterQuality.medium,
              errorBuilder: (BuildContext context, Object error, StackTrace? stack) => SizedBox(
                width: width,
                height: height,
                child: Center(child: Text('Page image missing', style: context.text.caption)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
