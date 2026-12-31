#!/usr/bin/env python3
"""Check the installed identity and exported entry points in an APK manifest.

Input is XML from `apkanalyzer manifest print app-gallery-debug.apk`.
The check intentionally runs on the merged artifact, including plugin manifests.
"""

import argparse
import sys
import xml.etree.ElementTree as ET

ANDROID = "{http://schemas.android.com/apk/res/android}"
PACKAGE = "com.ente.gallery"
NAMESPACE = "io.ente.photos"


def check(root):
    errors = []

    def require(condition, message):
        if not condition:
            errors.append(message)

    package = root.get("package", "")
    require(package in (PACKAGE, PACKAGE + ".debug"), "Unexpected application ID: " + package)
    for permission in root.findall("uses-permission"):
        require(permission.get(ANDROID + "name") not in ("android.permission.SCHEDULE_EXACT_ALARM", "android.permission.USE_EXACT_ALARM"), "Gallery uses inexact reminders only")
    app = root.find("application")
    if app is None:
        return errors + ["Missing application element"]

    require(app.get(ANDROID + "name") == NAMESPACE + ".EnteApplication", "Application class changed")
    require(app.get(ANDROID + "allowBackup") == "false", "App data backup must remain disabled")
    activities = {item.get(ANDROID + "name"): item for item in app.findall("activity")}
    for name in ("MainActivity", "MediaPickerActivity", "MediaReviewActivity"):
        require(NAMESPACE + "." + name in activities, "Missing media entry point: " + name)
    pip = activities.get(NAMESPACE + ".platform.pip.PipActivity")
    require(pip is not None and pip.get(ANDROID + "supportsPictureInPicture") == "true", "Missing picture-in-picture support")
    if pip is not None:
        require(pip.get(ANDROID + "exported") == "false", "Picture-in-picture activity must be private")
        require(pip.get(ANDROID + "taskAffinity") == package + ".pip", "Picture-in-picture task must be scoped to Gallery")

    receivers = {item.get(ANDROID + "name") for item in app.findall("receiver")}
    require(NAMESPACE + ".EnteMemoryWidgetProvider" in receivers, "Missing local memory widget")
    for name in ("EnteAlbumsWidgetProvider", "EntePeopleWidgetProvider"):
        require(NAMESPACE + "." + name not in receivers, "Cloud widget still registered: " + name)

    for component in app:
        if component.tag == "meta-data":
            continue
        name = component.get(ANDROID + "name", "")
        require(not name.startswith(("com.google.firebase.", "io.flutter.plugins.firebase.messaging.", "io.sentry.")), "Telemetry/push entry point still registered: " + name)

    aliases = app.findall("activity-alias")
    require(bool(aliases), "Missing launcher aliases")
    for alias in aliases:
        require(alias.get(ANDROID + "name", "").startswith(package + ".Icon"), "Launcher alias uses another app's package")
        require(alias.get(ANDROID + "targetActivity") == NAMESPACE + ".MainActivity", "Launcher alias targets an unknown activity")

    launchers = []
    for component in list(activities.values()) + aliases:
        if component.get(ANDROID + "enabled") == "false":
            continue
        for intent in component.findall("intent-filter"):
            if any(category.get(ANDROID + "name") == "android.intent.category.LAUNCHER" for category in intent.findall("category")):
                launchers.append(component.get(ANDROID + "name"))
    require(launchers == [package + ".IconGreen"], "Expected one enabled gallery launcher, found: " + repr(launchers))

    for data in root.findall(".//intent-filter/data"):
        require(data.get(ANDROID + "scheme") != "ente", "Gallery must not claim the ente:// scheme")
        host = data.get(ANDROID + "host", "")
        require(not any(host == domain or host.endswith("." + domain) for domain in ("ente.com", "ente.io")), "Gallery must not claim an Ente web link: " + host)
    for meta in app.findall("meta-data"):
        require(meta.get(ANDROID + "name") != "io.sentry.dsn", "Sentry DSN is still configured")
        if meta.get(ANDROID + "name") == "io.sentry.auto-init":
            require(meta.get(ANDROID + "value") == "false", "Sentry auto-init must be disabled")
        require(meta.get(ANDROID + "name") != "asset_statements", "Upstream web associations are still registered")
    for action in root.findall(".//intent-filter/action"):
        require(action.get(ANDROID + "name") not in ("android.intent.action.SEND", "android.intent.action.SEND_MULTIPLE"), "Upstream backup import is still registered")

    for permission in root.findall("uses-permission"):
        require(permission.get(ANDROID + "name") != "com.android.vending.BILLING", "Play Billing is still packaged")

    for provider in app.findall("provider"):
        for authority in provider.get(ANDROID + "authorities", "").split(";"):
            require(authority.startswith(package + "."), "Provider authority is not scoped to the gallery app: " + authority)

    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", help="XML produced by apkanalyzer manifest print")
    args = parser.parse_args()
    try:
        errors = check(ET.parse(args.manifest).getroot())
    except (OSError, ET.ParseError) as error:
        print(error, file=sys.stderr)
        return 1
    if errors:
        for error in errors:
            print(error, file=sys.stderr)
        return 1
    print("Gallery manifest: isolated app ID, launcher, providers and media entry points verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
