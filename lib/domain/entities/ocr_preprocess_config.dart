import 'package:flutter/material.dart';

/// How recognized text is cleaned up before it is shown or copied.
///
/// The reference `ocrf` script trims each line's leading and trailing
/// whitespace before output, which keeps leading indentation and stray
/// padding out of the result. Dropping that made OCR text carry the
/// rendering indentation of the source image.
enum OcrTextTrimMode {
  /// leave the text as tesseract produced it
  none,

  /// trim each line's leading and trailing whitespace (ocrf's
  /// `sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'`)
  perLine,

  /// trim the whole text and collapse its blank line runs, keeping the
  /// paragraph structure without runs of empty lines
  collapse,
}

extension OcrTextTrimModeX on OcrTextTrimMode {
  String get label => switch (this) {
    OcrTextTrimMode.none => 'None',
    OcrTextTrimMode.perLine => 'Trim each line',
    OcrTextTrimMode.collapse => 'Trim and collapse blank lines',
  };
}

/// Image preprocessing applied before tesseract reads a frame.
///
/// Each step is independently switchable because they are not equally
/// useful on every image: a photo of a sign needs the upscale and
/// threshold, while a clean screenshot is only harmed by the Otsu pass
/// (it flattens already-crisp text into blobs).
class OcrPreprocessConfig {
  const OcrPreprocessConfig({
    this.enabled = true,
    this.grayscale = true,
    this.upscalePercent = 200,
    this.sharpen = true,
    this.otsuThreshold = true,
    this.whiteBorderPixels = 20,
    this.trimMode = OcrTextTrimMode.perLine,
    this.psm = 6,
    this.adaptive = false,
    this.autoInvert = true,
    this.cjk = false,
  });

  /// Whether preprocessing runs at all. Off means tesseract gets the
  /// original bytes, which is the right choice for clean digital text.
  final bool enabled;

  /// `-modulate 100,0`: drop chroma, keep luminance.
  final bool grayscale;

  /// `-resize N%`: tesseract reads ~30px caps poorly, so a small capture
  /// is enlarged. 100 keeps the source size.
  final int upscalePercent;

  /// `-sharpen 0x1`.
  final bool sharpen;

  /// `-auto-threshold Otsu`.
  final bool otsuThreshold;

  /// `-bordercolor white -border N`: tesseract's page segmentation
  /// needs margin, or it clips glyphs that touch the frame edge.
  final int whiteBorderPixels;

  /// What happens to the recognized text after tesseract writes it.
  final OcrTextTrimMode trimMode;

  /// tesseract page segmentation mode (`--psm`).
  ///
  /// 6 = "assume a single uniform block of text", which ocrf uses and
  /// which fits screenshots. 3 = "fully automatic", better for photos
  /// and mixed layouts.
  final int psm;

  /// Whether preprocessing is chosen from the image's own statistics
  /// (ocrf v5's `preprocess` filter) instead of from fixed settings.
  ///
  /// On: invert when the mean luminance is dark, upscale 2.5× only when
  /// the image is small, sharpen only when there is contrast to sharpen
  /// and the language is not CJK, and always add the white border. Off:
  /// the fields above are applied literally.
  final bool adaptive;

  /// Invert a dark image before reading it (ocrf's `auto_invert`).
  ///
  /// Independent of [adaptive]: a dark-mode screenshot needs inverting
  /// whether or not the rest of the pipeline is adaptive.
  final bool autoInvert;

  /// Whether the target script is CJK (ja/zh/ko).
  ///
  /// ocrf skips the sharpen pass for CJK because its glyph strokes are
  /// already dense and sharpening thickens them into blobs.
  final bool cjk;

  static const List<int> availablePsm = const [3, 4, 6, 11, 12];

  OcrPreprocessConfig copyWith({
    bool? enabled,
    bool? grayscale,
    int? upscalePercent,
    bool? sharpen,
    bool? otsuThreshold,
    int? whiteBorderPixels,
    OcrTextTrimMode? trimMode,
    int? psm,
    bool? adaptive,
    bool? autoInvert,
    bool? cjk,
  }) => OcrPreprocessConfig(
    enabled: enabled ?? this.enabled,
    grayscale: grayscale ?? this.grayscale,
    upscalePercent: upscalePercent ?? this.upscalePercent,
    sharpen: sharpen ?? this.sharpen,
    otsuThreshold: otsuThreshold ?? this.otsuThreshold,
    whiteBorderPixels: whiteBorderPixels ?? this.whiteBorderPixels,
    trimMode: trimMode ?? this.trimMode,
    psm: psm ?? this.psm,
    adaptive: adaptive ?? this.adaptive,
    autoInvert: autoInvert ?? this.autoInvert,
    cjk: cjk ?? this.cjk,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'grayscale': grayscale,
    'upscalePercent': upscalePercent,
    'sharpen': sharpen,
    'otsuThreshold': otsuThreshold,
    'whiteBorderPixels': whiteBorderPixels,
    'trimMode': trimMode.name,
    'psm': psm,
    'adaptive': adaptive,
    'autoInvert': autoInvert,
    'cjk': cjk,
  };

