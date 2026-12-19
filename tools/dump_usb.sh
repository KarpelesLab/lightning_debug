#!/bin/sh
# Dump what an iPhone gives a paired USB host (libimobiledevice), into dumps/<ProductType>-<date>/.
# The phone is reached through the board (explore.py watch --id usb --replug) or any cable.
# dumps/ is not committed: the files carry serial numbers and other identifiers.
set -u
cd "$(dirname "$0")/.."
type=$(ideviceinfo -s -k ProductType) || { echo "no device"; exit 1; }
out="dumps/$type-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out/lockdown" "$out/ioreg" "$out/crash"
run() { name=$1; shift; "$@" > "$out/$name" 2> "$out/$name.err"; rc=$?; [ -s "$out/$name.err" ] || rm -f "$out/$name.err"; echo "$rc $(wc -c < "$out/$name" | tr -d ' ') $name"; }
run lockdown/unpaired.txt ideviceinfo -s
run pair.txt idevicepair pair
run pair-validate.txt idevicepair validate
run lockdown/default.xml ideviceinfo -x
for d in com.apple.disk_usage com.apple.disk_usage.factory com.apple.mobile.battery com.apple.iqagent \
         com.apple.purplebuddy com.apple.PurpleBuddy com.apple.mobile.chaperone com.apple.mobile.third_party_termination \
         com.apple.mobile.lockdownd com.apple.mobile.lockdown_cache com.apple.xcode.developerdomain \
         com.apple.international com.apple.mobile.data_sync com.apple.mobile.tethered_sync \
         com.apple.mobile.mobile_application_usage com.apple.mobile.backup com.apple.mobile.nikita \
         com.apple.mobile.restriction com.apple.mobile.user_preferences com.apple.mobile.sync_data_class \
         com.apple.mobile.software_behavior com.apple.mobile.iTunes.SQLMusicLibraryPostProcessCommands \
         com.apple.mobile.iTunes.accessories com.apple.mobile.internal com.apple.mobile.wireless_lockdown \
         com.apple.fairplay com.apple.iTunes com.apple.mobile.iTunes.store com.apple.mobile.iTunes \
         com.apple.fmip com.apple.Accessibility; do
    run "lockdown/$d.xml" ideviceinfo -x -q "$d"
done
for plane in IODeviceTree IOService IOPower IOUSB IOACPIPlane IOFireWire; do
    run "ioreg/$plane.plist" idevicediagnostics ioreg "$plane"
done
run diagnostics-all.plist idevicediagnostics diagnostics All
run diagnostics-gasgauge.plist idevicediagnostics diagnostics GasGauge
run diagnostics-wifi.plist idevicediagnostics diagnostics WiFi
run mobilegestalt.plist idevicediagnostics mobilegestalt \
    HWModelStr ProductType BoardId ChipID UniqueChipID DieId CPUArchitecture FirmwareVersion BuildVersion \
    ProductVersion SerialNumber MLBSerialNumber RegionInfo ModelNumber DeviceName HardwarePlatform \
    BasebandChipset BasebandFirmwareVersion WifiChipset BluetoothAddress WifiAddress EthernetMacAddress \
    DiskUsage DeviceColor DeviceEnclosureColor main-screen-height main-screen-width main-screen-scale \
    SecureElementID RegulatoryModelNumber ReleaseType SupplementalBuildVersion DeviceSupportsUSBTypeC
( idevicesyslog > "$out/syslog-30s.txt" 2>&1 & p=$!; sleep 30; kill $p ) ; echo "- $(wc -l < "$out/syslog-30s.txt" | tr -d ' ') lines syslog-30s.txt"
run crash/log.txt idevicecrashreport -k -e "$out/crash"
echo "$out: $(du -sh "$out" | cut -f1), $(find "$out" -type f | wc -l | tr -d ' ') files"
