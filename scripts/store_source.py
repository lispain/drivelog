"""Generate an AltStore Classic / SideStore source from the actual unsigned IPA."""
import argparse
import datetime
import json
import pathlib
import plistlib
import re
import zipfile

parser = argparse.ArgumentParser()
parser.add_argument("channel", choices=("main", "test", "waypoint"))
parser.add_argument("commit")
parser.add_argument("tag")
parser.add_argument("path")
parser.add_argument("--commit-json", type=pathlib.Path)
parser.add_argument("--compare-json", type=pathlib.Path)
parser.add_argument("--previous-source", type=pathlib.Path)
args = parser.parse_args()
channel, commit, tag, path = args.channel, args.commit, args.tag, args.path

def read_object(path):
    if path is None:
        return {}
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}

def message_of(record):
    value = record.get("commit", {}) if isinstance(record, dict) else {}
    return value.get("message", "") if isinstance(value, dict) else ""

def safe_line(line):
    # Notes are public text from public commit metadata. Do not echo likely
    # secrets, VINs, URLs, precise coordinates, or control characters.
    line = " ".join(line.split()).strip(" •*-")
    if not line or len(line) > 180:
        return ""
    if re.search(r"(?i)(https?://|\b(?:token|secret|password|api[_ -]?key)\s*[:=]|ghp_|github_pat_|sk-[A-Za-z0-9]{12}|\b[A-HJ-NPR-Z0-9]{17}\b|[-+]?\d{1,3}\.\d{4,}\s*[,/]\s*[-+]?\d{1,3}\.\d{4,}|[\w.+-]+@[\w.-]+\.[A-Za-z]{2,})", line):
        return ""
    return line

def explicit_notes(message):
    # A release author can supply Korean or English bullet lines in the
    # actual build commit, following a dedicated heading.
    result = []
    inside = False
    for raw in message.splitlines():
        line = raw.strip()
        if re.fullmatch(r"(?i)(?:#+\s*)?(?:release notes|릴리스 노트|변경사항)\s*[:：]?", line):
            inside = True
            continue
        if inside:
            if not line and result:
                break
            if line.startswith(("-", "*", "•")):
                note = safe_line(line)
                if note and note not in result:
                    result.append(note)
            elif line:
                break
    return result[:6]

def release_notes(commit_record, compare_record):
    message = message_of(commit_record)
    if not isinstance(message, str):
        message = ""
    curated = explicit_notes(message)
    if curated:
        return curated
    # Without authored notes, summarize *actual* public commit subjects.
    # Only use the comparison when it represents an ahead history.
    changes = compare_record.get("commits", [])
    candidates = []
    if compare_record.get("status") == "ahead" and isinstance(changes, list):
        candidates = [message_of(c) for c in reversed(changes)]
    # Always include the exact built commit if the compare result is missing.
    candidates.insert(0, message)
    result = []
    for candidate in candidates:
        if not isinstance(candidate, str) or not candidate.strip():
            continue
        if re.search(r"(?i)\[(?:skip ci|ci skip)\]", candidate):
            continue
        subject = safe_line(candidate.splitlines()[0])
        if not subject or re.match(r"(?i)^(?:merge\b|bump (?:the )?version\b|update (?:app )?version\b)", subject):
            continue
        if subject not in result:
            result.append(subject)
        if len(result) == 6:
            break
    return result or ["상세 변경사항이 등록되지 않았어요. 해당 빌드의 GitHub 커밋 이력을 참고해 주세요."]

def previous_versions(previous_source, bundle, latest):
    # Preserve already-published records and hand-written notes for distinct
    # versions. Do not expose duplicate marketing versions as separate entries.
    apps = previous_source.get("apps", [])
    if not isinstance(apps, list):
        return [latest]
    previous = next((a for a in apps if isinstance(a, dict)
                     and a.get("bundleIdentifier") == bundle), {})
    result = [latest]
    seen = {latest["version"]}
    versions = previous.get("versions", [])
    if not isinstance(versions, list):
        return result
    for item in versions:
        if not isinstance(item, dict):
            continue
        version = item.get("version")
        if isinstance(version, str) and version and version not in seen:
            result.append(item)
            seen.add(version)
    return result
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
if not wp:
    notes = release_notes(read_object(args.commit_json), read_object(args.compare_json))
    version["localizedDescription"] += "\n" + "\n".join("• " + note for note in notes)
versions = previous_versions(read_object(args.previous_source), bundle, version)
name = "웨이포인트" if wp else ("드라이브로그" if channel == "test" else "드라이브로그 (메인)")
privacy = {key[2:-len("UsageDescription")]: value for key, value in info.items()
           if key.startswith("NS") and key.endswith("UsageDescription")}
app = dict(name=name, bundleIdentifier=bundle, developerName="lispain",
           iconURL=icon, versions=versions, appPermissions=dict(entitlements=[], privacy=privacy),
           localizedDescription="테슬라 목적지와 경유지 전송" if wp else "테슬라 BLE 계기판, 경유지 전송 및 주행기록.")
source = dict(name="Lispain Apps" if channel == "main" else name, identifier=f"com.lispain.drivelog.source.{channel}",
              iconURL=icon, apps=[app], news=[])
print(json.dumps(source, ensure_ascii=False, indent=2))
