"""Generate an AltStore Classic / SideStore source from the actual unsigned IPA."""
import datetime
import json
import pathlib
import plistlib
import sys
import zipfile

channel, commit, tag, path = sys.argv[1:]
label = {"main":"메인","test":"테스트","waypoint":"웨이포인트"}[channel]
wp = channel == "waypoint"
repo = "waypoint" if wp else "drivelog"
ipa = pathlib.Path(path)
with zipfile.ZipFile(ipa) as archive:
    info_path, = [p for p in archive.namelist() if p.startswith("Payload/")
                  and p.endswith(".app/Info.plist") and p.count("/") == 2]
    info = plistlib.loads(archive.read(info_path))
bundle = info["CFBundleIdentifier"]
if bundle != ("com.lispain.waypoint" if wp else "com.lispain.teslablelogger"):
    raise ValueError("Unexpected bundle identifier")
icon = (f"https://raw.githubusercontent.com/lispain/{repo}/{commit}/"
        "TeslaBLELogger/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
version = dict(version=info["CFBundleShortVersionString"],
               date=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
               size=ipa.stat().st_size, minOSVersion=info["MinimumOSVersion"],
               localizedDescription=f"{label} · 빌드 {info['CFBundleVersion']} · {commit[:7]}",
               downloadURL=f"https://github.com/lispain/{repo}/releases/download/{tag}/{ipa.name}")
name = "웨이포인트" if wp else ("드라이브로그" if channel == "test" else "드라이브로그 (메인)")
privacy = {key[2:-len("UsageDescription")]: value for key, value in info.items()
           if key.startswith("NS") and key.endswith("UsageDescription")}
app = dict(name=name, bundleIdentifier=bundle, developerName="lispain",
           iconURL=icon, versions=[version], appPermissions=dict(entitlements=[], privacy=privacy),
           localizedDescription="테슬라 목적지와 경유지 전송" if wp else "테슬라 BLE 계기판, 경유지 전송 및 주행기록.")
source = dict(name="Lispain Apps" if channel == "main" else name, identifier=f"com.lispain.drivelog.source.{channel}",
              iconURL=icon, apps=[app], news=[])
print(json.dumps(source, ensure_ascii=False, indent=2))
