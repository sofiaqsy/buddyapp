# App Store privacy answers (draft, 17 Dec 2026)

For Keyla to enter in App Store Connect: Apps > Buddy > App Privacy > Edit.
Publish these answers together with the version that has the recorder on, not before.
They match `BuddyApp/Resources/PrivacyInfo.xcprivacy`.

## Add

| Data type (Apple's name) | Group | Purposes | Linked to the user? | Used for tracking? |
|---|---|---|---|---|
| Product Interaction | Usage Data | Analytics | Yes | No |
| Performance Data | Diagnostics | Analytics, App Functionality | Yes | No |
| Other Diagnostic Data | Diagnostics | Analytics, App Functionality | Yes | No |

## Change

| Data type | Change |
|---|---|
| Device ID (Identifiers) | Add the purpose "Analytics". Keep "App Functionality", linked: Yes, tracking: No |

## Compare with what is there now (the app's privacy file already lists these)

All with the purpose App Functionality, linked: Yes, tracking: No:
Name, Email Address, Phone Number, Precise Location, Photos or Videos, Audio Data, Other User Content, User ID.

## Do not mark

- Crash Data: the app does not send crash reports yet.
- Search History: the recorder keeps the length of a search and its number of results, never the text.
- Advertising Data, Third-Party Advertising: not used.

## Why "linked: Yes"

The events carry no name or account, but when someone writes to a business the event includes the
conversation number, and our database knows whose conversation it is. So the data could be connected
to a person. Saying "Yes" is the accurate answer. To say "No", that number would have to be removed first.

## What must be true on the same day

1. The website policy (buddy-admin, /privacidad, version 1.1) is published and users are told about the change (section 11 of the policy promises it).
2. Migration 068 (nightly job) is active. Without it, "30 days" in the policy is not true: nothing deletes old events.
3. `TELEMETRY_INGEST=on` in buddy-core.
4. `enabledInThisVersion = true` in Telemetry.swift, and the new app version.

Android: the recorder does not exist there yet. Google Play's Data safety form changes only when it does.
