# AstroCross 1.0 (58) — release preparation

Prepared October 2, 2026. App Store Connect app: 6811454751.

- Build 58 uploaded, processing VALID, audience APP_STORE_ELIGIBLE.
- Build 58 attached to App Store version 1.0.
- Release after approval is configured. Nothing submitted for App Review.
- 275 Swift package tests in 29 suites passed.
- Release archive/export/upload passed; simulator build/install/launch and landscape race UI inspected.
- Screenshot UI test passed after adding its required MainActor annotation.
- All four non-consumable product IDs match code/StoreKit/ASC; review screenshots COMPLETE.
- Three iPhone and three iPad App Store screenshots COMPLETE.
- Listing updated for 14 circuits, Track Builder, pilot lobby and cosmetic hulls.
- Support/privacy URLs respond. CloudKit disclosure published in AstroCross-support commit f855051.

## Remaining browser steps

1. Sign in to App Store Connect. API credentials work; browser sessions are signed out.
2. Update App Privacy for public CloudKit lobby identifiers and gameplay content,
   linked to the user, App Functionality only, no tracking. See
   `fastlane/metadata/app_privacy_review.md` for source-derived declarations.
3. Add Bulwark, Wraith, Hornet and Comet to the same review draft as version 1.0.
   Apple requires the web interface for a first In-App Purchase submission:
   https://developer.apple.com/documentation/appstoreconnectapi/managing-in-app-purchases
4. Verify that draft has this version/build and all four purchases, then obtain
   explicit confirmation immediately before submitting with auto-release enabled.

Physical cross-device Game Center/IAP acceptance was not performed in this run.
The original checkout's pre-existing edits and archive artifacts were preserved.
