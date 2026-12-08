#!/usr/bin/env python3
"""Checks that what Gatefold tells Apple and its readers about privacy matches what the app does.

    python3 -I scripts/store-readiness.py check      # this checkout
    python3 -I scripts/store-readiness.py --selftest

App Review rejects an app whose privacy manifest misses a required-reason API (ITMS-91053), and a privacy label or
policy that says less than the app does breaks Guideline 5.1.1 and 5.1.2. Each rule below reads the source, so a
change to what the app touches fails here, on Linux, before it reaches a build:

  - Gatefold/Support/PrivacyInfo.xcprivacy exists, says no tracking, and is copied into the app: project.yml's app
    target takes all of Gatefold/ and excludes no .xcprivacy (xcodegen puts it in Resources; checked with 2.46.0), and
    a generated project.pbxproj, where there is one, has it in Resources.
  - Every required-reason API the app's own code calls, and those its linked packages call without shipping their
    own manifest (UNMANIFESTED_PACKAGES), is declared with a reason Apple accepts for that category.
  - When the app sends telemetry (TELEMETRY_MARKERS in its code), the manifest declares the data it sends, none of it
    linked to the person or used for tracking, the privacy page says so and no longer says it collects nothing, and
    distribution/apple-distribution.json says data is collected and points at that page.
  - When every copy sends the same client ID, neither the privacy page nor distribution/app-store/listing.json (App
    Review's notes and the store copy) says reports carry an ID of their own.
"""

from __future__ import annotations

import json
import plistlib
import re
import sys
import tempfile
from pathlib import Path

MANIFEST = "Gatefold/Support/PrivacyInfo.xcprivacy"
PBXPROJ = "Gatefold.xcodeproj/project.pbxproj"
PROJECT_YML = "project.yml"
PRIVACY_PAGE = "docs/privacy/index.html"
DISTRIBUTION = "distribution/apple-distribution.json"
LISTING = "distribution/app-store/listing.json"  # the App Store copy and App Review's notes
PRIVACY_URL = "https://ourostack.github.io/gatefold/privacy/"
SOURCE_GLOBS = ["Gatefold/**/*.swift", "Packages/*/Sources/**/*.swift"]

# Apple's required-reason API categories: what in Swift reaches each, and the reasons that fit an app like this one.
# https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api
REQUIRED_REASON = {
    "NSPrivacyAccessedAPICategoryUserDefaults": {
        "pattern": r"\bUserDefaults\b|@AppStorage\b",
        "reasons": {"CA92.1", "1C8F.1", "C56D.1", "AC6B.1"},
    },
    "NSPrivacyAccessedAPICategoryFileTimestamp": {
        "pattern": r"\b(creationDate|modificationDate|contentModificationDate\w*|creationDateKey|fileModificationDate|"
                   r"attributesOfItem|getattrlist\w*|fstatat|lstat|fstat)\b|[^\w.]stat\(",
        "reasons": {"C617.1", "3B52.1", "0A2A.1", "DDA9.1"},
    },
    "NSPrivacyAccessedAPICategorySystemBootTime": {
        "pattern": r"\b(systemUptime|mach_absolute_time)\b",
        "reasons": {"35F9.1", "8FFB.1", "3D61.1"},
    },
    "NSPrivacyAccessedAPICategoryDiskSpace": {
        "pattern": r"\b(volumeAvailableCapacity\w*|volumeTotalCapacity\w*|systemFreeSize|systemSize|statv?fs)\b",
        "reasons": {"85F4.1", "E174.1", "7D9E.1", "B728.1"},
    },
    "NSPrivacyAccessedAPICategoryActiveKeyboards": {
        "pattern": r"\bactiveInputModes\b",
        "reasons": {"3EC4.1", "54BD.1"},
    },
}

# Packages linked into the app that ship no PrivacyInfo.xcprivacy of their own, and the required-reason APIs their
# code calls, read from each one's source at the revision Package.resolved pins. Their calls are the app's to declare.
# (CryptoSwift, ZIPFoundation and SQLite.swift ship manifests; SwiftSoup, Fuzi and DifferenceKit call none of these.)
UNMANIFESTED_PACKAGES = {
    "NSPrivacyAccessedAPICategoryUserDefaults": "Readium Navigator (EPUBPreferences+Legacy.swift reads UserDefaults.standard)",
    "NSPrivacyAccessedAPICategoryFileTimestamp": "Zip, which Readium links (Zip.swift reads FileAttributeKey.modificationDate)",
}

