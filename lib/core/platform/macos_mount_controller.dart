import '../models/drive_models.dart';
import 'host_platform_bridge.dart';

class MacosMountController implements MountController {
  @override
  Future<MountStatus> getStatus() async {
    return const MountStatus(
      mounted: false,
      mountDir: '/Users/marspater/RcloneDrive',
      mountHost: 'totally-homework.localhost',
      vfsCacheBytes: 0,
      vfsCachePolicy: '24h sliding',
      launchAgentLoaded: false,
    );
  }

  @override
  Future<bool> ensureMounted() async => false;

  @override
  Future<MountStatus> startOrRestartMount() => getStatus();

  @override
  Future<int> clearVfsStreamingCache() async => 0;

  @override
  Future<bool> updateMountHost(String newHost) async => false;
}
