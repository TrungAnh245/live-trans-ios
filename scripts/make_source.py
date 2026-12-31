"""Print an AltStore/SideStore source JSON for one build.

Usage: make_source.py VERSION BUILD SIZE_BYTES  (repo from $GITHUB_REPOSITORY)
"""
import datetime
import json
import os
import sys


def build_source(version: str, build: str, size: int, repo: str) -> dict:
    base = f"https://github.com/{repo}"
    download = f"{base}/releases/download/v{version}/LiveCaption.ipa"
    icon = f"https://raw.githubusercontent.com/{repo}/main/docs/icon.png"
    date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    description = "Live captions and translation for video playing on this iPhone."
    return {
        "name": "LiveCaption",
        "identifier": "com.example.livecaption.source",
        "subtitle": "Builds of LiveCaption",
        "iconURL": icon,
        "website": base,
        "apps": [
            {
                "name": "LiveCaption",
                "bundleIdentifier": "com.example.livecaption",
                "developerName": "LiveCaption",
                "subtitle": "Live translated captions",
                "localizedDescription": description,
                "iconURL": icon,
                "tintColor": "#1F6FEB",
                "category": "utilities",
                "screenshots": [],
                "versions": [
                    {
                        "version": version,
                        "buildVersion": build,
                        "date": date,
                        "localizedDescription": f"Automated build {build}.",
                        "downloadURL": download,
                        "size": size,
                        "minOSVersion": "26.0",
                    }
                ],
                "appPermissions": {"entitlements": [], "privacy": {}},
                # Legacy fields read by older clients.
                "version": version,
                "versionDate": date,
                "versionDescription": f"Automated build {build}.",
                "downloadURL": download,
                "size": size,
            }
        ],
        "news": [],
    }


if __name__ == "__main__":
    version, build, size = sys.argv[1], sys.argv[2], int(sys.argv[3])
    repo = os.environ.get("GITHUB_REPOSITORY", "TrungAnh245/live-trans-ios")
    print(json.dumps(build_source(version, build, size, repo), indent=2))
