import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' as widgets;
import 'package:image/image.dart' as img;
import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/log.dart';
import 'package:zxing2/qrcode.dart';

/// QR code rendering and scanning (zxing2 + image packages).
class QrcodeUtils {
  QrcodeUtils._();

  static const int _kQuietZoneModules = 4;
  static const int _kTargetSize = 512;

  static Uint8List _renderPng(String content) {
    final EncodeHints hints = EncodeHints();
    hints.put(EncodeHintType.characterSet, CharacterSetECI.UTF8);
    final QRCode qr = Encoder.encode(
      content,
      ErrorCorrectionLevel.m,
      hints: hints,
    );
    final matrix = qr.matrix;
    if (matrix == null) {
      throw StateError('qr matrix is empty');
    }
    final int modules = matrix.width + _kQuietZoneModules * 2;
    int scale = _kTargetSize ~/ modules;
    if (scale < 1) {
      scale = 1;
    }
    final int size = modules * scale;
    final img.Image image = img.Image(width: size, height: size);
    // White background, black modules.
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    final img.ColorRgb8 black = img.ColorRgb8(0, 0, 0);
    for (int y = 0; y < matrix.height; y++) {
      for (int x = 0; x < matrix.width; x++) {
        if (matrix.get(x, y) != 1) {
          continue;
        }
        final int px = (x + _kQuietZoneModules) * scale;
        final int py = (y + _kQuietZoneModules) * scale;
        img.fillRect(
          image,
          x1: px,
          y1: py,
          x2: px + scale - 1,
          y2: py + scale - 1,
          color: black,
        );
      }
    }
    return img.encodePng(image);
  }

  /// Render [content] as a QR image widget. Fails when the content is
  /// too long to fit in a QR code.
  static ReturnResult<widgets.Image> toImage(String content) {
    try {
      if (content.isEmpty) {
        return ReturnResult<widgets.Image>(
          error: ReturnResultError('content is empty', report: false),
        );
      }
      final Uint8List png = _renderPng(content);
      return ReturnResult<widgets.Image>(
        data: widgets.Image.memory(
          png,
          filterQuality: widgets.FilterQuality.none,
        ),
      );
    } catch (err, stacktrace) {
      return ReturnResult<widgets.Image>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    }
  }

  static Future<void> saveAsImage(String content, String savePath) async {
    final Uint8List png = _renderPng(content);
    final File file = File(savePath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(png, flush: true);
  }

  static String? _decode(img.Image image) {
    final int width = image.width;
    final int height = image.height;
    final Int32List pixels = Int32List(width * height);
    int index = 0;
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final img.Pixel pixel = image.getPixel(x, y);
        pixels[index++] =
            (pixel.r.toInt() << 16) | (pixel.g.toInt() << 8) | pixel.b.toInt();
      }
    }
    final RGBLuminanceSource source = RGBLuminanceSource(width, height, pixels);
    final BinaryBitmap bitmap = BinaryBitmap(HybridBinarizer(source));
    try {
      return QRCodeReader().decode(bitmap).text;
    } catch (_) {
      // Try inverted (white-on-black screenshots).
      try {
        final BinaryBitmap inverted = BinaryBitmap(
          HybridBinarizer(InvertedLuminanceSource(source)),
        );
        return QRCodeReader().decode(inverted).text;
      } catch (_) {
        return null;
      }
    }
  }

  static Future<String?> scanFromImageData(Uint8List bytes) async {
    try {
      final img.Image? image = img.decodeImage(bytes);
      if (image == null) {
        return null;
      }
      return _decode(image);
    } catch (err) {
      Log.w('QrcodeUtils.scanFromImageData exception: $err');
      return null;
    }
  }

  static Future<String?> scanFromFile(String filePath) async {
    try {
      final Uint8List bytes = await File(filePath).readAsBytes();
      return await scanFromImageData(bytes);
    } catch (err) {
      Log.w('QrcodeUtils.scanFromFile $filePath exception: $err');
      return null;
    }
  }
}
