# Connection Failure UX

Every online connection failure in AstroCross shows a specific, human-readable reason — never a generic "connection failed".

## Architecture

The failure-to-message mapping lives in `WARBLECore/ConnectionFailure.swift`:

- **`ConnectionFailureReason`** — exhaustive enum of every way a connection can fail, with associated data where needed (peer names, version numbers, error details).
- **`InviteNotice`** — transient notices about invite progress (accepted, declined, joining, etc.) that aren't fatal failures.

Both are `Codable`, `Equatable`, and `Sendable` so they're safe across concurrency boundaries.

## Adding a new failure reason

1. **Add a case** to `ConnectionFailureReason` in `WARBLECore/ConnectionFailure.swift` with any associated data needed (e.g., peer name, error code).

2. **Add the user message** in the `userMessage` computed property. Messages should be:
   - Actionable where possible ("Sign in to Game Center", "update AstroCross")
   - Specific about who needs to act ("Alice needs to update", not "someone needs to update")
   - Brief but complete

3. **Add a test** in `WARBLECoreTests/ConnectionFailureTests.swift` verifying the copy is non-empty and mentions the relevant information.

4. **Wire it up** in `OnlineMatchCoordinator.swift` or `GameCenter.swift` — use `status = .failed(reason: .yourNewCase)` at the failure site.

## Current failure categories

### Authentication
- `notSignedIn` — needs to sign into Game Center
- `authFailed(detail:)` — auth failed with a reason
- `authTimeout` — Game Center didn't respond
- `multiplayerRestricted` — Screen Time / parental controls

### Matchmaking
- `cancelledByUser` — player cancelled
- `matchmakingUnavailable` — Game Center service down
- `connectionTimeout` — network timeout
- `communicationFailure(detail:)` — Game Center comms error
- `invitationsDisabled` — disabled in settings
- `alreadyInMatch` — must leave current match first

### Invite responses
- `inviteDeclined(name:)` — they said no
- `inviteDeliveryFailed(name:)` — couldn't reach them
- `inviteIncompatible(name:)` — needs to install/update
- `inviteUnableToConnect(name:)` — may be offline
- `inviteNoAnswer(name:)` — no response
- `allInvitesDeclined(lastName:)` — everyone said no

### Wire protocol
- `wireMismatch(peerName:peerVersion:localVersion:)` — incompatible builds, tells who needs to update
- `wireUnreadable(peerName:)` — packet decode failed

### Handshake
- `connectTimeout` — peer never connected after matchmaking
- `handshakeTimeout` — peer connected but never answered
- `peerLeftBeforeStart(name:)` — left during setup

### During race
- `hostLeft(name:)` — host gone, race over for guests
- `gridMismatch` — host/guest disagree on car count
- `sendFailed(detail:)` — network send error
- `everyoneLeft` — all peers gone, now racing bots

### General
- `matchEnded(detail:)` — unexpected match end
- `pickerUnavailable` — couldn't open Game Center picker
- `inviteOpenFailed` — couldn't open invitation
- `gameCenterError(code:detail:)` — catch-all for other GK errors

## Transient notices (`InviteNotice`)

These appear briefly during invite flow and aren't failures:
- `signingIn` — signing into Game Center
- `joining(hostName:)` — joining someone's match
- `accepted/declined/etc.(name:)` — invite responses
- `pilotDropped/pilotBack(name:)` — player drop/rejoin
- `wireMismatch/unreadablePacket(name:)` — protocol issues shown as notices when not fatal

## Testing

Run the WARBLECore tests to verify all reasons have non-empty messages:

```bash
xcrun swift test --filter ConnectionFailureTests
```

The `everyReasonHasNonEmptyMessage` test iterates all cases to catch regressions.