  static OcrPreprocessConfig fromJson(Map<String, dynamic> json) {
    const defaults = OcrPreprocessConfig();
    return OcrPreprocessConfig(
      enabled: json['enabled'] as bool? ?? defaults.enabled,
      grayscale: json['grayscale'] as bool? ?? defaults.grayscale,
      upscalePercent:
          (json['upscalePercent'] as num?)?.toInt() ?? defaults.upscalePercent,
      sharpen: json['sharpen'] as bool? ?? defaults.sharpen,
      otsuThreshold: json['otsuThreshold'] as bool? ?? defaults.otsuThreshold,
      whiteBorderPixels:
          (json['whiteBorderPixels'] as num?)?.toInt() ??
          defaults.whiteBorderPixels,
      trimMode: OcrTextTrimMode.values.firstWhere(
        (m) => m.name == json['trimMode'],
        orElse: () => defaults.trimMode,
      ),
      psm: (json['psm'] as num?)?.toInt() ?? defaults.psm,
      adaptive: json['adaptive'] as bool? ?? defaults.adaptive,
      autoInvert: json['autoInvert'] as bool? ?? defaults.autoInvert,
      cjk: json['cjk'] as bool? ?? defaults.cjk,
    );
  }

  /// The `mogrify` argument list for this config, or null when
  /// preprocessing is off (the caller then uses the original image).
  List<String>? toMogrifyArgs(String path) {
    if (!enabled) return null;
    return toMogrifyArgsWithStats(path, OcrImageStats.unknown);
  }

  /// The `mogrify` argument list, using [stats] to decide each step when
  /// [adaptive] is on.
  ///
  /// Unknown statistics fall back to the fixed settings rather than
  /// failing, so an `identify` that is missing or errors still runs the
  /// OCR with the configured pipeline.
  ///
  /// ocrf v5's adaptive order is: invert if dark, grayscale, upscale if
  /// small, sharpen if there is contrast and the script is not CJK,
  /// contrast stretch if there is contrast, then the white border.
  List<String>? toMogrifyArgsWithStats(String path, OcrImageStats stats) {
    if (!enabled) return null;
    final adaptiveMode = adaptive && !stats.isUnknown;
    final args = <String>['+repage'];

    // auto_invert: a dark image is white-on-black, which tesseract reads
    // as noise. It runs in both modes, because a dark-mode screenshot
    // needs it regardless of what else is adaptive.
    if (autoInvert && stats.looksInverted) {
      args.addAll(['-negate']);
    }

    if (!adaptiveMode || grayscale) {
      if (grayscale) args.addAll(['-modulate', '100,0']);
    }

    if (adaptiveMode) {
      if (stats.isSmall) {
        // ocrf upscales 2.5×, only for images small enough to need it
        args.addAll(['-filter', 'Lanczos', '-resize', '250%']);
      }
      if (sharpen && !cjk && !stats.isFlat) {
        args.addAll(['-sharpen', '0x1']);
      }
      if (otsuThreshold && !stats.isFlat) {
        // ocrf stretches the contrast instead of thresholding outright:
        // (p - 51) * 255/153 keeps the mid-tones that Otsu flattens away
        args.addAll(['-level', '20%,80%']);
      }
    } else {
      if (upscalePercent != 100) {
        args.addAll(['-resize', '$upscalePercent%']);
      }
      if (sharpen) {
        args.addAll(['-sharpen', '0x1']);
      }
      if (otsuThreshold) {
        args.addAll(['-auto-threshold', 'Otsu']);
      }
    }

    if (whiteBorderPixels > 0) {
      args.addAll(['-bordercolor', 'white', '-border', '$whiteBorderPixels']);
    }
    args.add('+repage');
    args.add(path);
    return args;
  }

  /// Applies [trimMode] to [text].
  String applyTextFilter(String text) {
    switch (trimMode) {
      case OcrTextTrimMode.none:
        return text;
      case OcrTextTrimMode.perLine:
        // ocrf: strip each line's leading and trailing whitespace
        return text
            .split('\n')
            .map((line) => line.replaceAll(RegExp(r'^[ \t]+|[ \t]+$'), ''))
            .join('\n')
            .trim();
      case OcrTextTrimMode.collapse:
        return text
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .join('\n');
    }
  }
}
