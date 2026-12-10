import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Native channel serving Settings → Info. See `MainActivity.deviceInfo()`.
const MethodChannel _channel = MethodChannel('vixeo/device');

/// What the box running the app will admit to. Every field is nullable: the
/// platform leaves out anything it can't answer and the Info tab drops that row
/// rather than printing a placeholder.
@immutable
class DeviceInfo {
  const DeviceInfo({
    this.brand,
    this.manufacturer,
    this.model,
    this.device,
    this.androidRelease,
    this.sdkInt,
    this.appVersion,
    this.appBuild,
    this.displayWidth,
    this.displayHeight,
    this.refreshRate,
  });

  final String? brand;
  final String? manufacturer;
  final String? model;
  final String? device;
  final String? androidRelease;
  final int? sdkInt;
  final String? appVersion;
  final String? appBuild;
  final int? displayWidth;
  final int? displayHeight;
  final double? refreshRate;

  /// "Google TV Streamer (kirkwood)" — the model with its codename, the way the
  /// reference apps print it, and null when there's no model to print.
  String? get modelLine {
    final m = model?.trim();
    if (m == null || m.isEmpty) return null;
    final d = device?.trim();
    return (d == null || d.isEmpty || d == m) ? m : '$m ($d)';
  }

  /// "Android 14 · API 34".
  String? get osLine {
    final release = androidRelease?.trim();
    if (release == null || release.isEmpty) return null;
    return sdkInt == null ? 'Android $release' : 'Android $release · API $sdkInt';
  }

  /// "1920 x 1080 @ 60Hz".
  String? get displayLine {
    final w = displayWidth, h = displayHeight;
    if (w == null || h == null) return null;
    final hz = refreshRate;
    if (hz == null || hz <= 0) return '$w x $h';
    // 59.94 matters here (it's the difference between smooth and juddery), so
    // keep two decimals unless the panel is on a whole number.
    final rate = (hz - hz.roundToDouble()).abs() < 0.01
        ? '${hz.round()}'
        : hz.toStringAsFixed(2);
    return '$w x $h @ ${rate}Hz';
  }

  static DeviceInfo fromMap(Map<Object?, Object?> m) => DeviceInfo(
    brand: m['brand'] as String?,
    manufacturer: m['manufacturer'] as String?,
    model: m['model'] as String?,
    device: m['device'] as String?,
    androidRelease: m['androidRelease'] as String?,
    sdkInt: (m['sdkInt'] as num?)?.toInt(),
    appVersion: m['appVersion'] as String?,
    appBuild: m['appBuild'] as String?,
    displayWidth: (m['displayWidth'] as num?)?.toInt(),
    displayHeight: (m['displayHeight'] as num?)?.toInt(),
    refreshRate: (m['refreshRate'] as num?)?.toDouble(),
  );
}

/// Asks the platform once and caches the answer — nothing here changes while
/// the app is running.
final deviceInfoProvider = FutureProvider<DeviceInfo>((ref) async {
  if (!Platform.isAndroid) {
    // The Linux/desktop build has no channel behind it; report what dart:io
    // knows so the tab still says something true.
    return DeviceInfo(androidRelease: null, model: Platform.operatingSystem);
  }
  try {
    final m = await _channel.invokeMapMethod<Object?, Object?>('info');
    return m == null ? const DeviceInfo() : DeviceInfo.fromMap(m);
  } catch (e) {
    debugPrint('[Vixeo] device info unavailable: $e');
    return const DeviceInfo();
  }
});
