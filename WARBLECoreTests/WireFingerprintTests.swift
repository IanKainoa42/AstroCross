import CryptoKit
import Foundation
import Testing
import simd
@testable import WARBLECore

/// Safeguard: anything two boards must agree on goes through one
/// fingerprint, pinned to `OnlineVersions.simulationVersion`. Change any of it and
/// this fails until the version is bumped, so a guest on an older build is
/// turned away at the door with a reason instead of racing on mismatched
/// rules (build 9: an unbumped `PlayerInput` change left a guest's ship on
/// autopilot with no error).
///
/// Three parts, reported separately when the fingerprint moves:
/// - wire: every payload case encoded from fixed values, tuning defaults included
///   (the format fingerprint hashes the same fixtures with tuning values blanked).
/// - snapshots: keyframe cadence and ring size.
/// - physics: the online race configuration. The guest predicts its own
///   ship on its own build's numbers, so a feel change the host has and the
///   guest does not shows up as corrections on every rail strike.
/// - flight: two pilots flown by script round every online track, weapons
///   and all. Catches a physics change made in code rather than in a
///   constant (a new track piece, a damage rule). Bots stay off the grid:
///   they fly only on the host, so their changes need no bump.
/// - tracks: every online track's blueprint. A guest on old geometry draws
///   the host's ships off the rails.
@Suite("Wire fingerprint") struct WireFingerprintTests {
    /// One entry per wire version, oldest first. When the fingerprint moves:
    /// bump `OnlineVersions.simulationVersion` and ADD the new version's line.
    /// Never edit an existing line -- that is the very bump this guards.
    static let pinned: [UInt16: String] = [
        40: "946fc2f3f5851fc4",
        41: "f85fcb78f9a565c3",
        42: "a4cae5d7824384cf",
        43: "379f27e233889405",
        44: "ab8d98fb4cd8e5c7",
        45: "7944769d63170e97",
        46: "f26fb6b98ac9fb5f",
        47: "19d2a431e4050d25",
        48: "d66863c69d866089",
        49: "447080743e91d0ef",
        50: "ffb49e4d5ad57985",
        51: "10e952cb6f222001",
        52: "6135168dec27ddd4",
        53: "57c50951cd166573",
        54: "0620b30407f876cf",
        55: "ba34ee4d66f621df",
        56: "1a687f4165c633d1",
        57: "11e13a0fd873fdc4",
        58: "8011c4bb2d6e1907",
        59: "d2fb686bed47ec46",
        60: "0ba0f7ef05094b40",
        61: "b2cc87db8044193d",
        62: "c322acd546265772",
        63: "e914c43a14910108",
        64: "dff178dd76bd0b75",
        65: "4b7e8294e67d962a",
        66: "f00ff30dc39485ec",
        67: "941fbd76607ec9d9",
        68: "024f4d6445dc8194",
        69: "f562a577eb2dabbd",
        70: "457e18f3a505fd69",
        71: "4407e65a11ce8494",
        72: "da357991cbf94403",
        73: "afd395070d762b72",
        74: "ae89116f204be035",
        75: "58da30a74822370f",
        77: "aaa21ae872552dc8",
        78: "a5b78d81824b6e90",
        79: "f86c704205009836",
        80: "44f44bef61f436a1",
        81: "0fbd9427ccbb597e",
        82: "794f91904fb07a06",
        83: "eedd59f0e7aa7d85",
        84: "02e95093b771286e",
        85: "00dc5cfd2757ac0d",
        86: "b6976cb911ca5f8c",
        87: "3ae0e881d14dd9c7",
        88: "0c8f3e8a9829c585",
        90: "753b94dc5e9e9a58",
        // 89: build 153 on berm-bowls-ruts (berm bowls, ruts, heavy bumps). Its own 87 and 88
        // pins ("02f4cded5ef64375", "c1c302693863cffb") were a different history from main's
        // 87/88 above; keys can't repeat, so main's lines stay and 89 is carried as-is.
        89: "091b92e38a08b655",
        // 91: berm-bowls-ruts merged onto main (jump guidance + iPhone defaults + berm bowls).
        91: "462b6296c9c7137d",
        // 92: Whoop Yard, Gate Pick and Outer Bowl rebuilt without jumps; Pinwheel, Ribbon, Snapback added.
        92: "2f269565f859352b",
        // 93: berm bowls steepen toward the rail (height^curve), are sized for race speed, and have a soft (squish) top.
        93: "c6edc2bc4b1aeb26",
        // 94: the wire fixtures cover `.display(maxFrameRate:)` (wire 83). Physics, tracks and flight are unchanged.
        94: "21ccd0304a81da3e",
        // 95: hull repair: a pit stop each race (+25%, floor 50%), a lap repair, self-repair; Lady Lamp added as a built-in. Wire 84.
        95: "ea3c860f4e5d4632",
        // 96: gentler hull repair defaults: 15% a race, no starting floor, 2% a lap, self-repair off.
        96: "48c104f0eb54bc9f",
        // 97: berm carve (the drop back down a bowl's face turns along the berm, 30) and rebound (half the push on the way down); the squish release no longer kicks (0.6 -> 0). Wire 85.
        97: "4d82544fc2509daa",
        // 98: one locked online ruleset (the stock tuning); a corner berm's drop only bleeds (carve 20) except the berm pump (25% of the drop's work along the road, per height lost); rhythm pockets keep 160's carve (bermPocketReturn 0.5); bowl width doubled (share up to 2, stock 1.0, climb grows with width); Berm drive and Rut drive cap off the ship's own full-burn top speed. Wire 86.
        98: "f940a442ae9e76dd",
        // 99: one impact soak: a hard square hit on a rail, berm rail, jump face landing rail or island soaks up to 60% of its speed into the wall (impactSoak, impactSoft 0.6, impactHard 3); speed along the wall untouched. Wire 87.
        99: "25e062ddf56ed32f",
        // 100: lasso casts and holds stop at island surfaces. Wire 87.
        100: "59f2ae62c81b959e",
        // 101: solo glide thrust gain replaces the fixed ramp in configuration. Wire 87.
        101: "b9eee0ea566842dd",
        // 102: exclusive jump approaches and thin forward-tilted repulsors. Wire 87.
        102: "9b02107e1b89f693",
        // 103: ride cutouts repel only at the launch lip. Wire 87.
        103: "a2b0689a240be98b",
        // 104: thin jump brushes with independent landing angles. Wire 87.
        104: "fe35b5d5e81661c6",
        // 105: shared glide controls and a match-local course on GO. Wire 88.
        105: sharedFlightFingerprint,
        // 106: the wire fixtures cover `.loaded(race:)` (wire 89). Physics, tracks and flight are unchanged.
        106: loadGateFingerprint,
        // 107: glide modes use the full pump setting. The pinned flight uses standard handling.
        107: glidePumpFingerprint,
        // 108: every built-in shortened and re-bermed (Dec 2026). Physics and flight are unchanged.
        108: shorterTracksFingerprint,
        // 109: new built-in berby medo (bunker tooth styles, time warps, berm flare).
        109: berbyMedoFingerprint,
        // 110: release on loss of outgoing face contact, including build 172's track.
        110: outgoingFaceFingerprint,
        // 111: a deeper start grid (pole 0.6 back, gaps 0.55 opening 4% a slot, packed in on short laps); inside berms laid on the piece's plain width with their own width, smoother curves (0.008 resample) and a pinch more drive (x1.3, cap +5%). Wire 91.
        111: bermsGridFingerprint,
        // 112: five bolts and five lassos a race (ammo rides the snapshot), the experimental fuel rules in the tuning (off by default), and bolt hits shove 65% less and spin 3x harder (dead-centre floor 0.3 -> 0.6). Wire 93.
        112: resourceLimitsFingerprint,
        // 113: Ian's 2026-12-21 playtest pass: ship size is physical (collision radius 0.048 x 1.3 = 0.0624 on the stock and online grid), the counter-turn charges at 180 degrees (was 270), new races are two laps and auto laps run 2-7 (was 3-10). Wire 93.
        113: playtestTuningFingerprint,
        // 114: snowboard-style carve edge and sideways scrub (steering alone controls speed; retro braking removed), bermPump default 0.35. Wire 94.
        114: snowboardCarveFingerprint,
        // 115: carveEdge rides the snapshot in thousandths (was hundredths) so a guest predicts the host's carve; wire 95.
        115: carveEdgePrecisionFingerprint,
        // 116: carve defaults 0.1, new races on Auto laps (2-7 by length), new built-in Croikey!. Wire 95.
        116: croikeyDefaultsFingerprint,
        // 117: bolt hits tumble the victim: no forward shove from behind, a quarter more spin, a 1.4 s roll with slow spin decay and roll drag. The tumble left rides the snapshot (wire 96).
        117: boltTumbleFingerprint,
        // 118: jump bristles restored to before build 173: the pad no longer brakes a square arrival, the landing brushes and exit pad push a nearby hull away and forward whether it arrives or rides out, and the lip throw releases half a hull off the lip.
        118: jumpBristleFingerprint,
        // 119: quarter-pipe berms (squish removed), grind-only boost on rounded coping, center spine, extended Hold, optional track forks. Wire 96.
        119: quarterPipeSpineForkFingerprint,
        // 120: grind tilt and fork/berm-airborne state ride the snapshot (wire 97) so guests predict quarter-pipe grinds and forks.
        120: grindForkOnWireFingerprint,
        // 121: berm lip launch before Hold-deck skip, quarter-pipe deck transition climb, inside-berm groove on light rail scrape.
        121: bermDeckLaunchFingerprint,
        // 122: centre-spine lay, fork bypass geometry, inside-berm groove reconciliation (TestFlight after #136).
        122: post136ReleaseFingerprint,
        // 123: capped quarter-pipe lip skim (bermLipAirCap), harder launch gate.
        123: bermLipSkimFingerprint,
        // 124: crest launch from along-road speed so corner burns leave the lip.
        124: crestBermLaunchFingerprint,
        // 125: longer lip skim, rail hold skipped in air, ballistic vertical.
        125: lipSkimHangFingerprint,
        // 126: lip skim height-only (no peel drift), coping snap while airborne.
        126: lipSkimRailSnapFingerprint,
        // 127: quarter-pipe arc height-only; screen-up lift; coping snap.
        127: lipSkimArcFingerprint,
        // 128: preserve guest flight through apex and landing (wire 98).
        128: guestFlightFingerprint,
        // 129: the wire fixtures cover hull parts on `.profile` (wire 99). Physics, tracks and flight are unchanged.
        129: hullPartsFingerprint,
        // 130: hops off a berm's lip float: twice the hang, the climb turned round over the flight instead of cut at the lip and kicked back at the landing, looser steering in the air.
        130: floatJumpFingerprint,
        // 131: a grind lasts while the ship stays on the green (berm lip, rail, a spine's flat top, now sized off the spine); a thrown ship settles onto a jump's landing wall.
        131: grindFingerprint,
        // 132: Ian's dial-in sheet: jumps run on along the berm's face, a berm's lip rail locks, a spine is a box you slide off, the inside berm is a cut that holds the nose, kickers are gone.
        132: dialInFingerprint,
        // 133: a jump that comes down past its berm or on teeth crashes on the flat; rails slide and never hold; full engine on a spine bar.
        133: crashFlatFingerprint,
        // 134: a berm face grips; a jump may land on the next berm; rails neither pin nor hurt at their end; jump boosts halved.
        134: bermGripFingerprint,
        // 135: a berm's lip stands at 45 degrees; face grip 2; carve build and scrub 0.15.
        135: lip45Fingerprint,
        // 136: a weapon's first tap lights its targeting laser, the second fires; a sling costs a lasso.
        136: aimLaserFingerprint,
        // 137: bumping samples (shipBrace, shipLeanBounce; stock is 0 and flies as before).
        137: bumpStyleFingerprint,
        // 138: teeth hit square and unpadded, no longer notch the berm facing them; grid 10% tighter.
        138: toothBiteFingerprint,
        // 139: Claw, Wetzel, Floopfinity, Bozo, Omega and Serpent scaled up (wider road, bigger corners).
        139: widerTracksFingerprint,
        // 140: edge bumpers toggle and kill points; a spine bar is a wall from the side; ruts looser with a clean-slide boost; lip rail charges slower to 10%, spine to 16%; thrust pressure (solo).
        140: openEdgesFingerprint,
        // 141: gun and lasso mounts (solo); a missed berm landing is scaled hull damage and a rattle, not a wreck; over an open edge a ship drifts off (solo); whole teeth only beside a berm; the outside rail eases in after a hairpin; two Shave Ice inside-line stubs gone.
        141: weaponMountsFingerprint,
        // 142: edge bumpers are the host's call online and off by default; berm Slope capped at 200% (four tracks clamped); last place's bolt lands up to 35% harder.
        142: fallOnlineFingerprint,
        // 143: the place handicap is speed too (last place +6% thrust and top speed, by place) and rides the snapshot.
        143: trailSpeedFingerprint,
        // 144: a stunned ship takes no push along its own travel from a touch, and the ship that ran into it loses that much.
        144: stunAnchorFingerprint,
        // 145: a bolt up the tail of a burning ship lands at 35%; a ship hold let go at the end of its safe time slings the holder at the ship.
        145: blockSlingFingerprint,
        // 146: an open edge's last hull width is a rim that soaks speed; Bristler's and Shark Bait's islands moved to mid-road.
        146: edgeRimFingerprint,
        // 147: the hull meets other hulls and bolts as a capsule, 10% longer and 8% narrower than the old circle.
        147: capsuleHullFingerprint,
        // 148: rails, edges and islands keep the hull off by its real reach (narrower side on, longer nose on), and a ship burning in place for 2.5 s is set back on the road.
        148: hullReachFingerprint,
        // 149: fork bypasses connect to the main road, preserve route identity for placement, bots and weapons, and support one route consistently.
        149: forkRouteFingerprint,
        // 150: every built-in track redrawn as a shorter professional circuit in `ProfessionalLayouts.swift`; bundled JSON reshapes removed.
        150: professionalTrackLayoutsFingerprint,
        // 151: the physics oval's straights and corner radii match its blurb so glide bots finish within pace budget.
        151: ovalGlidePaceFingerprint,
        // 152: Bristler widened (`stadiumLane`) and opened so rhythm boxes and parallel straights race cleanly.
        152: bristlerWidthFingerprint,
        // 153: online stock race speed is 100% (`defaultOnlineRaceSpeed`) and the host's speed pick rides locked tuning.
        153: "79a18e4219f37e74",
        // 154: main's sim 153 plus #195: bully+grapple bumping, void fall keeps spin, guest link stops on match failure.
        154: combinedBumpingOnMainFingerprint,
        // 155: Ian's own 33 built-in tracks are back (`Tracks/<id>.json` and `TrackCatalog.sourceBlueprints` as of sim 149).
        155: originalTracksFingerprint,
        // 156: a bare edge resists at 35% of b220's strip, and Race Tuning has the slider (the host's online);
        // hairpin walls and bridge decks are bare edges too; two ships touch at the average drawn hull and a knock on the tail's side turns it.
        156: edgeFrictionFingerprint,
        // 157: 3D Supercross vertical rhythm sections (doubles, triples, quads, tabletops, whoops) and jumps on Soggy Gram, Whoop Yard, and Gate Pick.
        157: supercrossRhythmsFingerprint,
        // 158: Gate Pick's double moves to the start straight; no mound where the grid forms up.
        158: gatePickJumpsFingerprint,
        // 159: long rolling jumps that pay speed, soft landings, no redline stall, wider gears.
        159: rollingJumpsFingerprint,
        // 160: big ballistic jumps: one gravity, no thrust or grip in the air.
        160: projectileJumpsFingerprint,
        // 161: a perfectly timed upshift burns harder for half a second (gears only).
        161: perfectShiftFingerprint,
        // 162: steering and gas work in the air, a jump over a bare edge is only out where it lands, rounder mounds, carve buildup 0.3.
        162: airSteerFingerprint,
        // 163: Genesis is a built-in, and teeth a berm took away no longer spoil a landing.
        163: genesisFingerprint,
    ]

