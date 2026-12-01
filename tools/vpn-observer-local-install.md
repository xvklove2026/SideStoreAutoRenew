# VPN observer local packaging and installation

2026-12-01: Cloud source f20bb63c7658bc5cdd503177be709bf3a70fa6ed exported an unsigned roothide library through tools/cloud-vpn-observer. Cloud marker: f20bb63c7658bc5cdd503177be709bf3a70fa6ed-46623174257.

For this diagnostic only, temporarily select apelin/package-vpn-observer.sh as external.script in apelin-project.json, then use apelin_project_build (roothide). The script verifies SHA256SUMS using the device's sha256sum, signs a staging copy with ldid and creates exactly one package inside the official build output. It does not need a local compiler or SDK. Restore external.script to apelin/build.sh afterward. Do not execute this packaging script directly through shell_run.

Official build 5974706f-bdf6-4602-8786-c4de6c058bc7 succeeded and package installation 89a4cf6a-51c9-43be-ae0d-85990e02b9bc succeeded. Package com.xx.autosidestore.lockdiag 0.2.0 iphoneos-arm64e; package SHA256 00799565f638a27312ee3d5ccbfeb71e0641819b1b7ddf123b52f54c19402835. apelin_package_list independently confirms it is installed and removable.

The embedded cloud marker differs from the local packaging build ID. Do not use a missing local marker as proof that injection failed. Installation has not proved runtime loading or behavior. No service restart, VPN reconnection or network switching was executed. Existing nesessionmanager remained PID 15265 when queried. Actual daemon injection and competing-hook exclusion remain unverified. Observation targets setDelegateInterfaceName: only, up to 32 calls with bounded stacks.

Next deployment requires explicit consent to restart com.apple.nesessionmanager with icli svc kickstart --kill as root, reconnect LocalDevVPN, compare Wi-Fi/cellular/Wi-Fi and restore the initial Wi-Fi state. Restart briefly interrupts VPN. Collect the cloud marker and bounded observations. Do not trigger renewal. Removal uses the recorded installation ID; a running hook remains until its host process restarts.
