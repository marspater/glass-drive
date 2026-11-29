import 'package:flutter/services.dart';

const _channel = MethodChannel('drive_glass/host_bridge');

/// Shows the Upload open panel (files and folders, multiple) as a sheet on
/// the main window. The chosen paths, or [] on cancel or without the host.
Future<List<String>> chooseUploadItems() async {
  try {
    return await _channel.invokeListMethod<String>('chooseUploadItems') ??
        const [];
  } on MissingPluginException {
    return const [];
  } on PlatformException {
    return const [];
  }
}

/// Shows a single-image open panel (JPEG, PNG or HEIC) as a sheet on the
/// main window. The chosen path (a JPEG), or null on cancel or without the
/// host. Throws [PlatformException] when the image cannot be read or
/// converted, so the caller can tell the user.
Future<String?> chooseImage() async {
  try {
    return await _channel.invokeMethod<String>('chooseImage');
  } on MissingPluginException {
    return null;
  }
}