    #if DEBUG
    private static let jumpBristleFingerprint = "1524f0606b616bca"
    #else
    private static let jumpBristleFingerprint = "b96c100c77211e2e"
    #endif

    #if DEBUG
    private static let boltTumbleFingerprint = "c9313687887f7d18"
    #else
    private static let boltTumbleFingerprint = "f7b7ffad35f40561"
    #endif

    // The scripted flight differs under optimization (also reproduced
    // on v104). Keep an exact expectation for each build configuration.
    #if DEBUG
    private static let sharedFlightFingerprint = "c1575549fa4fc65e"
    #else
    private static let sharedFlightFingerprint = "4febb7a7d2446e9e"
    #endif
    #if DEBUG
    private static let glidePumpFingerprint = "9e0ab34baec0f311"
    private static let loadGateFingerprint = "5bf4f9463b126a82"
    private static let outgoingFaceFingerprint = "cf1f721a4f946028"
    private static let bermsGridFingerprint = "7e0a5c44514bd122"
    private static let shorterTracksFingerprint = "979003134dfbe748"
    #else
    private static let glidePumpFingerprint = "332124c0754a0fd0"
    private static let loadGateFingerprint = "3078d8e1c4eb06c5"
    private static let outgoingFaceFingerprint = "be287c1544728f75"
    private static let bermsGridFingerprint = "946fa3055324bbf8"
    private static let shorterTracksFingerprint = "05ca888cfcab6559"
    #endif
    private static let resourceLimitsFingerprint = "901b25640048d45d"
    #if DEBUG
    private static let quarterPipeSpineForkFingerprint = "81f74a875bca5610"
    #else
    private static let quarterPipeSpineForkFingerprint = "28358ecb6e2c2f12"
    #endif
    #if DEBUG
    private static let grindForkOnWireFingerprint = "0cdf4e1a9065670c"
    private static let bermDeckLaunchFingerprint = "40379aa2668384f4"
    private static let post136ReleaseFingerprint = "8831a45077d4bb28"
    private static let bermLipSkimFingerprint = "020e3d0622e7e643"
    private static let crestBermLaunchFingerprint = "54d7210efa78d499"
    private static let lipSkimHangFingerprint = "28c12676a8d2629b"
    private static let lipSkimRailSnapFingerprint = "7dd004a3551f4aaa"
    private static let lipSkimArcFingerprint = "8c5f820fb3cf28fd"
    private static let guestFlightFingerprint = "88d10cc03be499aa"
    private static let hullPartsFingerprint = "934249059a47d21a"
    private static let floatJumpFingerprint = "dfd222fc26155ed3"
    private static let grindFingerprint = "8a3e419d118356ea"
    #else
    private static let grindForkOnWireFingerprint = "0dc3b3ccce32a41d"
    private static let bermDeckLaunchFingerprint = "40379aa2668384f4"
    private static let post136ReleaseFingerprint = "8831a45077d4bb28"
    private static let bermLipSkimFingerprint = "020e3d0622e7e643"
    private static let crestBermLaunchFingerprint = "54d7210efa78d499"
    private static let lipSkimHangFingerprint = "28c12676a8d2629b"
    private static let lipSkimRailSnapFingerprint = "7dd004a3551f4aaa"
    private static let lipSkimArcFingerprint = "8c5f820fb3cf28fd"
    private static let guestFlightFingerprint = "5abfe59e9151252f"
    private static let hullPartsFingerprint = "bfe2b60f5cb6bea9"
    private static let floatJumpFingerprint = "f8ceb554a703f3a4"
    private static let grindFingerprint = "4324ca7f0e618859"
    #endif
    #if DEBUG
    private static let dialInFingerprint = "b14e4668f98fce16"
    #else
    private static let dialInFingerprint = "090f3d4281f5c008"
    #endif
    #if DEBUG
    private static let crashFlatFingerprint = "9e07c8c7775182ec"
    #else
    private static let crashFlatFingerprint = "7acbbfa47bfbaa25"
    #endif
    #if DEBUG
    private static let bermGripFingerprint = "8f9bf3fd54b9b252"
    #else
    private static let bermGripFingerprint = "1584cb64a32d2313"
    #endif
    #if DEBUG
    private static let lip45Fingerprint = "cfde6962e8d3ad78"
    #else
    private static let lip45Fingerprint = "7455327f230c032b"
    #endif
    #if DEBUG
    private static let aimLaserFingerprint = "1291f1ada677cd9b"
    #else
    private static let aimLaserFingerprint = "07e1c8732a2ba29b"
    #endif
    #if DEBUG
    private static let bumpStyleFingerprint = "6fc424a4b352c31e"
    #else
    private static let bumpStyleFingerprint = "80c46715b90e3815"
    #endif
    #if DEBUG
    private static let toothBiteFingerprint = "4b7a409fb3b743fe"
    #else
    private static let toothBiteFingerprint = "18f2d658bfc798da"
    #endif
    #if DEBUG
    private static let widerTracksFingerprint = "c70a055af7be7d8d"
    #else
    private static let widerTracksFingerprint = "f7f5fe418223e5ec"
    #endif
    #if DEBUG
    private static let openEdgesFingerprint = "eca162eac23dc6c7"
    #else
    private static let openEdgesFingerprint = "e8e3f9aca872728f"
    #endif
    #if DEBUG
    private static let hullReachFingerprint = "1445b6e70745934f"
    #else
    private static let hullReachFingerprint = "3371f499e9669e2f"
    #endif
    #if DEBUG
    private static let forkRouteFingerprint = "7c0ac0b2aec246c7"
    #else
    private static let forkRouteFingerprint = "339a65dcac8c3a36"
    #endif
    #if DEBUG
    private static let professionalTrackLayoutsFingerprint = "a106ed668811de97"
    #else
    private static let professionalTrackLayoutsFingerprint = "ba7cf2c9fba93594"
    #endif
    #if DEBUG
    private static let ovalGlidePaceFingerprint = "c2fbcbc21aecc336"
    #else
    private static let ovalGlidePaceFingerprint = "41c8f4ee7e35607a"
    #endif
    #if DEBUG
    private static let bristlerWidthFingerprint = "99bcc5dabe8c7e9a"
    #else
    private static let bristlerWidthFingerprint = "6ba89bc4431284e1"
    #endif
    #if DEBUG
    private static let edgeFrictionFingerprint = "4e3beea2dd74b4ae"
    #else
    private static let edgeFrictionFingerprint = "7615116a061666f2"
    #endif
    #if DEBUG
    private static let originalTracksFingerprint = "68cd8a5c51e3dde4"
    #else
    private static let originalTracksFingerprint = "c09ec6b132944efe"
    #endif
    #if DEBUG
    private static let combinedBumpingOnMainFingerprint = "c1f94275a895452f"
    #else
    private static let combinedBumpingOnMainFingerprint = "88aeabb60163a149"
    #endif
    #if DEBUG
    private static let rollingJumpsFingerprint = "105c92047cb0c5dc"
    #else
    private static let rollingJumpsFingerprint = "7f9a68f5e702096c"
    #endif
    #if DEBUG
    private static let perfectShiftFingerprint = "6145754a1b6ee2bb"
    #else
    private static let perfectShiftFingerprint = "6a063eca9a9f7a8c"
    #endif
    #if DEBUG
    private static let genesisFingerprint = "a34a850718fa45fa"
    #else
    private static let genesisFingerprint = "83f2709137d17bfb"
    #endif
    #if DEBUG
    private static let airSteerFingerprint = "521197bf0d8142f4"
    #else
    private static let airSteerFingerprint = "beb5a724441674eb"
    #endif
    #if DEBUG
    private static let projectileJumpsFingerprint = "80915ec57cbe86b4"
    #else
    private static let projectileJumpsFingerprint = "82cba994681f8e67"
    #endif
    #if DEBUG
    private static let gatePickJumpsFingerprint = "6a72071b88cd5f3b"
    #else
    private static let gatePickJumpsFingerprint = "49b576eff25daf7b"
    #endif
    #if DEBUG
    private static let supercrossRhythmsFingerprint = "1c2439766e816c28"
    #else
    private static let supercrossRhythmsFingerprint = "0f38f641948e4e49"
    #endif
    #if DEBUG
    private static let capsuleHullFingerprint = "eb4094626ee10de1"
    #else
    private static let capsuleHullFingerprint = "4b50904c9820c063"
    #endif
    #if DEBUG
    private static let edgeRimFingerprint = "ec3145245054b7bb"
    #else
    private static let edgeRimFingerprint = "1317b45563fe266a"
    #endif
    #if DEBUG
    private static let blockSlingFingerprint = "9931013325037c3b"
    #else
    private static let blockSlingFingerprint = "0a90c2378a0d3822"
    #endif
    #if DEBUG
    private static let stunAnchorFingerprint = "d91ef487af34b91f"
    #else
    private static let stunAnchorFingerprint = "86fb004e836975b2"
    #endif
    #if DEBUG
    private static let trailSpeedFingerprint = "1b79b67226ca97b7"
    #else
    private static let trailSpeedFingerprint = "49d0b5cc70283ddd"
    #endif
    #if DEBUG
    private static let fallOnlineFingerprint = "f69bc834465a2a50"
    #else
    private static let fallOnlineFingerprint = "76e1e1621c4d765c"
    #endif
    #if DEBUG
    private static let weaponMountsFingerprint = "8bde61ba299224a4"
    #else
    private static let weaponMountsFingerprint = "3e131717d693dce0"
    #endif
    private static let playtestTuningFingerprint = "7754ba81cfa36ca7"
    private static let snowboardCarveFingerprint = "04ae9ed287a47ad0"
    #if DEBUG
    private static let croikeyDefaultsFingerprint = "2fea65e36e498ba9"
    #else
    private static let croikeyDefaultsFingerprint = "10e35e8ed17c996f"
    #endif
    #if DEBUG
    private static let carveEdgePrecisionFingerprint = "3fff72037e26b5e8"
    #else
    private static let carveEdgePrecisionFingerprint = "71bacaa6fff2cf88"
    #endif
    #if DEBUG
    private static let berbyMedoFingerprint = "599d9d799bcd1b06"
    #else
    private static let berbyMedoFingerprint = "df616629b96f5503"
    #endif