# Code that sends anything off the device to us rather than to the reader's own PocketBook Cloud.
TELEMETRY_MARKERS = [r"posthog\.com"]

# Every event the app sends (`capture("gatefold_…"` in its code, plus the place events GatefoldTelemetry names) and
# the App Privacy data types it is. Every event also carries the app and iOS versions, phone, pad or foldable
# (COMMON_PROPERTIES), and one client ID that every copy of Gatefold shares, so no report can be told apart by phone
# and there is no Device ID to declare (Drift Remote does the same). None is linked to a person or used for tracking. A new event fails the check until it is listed
# here, in the manifest and on the privacy page.
TELEMETRY_EVENTS = {
    "gatefold_download": {"NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    "gatefold_place_push": {"NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    "gatefold_place_pull": {"NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    "gatefold_download_tap": {"NSPrivacyCollectedDataTypeProductInteraction"},
    "gatefold_books_added": {"NSPrivacyCollectedDataTypeProductInteraction"},
    # How the note about books that came aboard ended (timed out, closed, Read, replaced) and whether it offered Read.
    "gatefold_arrival_note": {"NSPrivacyCollectedDataTypeProductInteraction"},
    # A book handed over from Files or another app: that it happened, and whether the shelf opened it or showed the note.
    "gatefold_hand_off": {"NSPrivacyCollectedDataTypeProductInteraction", "NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    # A catalog page's books and how many of them the catalog gave a picture: counts only.
    "gatefold_catalog_covers": {"NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    "gatefold_open": {"NSPrivacyCollectedDataTypePerformanceData"},
    "gatefold_jump": {"NSPrivacyCollectedDataTypePerformanceData"},
    # A turn or jump into another chapter: turn or jump, how long its words took to show (in buckets), whether its web
    # view was new or reused (#788), for a jump whether it came from Contents or a link, whether it was the first
    # since launch (#813), for a chapter that never placed whether its reload or the last resort brought it, and whether
    # its words showed, it was still waiting when sent as slow, or he left first (#821).
    "gatefold_chapter_arrival": {"NSPrivacyCollectedDataTypePerformanceData"},
    # The launch's longest gap between frames in the 5 s after the first (in buckets), whether it was cold or warm
    # (#813), its time from the process starting to the first frame (in buckets) and whether iOS prewarmed it (#1070),
    # whether it opened to the shelf or into a book, and its time to the shelf's covers drawn (in buckets) (#1131).
    "gatefold_launch_hold": {"NSPrivacyCollectedDataTypePerformanceData"},
    # A page built again because it stopped answering a reflow's script, or because WebKit ended its web content process:
    # which of the two, whether the new page was swapped in, how many misses were refused a second rebuild at a place
    # already built again, and the reflow's restarts by then (#1037).
    "gatefold_silent_page": {"NSPrivacyCollectedDataTypePerformanceData"},
    # A reopened page that slipped off his saved place and was put back on it, once: whether it landed there, and which
    # of the guard's looks found it off (#780). The app's own behaviour, not his: other diagnostic data.
    "gatefold_landing_guard": {"NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    # A Cloud catch-up's landing whose web view hadn't yet scrolled to the place written: whether the screen came there
    # (#793). The app's own behaviour, not his: other diagnostic data.
    "gatefold_landing_screen_lag": {"NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    # An open's settle that read the page before Readium had shown its spread, because the show never came within the
    # settle's bound: that it happened, nothing more. The app's own behaviour, not his: other diagnostic data.
    "gatefold_settle_unshown": {"NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    # Page turns' longest frames, counted: for the first turn after the open, a tap's and a swipe's, how many turns had
    # their longest frame in each bucket, how many began with their leaf picture ready, being made or neither, and the
    # leaves pictured by main's time for each, and how many curls the Metal layer drew, SwiftUI drew or faded; sent
    # every 50 turns, on closing the book and on leaving the app. How the app performs: performance data.
    "gatefold_turn_frames": {"NSPrivacyCollectedDataTypePerformanceData"},
    # Page turns' hitches as MetricKit measured them, about once a day: the turns, their hitch and animation time and a
    # bucket of hitch time per second of turning. How the app performs: performance data.
    "gatefold_turn_hitches": {"NSPrivacyCollectedDataTypePerformanceData"},
    # Long presses on the page, counted: presses on words and how many ended with no selection (the first since launch
    # apart), and presses off the words; sent on closing the book and on leaving the app. How he uses the page and how
    # often it drops a press: product interaction and diagnostic data.
    "gatefold_long_presses": {"NSPrivacyCollectedDataTypeProductInteraction", "NSPrivacyCollectedDataTypeOtherDiagnosticData"},
    # An open's holds in the 30 s after he asked for the book: how many gaps between frames of 100 ms or more fell in
    # each bucket, the longest's bucket (also in millisecond buckets, #1070), and whether it was the first open since
    # launch (#832). Performance data.
    "gatefold_open_holds": {"NSPrivacyCollectedDataTypePerformanceData"},
    # A sheet's open in the reader (Search, Contents, Your Page, a highlight's card, a note, sign-in): which sheet by
    # its fixed name, the longest gap between frames in the 1.5 s after he asked for it in a few steps, and whether it
    # was the first of that sheet and the first sheet since launch (#1122). Performance data.
    "gatefold_sheet_open": {"NSPrivacyCollectedDataTypePerformanceData"},
    # How long chapter requests took to reach the reader's server after their load began, counted by bucket for a web
    # view's first document and a later one, sent every 50 loads, on closing the book and on leaving the app (#832).
    # Performance data.
    "gatefold_server_waits": {"NSPrivacyCollectedDataTypePerformanceData"},
    # How long chapter pages took from their load's start until shown, counted by bucket for a web view's first
    # document and a later one, such as a turn's crossing into the next chapter, sent every 50 loads, on closing the
    # book and on leaving the app (#94). Performance data.
    "gatefold_shown_waits": {"NSPrivacyCollectedDataTypePerformanceData"},
    # How long the page count behind an open book took, in all and per chapter, in wide steps, with the book's chapters
    # in wide steps, its counters, whether it finished and whether it waited for turns (#832). Performance data.
    "gatefold_page_count": {"NSPrivacyCollectedDataTypePerformanceData"},
    # After he taps a book waiting open behind the shelf, a wait for the page to rest that ran out instead: which one
    # (the zoom never told its end, or a page loading behind his never told its first page), by a fixed name.
    # Performance data.
    "gatefold_rest_bound": {"NSPrivacyCollectedDataTypePerformanceData"},
    # How long the picture of the page kept for a later reopen held the main thread when he looked away from the app,
    # in buckets, and whether a picture was kept (#850). Performance data.
    "gatefold_reopen_picture": {"NSPrivacyCollectedDataTypePerformanceData"},
    # His jumps and turns the page was too busy to take at once, counted: for each way he moved (the scrubber,
    # Contents, a search hit, a highlight, a bookmark, a link, a turn) how many were sent again and taken, gave up, were
    # dropped by his next move or replaced by a newer one, and the refusals in all; sent on closing the book and on
    # leaving the app. How he moves and how often the app drops a move: product interaction and diagnostic data.
    "gatefold_refused_jumps": {"NSPrivacyCollectedDataTypeProductInteraction", "NSPrivacyCollectedDataTypeOtherDiagnosticData"},
}
TELEMETRY_DATA = set().union(*TELEMETRY_EVENTS.values())
DEVICE_ID = "NSPrivacyCollectedDataTypeDeviceID"
# The telemetry sends no ID of its own only while its file names one fixed client ID, sends nothing else as
# distinct_id and makes no unique value. Anywhere in the app, a vendor or advertising ID is a Device ID too.
SHARED_CLIENT_ID = r'static let sharedClientID = "[^"\\]+"'
SENDS_SHARED_ID = r"distinct_id: Self\.sharedClientID"
SENDS_OTHER_ID = r"distinct_id: (?!Self\.sharedClientID\b|String\b)"  # String: the payload's own field
MAKES_UNIQUE_VALUE = r"UUID\(\)|globallyUniqueString"
DEVICE_IDENTIFIER = r"identifierForVendor|advertisingIdentifier"
# Page wording that promises each report an ID of its own.
PAGE_OWN_ID = (r"(?<!no )(?<!not a )(?<!not an )\b(random|install(ation)?|unique|anonymous|per[- ]install)\s+ID\b"
               r"|\bID (made|created) (at|when you) install")
EVENT_NAME = r'"(gatefold_[a-z_]+)"'
# What every report carries besides its own properties (`props["…"] = ` in the telemetry's capture), and the words
# the privacy page must use to tell it. `app` is the fixed name "gatefold", which tells nothing. PostHog's own
# `$` switches are not data and are left out.
COMMON_PROPERTY = r'props\["([a-z_]+)"\] ='
COMMON_PROPERTIES = {
    "app": None,
    "app_version": r"version of Gatefold",
    "app_build": r"version of Gatefold",
    "os_version": r"\bof iOS\b",
    "device_class": r"\bphone, an iPad or a foldable\b",
}
# A model identifier ("iPhone18,3") would say which phone sent a report. Only the class (DeviceClass) may go out.
MODEL_IDENTIFIER = r"\butsname\b|\bhw\.machine\b|\bhw\.model\b"

# Sentences the privacy page may not carry while telemetry ships.
NOTHING_COLLECTED = [r"collects nothing", r"No analytics", r"We never see .*anything you do"]

# The signed-in session keeps the password in the Keychain to sign in again (GatefoldCloud's StoredSession), so the
# page may not say it is never stored.
KEPT_PASSWORD = r"\bvar password: String\?"
PASSWORD_NEVER_KEPT = r"password is never (stored|kept|saved)|never (store|keep|save)s? your password"


def sources(root: Path) -> list[Path]:
    out: list[Path] = []
    for glob in SOURCE_GLOBS:
        out += [p for p in root.glob(glob) if "/.build/" not in p.as_posix() and "Tests" not in p.parts[-2]]
    return sorted(set(out))


def read_sources(root: Path) -> str:
    return "\n".join(p.read_text(errors="replace") for p in sources(root))


def check(root: Path) -> list[str]:
    problems: list[str] = []
    manifest_path = root / MANIFEST
    if not manifest_path.is_file():
        return [f"{MANIFEST} is missing: App Store Connect refuses a build without a privacy manifest (ITMS-91053)."]
    try:
        manifest = plistlib.loads(manifest_path.read_bytes())
    except Exception as e:  # noqa: BLE001 - any parse failure is the finding
        return [f"{MANIFEST} is not a property list: {e}"]

    spec = (root / PROJECT_YML).read_text(errors="replace") if (root / PROJECT_YML).is_file() else ""
    app = spec.split("\n  Gatefold:\n", 1)[1].split("\n  Gatefold", 1)[0] if "\n  Gatefold:\n" in spec else ""
    excluded = re.findall(r"^ +excludes:\n((?:          - .*\n?)+)", app, re.M)
    if not re.search(r"- path: Gatefold\n", app) or any(re.search(r"xcprivacy|Support", e) for e in excluded):
        problems.append(f"{PROJECT_YML}: the Gatefold target must take Gatefold/ whole, so {MANIFEST} is a resource.")
    pbx = root / PBXPROJ
    if pbx.is_file() and "PrivacyInfo.xcprivacy in Resources" not in pbx.read_text(errors="replace"):
        problems.append(f"{MANIFEST} is not in the app's Resources build phase ({PBXPROJ}); run xcodegen generate.")

    if manifest.get("NSPrivacyTracking") is not False:
        problems.append("NSPrivacyTracking must be false: Gatefold tracks no one.")
    if manifest.get("NSPrivacyTrackingDomains"):
        problems.append("NSPrivacyTrackingDomains must be empty.")

    declared: dict[str, set[str]] = {}
    for entry in manifest.get("NSPrivacyAccessedAPITypes", []):
        declared[entry.get("NSPrivacyAccessedAPIType", "")] = set(entry.get("NSPrivacyAccessedAPITypeReasons", []))
    code = read_sources(root)
    for category, rule in REQUIRED_REASON.items():
        needed_by = []
        m = re.search(rule["pattern"], code)
        if m:
            needed_by.append(f"the app's code ({m.group(0).strip()})")
        if category in UNMANIFESTED_PACKAGES:
            needed_by.append(UNMANIFESTED_PACKAGES[category])
        if not needed_by:
            continue
        reasons = declared.get(category)
        if reasons is None:
            problems.append(f"{category} is used by {' and '.join(needed_by)} but not declared in {MANIFEST}.")
        elif not reasons & rule["reasons"]:
            problems.append(f"{category} needs one of {sorted(rule['reasons'])}; {MANIFEST} gives {sorted(reasons)}.")

    collected = {e.get("NSPrivacyCollectedDataType"): e for e in manifest.get("NSPrivacyCollectedDataTypes", [])}
    for kind, e in collected.items():
        if e.get("NSPrivacyCollectedDataTypeTracking") is not False:
            problems.append(f"{kind} must say NSPrivacyCollectedDataTypeTracking false.")
        if not e.get("NSPrivacyCollectedDataTypePurposes"):
            problems.append(f"{kind} needs at least one NSPrivacyCollectedDataTypePurposes entry.")

    sends = any(re.search(m, code) for m in TELEMETRY_MARKERS)
    for event in sorted(set(re.findall(EVENT_NAME, code)) - TELEMETRY_EVENTS.keys()):
        problems.append(f"The app sends the event {event}, which TELEMETRY_EVENTS doesn't list: add its App Privacy "
                        f"data types there, to {MANIFEST} and to {PRIVACY_PAGE}.")
    page = (root / PRIVACY_PAGE).read_text(errors="replace") if (root / PRIVACY_PAGE).is_file() else ""
    dist = json.loads((root / DISTRIBUTION).read_text()) if (root / DISTRIBUTION).is_file() else {}
    listing = json.loads((root / LISTING).read_text()) if (root / LISTING).is_file() else {}
    # What App Review and the store page read: the review notes and every localization's copy.
    review = listing.get("review") if isinstance(listing.get("review"), dict) else {}
    locs = listing.get("localizations") if isinstance(listing.get("localizations"), dict) else {}
    listing_text = "\n".join([str(review.get("notes") or "")] + [
        str(v) for loc in locs.values() if isinstance(loc, dict) for v in loc.values() if v is not None])
    privacy = [c.get("store", {}).get("privacy", {}) for c in dist.get("channels", [])]
    telemetry_code = "\n".join(p.read_text(errors="replace") for p in sources(root)
                               if "distinct_id" in p.read_text(errors="replace"))
    own_id = bool(re.search(DEVICE_IDENTIFIER, code)) or (sends and not (
        re.search(SHARED_CLIENT_ID, telemetry_code) and re.search(SENDS_SHARED_ID, telemetry_code)
        and not re.search(SENDS_OTHER_ID, telemetry_code) and not re.search(MAKES_UNIQUE_VALUE, telemetry_code)))
    expected = (TELEMETRY_DATA | ({DEVICE_ID} if own_id else set())) if sends else set()
    m = re.search(MODEL_IDENTIFIER, code)
    if m:
        problems.append(f"The app reads a model identifier ({m.group(0)}); reports may say only phone, pad or foldable.")
    for prop in sorted(set(re.findall(COMMON_PROPERTY, telemetry_code))):
        if prop not in COMMON_PROPERTIES:
            problems.append(f"The telemetry sends {prop} on every report, which COMMON_PROPERTIES doesn't list: add it "
                            f"there with the words {PRIVACY_PAGE} uses to tell it.")
        elif sends and COMMON_PROPERTIES[prop] and not re.search(COMMON_PROPERTIES[prop], page):
            problems.append(f"{PRIVACY_PAGE} must say every report carries {prop} "
                            f"(matching {COMMON_PROPERTIES[prop]!r}).")
    if DEVICE_ID in collected.keys() - expected:
        why = "every copy sends the same client ID" if sends else "the app sends no telemetry"
        problems.append(f"{MANIFEST} declares {DEVICE_ID}, but {why}: drop it.")
    if sends:
        for kind in sorted(expected - collected.keys()):
            problems.append(f"The app sends telemetry, so {MANIFEST} must declare {kind}.")
        for kind in sorted(expected & collected.keys()):
            if collected[kind].get("NSPrivacyCollectedDataTypeLinked") is not False:
                problems.append(f"{kind} is sent with no account and no ID of its own, so it must say Linked false.")
        if not own_id and re.search(PAGE_OWN_ID, page, re.I):
            problems.append(f"{PRIVACY_PAGE} says reports carry an ID of their own, but every copy sends the same one.")
        if not own_id and re.search(PAGE_OWN_ID, listing_text, re.I):
            problems.append(f"{LISTING} says reports carry an ID of their own, but every copy sends the same one.")
        for phrase in NOTHING_COLLECTED:
            if re.search(phrase, page):
                problems.append(f"{PRIVACY_PAGE} says \"{phrase}\", but release builds send telemetry.")
        if not re.search(r"diagnostic", page, re.I):
            problems.append(f"{PRIVACY_PAGE} must say what the diagnostic telemetry sends.")
        for p in privacy:
            if p.get("collectsData") is not True:
                problems.append(f"{DISTRIBUTION}: privacy.collectsData must be true while telemetry ships.")
    if re.search(KEPT_PASSWORD, code) and re.search(PASSWORD_NEVER_KEPT, page, re.I):
        problems.append(f"{PRIVACY_PAGE} says the password is never stored, but the Keychain keeps it to sign in again.")
    for p in privacy:
        if p.get("policyUrl") != PRIVACY_URL:
            problems.append(f"{DISTRIBUTION}: privacy.policyUrl must be {PRIVACY_URL}, the page the listing names.")
    return problems


# --- selftest -------------------------------------------------------------------------------------------------------

def _manifest(api_types=None, collected=None, tracking=False, extra=()) -> bytes:
    kinds = sorted(TELEMETRY_DATA) if collected is None else []
    entries = (collected or []) + [
        {"NSPrivacyCollectedDataType": k, "NSPrivacyCollectedDataTypeLinked": False,
         "NSPrivacyCollectedDataTypeTracking": False,
         "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]}
        for k in kinds + list(extra)]
    return plistlib.dumps({
        "NSPrivacyTracking": tracking,
        "NSPrivacyTrackingDomains": [],
        "NSPrivacyAccessedAPITypes": api_types if api_types is not None else [
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
             "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]},
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
             "NSPrivacyAccessedAPITypeReasons": ["C617.1"]},
        ],
        "NSPrivacyCollectedDataTypes": entries,
    })


def _tree(tmp: Path, *, manifest: bytes | None = None, code: str = "let d = UserDefaults.standard\n",
          page: str = "<p>Diagnostic counts only.</p>", collects=True, url=PRIVACY_URL, in_resources=True,
          excludes: str = '"**/.DS_Store"', notes: str | None = None, description: str | None = None) -> Path:
    (tmp / "Gatefold/Support").mkdir(parents=True)
    (tmp / "Gatefold/App").mkdir(parents=True)
    (tmp / "Gatefold.xcodeproj").mkdir()
    (tmp / "docs/privacy").mkdir(parents=True)
    (tmp / "distribution").mkdir()
    if manifest is not None:
        (tmp / MANIFEST).write_bytes(manifest)
    (tmp / "Gatefold/App/App.swift").write_text(code)
    (tmp / PBXPROJ).write_text("PrivacyInfo.xcprivacy in Resources" if in_resources else "")
    (tmp / PROJECT_YML).write_text("targets:\n  Gatefold:\n    type: application\n    sources:\n      - path: Gatefold\n"
                                   f"        excludes:\n          - {excludes}\n  GatefoldTests:\n    type: bundle\n")
    (tmp / PRIVACY_PAGE).write_text(page)
    if notes is not None or description is not None:
        (tmp / LISTING).parent.mkdir(parents=True, exist_ok=True)
        (tmp / LISTING).write_text(json.dumps({"review": {"notes": notes},
                                               "localizations": {"en-US": {"description": description, "whatsNew": None}}}))
    (tmp / DISTRIBUTION).write_text(json.dumps(
        {"channels": [{"store": {"privacy": {"policyUrl": url, "collectsData": collects}}}]}))
    return tmp


def selftest() -> int:
    telemetry = ('let u = URL(string: "https://us.i.posthog.com/i/v0/e/")\nlet d = UserDefaults.standard\n'
                 'static let sharedClientID = "gatefold-app"\nlet p = Payload(distinct_id: Self.sharedClientID)\n')
    own_id_page = "<p>Diagnostic counts, with a random ID made at install.</p>"
    cases = [
        ("a missing manifest fails", dict(manifest=None), ["is missing"]),
        ("a good manifest, no telemetry, passes", dict(manifest=_manifest(collected=[]), collects=False), []),
        ("a good manifest with telemetry passes", dict(manifest=_manifest(), code=telemetry), []),
        ("a manifest outside the build fails", dict(manifest=_manifest(), in_resources=False), ["Resources build phase"]),
        ("a project.yml that excludes the manifest fails",
         dict(manifest=_manifest(), excludes='"**/*.xcprivacy"'), ["must take Gatefold/ whole"]),
        ("tracking fails", dict(manifest=_manifest(tracking=True)), ["NSPrivacyTracking must be false"]),
        ("an event nobody listed fails",
         dict(manifest=_manifest(), code=telemetry + 'capture("gatefold_secret_sauce", properties: [:])\n'),
         ["sends the event gatefold_secret_sauce"]),
        ("a listed event passes",
         dict(manifest=_manifest(), code=telemetry + 'capture("gatefold_jump", properties: [:])\n'), []),
        ("a later source path naming Support is no exclude",
         dict(manifest=_manifest(), excludes='"**/.DS_Store"\n      - path: Support/Generated.swift'), []),
        ("an undeclared UserDefaults use fails",
         dict(manifest=_manifest(api_types=[{"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
                                             "NSPrivacyAccessedAPITypeReasons": ["C617.1"]}])),
         ["NSPrivacyAccessedAPICategoryUserDefaults is used by"]),
        ("a package's file timestamps count even when the app's code has none",
         dict(manifest=_manifest(api_types=[{"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
                                             "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]}])),
         ["NSPrivacyAccessedAPICategoryFileTimestamp is used by Zip"]),
        ("a reason from another category fails",
         dict(manifest=_manifest(api_types=[
             {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
              "NSPrivacyAccessedAPITypeReasons": ["C617.1"]},
             {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
              "NSPrivacyAccessedAPITypeReasons": ["C617.1"]}])),
         ["NSPrivacyAccessedAPICategoryUserDefaults needs one of"]),
        ("boot time in the app's code must be declared",
         dict(manifest=_manifest(), code="let t = ProcessInfo.processInfo.systemUptime\n"),
         ["NSPrivacyAccessedAPICategorySystemBootTime is used by the app's code (systemUptime)"]),
        ("telemetry without its data types fails",
         dict(manifest=_manifest(collected=[]), code=telemetry),
         ["must declare NSPrivacyCollectedDataTypeOtherDiagnosticData",
          "must declare NSPrivacyCollectedDataTypePerformanceData"]),
        ("a device ID the app doesn't send fails",
         dict(manifest=_manifest(extra=[DEVICE_ID]), code=telemetry),
         [f"declares {DEVICE_ID}, but every copy sends the same client ID"]),
        ("a random install ID must be declared as a device ID",
         dict(manifest=_manifest(), code=telemetry + "let id = UUID().uuidString\n"),
         [f"must declare {DEVICE_ID}"]),
        ("a distinct_id other than the shared client ID must be declared as a device ID",
         dict(manifest=_manifest(), code=telemetry.replace("distinct_id: Self.sharedClientID", "distinct_id: installID")),
         [f"must declare {DEVICE_ID}"]),
        ("a system-made unique string must be declared as a device ID",
         dict(manifest=_manifest(), code=telemetry + "let s = ProcessInfo.processInfo.globallyUniqueString\n"),
         [f"must declare {DEVICE_ID}"]),
        ("a declared random install ID, told on the page, passes",
         dict(manifest=_manifest(extra=[DEVICE_ID]), code=telemetry + "let id = UUID().uuidString\n", page=own_id_page),
         []),
        ("a page that promises a random install ID fails",
         dict(manifest=_manifest(), code=telemetry, page=own_id_page), ["says reports carry an ID of their own"]),
        ("review notes that promise a random install ID fail",
         dict(manifest=_manifest(), code=telemetry, notes="Counts go to PostHog, with a random install ID."),
         [f"{LISTING} says reports carry an ID of their own"]),
        ("store copy that promises a unique ID fails",
         dict(manifest=_manifest(), code=telemetry, description="Anonymous counts, each with a unique ID."),
         [f"{LISTING} says reports carry an ID of their own"]),
        ("review notes that say every copy sends the same name pass",
         dict(manifest=_manifest(), code=telemetry, notes="Counts go to PostHog under one name every copy shares."),
         []),
        ("a page that says there is no device ID passes",
         dict(manifest=_manifest(), code=telemetry, page="<p>Diagnostic counts. No device ID, no unique ID.</p>"), []),
        ("a device ID declared with no telemetry fails",
         dict(manifest=_manifest(collected=[], extra=[DEVICE_ID]), collects=False),
         [f"declares {DEVICE_ID}, but the app sends no telemetry"]),
        ("telemetry with a page that says nothing is collected fails",
         dict(manifest=_manifest(), code=telemetry, page="<p>Gatefold collects nothing. No analytics.</p>"),
         ['says "collects nothing"', 'says "No analytics"', "must say what the diagnostic telemetry sends"]),
        ("a page that says the password is never stored fails while the session keeps it",
         dict(manifest=_manifest(), code="struct StoredSession { public var password: String? }\n",
              page="<p>No tracking. Diagnostic counts only. Your password is never stored.</p>"),
         ["says the password is never stored"]),
        ("telemetry with collectsData false fails",
         dict(manifest=_manifest(), code=telemetry, collects=False), ["collectsData must be true"]),
        ("another privacy URL fails", dict(manifest=_manifest(), url="https://ouroboros.bot/privacy"),
         ["policyUrl must be"]),
        ("a property every report carries that COMMON_PROPERTIES doesn't list fails",
         dict(manifest=_manifest(), code=telemetry + 'props["battery_level"] = .int(80)\n'),
         ["sends battery_level on every report"]),
        ("a device class the page doesn't tell fails",
         dict(manifest=_manifest(), code=telemetry + 'props["device_class"] = .string(deviceClass().rawValue)\n'),
         [f"{PRIVACY_PAGE} must say every report carries device_class"]),
        ("a device class told on the page passes",
         dict(manifest=_manifest(), code=telemetry + 'props["device_class"] = .string(deviceClass().rawValue)\n',
              page="<p>Diagnostic counts. Each says whether a phone, an iPad or a foldable sent it.</p>"), []),
        ("a model identifier fails",
         dict(manifest=_manifest(), code=telemetry + "var u = utsname(); uname(&u)\n"), ["model identifier"]),
        ("linked telemetry fails",
         dict(manifest=_manifest(collected=[
             {"NSPrivacyCollectedDataType": k, "NSPrivacyCollectedDataTypeLinked": True,
              "NSPrivacyCollectedDataTypeTracking": False,
              "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]}
             for k in sorted(TELEMETRY_DATA)]), code=telemetry),
         ["must say Linked false"]),
    ]
    failed = 0
    for name, kwargs, expected in cases:
        with tempfile.TemporaryDirectory() as tmp:
            got = check(_tree(Path(tmp), **kwargs))
        ok = all(any(e in g for g in got) for e in expected) and (bool(expected) == bool(got))
        print(f"{'ok  ' if ok else 'FAIL'} {name}")
        if not ok:
            failed += 1
            print("     expected:", expected)
            print("     got:     ", got)
    print(f"{len(cases) - failed}/{len(cases)} passed")
    return 1 if failed else 0


def main(argv: list[str]) -> int:
    if argv[1:] == ["--selftest"]:
        return selftest()
    if argv[1:2] == ["check"]:
        root = Path(argv[2]) if len(argv) > 2 else Path(__file__).resolve().parent.parent
        problems = check(root)
        for p in problems:
            print(f"::error::{p}")
        print("Store readiness: " + ("ok" if not problems else f"{len(problems)} problem(s)"))
        return 1 if problems else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
