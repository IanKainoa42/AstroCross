# AstroCross App Privacy review

The pilot lobby writes to the public CloudKit database in
`iCloud.com.ianrichardson.ASTRORACER`. The previous policy omitted this.

Published and verified in App Store Connect on October 2, 2026:

- User ID: Game Center player identifiers and CloudKit record identifiers.
- Gameplay Content: selected ship and invitations/replies.
- Product Interaction: multiplayer presence/activity and update timestamps.
- Game Center display names are player handles; include these in the User ID disclosure.
- Purpose: App Functionality only.
- Linked to the user: Yes.
- Tracking: No.

Local preferences, custom tracks and ownership caches stay on device. Apple
processes StoreKit payments; the app has no developer payment backend, ads or
analytics SDK. Review the actual questionnaire categories before publishing.

Policy: https://iankainoa42.github.io/AstroCross-support/privacy-policy.html
Apple guidance: https://developer.apple.com/app-store/app-privacy-details/

First-time hull purchases must be added through the web interface to the same
review draft as app version 1.0: Bulwark, Wraith, Hornet, Comet.
