import 'host_platform_bridge.dart';
import 'macos_host_bridge.dart';
import 'macos_mount_controller.dart';

HostPlatformBridge createHostPlatformBridge() => MacosHostBridge();

MountController createMountController() => MacosMountController();
