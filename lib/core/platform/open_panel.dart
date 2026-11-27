import 'package:flutter/services.dart';

const _channel = MethodChannel('drive_glass/host_bridge');

/// Shows the Upload open panel (files and folders, multiple) as a sheet on
/// the key window. The chosen paths, or [] on cancel or without the host.
Future<List<String>> chooseUploadItems() async {
  try {
    return await _channel.invokeListMethod<String>('chooseUploadItems') ??
        const [];
  } on MissingPluginException {
    return const [];
  }
}