    @Test func theSimulationFingerprintIsPinnedToTheCurrentSimulationVersion() throws {
        let parts = try Self.simulationParts()
        let fingerprint = Self.hash(parts.map(\.hash).joined())
        let version = OnlineVersions.simulationVersion
        let breakdown = parts.map { "  \($0.name): \($0.hash)" }.joined(separator: "\n")
        if Self.pinned[version] == nil {
            Issue.record("""
                Simulation v\(version) has no pinned fingerprint. Add \
                `\(version): "\(fingerprint)",` to WireFingerprintTests.pinned.
                \(breakdown)
                """)
        } else {
            #expect(Self.pinned[version] == fingerprint, """
                Physics, tracks, or flight data guests predict against has changed \
                under simulation v\(version). Bump `OnlineVersions.simulationVersion` to \
                v\(version + 1) and add `\(version + 1): "\(fingerprint)",` to \
                WireFingerprintTests.pinned (never edit an existing line). Format-only \
                changes go through `WireFormatFingerprintTests` and `formatVersion`.
                \(breakdown)
                """)
        }
        #expect(Self.pinned.keys.max() == version, "pinned has a simulation version newer than OnlineVersions.simulationVersion")
        #expect(Set(Self.pinned.values).count == Self.pinned.count, "two simulation versions pinned to one fingerprint")
    }

    @Test func versionsShareOneSourceOfTruth() {
        #expect(WireEnvelope.formatVersion == OnlineVersions.formatVersion)
        #expect(WireEnvelope.simulationVersion == OnlineVersions.simulationVersion)
        #expect(WireEnvelope.currentVersion == OnlineVersions.formatVersion)
    }

    /// The fixtures must reach every case: a case left out is a shape the
    /// fingerprint cannot see.
    @Test func theFixturesCoverEveryCase() {
        #expect(Set(Self.payloads().map(Self.payloadCase)).count == Self.payloadCases)
        #expect(Set(Self.events().map(Self.eventCase)).count == Self.eventCases)
    }

    // MARK: Parts

    /// Guest determinism: physics, tracks, scripted flight, and the raw wire
    /// fixture. The raw "wire" part is encoded with the real
    /// `TrackTuningSnapshot.defaults`, so a tuning-default change moves THIS
    /// fingerprint (simulation) and not the format fingerprint, which hashes the
    /// same fixtures with the tuning values normalised away
    /// (`WireFormatFingerprintTests.formatParts`). Part order is the order the
    /// single fingerprint always hashed (wire, physics, tracks, flight,
    /// snapshots), so every pinned line above stays valid.
    /// Stock online host setup: full race-speed clock, separate from solo defaults.
    static let onlineHostTuning: TrackTuningSnapshot = {
        var tuning = TrackTuningSnapshot.defaults
        tuning.raceSpeed = TrackTuningSnapshot.defaultOnlineRaceSpeed
        return tuning
    }()

    static func simulationParts(tuning base: TrackTuningSnapshot = onlineHostTuning) throws -> [(name: String, hash: String)] {
        // Online races the locked ruleset, the stock tuning: the physics
        // part is the tuning as the defaults stand (a default change moves
        // it), with the match's own fields as raceTuning sets them.
        let race = OnlineSeating.raceTuning(base, pilots: 2)
        var physicsTuning = base
        physicsTuning.trackID = race.trackID
        physicsTuning.onlineFrameRate = race.onlineFrameRate
        physicsTuning.rivalCount = TrackTuningSnapshot.defaults.rivalCount
        let physics = Data((String(describing: physicsTuning.configuration) + "|fork-route-v1").utf8)
        // Standard flight alone cannot detect changes to glide acceleration or pump.
        let glide = GlideMode.allCases.map { mode in
            var tuning = physicsTuning
            tuning.glideMode = mode
            return String(describing: tuning.configuration)
        }.joined(separator: "\n")
        let onlineIDs = Set(TrackCatalog.onlineTracks.map(\.id))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let tracks = try encoder.encode(TrackCatalog.builtInBlueprints.filter { onlineIDs.contains($0.id) })
        let wire = try encoder.encode(envelopes(tuning: base))
        let snapshots = Data(WireFormatFingerprintTests.snapshotStreamText.utf8)
        return [
            ("wire", hash(wire)),
            ("physics", hash(physics)),
            ("glide", hash(glide)),
            ("tracks", hash(tracks)),
            ("flight", hash(flight(tuning: base))),
            ("snapshots", hash(snapshots)),
        ]
    }

    static func envelopes(tuning: TrackTuningSnapshot = .defaults) -> [WireEnvelope] {
        payloads(tuning: tuning).enumerated().map {
            WireEnvelope(version: 0, sequence: UInt64($0.offset), payload: $0.element)
        }
    }

    /// Every online track, two pilots round a full lap on scripted pads,
    /// written out to the last bit. The pilot is this test's own, never the
    /// bot autopilot: bot changes run on the host only and must not demand a
    /// bump. Wrecks are off so both ships reach every feature on the lap;
    /// the wreck limits are already in the physics part.
    static func flight(tuning base: TrackTuningSnapshot = onlineHostTuning) -> String {
        TrackCatalog.onlineTracks.map { track in
            var tuning = OnlineSeating.raceTuning(base, pilots: 2)
            tuning.trackID = track.id
            tuning.rivalCount = 1
            tuning.hullDamage = false
            tuning.crashOutMode = false
            let configuration = tuning.configuration
            var engine = TrackEngine(track: track, configuration: configuration, laps: 3, pilots: 2)
            engine.state.phase = .racing
            engine.state.elapsed = 10
            var tick = 0
            while tick < 120 * flightSeconds, engine.state.cars.contains(where: { $0.lapsCompleted < 1 }) {
                var inputs: [Int: PlayerInput] = [:]
                for car in 0 ..< 2 {
                    var input = scriptedPilot(track: track, car: engine.state.cars[car], tick: tick)
                    input.fire = (tick + 60 * car) % 240 < 4
                    input.rope = (tick + 90 * car) % 360 >= 120 && (tick + 90 * car) % 360 < 200
                    inputs[car] = input
                }
                engine.step(inputs: inputs)
                tick += 1
            }
            let state = engine.state
            return "\(track.id) \(tick) \(state.cars) \(state.bolts) \(state.ropes) \(state.deformation.revision) \(state.finishOrder)"
        }.joined(separator: "\n")
    }

    static let flightSeconds = 300

    /// Aim at the centreline a little way ahead; gas under a fixed speed.
    static func scriptedPilot(track: TrackGeometry, car: CarState, tick: Int) -> PlayerInput {
        let placement = track.placement(of: car.position, near: car.sampleIndex)
        let ahead = track.samples[(placement.sampleIndex + 12) % track.samples.count].point
        let want = atan2(ahead.y - car.position.y, ahead.x - car.position.x)
        let error = atan2(sin(want - car.heading), cos(want - car.heading))
        let torque: Double = error > 0.05 ? 1 : error < -0.05 ? -1 : 0
        let thrust = simd_length(car.velocity) < 1.7 && abs(error) < 1.2
        return PlayerInput(tick: UInt64(tick), torque: torque, thrust: thrust)
    }

    @Test func theFlightLapsEveryOnlineTrack() {
        for line in Self.flight().split(separator: "\n") {
            let ticks = Int(line.split(separator: " ")[1]) ?? .max
            #expect(ticks < 120 * Self.flightSeconds, "\(line.prefix(40)): a scripted pilot never finished a lap, so the flight misses part of it")
        }
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    static func hash(_ text: String) -> String { hash(Data(text.utf8)) }

    // MARK: Fixtures -- fixed values only, never anything a race produced

    static func payloads(tuning: TrackTuningSnapshot = .defaults) -> [WirePayload] {
        let input = PlayerInput(tick: 1234, torque: -0.75, thrust: true, fire: true, tractor: false, rope: true, launchReaction: 0.21)
        var series = GrandPrix(rounds: 4, cars: 3)
        series.results = [[2, 0, 1]]
        series.trackIDs = ["oval"]
        var setup = tuning
        var course = TrackCatalog.builtInBlueprints.first { $0.id == "ladylamp" }!
        course.id = "custom_fixture"
        setup.trackID = course.id
        setup.sharedCourse = OnlineCourse(course)
        setup.glideMode = .flow
        setup.glideStart = 0.25
        setup.glideBuildup = 1.5
        var lobby = OnlineLobby(race: 2, votes: ["G:host": "oval"], secondsLeft: 12, series: series)
        lobby.preview(setup, course: setup.sharedCourse)
        let state = fixtureState(tuning: tuning)
        var bent = state.deformation
        bent.bend(.left, around: 40, by: 0.05, radius: 0.24, cap: 0.3, track: fixtureTrack)
        var carved = state.rutMap
        carved.deposit(around: 40, normalizedOffset: 0.25, amount: 0.5, radius: 2)
        return [
            .input(seat: 2, race: 3, values: [input]),
            .snapshot(RaceSnapshot(state, race: 3, inputTicks: [0: 100, 2: 98])),
            .snapshotDelta(SnapshotDelta(from: RaceSnapshot(state, race: 3, inputTicks: [0: 100, 2: 98]),
                                         base: RaceSnapshot(state, race: 3, inputTicks: [0: 100, 2: 98]))!),
            .snapshotAck(tick: 100),
            .events(events()),
            .rails(RailSnapshot(bent, since: state.deformation, inputTicks: [2: 98])),
            .ruts(RutSnapshot(carved, since: state.rutMap, inputTicks: [2: 98])),
            .ready,
            .hello,
            .seating(plan: ["G:host": 0, "G:guest": 2], tuning: tuning),
            .ping(nanoseconds: 123_456_789),
            .pong(nanoseconds: 123_456_789),
            .lobby(lobby),
            .vote(trackID: "serpent"),
            .go(race: 2, tuning: setup, series: series, inputDelayTicks: 8),
            .inputDelay(ticks: 8),
            .profile(seat: 2, hull: .manta, parts: ["wing_glide", "jet_torch"]),
            .display(maxFrameRate: 120),
            .loaded(race: 3),
        ]
    }

    static func events() -> [TrackEvent] {
        let p = SIMD2(1.5, -2.25)
        return [
            .railStrike(car: 1, position: p, severity: 0.5, angle: 0.25, impactSpeed: 2),
            .shipContact(first: 0, second: 2, position: p, severity: 0.75),
            .lapCompleted(car: 2, lap: 1, seconds: 31.5),
            .carFinished(car: 2, place: 1),
            .boltFired(car: 1, position: p),
            .boltHit(car: 1, target: 2, position: p),
            .ropeCast(car: 0, target: .car(2), from: p, to: -p),
            .ropeSnapped(car: 0, target: .wall(p)),
            .carWrecked(car: 2, position: p, velocity: -p, place: 3),
            .impact(car: 0, share: 0.875),
            .raceFinished(place: 2),
            .launch(car: 1, grade: .good, reaction: 0.25),
            .relit(car: 2),
            .countered(car: 2, holder: 1, zap: true, from: p, to: -p),
        ]
    }

    static let fixtureTrack = TrackCatalog.track(id: "oval")

    static func fixtureState(tuning base: TrackTuningSnapshot = .defaults) -> TrackState {
        var tuning = base
        tuning.trackID = "oval"
        tuning.rivalCount = 2
        var state = TrackEngine(track: fixtureTrack, configuration: tuning.configuration, laps: 3, pilots: 2).state
        state.tick = 4321
        // Fixed, not the configured start value (0.7 today): the wire fixture must
        // not carry a tuning default, or the format fingerprint would see it.
        state.timeScale = 0.7
        state.phase = .racing
        state.elapsed = 36
        for index in state.cars.indices {
            state.cars[index].position = SIMD2(Double(index), 0.5)
            state.cars[index].heading = 0.5 * Double(index)
            state.cars[index].velocity = SIMD2(1.25, -0.5)
            state.cars[index].damage = 0.25
            state.cars[index].sampleIndex = 10 * index
            state.cars[index].lapProgress = 0.5
            state.cars[index].lapsCompleted = 1
            state.cars[index].strikeCooldown = 3
            state.cars[index].ropeCharge = 0.5
        }
        state.cars[2].wrecked = true
        state.finishOrder = [1]
        state.bolts = [Bolt(owner: 0, position: SIMD2(0.25, 0.75), velocity: SIMD2(3, 0), sampleIndex: 12, ticksLeft: 40)]
        state.ropes = [Rope(owner: 1, target: .car(0), ticksLeft: 60)]
        return state
    }

    // MARK: Case coverage -- no `default:`, so a new case will not compile here

    static let payloadCases = 19
    static func payloadCase(_ payload: WirePayload) -> Int {
        switch payload {
        case .input: 0
        case .snapshot: 1
        case .events: 2
        case .rails: 3
        case .ruts: 4
        case .ready: 5
        case .hello: 6
        case .seating: 7
        case .ping: 8
        case .pong: 14
        case .lobby: 9
        case .vote: 10
        case .go: 11
        case .profile: 12
        case .snapshotDelta: 15
        case .snapshotAck: 16
        case .inputDelay: 17
        case .display: 18
        case .loaded: 19
        }
    }

    static let eventCases = 14
    static func eventCase(_ event: TrackEvent) -> Int {
        switch event {
        case .railStrike: 0
        case .shipContact: 1
        case .lapCompleted: 2
        case .carFinished: 3
        case .boltFired: 4
        case .boltHit: 5
        case .ropeCast: 6
        case .ropeSnapped: 7
        case .carWrecked: 8
        case .impact: 9
        case .raceFinished: 10
        case .launch: 11
        case .relit: 12
        case .countered: 13
        }
    }
}
